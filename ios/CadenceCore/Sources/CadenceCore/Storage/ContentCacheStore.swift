import Foundation

public struct ContentCacheSnapshot: Codable, Sendable {
    public let accountKey: String
    public let capabilities: ServerCapabilities
    public let homeFeedsByMood: [String: HomeFeed]
    public let playlists: [PlaylistSummary]
    public let albums: [AlbumCard]
    public let artists: [ArtistCard]
    public let starredTracks: [Track]
    public let likedAlbums: [AlbumCard]
    public let savedAt: Date

    public init(
        accountKey: String,
        capabilities: ServerCapabilities,
        homeFeedsByMood: [String: HomeFeed],
        playlists: [PlaylistSummary],
        albums: [AlbumCard],
        artists: [ArtistCard],
        starredTracks: [Track],
        likedAlbums: [AlbumCard] = [],
        savedAt: Date = Date()
    ) {
        self.accountKey = accountKey
        self.capabilities = capabilities
        self.homeFeedsByMood = homeFeedsByMood
        self.playlists = playlists
        self.albums = albums
        self.artists = artists
        self.starredTracks = starredTracks
        self.likedAlbums = likedAlbums
        self.savedAt = savedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accountKey = try c.decode(String.self, forKey: .accountKey)
        capabilities = try c.decode(ServerCapabilities.self, forKey: .capabilities)
        homeFeedsByMood = try c.decode([String: HomeFeed].self, forKey: .homeFeedsByMood)
        playlists = try c.decode([PlaylistSummary].self, forKey: .playlists)
        albums = try c.decode([AlbumCard].self, forKey: .albums)
        artists = try c.decode([ArtistCard].self, forKey: .artists)
        starredTracks = try c.decode([Track].self, forKey: .starredTracks)
        // Caches of earlier versions have none.
        likedAlbums = try c.decodeIfPresent([AlbumCard].self, forKey: .likedAlbums) ?? []
        savedAt = try c.decode(Date.self, forKey: .savedAt)
    }
}

public final class ContentCacheStore: Sendable {
    private static let maxCachedMoods = 8
    private let fileURL: URL
    private let disk = DiskWriter(label: "dev.jhinx.cadence.content-cache")
    /// What the file holds. Only touched on the disk queue.
    private let written = Locked<Data?>(nil)

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? AccountStorage.defaultRoot().appendingPathComponent("content-cache.json")
    }

    public static func accountKey(for account: UserAccount) -> String {
        account.accountKey
    }

    /// Returns at once; trimming, encoding and writing happen on a background queue. A snapshot
    /// with nothing new in it is not written again.
    public func save(_ snapshot: ContentCacheSnapshot) {
        disk.run { [fileURL, written] in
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
            // The day is enough: the app only asks whether the cache is from today.
            let day = Calendar.current.startOfDay(for: snapshot.savedAt)
            guard let content = Self.encode(snapshot, feeds: feeds, savedAt: day), content != written.current,
                  let data = Self.encode(snapshot, feeds: feeds, savedAt: snapshot.savedAt),
                  DiskWriter.save(data, to: fileURL) else { return }
            written.withValue { $0 = content }
        }
    }

    private static func encode(
        _ snapshot: ContentCacheSnapshot,
        feeds: [String: HomeFeed],
        savedAt: Date
    ) -> Data? {
        let compact = ContentCacheSnapshot(
            accountKey: snapshot.accountKey,
            capabilities: snapshot.capabilities,
            homeFeedsByMood: feeds,
            playlists: snapshot.playlists,
            albums: snapshot.albums,
            artists: snapshot.artists,
            starredTracks: snapshot.starredTracks,
            likedAlbums: snapshot.likedAlbums,
            savedAt: savedAt
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Without a fixed order the same feeds could look different.
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(compact)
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
        written.withValue { $0 = nil }
    }

    public func flush() {
        disk.flush()
    }
}
