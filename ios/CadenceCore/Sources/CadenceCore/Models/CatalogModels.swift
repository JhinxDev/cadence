import Foundation

/// Server features from `GET /capabilities`. A route is only used when its flag is present.
public enum ServerFeature: String, CaseIterable, Sendable {
    case eventsBatch = "events_batch"
    case streamErrors = "stream_errors"
    case feedback
    case releases
    case artistPages = "artist_pages"
    case playbackState = "playback_state"
    case playlists
    case loudness
    case stats
    case dailyMixes = "daily_mixes"
    case likes
    case artistSongs = "artist_songs"
    case discoveryPlaylists = "discovery_playlists"
}

/// The liked songs and albums, the latest like first.
public struct Likes: Codable, Hashable, Sendable {
    public var songs: [Track]
    public var albums: [AlbumCard]

    public init(songs: [Track] = [], albums: [AlbumCard] = []) {
        self.songs = songs
        self.albums = albums
    }

    /// Puts both lists in order. Likes nobody knows the date of come last, as they were.
    func newestFirst() -> Likes {
        func sorted<Item>(_ items: [Item], by date: (Item) -> Int?) -> [Item] {
            items.enumerated()
                .sorted {
                    let first = date($0.element) ?? .min, second = date($1.element) ?? .min
                    return first == second ? $0.offset < $1.offset : first > second
                }
                .map(\.element)
        }
        return Likes(songs: sorted(songs, by: \.likedAt), albums: sorted(albums, by: \.likedAt))
    }
}

/// Every song of an artist. `complete` is false while the server is still reading a long
/// discography.
public struct ArtistSongs: Codable, Hashable, Sendable {
    public let name: String
    public let songs: [Track]
    public let total: Int
    public let complete: Bool

    public init(name: String, songs: [Track], total: Int? = nil, complete: Bool = true) {
        self.name = name
        self.songs = songs
        self.total = total ?? songs.count
        self.complete = complete
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        songs = try c.decodeIfPresent([Track].self, forKey: .songs) ?? []
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? songs.count
        complete = try c.decodeIfPresent(Bool.self, forKey: .complete) ?? true
    }
}

public enum ReleaseKind: String, Codable, Sendable {
    case album
    case ep
    case single
}

public struct Release: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let kind: ReleaseKind
    /// `YYYY-MM-DD`.
    public let releaseDate: String
    public let artworkURL: String?
    public let trackCount: Int
    public let inLibrary: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, artist, kind
        case releaseDate = "release_date"
        case artworkURL = "artwork_url"
        case trackCount = "track_count"
        case inLibrary = "in_library"
    }

    public init(
        id: String,
        title: String,
        artist: String,
        kind: ReleaseKind = .album,
        releaseDate: String = "",
        artworkURL: String? = nil,
        trackCount: Int = 0,
        inLibrary: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.kind = kind
        self.releaseDate = releaseDate
        self.artworkURL = artworkURL
        self.trackCount = trackCount
        self.inLibrary = inLibrary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        kind = (try c.decodeIfPresent(String.self, forKey: .kind)).flatMap(ReleaseKind.init) ?? .album
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate) ?? ""
        artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        trackCount = try c.decodeIfPresent(Int.self, forKey: .trackCount) ?? 0
        inLibrary = try c.decodeIfPresent(Bool.self, forKey: .inLibrary) ?? false
    }
}

