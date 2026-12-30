import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct LoginResult: Codable, Sendable {
    public let token: String
    public let username: String
    public let expiresAt: Int
    public let capabilities: ServerCapabilities

    enum CodingKeys: String, CodingKey {
        case token, username, capabilities
        case expiresAt = "expires_at"
    }
}

public struct SaveTrackResult: Codable, Sendable {
    public let status: String
    public let trackId: String
    public let navidromeId: String?

    enum CodingKeys: String, CodingKey {
        case status
        case trackId = "track_id"
        case navidromeId = "navidrome_id"
    }
}

public struct StarTrackResult: Codable, Sendable {
    public let trackId: String
    public let starred: Bool
    public let savedNavidromeId: String?

    enum CodingKeys: String, CodingKey {
        case starred
        case trackId = "track_id"
        case savedNavidromeId = "saved_navidrome_id"
    }
}

public struct DeleteTrackResult: Codable, Sendable {
    public let status: String
    public let trackId: String
    public let deletedPath: String?

    enum CodingKeys: String, CodingKey {
        case status
        case trackId = "track_id"
        case deletedPath = "deleted_path"
    }
}

/// Client for the Cadence server's `/api/v1` routes (docs/API.md).
///
/// Calls for optional features take the server's capabilities and answer nil, without touching
/// the network, when the feature flag is missing.
public final class CadenceAPIClient: Sendable {
    private let transport: HTTPTransport
    private let accountStore: AccountStoring?
    private let broker = TokenBroker()
    private let refreshHandler = Locked<(@Sendable (UserAccount) -> Void)?>(nil)

    public static let defaultTimeout: TimeInterval = 20
    /// Saving discovery tracks while building a playlist can take a minute.
    private static let slowTimeout: TimeInterval = 180

    public init(transport: HTTPTransport, accountStore: AccountStoring?) {
        self.transport = transport
        self.accountStore = accountStore
    }

    public convenience init(session: URLSession = .shared, accountStore: AccountStoring? = KeychainStore()) {
        self.init(transport: URLSessionTransport(session: session), accountStore: accountStore)
    }

    /// Called after an automatic re-login, with the account carrying the new token.
    public func setAccountRefreshHandler(_ handler: (@Sendable (UserAccount) -> Void)?) {
        refreshHandler.withValue { $0 = handler }
    }

    public func resetSession() {
        broker.reset()
    }

