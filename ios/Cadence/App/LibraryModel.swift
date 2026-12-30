import CadenceCore
import Foundation

enum LibrarySection: String, CaseIterable, Identifiable {
    case playlists, albums, artists, songs, downloads

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum AlbumOrder: String, CaseIterable {
    case recentlyAdded, name, artist, mostPlayed, year

    var title: String {
        switch self {
        case .recentlyAdded: "Recently added"
        case .name: "A to Z"
        case .artist: "Artist"
        case .mostPlayed: "Most played"
        case .year: "Year"
        }
    }

    var sort: AlbumSort {
        switch self {
        case .recentlyAdded: .recentlyAdded
        case .name: .name
        case .artist: .artist
        case .mostPlayed: .mostPlayed
        case .year: .year(ascending: false)
        }
    }
}

enum SongOrder: String, CaseIterable {
    case recentlyAdded, title, artist, mostPlayed, year

    var label: String {
        switch self {
        case .recentlyAdded: "Recently added"
        case .title: "A to Z"
        case .artist: "Artist"
        case .mostPlayed: "Most played"
        case .year: "Year"
        }
    }

    var sort: SongSort {
        switch self {
        case .recentlyAdded: .recentlyAdded
        case .title: .title
        case .artist: .artist
        case .mostPlayed: .mostPlayed
        case .year: .year
        }
    }
}

enum ArtistOrder: String, CaseIterable {
    case name, albumCount

    var title: String {
        switch self {
        case .name: "A to Z"
        case .albumCount: "Most albums"
        }
    }

    var sort: ArtistSort { self == .name ? .name : .albumCount }
}

/// A list that loads page by page while it is scrolled.
@MainActor
@Observable
final class Pager<Item: Identifiable & Sendable> where Item.ID == String {
    private(set) var items: [Item] = []
    private(set) var isLoading = false
    private(set) var problem: String?
    private(set) var hasLoaded = false

    @ObservationIgnored private var nextOffset: Int? = 0
    @ObservationIgnored private var generation = 0
    /// The page on its way. It is the pager's own: the row that asked for it may scroll away.
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var isAppending = false
    @ObservationIgnored var fetch: (@MainActor (Int) async throws -> Page<Item>?)?

    func seed(_ cached: [Item]) {
        items = cached
        nextOffset = cached.count
    }

    func reset() {
        cancel()
        items = []
        nextOffset = 0
        hasLoaded = false
        problem = nil
    }

    /// Fetches the first page again. What is on screen stays until the answer is there.
    func reload() async {
        await start(offset: 0).value
    }

    func loadMore(after item: Item) {
        guard let nextOffset, !isLoading, items.suffix(12).contains(where: { $0.id == item.id }) else { return }
        start(offset: nextOffset)
    }

    /// Drops a following page, for when the screen shows something else than this list.
    func cancelMore() {
        if isAppending { cancel() }
    }

    private func cancel() {
        generation += 1
        request?.cancel()
        request = nil
        isAppending = false
        isLoading = false
    }

    @discardableResult
    private func start(offset: Int) -> Task<Void, Never> {
        cancel()
        isAppending = offset > 0
        isLoading = true
        let mine = generation
        let task = Task { await load(offset: offset, generation: mine) }
        request = task
        return task
    }

    private func load(offset: Int, generation mine: Int) async {
        guard mine == generation else { return }
        do {
            let page = try await fetch?(offset)
            guard mine == generation else { return }
            if let page {
                if offset == 0 {
                    items = page.items
                } else {
                    let known = Set(items.map(\.id))
                    items += page.items.filter { !known.contains($0.id) }
                }
                nextOffset = page.nextOffset
                hasLoaded = true
                problem = nil
            }
        } catch {
            guard mine == generation else { return }
            if !(error is CancellationError) { problem = error.readableMessage }
        }
        request = nil
        isAppending = false
        isLoading = false
    }

