import Foundation

/// The library actions screens need, routed to the Cadence server when it has the feature and to
/// Navidrome otherwise. Optional features answer nil when the server does not have them.
public struct MusicService: Sendable {
    public let account: UserAccount
    public let capabilities: ServerCapabilities
    public let api: CadenceAPIClient
    public let subsonic: OpenSubsonicClient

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
        !account.isDemo && account.bearerToken != nil && capabilities.has(feature)
    }

    // MARK: - Discovery

    public func releases(days: Int = 120) async throws -> [Release]? {
        try await api.fetchReleases(account: account, capabilities: capabilities, days: days)
    }

    /// Library albums work on every server; `ext:` albums need the `releases` feature.
    public func albumDetail(id: String) async throws -> AlbumDetail? {
        if let detail = try await api.fetchAlbumDetail(account: account, capabilities: capabilities, albumId: id) {
            return detail
        }
        guard !id.hasPrefix("ext:") else { return nil }
        let tracks = try await subsonic.fetchAlbumTracks(account: account, albumId: id)
        guard let first = tracks.first else { return nil }
        return AlbumDetail(
            id: id,
            title: first.album,
            artist: first.artist,
            year: first.year,
            artworkURL: first.artworkURL,
            genre: first.genre,
            tracks: tracks
        )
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

    public func reorderPlaylist(id: String, tracks: [Track]) async throws {
        try await subsonic.reorderPlaylist(account: account, playlistId: id, songIds: libraryIds(tracks))
    }

    public func removeFromPlaylist(id: String, songIndexes: [Int]) async throws {
        try await subsonic.removeFromPlaylist(account: account, playlistId: id, songIndexes: songIndexes)
    }

    public func deletePlaylist(id: String) async throws {
        try await subsonic.deletePlaylist(account: account, playlistId: id)
    }

    /// A saved discovery track is known to Navidrome under its library id.
    private func libraryIds(_ tracks: [Track]) -> [String] {
        tracks.map { $0.navidromeId ?? $0.id }
    }
}