public struct AlbumDetail: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let kind: ReleaseKind
    public let releaseDate: String?
    public let year: Int?
    public let artworkURL: String?
    public let genre: String?
    public let inLibrary: Bool
    public var isStarred: Bool
    public let tracks: [Track]

    enum CodingKeys: String, CodingKey {
        case id, title, artist, kind, year, genre, tracks
        case releaseDate = "release_date"
        case artworkURL = "artwork_url"
        case inLibrary = "in_library"
        case isStarred = "is_starred"
    }

    public init(
        id: String,
        title: String,
        artist: String,
        kind: ReleaseKind = .album,
        releaseDate: String? = nil,
        year: Int? = nil,
        artworkURL: String? = nil,
        genre: String? = nil,
        inLibrary: Bool = true,
        tracks: [Track] = [],
        isStarred: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.kind = kind
        self.releaseDate = releaseDate
        self.year = year
        self.artworkURL = artworkURL
        self.genre = genre
        self.inLibrary = inLibrary
        self.tracks = tracks
        self.isStarred = isStarred
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        kind = (try c.decodeIfPresent(String.self, forKey: .kind)).flatMap(ReleaseKind.init) ?? .album
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        inLibrary = try c.decodeIfPresent(Bool.self, forKey: .inLibrary) ?? false
        isStarred = try c.decodeIfPresent(Bool.self, forKey: .isStarred) ?? false
        tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
    }
}

public struct ArtistProfile: Codable, Hashable, Sendable {
    public let name: String
    public let pictureURL: String?
    public let genres: [String]
    public let fans: Int
    public let inLibrary: Bool
    public let blocked: Bool
    public let plays: Int
    public let libraryTracks: [Track]
    public let topTracks: [Track]
    public let releases: [Release]
    public let relatedArtists: [ArtistCard]

    enum CodingKeys: String, CodingKey {
        case name, genres, fans, blocked, plays, releases
        case pictureURL = "picture_url"
        case inLibrary = "in_library"
        case libraryTracks = "library_tracks"
        case topTracks = "top_tracks"
        case relatedArtists = "related_artists"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        pictureURL = try c.decodeIfPresent(String.self, forKey: .pictureURL)
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        fans = try c.decodeIfPresent(Int.self, forKey: .fans) ?? 0
        inLibrary = try c.decodeIfPresent(Bool.self, forKey: .inLibrary) ?? false
        blocked = try c.decodeIfPresent(Bool.self, forKey: .blocked) ?? false
        plays = try c.decodeIfPresent(Int.self, forKey: .plays) ?? 0
        libraryTracks = try c.decodeIfPresent([Track].self, forKey: .libraryTracks) ?? []
        topTracks = try c.decodeIfPresent([Track].self, forKey: .topTracks) ?? []
        releases = try c.decodeIfPresent([Release].self, forKey: .releases) ?? []
        relatedArtists = try c.decodeIfPresent([ArtistCard].self, forKey: .relatedArtists) ?? []
    }
}

public enum FeedbackKind: String, Codable, Sendable {
    case track
    case artist
}

/// One "don't play this again" entry.
public struct FeedbackItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(kind.rawValue):\(key)" }
    public let kind: FeedbackKind
    public let key: String
    public let label: String
    public let subtitle: String?
    public let artworkURL: String?
    public let createdAt: Int

    enum CodingKeys: String, CodingKey {
        case kind, key, label, subtitle
        case artworkURL = "artwork_url"
        case createdAt = "created_at"
    }

    public init(
        kind: FeedbackKind,
        key: String,
        label: String,
        subtitle: String? = nil,
        artworkURL: String? = nil,
        createdAt: Int = 0
    ) {
        self.kind = kind
        self.key = key
        self.label = label
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.createdAt = createdAt
    }
}

struct FeedbackList: Decodable {
    let items: [FeedbackItem]
}

struct ReleaseList: Decodable {
    let releases: [Release]
}

/// The outcome of creating a playlist or adding songs to one.
public struct PlaylistChange: Codable, Hashable, Sendable {
    public let playlistId: String
    public let added: Int
    public let alreadyThere: Int
    public let failed: [String]

    enum CodingKeys: String, CodingKey {
        case added, failed
        case playlistId = "playlist_id"
        case alreadyThere = "already_there"
    }

    public init(playlistId: String, added: Int = 0, alreadyThere: Int = 0, failed: [String] = []) {
        self.playlistId = playlistId
        self.added = added
        self.alreadyThere = alreadyThere
        self.failed = failed
    }
}

