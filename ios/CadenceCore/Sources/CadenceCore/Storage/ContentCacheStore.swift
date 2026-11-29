import Foundation

public struct ContentCacheSnapshot: Codable, Sendable {
    public let accountKey: String
    public let capabilities: ServerCapabilities
    public let homeFeedsByMood: [String: HomeFeed]
    public let playlists: [PlaylistSummary]
    public let albums: [AlbumCard]
    public let artists: [ArtistCard]
    public let starredTracks: [Track]
    public let savedAt: Date

    public init(
        accountKey: String,
        capabilities: ServerCapabilities,
        homeFeedsByMood: [String: HomeFeed],
        playlists: [PlaylistSummary],
        albums: [AlbumCard],
        artists: [ArtistCard],
        starredTracks: [Track],
        savedAt: Date = Date()
    ) {
        self.accountKey = accountKey
        self.capabilities = capabilities
        self.homeFeedsByMood = homeFeedsByMood
        self.playlists = playlists
        self.albums = albums
        self.artists = artists
        self.starredTracks = starredTracks
        self.savedAt = savedAt
    }
}

public final class ContentCacheStore: Sendable {
    private static let maxCachedMoods = 8
    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Cadence", isDirectory: true)
            self.fileURL = appSupport.appendingPathComponent("content-cache.json")
        }
    }

    public static func accountKey(for account: UserAccount) -> String {
        let base = CadenceAPIClient.normalizedBaseURL(account.serverURL).lowercased()
        let user = account.username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(base)::\(user)"
    }

    public func save(_ snapshot: ContentCacheSnapshot) {
        let trimmedFeeds: [String: HomeFeed]
        if snapshot.homeFeedsByMood.count > Self.maxCachedMoods {
            var kept: [String: HomeFeed] = [:]
            if let allFeed = snapshot.homeFeedsByMood["All"] {
                kept["All"] = allFeed
            }
            for (key, value) in snapshot.homeFeedsByMood.sorted(by: { $0.key < $1.key }) {
                if kept.count >= Self.maxCachedMoods { break }
                kept[key] = value
            }
            trimmedFeeds = kept
        } else {
            trimmedFeeds = snapshot.homeFeedsByMood
        }

        let compact = ContentCacheSnapshot(
            accountKey: snapshot.accountKey,
            capabilities: snapshot.capabilities,
            homeFeedsByMood: trimmedFeeds,
            playlists: snapshot.playlists,
            albums: snapshot.albums,
            artists: snapshot.artists,
            starredTracks: snapshot.starredTracks,
            savedAt: snapshot.savedAt
        )

        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(compact) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public func load(for account: UserAccount) -> ContentCacheSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(ContentCacheSnapshot.self, from: data),
              decoded.accountKey == Self.accountKey(for: account) else {
            return nil
        }
        return decoded
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