    func remove(id: String) {
        items.removeAll { $0.id == id }
    }
}

private func storedSetting<Value: RawRepresentable>(_ key: String) -> Value? where Value.RawValue == String {
    UserDefaults.standard.string(forKey: key).flatMap { Value(rawValue: $0) }
}

@MainActor
@Observable
final class LibraryModel {
    var section: LibrarySection = .playlists
    var albumOrder: AlbumOrder = storedSetting("cadence.albumOrder") ?? .recentlyAdded {
        didSet { store(albumOrder.rawValue, "cadence.albumOrder", changed: oldValue != albumOrder, albums.reload) }
    }
    var songOrder: SongOrder = storedSetting("cadence.songOrder") ?? .title {
        didSet { store(songOrder.rawValue, "cadence.songOrder", changed: oldValue != songOrder, songs.reload) }
    }
    var artistOrder: ArtistOrder = storedSetting("cadence.artistOrder") ?? .name {
        didSet { store(artistOrder.rawValue, "cadence.artistOrder", changed: oldValue != artistOrder, artists.reload) }
    }

    private(set) var playlists: [PlaylistSummary] = []
    /// Liked songs and albums, the latest like first.
    private(set) var liked: [Track] = []
    private(set) var likedAlbums: [AlbumCard] = []
    private(set) var hasLoadedLikes = false
    private(set) var hasLoadedOverview = false
    private(set) var problem: String?

    let albums = Pager<AlbumCard>()
    let artists = Pager<ArtistCard>()
    let songs = Pager<Track>()

    @ObservationIgnored var onLoad: (@MainActor () -> Void)?
    /// Counts the likes changed here, so that an answer asked for before one doesn't undo it.
    @ObservationIgnored private var likeChanges = 0
    /// Likes on their way to the server. Until they are stored it answers with the old list.
    @ObservationIgnored private var likesOnTheWay: Set<UUID> = []
    @ObservationIgnored private var waitingForLikes: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// A list that was put off until the likes on their way have arrived.
    @ObservationIgnored private var owesLikes = false
    /// Liking a song that the server has to save first can take a minute.
    private static let longestWaitForLikes = Duration.seconds(5)
    @ObservationIgnored private let services: CadenceServices

    init(services: CadenceServices) {
        self.services = services
        albums.fetch = { [weak self] offset in
            guard let self, let account = self.services.account else { return nil }
            return try await self.services.subsonic.fetchAlbums(
                account: account, sort: self.albumOrder.sort, offset: offset, size: 40
            )
        }
        artists.fetch = { [weak self] offset in
            guard let self, let account = self.services.account else { return nil }
            // Subsonic only hands out the whole artist list, so take all of it for the index.
            return try await self.services.subsonic.fetchArtists(
                account: account, sort: self.artistOrder.sort, offset: offset, size: 100_000
            )
        }
        songs.fetch = { [weak self] offset in
            guard let self, let account = self.services.account else { return nil }
            return try await self.services.subsonic.fetchSongs(
                account: account, sort: self.songOrder.sort, offset: offset, size: 60
            )
        }
    }

    private func store(_ value: String, _ key: String, changed: Bool, _ reload: @escaping @MainActor () async -> Void) {
        guard changed else { return }
        UserDefaults.standard.set(value, forKey: key)
        Task { await reload() }
    }

    func seed(_ cache: ContentCacheSnapshot) {
        playlists = cache.playlists
        liked = cache.starredTracks
        likedAlbums = cache.likedAlbums
        albums.seed(cache.albums)
        artists.seed(cache.artists)
    }

    func reset() {
        section = .playlists
        playlists = []
        liked = []
        likedAlbums = []
        hasLoadedLikes = false
        hasLoadedOverview = false
        problem = nil
        albums.reset()
        artists.reset()
        songs.reset()
        likesOnTheWay = []
        owesLikes = false
        resumeWaitingForLikes()
    }

    /// Playlists and likes, shown first and on CarPlay.
    func loadOverview() async {
        let account = services.account?.accountKey
        await loadPlaylists()
        await loadLiked()
        // A read that was cut off, or made for someone else, leaves this to the next one.
        guard !Task.isCancelled, account == services.account?.accountKey else { return }
        hasLoadedOverview = true
        onLoad?()
    }

