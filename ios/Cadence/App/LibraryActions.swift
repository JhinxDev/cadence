import CadenceCore
import SwiftUI

/// Everything the listener does to songs, in one place, so that every screen and the queue agree.
@MainActor
@Observable
final class LibraryActions {
    private(set) var savingIds: Set<String> = []
    /// Heart state changed in this session, by track id.
    private var likes: [String: Bool] = [:]
    /// The same for albums, by album id.
    private var albumLikes: [String: Bool] = [:]
    /// Discovery songs saved in this session: track id to library id.
    private var savedIds: [String: String] = [:]
    /// Hidden or deleted in this session. Lists leave these out.
    private(set) var removedIds: Set<String> = []
    private(set) var hiddenArtists: Set<String> = []

    @ObservationIgnored private let services: CadenceServices
    @ObservationIgnored private let messages: MessageCenter
    @ObservationIgnored private let router: Router
    @ObservationIgnored private let library: LibraryModel

    init(services: CadenceServices, messages: MessageCenter, router: Router, library: LibraryModel) {
        self.services = services
        self.messages = messages
        self.router = router
        self.library = library
    }

    func reset() {
        savingIds = []
        likes = [:]
        albumLikes = [:]
        savedIds = [:]
        removedIds = []
        hiddenArtists = []
    }

    // MARK: - State

    func isLiked(_ track: Track) -> Bool { likes[track.id] ?? track.isStarred }

    func isLiked(album: AlbumCard) -> Bool {
        albumLikes[album.id] ?? (album.isLiked || library.likedAlbums.contains { $0.id == album.id })
    }

    func isLiked(album: AlbumDetail) -> Bool { albumLikes[album.id] ?? album.isStarred }

    /// A server without likes can only keep likes for albums that are in the library.
    func canLike(albumId: String) -> Bool { services.has(.likes) || !albumId.hasPrefix("ext:") }

    func isInLibrary(_ track: Track) -> Bool { track.inLibrary || savedIds[track.id] != nil }

    /// The track with what this session changed.
    func current(_ track: Track) -> Track {
        var track = track
        track.isStarred = isLiked(track)
        if let libraryId = savedIds[track.id] {
            track.inLibrary = true
            track.navidromeId = libraryId
        }
        return track
    }

    func shown(_ tracks: [Track]) -> [Track] {
        tracks.filter { !removedIds.contains($0.id) && !hiddenArtists.contains($0.artist) }
    }

    // MARK: - Playing

    func play(_ tracks: [Track], startAt index: Int? = nil, context: PlaybackContext = .tracks, shuffled: Bool = false) {
        services.player.play(tracks: tracks.map(current), startAt: index, context: context, shuffled: shuffled)
    }

    func playNext(_ tracks: [Track]) {
        let hadQueue = !services.player.queue.entries.isEmpty
        services.player.playNext(tracks.map(current))
        if hadQueue { messages.show("Playing next", undo: { [weak self] in self?.undoQueueChange() }) }
    }

    func addToQueue(_ tracks: [Track]) {
        let hadQueue = !services.player.queue.entries.isEmpty
        services.player.addToQueue(tracks.map(current))
        if hadQueue { messages.show("Added to queue", undo: { [weak self] in self?.undoQueueChange() }) }
    }

    func undoQueueChange() {
        services.player.undoLastQueueChange()
    }

    func startRadio(from track: Track, mode: RadioMode) async {
        messages.show("Starting a radio from \(track.title)")
        let started = await services.radio.startRadio(from: current(track), mode: mode, title: "\(track.title) radio")
        if !started, let problem = services.radio.lastError {
            messages.show(problem, isError: true)
        }
    }

    // MARK: - Like, save, delete