public enum StatsRange: String, Codable, CaseIterable, Sendable {
    case week
    case month
    case year
    case all
}

public struct StatsDay: Identifiable, Codable, Hashable, Sendable {
    public var id: String { date }
    public let date: String
    public let minutes: Int
    public let plays: Int

    public init(date: String, minutes: Int = 0, plays: Int = 0) {
        self.date = date
        self.minutes = minutes
        self.plays = plays
    }
}

public struct StatsEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(name)|\(subtitle ?? "")" }
    public let name: String
    public let subtitle: String?
    public let artworkURL: String?
    public let plays: Int
    public let minutes: Int
    public let track: Track?

    enum CodingKeys: String, CodingKey {
        case name, subtitle, plays, minutes, track
        case artworkURL = "artwork_url"
    }

    public init(
        name: String,
        subtitle: String? = nil,
        artworkURL: String? = nil,
        plays: Int = 0,
        minutes: Int = 0,
        track: Track? = nil
    ) {
        self.name = name
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.plays = plays
        self.minutes = minutes
        self.track = track
    }
}

public struct ListeningStats: Codable, Hashable, Sendable {
    public let range: StatsRange
    public let plays: Int
    public let minutes: Int
    public let previousMinutes: Int?
    public let distinctTracks: Int
    public let distinctArtists: Int
    public let newArtists: Int
    public let finishedShare: Double?
    public let streakDays: Int
    public let days: [StatsDay]
    public let hours: [Int]
    public let topArtists: [StatsEntry]
    public let topTracks: [StatsEntry]
    public let topGenres: [StatsEntry]

    enum CodingKeys: String, CodingKey {
        case range, plays, minutes, days, hours
        case previousMinutes = "previous_minutes"
        case distinctTracks = "distinct_tracks"
        case distinctArtists = "distinct_artists"
        case newArtists = "new_artists"
        case finishedShare = "finished_share"
        case streakDays = "streak_days"
        case topArtists = "top_artists"
        case topTracks = "top_tracks"
        case topGenres = "top_genres"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        range = try c.decode(StatsRange.self, forKey: .range)
        plays = try c.decodeIfPresent(Int.self, forKey: .plays) ?? 0
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes) ?? 0
        previousMinutes = try c.decodeIfPresent(Int.self, forKey: .previousMinutes)
        distinctTracks = try c.decodeIfPresent(Int.self, forKey: .distinctTracks) ?? 0
        distinctArtists = try c.decodeIfPresent(Int.self, forKey: .distinctArtists) ?? 0
        newArtists = try c.decodeIfPresent(Int.self, forKey: .newArtists) ?? 0
        finishedShare = try c.decodeIfPresent(Double.self, forKey: .finishedShare)
        streakDays = try c.decodeIfPresent(Int.self, forKey: .streakDays) ?? 0
        days = try c.decodeIfPresent([StatsDay].self, forKey: .days) ?? []
        hours = try c.decodeIfPresent([Int].self, forKey: .hours) ?? Array(repeating: 0, count: 24)
        topArtists = try c.decodeIfPresent([StatsEntry].self, forKey: .topArtists) ?? []
        topTracks = try c.decodeIfPresent([StatsEntry].self, forKey: .topTracks) ?? []
        topGenres = try c.decodeIfPresent([StatsEntry].self, forKey: .topGenres) ?? []
    }
}

/// What one device is playing, so another can carry on.
public struct PlaybackStateReport: Codable, Equatable, Sendable {
    public static let maxTracks = 200
    /// A report older than this is no longer offered.
    public static let offerLifetime: TimeInterval = 12 * 60 * 60

    public let deviceId: String
    public let deviceName: String
    public let queue: [Track]
    public let index: Int
    public let positionSec: Double
    public let isPlaying: Bool
    public let contextLabel: String?
    public let radioSessionId: String?
    public let updatedAt: Int