    public static func normalizedBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "https://\(trimmed)"
        }
        return trimmed
    }

    // MARK: - Sign-in

    public func probeCapabilities(serverURL: String) async -> ServerCapabilities? {
        guard let data = try? await send(
            serverURL: serverURL, method: "GET", path: "/api/v1/capabilities",
            query: [], body: nil, token: nil, timeout: 6
        ) else { return nil }
        guard let caps = try? JSONDecoder().decode(ServerCapabilities.self, from: data) else { return nil }
        return caps.service == "cadence" ? caps : nil
    }

    public func login(serverURL: String, username: String, password: String) async throws -> LoginResult {
        let body = try JSONSerialization.data(withJSONObject: ["username": username, "password": password])
        let data = try await send(
            serverURL: serverURL, method: "POST", path: "/api/v1/auth/login",
            query: [], body: body, token: nil, timeout: Self.defaultTimeout
        )
        return try decode(data)
    }

    /// Logs in again after the token stopped working. Returns the new token, or nil when there
    /// is no stored account to log in with.
    @discardableResult
    public func refreshToken(for account: UserAccount) async throws -> String? {
        guard let stale = broker.current(account.bearerToken) else { return nil }
        return try await refreshToken(for: account, stale: stale)
    }

    private func refreshToken(for account: UserAccount, stale: String) async throws -> String? {
        let store = accountStore
        let credentials: UserAccount
        if let store {
            // A signed-out or switched account must not be logged back in.
            guard let stored = store.loadAccount(), stored.accountKey == account.accountKey else { return nil }
            credentials = stored
        } else {
            credentials = account
        }
        return try await broker.refresh(stale: stale) { [self] in
            let result = try await login(
                serverURL: credentials.serverURL,
                username: credentials.username,
                password: credentials.password
            )
            var updated = credentials
            updated.bearerToken = result.token
            if let store {
                guard store.loadAccount()?.accountKey == credentials.accountKey else {
                    throw CadenceAPIError.unauthorized
                }
                store.saveAccount(updated)
            }
            refreshHandler.current?(updated)
            return result.token
        }
    }

    // MARK: - Home, mixes, search

    public func fetchHome(
        account: UserAccount,
        mood: String = "All",
        refresh: Bool = false,
        localHour: Int? = nil
    ) async throws -> HomeFeed {
        var query = [item("mood", mood), item("local_hour", hour(localHour))]
        if refresh { query.append(item("refresh", "true")) }
        return try await get(account, "/api/v1/home", query)
    }

    public func fetchMix(
        account: UserAccount,
        mixId: String,
        mood: String = "All",
        mode: RadioMode? = nil,
        style: MixStyle = .natural,
        refresh: Bool = false,
        localHour: Int? = nil
    ) async throws -> MixDetail {
        var query = [item("mood", mood), item("style", style.rawValue), item("local_hour", hour(localHour))]
        if let mode { query.append(item("mode", mode.rawValue)) }
        if refresh { query.append(item("refresh", "true")) }
        return try await get(account, "/api/v1/mixes/\(RequestBuilder.pathSegment(mixId))", query)
    }

    public func fetchInsights(account: UserAccount, localHour: Int? = nil) async throws -> ListeningPulse {
        try await get(account, "/api/v1/insights", [item("local_hour", hour(localHour))])
    }

    public func fetchSearchHome(account: UserAccount, localHour: Int? = nil) async throws -> SearchHome {
        try await get(account, "/api/v1/search/home", [item("local_hour", hour(localHour))])
    }

    public func recordSearchHistory(
        account: UserAccount,
        query: String,
        kind: String = "recent",
        artworkURL: String? = nil,
        subtitle: String? = nil
    ) async {
        guard account.bearerToken != nil else { return }
        struct Payload: Encodable {
            let query: String
            let kind: String
            let artwork_url: String?
            let subtitle: String?
        }
        _ = try? await perform(
            account, "POST", "/api/v1/search/history",
            body: Payload(query: query, kind: kind, artwork_url: artworkURL, subtitle: subtitle)
        )
    }

    public func clearSearchHistory(account: UserAccount, query: String? = nil) async {
        guard account.bearerToken != nil else { return }
        let items = query.map { [item("q", $0)] } ?? []
        _ = try? await perform(account, "DELETE", "/api/v1/search/history", query: items)
    }

    public func search(account: UserAccount, query: String) async throws -> SearchResults {
        try await get(account, "/api/v1/search", [item("q", query)])
    }

    public func searchSuggest(account: UserAccount, query: String) async throws -> SearchSuggestions {
        try await get(account, "/api/v1/search/suggest", [item("q", query)])
    }

    public func fetchLyrics(account: UserAccount, track: Track) async throws -> LyricsResult {
        try await get(account, "/api/v1/lyrics", [
            item("artist", track.artist),
            item("title", track.title),
            item("duration_sec", "\(track.durationSec)"),
        ])
    }

    // MARK: - Radio

    public func startRadio(
        account: UserAccount,
        seedTrack: Track?,
        seedArtist: String? = nil,
        mood: String? = nil,
        mode: RadioMode = .balanced
    ) async throws -> RadioBatch {
        struct Payload: Encodable {
            let seed_track: Track?
            let seed_artist: String?
            let mood: String?
            let mode: RadioMode
            let count: Int
        }
        return try await post(
            account, "/api/v1/radio/start",
            Payload(seed_track: seedTrack, seed_artist: seedArtist, mood: mood, mode: mode, count: 20),
            timeout: 45
        )
    }

    public func nextRadio(
        account: UserAccount,
        sessionId: String,
        mode: RadioMode? = nil,
        replace: Bool = false
    ) async throws -> RadioBatch {
        struct Payload: Encodable {
            let session_id: String
            let mode: RadioMode?
            let count: Int
            let replace: Bool
        }
        return try await post(
            account, "/api/v1/radio/next",
            Payload(session_id: sessionId, mode: mode, count: 15, replace: replace),
            timeout: 45
        )
    }

    // MARK: - Library actions

    public func saveTrack(account: UserAccount, trackId: String, star: Bool = false) async throws -> SaveTrackResult {
        struct Payload: Encodable {
            let track_id: String
            let star: Bool
        }
        return try await post(
            account, "/api/v1/library/save",
            Payload(track_id: trackId, star: star), timeout: Self.slowTimeout
        )
    }

    public func starTrack(
        account: UserAccount,
        trackId: String,
        starred: Bool,
        autoSave: Bool
    ) async throws -> StarTrackResult {
        struct Payload: Encodable {
            let track_id: String
            let starred: Bool
            let auto_save: Bool
        }
        return try await post(
            account, "/api/v1/library/star",
            Payload(track_id: trackId, starred: starred, auto_save: autoSave), timeout: Self.slowTimeout
        )
    }

    public func deleteTrack(account: UserAccount, trackId: String) async throws -> DeleteTrackResult {
        let data = try await perform(account, "DELETE", "/api/v1/library/tracks/\(RequestBuilder.pathSegment(trackId))")
        return try decode(data)
    }

    // MARK: - Likes

    /// Nil when the server does not keep likes; the caller asks Navidrome then.
    public func fetchLikes(account: UserAccount, capabilities: ServerCapabilities) async throws -> Likes? {
        guard supports(.likes, account, capabilities) else { return nil }
        var likes: Likes = try await get(account, "/api/v1/library/likes", [])
        for index in likes.songs.indices { likes.songs[index].isStarred = true }
        for index in likes.albums.indices { likes.albums[index].isLiked = true }
        return likes.newestFirst()
    }

    /// Returns false when the server does not keep likes.
    public func starAlbum(
        account: UserAccount,
        capabilities: ServerCapabilities,
        albumId: String,
        starred: Bool
    ) async throws -> Bool {
        guard supports(.likes, account, capabilities) else { return false }
        struct Payload: Encodable {
            let album_id: String
            let starred: Bool
        }
        _ = try await perform(
            account, "POST", "/api/v1/library/star-album",
            body: Payload(album_id: albumId, starred: starred), timeout: Self.slowTimeout
        )
        return true
    }

    // MARK: - Releases, albums, artists

    public func fetchArtistSongs(
        account: UserAccount,
        capabilities: ServerCapabilities,
        name: String
    ) async throws -> ArtistSongs? {
        guard supports(.artistSongs, account, capabilities) else { return nil }
        return try await get(account, "/api/v1/artists/songs", [item("name", name)])
    }

    public func fetchReleases(
        account: UserAccount,
        capabilities: ServerCapabilities,
        days: Int = 120
    ) async throws -> [Release]? {
        guard supports(.releases, account, capabilities) else { return nil }
        let list: ReleaseList = try await get(account, "/api/v1/releases", [item("days", "\(days)")])
        return list.releases
    }

    /// Takes a library album id or `ext:deezer-album:<id>`.
    public func fetchAlbumDetail(
        account: UserAccount,
        capabilities: ServerCapabilities,
        albumId: String
    ) async throws -> AlbumDetail? {
        guard supports(.releases, account, capabilities) else { return nil }
        return try await get(account, "/api/v1/albums/\(RequestBuilder.pathSegment(albumId))", [])
    }

    public func fetchArtistProfile(
        account: UserAccount,
        capabilities: ServerCapabilities,
        name: String
    ) async throws -> ArtistProfile? {
        guard supports(.artistPages, account, capabilities) else { return nil }
        return try await get(account, "/api/v1/artists/profile", [item("name", name)])
    }

    // MARK: - "Don't play this again"

    public func fetchFeedback(account: UserAccount, capabilities: ServerCapabilities) async throws -> [FeedbackItem]? {
        guard supports(.feedback, account, capabilities) else { return nil }
        let list: FeedbackList = try await get(account, "/api/v1/feedback", [])
        return list.items
    }

    public func block(
        account: UserAccount,
        capabilities: ServerCapabilities,
        track: Track
    ) async throws -> [FeedbackItem]? {
        guard supports(.feedback, account, capabilities) else { return nil }
        struct Payload: Encodable {
            let kind = FeedbackKind.track
            let track: Track
        }
        let list: FeedbackList = try await post(account, "/api/v1/feedback", Payload(track: track))
        return list.items
    }

    public func block(
        account: UserAccount,
        capabilities: ServerCapabilities,
        artist: String
    ) async throws -> [FeedbackItem]? {
        guard supports(.feedback, account, capabilities) else { return nil }
        struct Payload: Encodable {
            let kind = FeedbackKind.artist
            let artist: String
        }
        let list: FeedbackList = try await post(account, "/api/v1/feedback", Payload(artist: artist))
        return list.items
    }

    public func unblock(
        account: UserAccount,
        capabilities: ServerCapabilities,
        kind: FeedbackKind,
        key: String
    ) async throws -> [FeedbackItem]? {
        guard supports(.feedback, account, capabilities) else { return nil }
        let data = try await perform(
            account, "DELETE", "/api/v1/feedback/\(kind.rawValue)", query: [item("key", key)]
        )
        let list: FeedbackList = try decode(data)
        return list.items
    }

    // MARK: - Playlists (library and discovery tracks)

    public func createPlaylist(
        account: UserAccount,
        capabilities: ServerCapabilities,
        name: String,
        trackIds: [String]
    ) async throws -> PlaylistChange? {
        guard supports(.playlists, account, capabilities) else { return nil }
        struct Payload: Encodable {
            let name: String
            let track_ids: [String]
        }
        let first = Array(trackIds.prefix(500))
        let created: PlaylistChange = try await post(
            account, "/api/v1/playlists", Payload(name: name, track_ids: first), timeout: Self.slowTimeout
        )
        guard trackIds.count > first.count else { return created }
        guard let rest = try await addToPlaylist(
            account: account, capabilities: capabilities,
            playlistId: created.playlistId, trackIds: Array(trackIds.dropFirst(first.count))
        ) else { return created }
        return PlaylistChange(
            playlistId: created.playlistId,
            added: created.added + rest.added,
            alreadyThere: created.alreadyThere + rest.alreadyThere,
            failed: created.failed + rest.failed
        )
    }

    public func addToPlaylist(
        account: UserAccount,
        capabilities: ServerCapabilities,
        playlistId: String,
        trackIds: [String]
    ) async throws -> PlaylistChange? {
        guard supports(.playlists, account, capabilities) else { return nil }
        struct Payload: Encodable {
            let track_ids: [String]
        }
        var added = 0, alreadyThere = 0
        var failed: [String] = []
        for start in stride(from: 0, to: trackIds.count, by: 500) {
            let chunk = Array(trackIds[start..<min(start + 500, trackIds.count)])
            let change: PlaylistChange = try await post(
                account, "/api/v1/playlists/\(RequestBuilder.pathSegment(playlistId))/tracks",
                Payload(track_ids: chunk), timeout: Self.slowTimeout
            )
            added += change.added
            alreadyThere += change.alreadyThere
            failed += change.failed
        }
        return PlaylistChange(playlistId: playlistId, added: added, alreadyThere: alreadyThere, failed: failed)
    }

    // MARK: - Stats, playback state, events

    public func fetchStats(
        account: UserAccount,
        capabilities: ServerCapabilities,
        range: StatsRange
    ) async throws -> ListeningStats? {
        guard supports(.stats, account, capabilities) else { return nil }
        return try await get(account, "/api/v1/stats", [item("range", range.rawValue)])
    }

    @discardableResult
    public func savePlaybackState(
        account: UserAccount,
        capabilities: ServerCapabilities,
        report: PlaybackStateReport
    ) async throws -> Bool {
        guard supports(.playbackState, account, capabilities) else { return false }
        _ = try await perform(account, "PUT", "/api/v1/playback/state", body: report)
        return true
    }

    /// Nil when nothing is stored or the server has no playback state.
    public func fetchPlaybackState(
        account: UserAccount,
        capabilities: ServerCapabilities
    ) async throws -> PlaybackStateReport? {
        guard supports(.playbackState, account, capabilities) else { return nil }
        let envelope: PlaybackStateEnvelope = try await get(account, "/api/v1/playback/state", [])
        return envelope.state
    }

    /// Sends one listening event. Older servers get the fields they know.
    public func sendEvent(
        account: UserAccount,
        capabilities: ServerCapabilities,
        event: ListeningEvent,
        device: String
    ) async throws {
        let payload = EventPayload(event, device: device, extended: capabilities.has(.eventsBatch))
        _ = try await perform(account, "POST", "/api/v1/events/play", body: payload)
    }

    /// Sends up to 200 events, oldest first. Returns nil when the server has no batch route.
    public func sendEvents(
        account: UserAccount,
        capabilities: ServerCapabilities,
        events: [ListeningEvent],
        device: String
    ) async throws -> Int? {
        guard supports(.eventsBatch, account, capabilities) else { return nil }
        struct Payload: Encodable {
            let events: [EventPayload]
        }
        struct Ack: Decodable { let recorded: Int }
        let ack: Ack = try await post(
            account, "/api/v1/events/batch",
            Payload(events: events.prefix(200).map { EventPayload($0, device: device, extended: true) })
        )
        return ack.recorded
    }

    // MARK: - Streams and artwork

    /// Returns false when the request did not get through.
    @discardableResult
    public func prefetchStreams(account: UserAccount, trackIds: [String]) async -> Bool {
        let extIds = Array(trackIds.filter { $0.hasPrefix("ext:") }.prefix(6))
        guard !extIds.isEmpty, !account.isDemo, account.bearerToken != nil else { return true }
        struct Payload: Encodable {
            let track_ids: [String]
        }
        do {
            _ = try await perform(account, "POST", "/api/v1/stream/prefetch", body: Payload(track_ids: extIds))
            return true
        } catch {
            return false
        }
    }

    public func resolveURL(account: UserAccount, rawPathOrURL: String?) -> URL? {
        guard let rawPathOrURL, !rawPathOrURL.isEmpty else { return nil }
        if rawPathOrURL.hasPrefix("http://") || rawPathOrURL.hasPrefix("https://") {
            return URL(string: rawPathOrURL)
        }
        let base = Self.normalizedBaseURL(account.serverURL)
        guard !base.isEmpty, var components = URLComponents(string: "\(base)\(rawPathOrURL)") else { return nil }
        if let token = broker.current(account.bearerToken), rawPathOrURL.hasPrefix("/api/v1/") {
            let extra = RequestBuilder.encodedQuery([item("token", token)])
            components.percentEncodedQuery = [components.percentEncodedQuery, extra]
                .compactMap { $0 }
                .joined(separator: "&")
        }
        return components.url
    }

    public func streamURL(
        account: UserAccount,
        track: Track,
        subsonic: OpenSubsonicClient,
        quality: StreamQuality = .original
    ) -> URL? {
        if let token = broker.current(account.bearerToken) {
            var query = [item("token", token)]
            let isLibrary = !track.id.hasPrefix("ext:") || track.navidromeId != nil
            if isLibrary, let kbps = quality.maxBitrate {
                query.append(item("max_bitrate", "\(kbps)"))
            }
            return try? RequestBuilder.url(
                base: Self.normalizedBaseURL(account.serverURL),
                path: "/api/v1/stream/\(RequestBuilder.pathSegment(track.id))",
                query: query
            )
        }
        if let songId = track.navidromeId ?? (track.source == .library ? track.id : nil) {
            return subsonic.streamURL(account: account, songId: songId, quality: quality)
        }
        if let preview = track.previewURL {
            return URL(string: preview)
        }
        return nil
    }

    /// Asks for the first bytes of a failed stream to learn why it did not play.
    public func diagnoseStream(_ url: URL) async -> StreamProblem {
        guard !url.isFileURL else { return .playable }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        do {
            let (data, response) = try await transport.send(request)
            return StreamProblem.classify(
                status: response.statusCode,
                contentType: response.value(forHTTPHeaderField: "Content-Type"),
                body: data
            )
        } catch {
            if (CadenceAPIError.from(error) as? CadenceAPIError) == .offline { return .offline }
            return .serverUnavailable("Your music server isn't answering.")
        }
    }

    // MARK: - Request layer

    private func supports(_ feature: ServerFeature, _ account: UserAccount, _ capabilities: ServerCapabilities) -> Bool {
        account.bearerToken != nil && capabilities.has(feature)
    }

    private func item(_ name: String, _ value: String) -> URLQueryItem {
        URLQueryItem(name: name, value: value)
    }

    private func hour(_ localHour: Int?) -> String {
        "\(localHour ?? Calendar.current.component(.hour, from: Date()))"
    }

    private func get<T: Decodable>(_ account: UserAccount, _ path: String, _ query: [URLQueryItem]) async throws -> T {
        try decode(try await perform(account, "GET", path, query: query))
    }

    private func post<T: Decodable>(
        _ account: UserAccount,
        _ path: String,
        _ body: some Encodable,
        timeout: TimeInterval = CadenceAPIClient.defaultTimeout
    ) async throws -> T {
        try decode(try await perform(account, "POST", path, body: body, timeout: timeout))
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw CadenceAPIError.decodingFailed
        }
    }

    /// One authorised request, with a single re-login and retry on 401.
    private func perform(
        _ account: UserAccount,
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        timeout: TimeInterval = CadenceAPIClient.defaultTimeout
    ) async throws -> Data {
        let payload = try body.map { try JSONEncoder().encode($0) }
        let token = broker.current(account.bearerToken)
        do {
            return try await send(
                serverURL: account.serverURL, method: method, path: path,
                query: query, body: payload, token: token, timeout: timeout
            )
        } catch CadenceAPIError.unauthorized {
            guard let token, let fresh = try await refreshToken(for: account, stale: token) else {
                throw CadenceAPIError.unauthorized
            }
            return try await send(
                serverURL: account.serverURL, method: method, path: path,
                query: query, body: payload, token: fresh, timeout: timeout
            )
        }
    }

    private func send(
        serverURL: String,
        method: String,
        path: String,
        query: [URLQueryItem],
        body: Data?,
        token: String?,
        timeout: TimeInterval
    ) async throws -> Data {
        let url = try RequestBuilder.url(base: Self.normalizedBaseURL(serverURL), path: path, query: query)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            throw CadenceAPIError.from(error)
        }
        guard response.statusCode < 400 else {
            if response.statusCode == 401 { throw CadenceAPIError.unauthorized }
            throw CadenceAPIError.server(Self.failure(status: response.statusCode, data: data))
        }
        return data
    }

    static func failure(status: Int, data: Data) -> ServerFailure {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = (json?["detail"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = detail.flatMap { $0.isEmpty ? nil : $0 } ?? "The server answered with an error (\(status))."
        return ServerFailure(status: status, code: json?["code"] as? String, message: message)
    }
}

/// The wire shape of one listening event.
struct EventPayload: Encodable {
    let track: Track
    let event_type: PlaybackEventKind
    let listened_sec: Double
    let duration_sec: Double
    let local_hour: Int
    let mood: String?
    let event_id: String?
    let occurred_at: Int?
    let device: String?

    init(_ event: ListeningEvent, device: String, extended: Bool) {
        track = event.track
        event_type = event.kind
        listened_sec = max(0, event.listenedSec)
        // Older servers only accept whole seconds.
        let duration = max(0, event.durationSec > 0 ? event.durationSec : Double(event.track.durationSec))
        duration_sec = extended ? duration : duration.rounded()
        local_hour = Calendar.current.component(.hour, from: event.occurredAt)
        mood = event.mood
        event_id = extended ? event.id : nil
        occurred_at = extended ? Int(event.occurredAt.timeIntervalSince1970) : nil
        self.device = extended ? String(device.prefix(60)) : nil
    }
}