    func toggleLike(_ track: Track) async {
        guard let account = services.account else { return }
        let liked = !isLiked(track)
        let before = library.likedEntry(of: track)
        apply(liked: liked, to: track)
        var entry = current(track)
        entry.likedAt = nil
        library.likeChanged(entry, liked: liked)
        let sent = library.likeSent()
        defer { library.likeSettled(sent) }
        do {
            var savedAs: String?
            if services.isCompanion {
                savedAs = try await services.api.starTrack(
                    account: account, trackId: track.id, starred: liked, autoSave: false
                ).savedNavidromeId
            } else {
                try await services.subsonic.starTrack(
                    account: account, songId: track.navidromeId ?? track.id, starred: liked
                )
            }
            guard services.isStill(account) else { return }
            if let savedAs, savedAs != track.id, !track.inLibrary {
                savedIds[track.id] = savedAs
                services.player.markTrackSaved(extId: track.id, navidromeId: savedAs)
            }
            services.record(liked ? .star : .unstar, track: track)
            services.subsonic.clearCachedListings()
            if !liked {
                messages.show("Removed from Liked", undo: { [weak self] in
                    Task { await self?.toggleLike(track) }
                })
            }
        } catch {
            guard services.isStill(account) else { return }
            apply(liked: !liked, to: track)
            library.likeChanged(before ?? entry, liked: !liked)
            messages.failure(liked ? "Couldn't like this song" : "Couldn't remove the like", error)
        }
    }

    func toggleLike(album: AlbumCard) async {
        await setLiked(!isLiked(album: album), album: album)
    }

    func setLiked(_ liked: Bool, album: AlbumCard) async {
        guard let account = services.account, let music = services.musicService else { return }
        let before = library.likedAlbums.first { $0.id == album.id }
        var entry = album
        entry.likedAt = nil
        albumLikes[album.id] = liked
        library.likeChanged(album: entry, liked: liked)
        let sent = library.likeSent()
        defer { library.likeSettled(sent) }
        do {
            try await music.setLiked(album: album.id, liked: liked)
            guard services.isStill(account) else { return }
            services.subsonic.clearCachedListings()
            if !liked {
                messages.show("Removed from Liked", undo: { [weak self] in
                    Task { await self?.setLiked(true, album: album) }
                })
            }
        } catch {
            guard services.isStill(account) else { return }
            albumLikes[album.id] = !liked
            library.likeChanged(album: before ?? entry, liked: !liked)
            messages.failure(liked ? "Couldn't like this album" : "Couldn't remove the like", error)
        }
    }

    private func apply(liked: Bool, to track: Track) {
        likes[track.id] = liked
        services.player.setStarred(trackId: track.id, starred: liked)
    }

    func save(_ tracks: [Track]) async {
        guard let account = services.account, services.canSave else { return }
        let wanted = tracks.filter { !isInLibrary($0) && !savingIds.contains($0.id) }
        guard !wanted.isEmpty else { return }
        savingIds.formUnion(wanted.map(\.id))
        var saved = 0
        for track in wanted {
            do {
                let result = try await services.api.saveTrack(account: account, trackId: track.id)
                guard services.isStill(account) else { return }
                let libraryId = result.navidromeId ?? track.id
                savedIds[track.id] = libraryId
                services.player.markTrackSaved(extId: track.id, navidromeId: libraryId)
                services.record(.save, track: track)
                saved += 1
            } catch {
                guard services.isStill(account) else { return }
                messages.failure("Couldn't save \(track.title)", error)
            }
            savingIds.remove(track.id)
        }
        guard saved > 0 else { return }
        services.subsonic.clearCachedListings()
        if saved == wanted.count {
            messages.show(saved == 1 ? "Saved to your library" : "Saved \(Format.songs(saved)) to your library")
        }
    }

    func confirmDelete(_ track: Track) {
        router.confirmation = Confirmation(
            title: "Delete \(track.title)?",
            message: "The file is removed from your server. This can't be undone.",
            button: "Delete"
        ) { [weak self] in
            Task { await self?.delete(track) }
        }
    }

    private func delete(_ track: Track) async {
        guard let account = services.account, services.canDelete else { return }
        do {
            _ = try await services.api.deleteTrack(account: account, trackId: track.navidromeId ?? track.id)
            guard services.isStill(account) else { return }
            removedIds.insert(track.id)
            services.player.removeTrack(id: track.id)
            services.downloads.remove(trackId: track.id)
            services.subsonic.clearCachedListings()
            library.removed(trackId: track.id)
            messages.show("Deleted from your library")
        } catch {
            guard services.isStill(account) else { return }
            messages.failure("Couldn't delete this song", error)
        }
    }

    // MARK: - Don't play again