    func loadPlaylists() async {
        guard let account = services.account, let music = services.musicService else { return }
        do {
            let fresh = try await music.playlists()
            guard account.accountKey == services.account?.accountKey else { return }
            playlists = fresh
            problem = nil
        } catch {
            guard account.accountKey == services.account?.accountKey else { return }
            if !(error is CancellationError) { problem = error.readableMessage }
        }
    }

    /// What is on screen stays, with the newest like first, until the server knows about it too.
    func loadLiked() async {
        guard await likesArrived() else {
            owesLikes = true
            return
        }
        guard let account = services.account, let music = services.musicService else { return }
        let before = likeChanges
        do {
            let fresh = try await music.likes()
            guard account.accountKey == services.account?.accountKey else { return }
            guard before == likeChanges else { return await loadLiked() }
            liked = fresh.songs
            likedAlbums = fresh.albums
            hasLoadedLikes = true
            problem = nil
        } catch {
            guard account.accountKey == services.account?.accountKey else { return }
            if !(error is CancellationError) { problem = error.readableMessage }
        }
    }

    /// False when it takes longer than a page should wait. The list then follows on its own.
    private func likesArrived() async -> Bool {
        guard !likesOnTheWay.isEmpty else { return true }
        let id = UUID()
        let limit = Task {
            try? await Task.sleep(for: Self.longestWaitForLikes)
            waitingForLikes.removeValue(forKey: id)?.resume()
        }
        await withCheckedContinuation { waitingForLikes[id] = $0 }
        limit.cancel()
        return likesOnTheWay.isEmpty
    }

    /// Call when a like goes to the server, and `likeSettled` when the server has answered.
    func likeSent() -> UUID {
        let id = UUID()
        likesOnTheWay.insert(id)
        return id
    }

    func likeSettled(_ id: UUID) {
        guard likesOnTheWay.remove(id) != nil else { return }
        // A list asked for before this answer may be the old one, so it is asked for again.
        likeChanges += 1
        guard likesOnTheWay.isEmpty else { return }
        resumeWaitingForLikes()
        guard owesLikes else { return }
        owesLikes = false
        Task { await loadLiked() }
    }

    private func resumeWaitingForLikes() {
        let waiting = waitingForLikes
        waitingForLikes = [:]
        waiting.values.forEach { $0.resume() }
    }

    /// The liked song as the list has it, to put back when a change doesn't reach the server.
    func likedEntry(of track: Track) -> Track? {
        liked.first { $0.id == track.id || $0.id == track.navidromeId }
    }

    /// Shows a like at once. A new one goes first; one that is put back returns to its place.
    func likeChanged(_ track: Track, liked isLiked: Bool) {
        likeChanges += 1
        liked.removeAll { $0.id == track.id || $0.id == track.navidromeId }
        if isLiked {
            var track = track
            track.isStarred = true
            let likedAt = track.likedAt ?? Int(Date().timeIntervalSince1970)
            track.likedAt = likedAt
            liked.insert(track, at: liked.firstIndex { ($0.likedAt ?? 0) <= likedAt } ?? liked.endIndex)
        }
        onLoad?()
    }

    func likeChanged(album: AlbumCard, liked isLiked: Bool) {
        likeChanges += 1
        likedAlbums.removeAll { $0.id == album.id }
        if isLiked {
            var album = album
            album.isLiked = true
            let likedAt = album.likedAt ?? Int(Date().timeIntervalSince1970)
            album.likedAt = likedAt
            let place = likedAlbums.firstIndex { ($0.likedAt ?? 0) <= likedAt } ?? likedAlbums.endIndex
            likedAlbums.insert(album, at: place)
        }
        onLoad?()
    }

    func removed(trackId: String) {
        liked.removeAll { $0.id == trackId }
        songs.remove(id: trackId)
    }
}
