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
    private let disk = DiskWriter(label: "dev.jhinx.cadence.content-cache")

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? AccountStorage.defaultRoot().appendingPathComponent("content-cache.json")
    }

    public static func accountKey(for account: UserAccount) -> String {
        account.accountKey
    }

    /// Returns at once; trimming, encoding and writing happen on a background queue.
    public func save(_ snapshot: ContentCacheSnapshot) {
        disk.write(to: fileURL) {
            var feeds = snapshot.homeFeedsByMood
            if feeds.count > Self.maxCachedMoods {
                var kept: [String: HomeFeed] = [:]
                kept["All"] = feeds["All"]
                for (key, value) in feeds.sorted(by: { $0.key < $1.key }) {
                    if kept.count >= Self.maxCachedMoods { break }
                    kept[key] = value
                }
                feeds = kept
            }
            let compact = ContentCacheSnapshot(
                accountKey: snapshot.accountKey,
                capabilities: snapshot.capabilities,
                homeFeedsByMood: feeds,
                playlists: snapshot.playlists,
                albums: snapshot.albums,
                artists: snapshot.artists,
                starredTracks: snapshot.starredTracks,
                savedAt: snapshot.savedAt
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return try? encoder.encode(compact)
        }
    }

    /// Synchronous, for the instant start from cache.
    public func load(for account: UserAccount) -> ContentCacheSnapshot? {
        guard let data = disk.read(fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(ContentCacheSnapshot.self, from: data),
              decoded.accountKey == account.accountKey else {
            return nil
        }
        return decoded
    }

    public func clear() {
        disk.remove(fileURL)
    }

    public func flush() {
        disk.flush()
    }
}