    func hide(_ track: Track) async {
        guard let account = services.account, let music = services.musicService else { return }
        do {
            guard let items = try await music.block(track: track), services.isStill(account) else { return }
            let wasUpcoming = services.player.queue.upNext.contains { $0.track.id == track.id }
                && services.player.currentTrack?.id != track.id
            removedIds.insert(track.id)
            services.player.removeTrack(id: track.id)
            let item = items.first { $0.kind == .track && $0.label == track.title }
            messages.show("Won't play \(track.title) again", undo: item.map { item in
                { [weak self] in
                    Task {
                        guard await self?.unhide(item) != nil else { return }
                        self?.removedIds.remove(track.id)
                        if wasUpcoming, self?.services.player.queue.lastChange == .remove {
                            self?.undoQueueChange()
                        }
                    }
                }
            })
        } catch {
            guard services.isStill(account) else { return }
            messages.failure("Couldn't hide this song", error)
        }
    }

    func hide(artist: String) async {
        guard let account = services.account, let music = services.musicService else { return }
        do {
            guard let items = try await music.block(artist: artist), services.isStill(account) else { return }
            hiddenArtists.insert(artist)
            for entry in services.player.queue.upNext where entry.track.artist == artist {
                services.player.remove(entryId: entry.id)
            }
            let item = items.first { $0.kind == .artist && $0.label == artist }
            messages.show("Won't play \(artist) again", undo: item.map { item in
                { [weak self] in
                    Task {
                        guard await self?.unhide(item) != nil else { return }
                        self?.hiddenArtists.remove(artist)
                    }
                }
            })
        } catch {
            guard services.isStill(account) else { return }
            messages.failure("Couldn't hide this artist", error)
        }
    }

    /// Returns what is still hidden, or nil when it did not work.
    @discardableResult
    func unhide(_ item: FeedbackItem) async -> [FeedbackItem]? {
        guard let account = services.account, let music = services.musicService else { return nil }
        do {
            let items = try await music.unblock(item)
            guard services.isStill(account) else { return nil }
            if item.kind == .track { removedIds.remove(item.key) }
            if item.kind == .artist { hiddenArtists.remove(item.label) }
            return items
        } catch {
            guard services.isStill(account) else { return nil }
            messages.failure("Couldn't bring it back", error)
            return nil
        }
    }

    // MARK: - Downloads

    func download(_ tracks: [Track], groupId: String? = nil, title: String? = nil, kind: DownloadGroupKind = .tracks) {
        let wanted = tracks.map(current)
        guard !wanted.isEmpty else { return }
        services.downloads.download(wanted, groupId: groupId, title: title, kind: kind)
        messages.show("Downloading \(wanted.count == 1 ? wanted[0].title : Format.songs(wanted.count))")
    }

    func removeDownload(_ track: Track) {
        services.downloads.remove(trackId: track.id)
        messages.show("Download removed")
    }

    // MARK: - Playlists

    func add(_ tracks: [Track], to playlist: PlaylistSummary) async {
        guard let account = services.account else { return }
        let wanted = tracks.map(current)
        do {
            let change = try await services.editPlaylist(playlist.id) {
                try await $0.addToPlaylist(id: playlist.id, tracks: wanted)
            }
            guard services.isStill(account) else { return }
            if !change.failed.isEmpty {
                messages.show(
                    "\(Format.songs(change.failed.count)) not in your library yet, so not added", isError: true
                )
            } else if change.added == 0 {
                messages.show("Already in \(playlist.name)")
            } else {
                messages.show("Added to \(playlist.name)")
            }
            await library.loadPlaylists()
        } catch is CancellationError {
            // Signed out in the meantime.
        } catch {
            guard services.isStill(account) else { return }
            messages.failure("Couldn't add to \(playlist.name)", error)
        }
    }

    /// Returns false when the playlist could not be made.
    func createPlaylist(name: String, tracks: [Track]) async -> Bool {
        guard let account = services.account, let music = services.musicService else { return false }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        do {
            _ = try await music.createPlaylist(name: name, tracks: tracks.map(current))
            guard services.isStill(account) else { return false }
            messages.show("Created \(name)")
            await library.loadPlaylists()
            return true
        } catch {
            guard services.isStill(account) else { return false }
            messages.failure("Couldn't create the playlist", error)
            return false
        }
    }
}