    enum CodingKeys: String, CodingKey {
        case queue, index
        case deviceId = "device_id"
        case deviceName = "device_name"
        case positionSec = "position_sec"
        case isPlaying = "is_playing"
        case contextLabel = "context_label"
        case radioSessionId = "radio_session_id"
        case updatedAt = "updated_at"
    }

    public init(
        deviceId: String,
        deviceName: String,
        queue: [Track],
        index: Int,
        positionSec: Double,
        isPlaying: Bool,
        contextLabel: String? = nil,
        radioSessionId: String? = nil,
        updatedAt: Int
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.queue = queue
        self.index = index
        self.positionSec = positionSec
        self.isPlaying = isPlaying
        self.contextLabel = contextLabel
        self.radioSessionId = radioSessionId
        self.updatedAt = updatedAt
    }

    func updated(at time: Int) -> PlaybackStateReport {
        PlaybackStateReport(
            deviceId: deviceId,
            deviceName: deviceName,
            queue: queue,
            index: index,
            positionSec: positionSec,
            isPlaying: isPlaying,
            contextLabel: contextLabel,
            radioSessionId: radioSessionId,
            updatedAt: time
        )
    }

    /// Keeps at most `maxTracks` around the current one and trims text to the server's limits.
    public static func make(
        deviceId: String,
        deviceName: String,
        tracks: [Track],
        index: Int,
        position: TimeInterval,
        isPlaying: Bool,
        contextLabel: String?,
        radioSessionId: String?,
        now: Date
    ) -> PlaybackStateReport? {
        guard tracks.indices.contains(index) else { return nil }
        let start = max(0, min(index - 30, tracks.count - maxTracks))
        let end = min(tracks.count, start + maxTracks)
        let name = String(deviceName.prefix(60))
        return PlaybackStateReport(
            deviceId: String(deviceId.prefix(80)),
            deviceName: name.isEmpty ? "iPhone" : name,
            queue: Array(tracks[start..<end]),
            index: index - start,
            positionSec: max(0, position),
            isPlaying: isPlaying,
            contextLabel: contextLabel.map { String($0.prefix(120)) },
            radioSessionId: radioSessionId.flatMap { $0.count <= 64 ? $0 : nil },
            updatedAt: Int(now.timeIntervalSince1970)
        )
    }

    /// True when the listener may be offered "Continue from that device".
    public func isOffer(forDevice localDeviceId: String, now: Date) -> Bool {
        deviceId != localDeviceId
            && queue.indices.contains(index)
            && now.timeIntervalSince1970 - Double(updatedAt) < Self.offerLifetime
    }
}

struct PlaybackStateEnvelope: Decodable {
    let state: PlaybackStateReport?
}

/// One page of a listing. `nextOffset` is nil on the last page.
public struct Page<Element: Sendable>: Sendable {
    public let items: [Element]
    public let nextOffset: Int?

    public init(items: [Element], nextOffset: Int?) {
        self.items = items
        self.nextOffset = nextOffset
    }

    /// Slices a complete list.
    public static func slice(_ all: [Element], offset: Int, size: Int) -> Page<Element> {
        let start = min(max(0, offset), all.count)
        let end = min(all.count, start + max(0, size))
        return Page(items: Array(all[start..<end]), nextOffset: end < all.count ? end : nil)
    }
}

public enum AlbumSort: Hashable, Sendable {
    case recentlyAdded
    case recentlyPlayed
    case mostPlayed
    case name
    case artist
    case random
    case starred
    case topRated
    case year(ascending: Bool)
    case genre(String)
}

public enum ArtistSort: Hashable, Sendable {
    case name
    case albumCount
}

public enum ArtistAlbumSort: Hashable, Sendable {
    case newestFirst
    case oldestFirst
    case name
}

public enum SongSort: Hashable, Sendable {
    /// The server's own order, paged by the server.
    case libraryOrder
    case title
    case artist
    case album
    case recentlyAdded
    case mostPlayed
    case year
    case duration
    case random
    case starred
    case genre(String)
}
