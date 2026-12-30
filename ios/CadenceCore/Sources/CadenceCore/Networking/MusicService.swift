import Foundation

/// Thrown instead of writing over a playlist that is not what the listener saw.
public struct PlaylistOutOfDate: LocalizedError, Equatable, Sendable {
    public init() {}

    public var errorDescription: String? {
        "This playlist changed on another device. Check it and try again."
    }
}

/// Thrown when an album that only the catalog has is liked without a server that can keep it.
public struct AlbumNotInLibrary: LocalizedError, Equatable, Sendable {
    public init() {}

    public var errorDescription: String? {
        "This album isn't in your library, so it can't be liked here."
    }
}

/// The library actions screens need, routed to the Cadence server when it has the feature and to
/// Navidrome otherwise. Optional features answer nil when the server does not have them.
public struct MusicService: Sendable {
    /// While the server is still reading a discography it is asked again this often.
    private static let artistSongsInterval: TimeInterval = 3
    private static let artistSongsRetries = 5

    public let account: UserAccount
    public let capabilities: ServerCapabilities
    public let api: CadenceAPIClient
    public let subsonic: OpenSubsonicClient
    var wait: @Sendable (TimeInterval) async throws -> Void = { seconds in
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    public init(
        account: UserAccount,
        capabilities: ServerCapabilities,
        api: CadenceAPIClient,
        subsonic: OpenSubsonicClient
    ) {
        self.account = account
        self.capabilities = capabilities
        self.api = api
        self.subsonic = subsonic
    }

    public func has(_ feature: ServerFeature) -> Bool {
        account.bearerToken != nil && capabilities.has(feature)
    }

    // MARK: - Discovery

    public func releases(days: Int = 120) async throws -> [Release]? {
        try await api.fetchReleases(account: account, capabilities: capabilities, days: days)
    }

    /// Library albums work on every server; `ext:` albums need the `releases` feature.
    public func albumDetail(id: String) async throws -> AlbumDetail? {
        if var detail = try await api.fetchAlbumDetail(account: account, capabilities: capabilities, albumId: id) {
            // A server without likes does not say; Navidrome knows about its own albums.
            if !has(.likes), !id.hasPrefix("ext:") {
                let found = try? await subsonic.fetchAlbum(account: account, albumId: id)
                detail.isStarred = found?.album?.isLiked ?? false
            }
            return detail
        }
        guard !id.hasPrefix("ext:") else { return nil }
        let (album, tracks) = try await subsonic.fetchAlbum(account: account, albumId: id)
        guard let first = tracks.first else { return nil }
        return AlbumDetail(
            id: id,
            title: first.album,
            artist: first.artist,
            year: first.year,
            artworkURL: first.artworkURL,
            genre: first.genre,
            tracks: tracks,
            isStarred: album?.isLiked ?? false
        )
    }

    // MARK: - Likes

    /// The liked songs and albums, the latest like first.
    public func likes() async throws -> Likes {
        if let likes = try await api.fetchLikes(account: account, capabilities: capabilities) { return likes }
        return try await subsonic.fetchStarred(account: account)
    }

    public func setLiked(album id: String, liked: Bool) async throws {
        if try await api.starAlbum(account: account, capabilities: capabilities, albumId: id, starred: liked) {
            return
        }
        // Only the Cadence server can keep an album that is not in the library.
        guard !id.hasPrefix("ext:") else { throw AlbumNotInLibrary() }
        try await subsonic.starAlbum(account: account, albumId: id, starred: liked)
    }

    // MARK: - Artist songs

    /// Every song of the artist, the most popular first. A long discography arrives in growing
    /// lists, each one complete up to that point.
    public func artistSongs(_ name: String) -> AsyncThrowingStream<ArtistSongs, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await readArtistSongs(name) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func readArtistSongs(_ name: String, publish: (ArtistSongs) -> Void) async throws {
        guard var page = try await api.fetchArtistSongs(account: account, capabilities: capabilities, name: name) else {
            publish(try await libraryArtistSongs(name))
            return
        }
        publish(page)
        for _ in 0..<Self.artistSongsRetries where !page.complete {
            try await wait(Self.artistSongsInterval)
            // What is already shown is worth more than an error, and the next answer may come.
            guard let next = try? await api.fetchArtistSongs(
                account: account, capabilities: capabilities, name: name
            ), next.songs.count >= page.songs.count else { continue }
            page = next
            publish(page)
        }
    }

    private func libraryArtistSongs(_ name: String) async throws -> ArtistSongs {
        let found = try await subsonic.search(account: account, query: name, songCount: 0, albumCount: 0, artistCount: 20)
        let artist = found.artists.first { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        guard let artist else { return ArtistSongs(name: name, songs: []) }
        let all = try await subsonic.fetchArtistSongs(account: account, artistId: artist.id, size: 100_000).items
        // By plays where they are known, then the newest.
        let songs = all.enumerated()
            .sorted {
                let first = ($0.element.playCount ?? 0, $0.element.year ?? 0)
                let second = ($1.element.playCount ?? 0, $1.element.year ?? 0)
                return first == second ? $0.offset < $1.offset : first > second
            }
            .map(\.element)
        return ArtistSongs(name: artist.name, songs: songs)
    }

    public func artistProfile(name: String) async throws -> ArtistProfile? {
        try await api.fetchArtistProfile(account: account, capabilities: capabilities, name: name)
    }

    public func feedback() async throws -> [FeedbackItem]? {
        try await api.fetchFeedback(account: account, capabilities: capabilities)
    }

    public func block(track: Track) async throws -> [FeedbackItem]? {
        try await api.block(account: account, capabilities: capabilities, track: track)
    }

    public func block(artist: String) async throws -> [FeedbackItem]? {
        try await api.block(account: account, capabilities: capabilities, artist: artist)
    }

    public func unblock(_ item: FeedbackItem) async throws -> [FeedbackItem]? {
        try await api.unblock(account: account, capabilities: capabilities, kind: item.kind, key: item.key)
    }

    public func stats(range: StatsRange) async throws -> ListeningStats? {
        try await api.fetchStats(account: account, capabilities: capabilities, range: range)
    }

    // MARK: - Playlists

    public func playlists() async throws -> [PlaylistSummary] {
        try await subsonic.fetchPlaylists(account: account)
    }

    public func playlistTracks(id: String) async throws -> [Track] {
        try await subsonic.fetchPlaylistTracks(account: account, playlistId: id)
    }

    public func createPlaylist(name: String, tracks: [Track]) async throws -> PlaylistChange {
        if let change = try await api.createPlaylist(
            account: account, capabilities: capabilities, name: name, trackIds: tracks.map(\.id)
        ) {
            return change
        }
        return try await subsonic.createPlaylist(account: account, name: name, songIds: libraryIds(tracks))
    }

    public func addToPlaylist(id: String, tracks: [Track]) async throws -> PlaylistChange {
        if let change = try await api.addToPlaylist(
            account: account, capabilities: capabilities, playlistId: id, trackIds: tracks.map(\.id)
        ) {
            return change
        }
        return try await subsonic.addToPlaylist(account: account, playlistId: id, songIds: libraryIds(tracks))
    }

    public func renamePlaylist(id: String, name: String) async throws {
        try await subsonic.renamePlaylist(account: account, playlistId: id, name: name)
    }

    /// Replaces the order with `tracks`. `basedOn` is the list the change was made from; when the
    /// server's list is different by now, nothing is written and `PlaylistOutOfDate` is thrown.
    public func reorderPlaylist(id: String, tracks: [Track], basedOn: [Track]) async throws {
        try await expect(basedOn, in: id)
        try await subsonic.reorderPlaylist(account: account, playlistId: id, songIds: libraryIds(tracks))
    }

    /// `songIndexes` are positions in `basedOn`, checked the same way.
    public func removeFromPlaylist(id: String, songIndexes: [Int], basedOn: [Track]) async throws {
        try await expect(basedOn, in: id)
        try await subsonic.removeFromPlaylist(account: account, playlistId: id, songIndexes: songIndexes)
    }

    private func expect(_ tracks: [Track], in playlistId: String) async throws {
        let current = try await playlistTracks(id: playlistId)
        guard libraryIds(current) == libraryIds(tracks) else { throw PlaylistOutOfDate() }
    }

    public func deletePlaylist(id: String) async throws {
        try await subsonic.deletePlaylist(account: account, playlistId: id)
    }

    /// A saved discovery track is known to Navidrome under its library id.
    private func libraryIds(_ tracks: [Track]) -> [String] {
        tracks.map { $0.navidromeId ?? $0.id }
    }
}
