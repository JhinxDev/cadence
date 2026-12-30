import Foundation

public enum RadioMode: String, Codable, CaseIterable, Sendable {
    case familiar
    case balanced
    case discover

    public var displayTitle: String {
        switch self {
        case .familiar: return "Familiar"
        case .balanced: return "Balanced"
        case .discover: return "Discover"
        }
    }

    public var subtitle: String {
        switch self {
        case .familiar: return "80% your library & familiar favorites"
        case .balanced: return "Half your favorites, half fresh discoveries"
        case .discover: return "100% new music outside your library"
        }
    }
}

public enum MixStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case natural
    case deepCuts = "deep_cuts"
    case upbeat
    case chill

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .natural: return "Natural Flow"
        case .deepCuts: return "Deep Cuts"
        case .upbeat: return "High Energy"
        case .chill: return "Chill Down"
        }
    }
}

public enum TrackSource: String, Codable, Sendable {
    case library
    case discovery
}

public enum PlaybackEventKind: String, Codable, Sendable {
    case playStart = "play_start"
    case playComplete = "play_complete"
    case skip = "skip"
    case save = "save"
    case star = "star"
    case unstar = "unstar"
    case radioSeed = "radio_seed"
}

public struct Track: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let durationSec: Int
    public let artworkURL: String?
    public let source: TrackSource
    public var inLibrary: Bool
    public var isPreview: Bool
    public var isStarred: Bool
    public let reason: String?
    public var navidromeId: String?
    public let year: Int?
    public let genre: String?
    public let bpm: Double?
    public let previewURL: String?
    public let deezerId: String?
    public let isrc: String?
    public let albumId: String?
    public let artistId: String?
    public let playCount: Int?
    public let matchScore: Int?
    public let affinityLabel: String?
    /// Change in dB that brings the track to the shared listening level. Nil: play unchanged.
    public var gainDb: Double?
    public let trackNumber: Int?
    public let discNumber: Int?
    /// When the library added the song (ISO 8601, Navidrome only).
    public let addedAt: String?
    /// When the listener liked it, in seconds since 1970.
    public var likedAt: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, artist, album, source, reason, year, genre, bpm, isrc
        case durationSec = "duration_sec"
        case artworkURL = "artwork_url"
        case inLibrary = "in_library"
        case isPreview = "is_preview"
        case isStarred = "is_starred"
        case navidromeId = "navidrome_id"
        case previewURL = "preview_url"
        case deezerId = "deezer_id"
        case albumId = "album_id"
        case artistId = "artist_id"
        case playCount = "play_count"
        case matchScore = "match_score"
        case affinityLabel = "affinity_label"
        case gainDb = "gain_db"
        case trackNumber = "track_number"
        case discNumber = "disc_number"
        case addedAt = "added_at"
        case likedAt = "liked_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.artist = try c.decode(String.self, forKey: .artist)
        self.album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        // Players report fractional lengths, so accept both.
        self.durationSec = Int((try c.decodeIfPresent(Double.self, forKey: .durationSec) ?? 0).rounded())
        self.artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        self.source = try c.decodeIfPresent(TrackSource.self, forKey: .source) ?? .library
        self.inLibrary = try c.decodeIfPresent(Bool.self, forKey: .inLibrary) ?? true
        self.isPreview = try c.decodeIfPresent(Bool.self, forKey: .isPreview) ?? false
        self.isStarred = try c.decodeIfPresent(Bool.self, forKey: .isStarred) ?? false
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason)
        self.navidromeId = try c.decodeIfPresent(String.self, forKey: .navidromeId)
        self.year = try c.decodeIfPresent(Int.self, forKey: .year)
        self.genre = try c.decodeIfPresent(String.self, forKey: .genre)
        self.bpm = try c.decodeIfPresent(Double.self, forKey: .bpm)
        self.previewURL = try c.decodeIfPresent(String.self, forKey: .previewURL)
        self.deezerId = try c.decodeIfPresent(String.self, forKey: .deezerId)
        self.isrc = try c.decodeIfPresent(String.self, forKey: .isrc)
        self.albumId = try c.decodeIfPresent(String.self, forKey: .albumId)
        self.artistId = try c.decodeIfPresent(String.self, forKey: .artistId)
        self.playCount = try c.decodeIfPresent(Int.self, forKey: .playCount)
        self.matchScore = try c.decodeIfPresent(Int.self, forKey: .matchScore)
        self.affinityLabel = try c.decodeIfPresent(String.self, forKey: .affinityLabel)
        self.gainDb = try c.decodeIfPresent(Double.self, forKey: .gainDb)
        self.trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        self.discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        self.addedAt = try c.decodeIfPresent(String.self, forKey: .addedAt)
        self.likedAt = try c.decodeIfPresent(Double.self, forKey: .likedAt).map { Int($0) }
    }

    public init(
        id: String,
        title: String,
        artist: String,
        album: String = "",
        durationSec: Int = 0,
        artworkURL: String? = nil,
        source: TrackSource = .library,
        inLibrary: Bool = true,
        isPreview: Bool = false,
        isStarred: Bool = false,
        reason: String? = nil,
        navidromeId: String? = nil,
        year: Int? = nil,
        genre: String? = nil,
        bpm: Double? = nil,
        previewURL: String? = nil,
        deezerId: String? = nil,
        isrc: String? = nil,
        albumId: String? = nil,
        artistId: String? = nil,
        playCount: Int? = nil,
        matchScore: Int? = nil,
        affinityLabel: String? = nil,
        gainDb: Double? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        addedAt: String? = nil,
        likedAt: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSec = durationSec
        self.artworkURL = artworkURL
        self.source = source
        self.inLibrary = inLibrary
        self.isPreview = isPreview
        self.isStarred = isStarred
        self.reason = reason
        self.navidromeId = navidromeId
        self.year = year
        self.genre = genre
        self.bpm = bpm
        self.previewURL = previewURL
        self.deezerId = deezerId
        self.isrc = isrc
        self.albumId = albumId
        self.artistId = artistId
        self.playCount = playCount
        self.matchScore = matchScore
        self.affinityLabel = affinityLabel
        self.gainDb = gainDb
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.addedAt = addedAt
        self.likedAt = likedAt
    }

    public var formattedDuration: String {
        let mins = max(0, durationSec) / 60
        let secs = max(0, durationSec) % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

public struct SpeedDialItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let kind: String
    public let title: String
    public let subtitle: String
    public let artworkURL: String?
    public let targetId: String
    public let tracks: [Track]
    public let badge: String?
    public let reason: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, title, subtitle, tracks, badge, reason
        case artworkURL = "artwork_url"
        case targetId = "target_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.kind = try c.decode(String.self, forKey: .kind)
        self.title = try c.decode(String.self, forKey: .title)
        self.subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        self.targetId = try c.decode(String.self, forKey: .targetId)
        self.tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
        self.badge = try c.decodeIfPresent(String.self, forKey: .badge)
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason)
    }

    public init(
        id: String,
        kind: String,
        title: String,
        subtitle: String,
        artworkURL: String? = nil,
        targetId: String,
        tracks: [Track] = [],
        badge: String? = nil,
        reason: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.targetId = targetId
        self.tracks = tracks
        self.badge = badge
        self.reason = reason
    }
}

public struct MixCard: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let accentHex: String
    public let trackCount: Int
    public let mood: String?
    public let artworkURLs: [String]
    public let badge: String
    public let kind: String
    public let reason: String?
    public let featuredArtists: [String]
    public let updatedLabel: String?

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, mood, badge, kind, reason
        case accentHex = "accent_hex"
        case trackCount = "track_count"
        case artworkURLs = "artwork_urls"
        case featuredArtists = "featured_artists"
        case updatedLabel = "updated_label"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? "#FF3B5C"
        self.trackCount = try c.decodeIfPresent(Int.self, forKey: .trackCount) ?? 0
        self.mood = try c.decodeIfPresent(String.self, forKey: .mood)
        self.artworkURLs = try c.decodeIfPresent([String].self, forKey: .artworkURLs) ?? []
        self.badge = try c.decodeIfPresent(String.self, forKey: .badge) ?? "MADE FOR YOU"
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "editorial"
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason)
        self.featuredArtists = try c.decodeIfPresent([String].self, forKey: .featuredArtists) ?? []
        self.updatedLabel = try c.decodeIfPresent(String.self, forKey: .updatedLabel)
    }

    public init(
        id: String,
        title: String,
        subtitle: String,
        accentHex: String,
        trackCount: Int,
        mood: String? = nil,
        artworkURLs: [String] = [],
        badge: String = "MADE FOR YOU",
        kind: String = "editorial",
        reason: String? = nil,
        featuredArtists: [String] = [],
        updatedLabel: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.accentHex = accentHex
        self.trackCount = trackCount
        self.mood = mood
        self.artworkURLs = artworkURLs
        self.badge = badge
        self.kind = kind
        self.reason = reason
        self.featuredArtists = featuredArtists
        self.updatedLabel = updatedLabel
    }
}

public struct AlbumCard: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let year: Int?
    public let songCount: Int
    public let artworkURL: String?
    public var isLiked: Bool
    /// When the listener liked it, in seconds since 1970.
    public var likedAt: Int?
    /// False for a liked catalog album that is not saved.
    public let inLibrary: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, artist, year
        case songCount = "song_count"
        case artworkURL = "artwork_url"
        case isLiked = "is_liked"
        case likedAt = "liked_at"
        case inLibrary = "in_library"
    }

    public init(
        id: String,
        title: String,
        artist: String,
        year: Int? = nil,
        songCount: Int = 0,
        artworkURL: String? = nil,
        isLiked: Bool = false,
        likedAt: Int? = nil,
        inLibrary: Bool = true
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.year = year
        self.songCount = songCount
        self.artworkURL = artworkURL
        self.isLiked = isLiked
        self.likedAt = likedAt
        self.inLibrary = inLibrary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        songCount = try c.decodeIfPresent(Int.self, forKey: .songCount) ?? 0
        artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        likedAt = try c.decodeIfPresent(Double.self, forKey: .likedAt).map { Int($0) }
        isLiked = try c.decodeIfPresent(Bool.self, forKey: .isLiked) ?? (likedAt != nil)
        inLibrary = try c.decodeIfPresent(Bool.self, forKey: .inLibrary) ?? true
    }
}

public struct ArtistCard: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let reason: String
    public let artworkURL: String?
    public let inLibrary: Bool
    public let seedArtist: String?

    enum CodingKeys: String, CodingKey {
        case id, name, reason
        case artworkURL = "artwork_url"
        case inLibrary = "in_library"
        case seedArtist = "seed_artist"
    }

    public init(
        id: String,
        name: String,
        reason: String,
        artworkURL: String? = nil,
        inLibrary: Bool = false,
        seedArtist: String? = nil
    ) {
        self.id = id
        self.name = name
        self.reason = reason
        self.artworkURL = artworkURL
        self.inLibrary = inLibrary
        self.seedArtist = seedArtist
    }
}

public struct PlaylistSummary: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let songCount: Int
    public let durationSec: Int
    public let artworkURL: String?
    /// When it was last changed, or else made. Nil when the server does not say.
    public let changedAt: Date?

    public init(
        id: String,
        name: String,
        songCount: Int,
        durationSec: Int = 0,
        artworkURL: String? = nil,
        changedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.songCount = songCount
        self.durationSec = durationSec
        self.artworkURL = artworkURL
        self.changedAt = changedAt
    }
}

public struct ListeningPulse: Codable, Hashable, Sendable {
    public let headline: String
    public let subheadline: String
    public let timeBucket: String
    public let timeLabel: String
    public let totalPlays7d: Int
    public let minutesListened7d: Int
    public let completionRate: Double
    public let topArtists: [ArtistCard]
    public let topGenres: [String]
    public let topTracks: [Track]
    public let vibeBreakdown: [String: Int]

    enum CodingKeys: String, CodingKey {
        case headline, subheadline
        case timeBucket = "time_bucket"
        case timeLabel = "time_label"
        case totalPlays7d = "total_plays_7d"
        case minutesListened7d = "minutes_listened_7d"
        case completionRate = "completion_rate"
        case topArtists = "top_artists"
        case topGenres = "top_genres"
        case topTracks = "top_tracks"
        case vibeBreakdown = "vibe_breakdown"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.headline = try c.decode(String.self, forKey: .headline)
        self.subheadline = try c.decodeIfPresent(String.self, forKey: .subheadline) ?? ""
        self.timeBucket = try c.decodeIfPresent(String.self, forKey: .timeBucket) ?? "evening"
        self.timeLabel = try c.decodeIfPresent(String.self, forKey: .timeLabel) ?? "Evening"
        self.totalPlays7d = try c.decodeIfPresent(Int.self, forKey: .totalPlays7d) ?? 0
        self.minutesListened7d = try c.decodeIfPresent(Int.self, forKey: .minutesListened7d) ?? 0
        self.completionRate = try c.decodeIfPresent(Double.self, forKey: .completionRate) ?? 0
        self.topArtists = try c.decodeIfPresent([ArtistCard].self, forKey: .topArtists) ?? []
        self.topGenres = try c.decodeIfPresent([String].self, forKey: .topGenres) ?? []
        self.topTracks = try c.decodeIfPresent([Track].self, forKey: .topTracks) ?? []
        self.vibeBreakdown = try c.decodeIfPresent([String: Int].self, forKey: .vibeBreakdown) ?? [:]
    }

    public init(
        headline: String,
        subheadline: String,
        timeBucket: String = "evening",
        timeLabel: String = "Evening",
        totalPlays7d: Int = 0,
        minutesListened7d: Int = 0,
        completionRate: Double = 0,
        topArtists: [ArtistCard] = [],
        topGenres: [String] = [],
        topTracks: [Track] = [],
        vibeBreakdown: [String: Int] = [:]
    ) {
        self.headline = headline
        self.subheadline = subheadline
        self.timeBucket = timeBucket
        self.timeLabel = timeLabel
        self.totalPlays7d = totalPlays7d
        self.minutesListened7d = minutesListened7d
        self.completionRate = completionRate
        self.topArtists = topArtists
        self.topGenres = topGenres
        self.topTracks = topTracks
        self.vibeBreakdown = vibeBreakdown
    }
}

public struct HomeFeed: Codable, Sendable {
    public let mood: String
    public let moods: [String]
    public let speedDial: [SpeedDialItem]
    public let quickPicks: [Track]
    public let madeForYou: [MixCard]
    public let listenAgain: [AlbumCard]
    public let recommendedArtists: [ArtistCard]
    public let newInLibrary: [AlbumCard]
    public let worthSaving: [Track]
    public let listeningPulse: ListeningPulse?
    public let generatedAt: Int?
    public let timeBucket: String?
    public let newReleases: [Release]

    enum CodingKeys: String, CodingKey {
        case mood, moods
        case newReleases = "new_releases"
        case speedDial = "speed_dial"
        case quickPicks = "quick_picks"
        case madeForYou = "made_for_you"
        case listenAgain = "listen_again"
        case recommendedArtists = "recommended_artists"
        case newInLibrary = "new_in_library"
        case worthSaving = "worth_saving"
        case listeningPulse = "listening_pulse"
        case generatedAt = "generated_at"
        case timeBucket = "time_bucket"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.mood = try c.decodeIfPresent(String.self, forKey: .mood) ?? "All"
        self.moods = try c.decodeIfPresent([String].self, forKey: .moods) ?? []
        self.speedDial = try c.decodeIfPresent([SpeedDialItem].self, forKey: .speedDial) ?? []
        self.quickPicks = try c.decodeIfPresent([Track].self, forKey: .quickPicks) ?? []
        self.madeForYou = try c.decodeIfPresent([MixCard].self, forKey: .madeForYou) ?? []
        self.listenAgain = try c.decodeIfPresent([AlbumCard].self, forKey: .listenAgain) ?? []
        self.recommendedArtists = try c.decodeIfPresent([ArtistCard].self, forKey: .recommendedArtists) ?? []
        self.newInLibrary = try c.decodeIfPresent([AlbumCard].self, forKey: .newInLibrary) ?? []
        self.worthSaving = try c.decodeIfPresent([Track].self, forKey: .worthSaving) ?? []
        self.listeningPulse = try c.decodeIfPresent(ListeningPulse.self, forKey: .listeningPulse)
        self.generatedAt = try c.decodeIfPresent(Int.self, forKey: .generatedAt)
        self.timeBucket = try c.decodeIfPresent(String.self, forKey: .timeBucket)
        self.newReleases = try c.decodeIfPresent([Release].self, forKey: .newReleases) ?? []
    }

    public init(
        mood: String,
        moods: [String],
        speedDial: [SpeedDialItem],
        quickPicks: [Track],
        madeForYou: [MixCard],
        listenAgain: [AlbumCard],
        recommendedArtists: [ArtistCard],
        newInLibrary: [AlbumCard],
        worthSaving: [Track] = [],
        listeningPulse: ListeningPulse? = nil,
        generatedAt: Int? = nil,
        timeBucket: String? = nil,
        newReleases: [Release] = []
    ) {
        self.mood = mood
        self.moods = moods
        self.speedDial = speedDial
        self.quickPicks = quickPicks
        self.madeForYou = madeForYou
        self.listenAgain = listenAgain
        self.recommendedArtists = recommendedArtists
        self.newInLibrary = newInLibrary
        self.worthSaving = worthSaving
        self.listeningPulse = listeningPulse
        self.generatedAt = generatedAt
        self.timeBucket = timeBucket
        self.newReleases = newReleases
    }
}

public struct SmartSearchItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let kind: String
    public let title: String
    public let subtitle: String
    public let query: String
    public let artworkURL: String?
    public let iconName: String?
    public let accentHex: String?
    public let badge: String?
    public let track: Track?
    public let artistName: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, title, subtitle, query, badge, track
        case artworkURL = "artwork_url"
        case iconName = "icon_name"
        case accentHex = "accent_hex"
        case artistName = "artist_name"
    }

    public init(
        id: String,
        kind: String,
        title: String,
        subtitle: String,
        query: String,
        artworkURL: String? = nil,
        iconName: String? = nil,
        accentHex: String? = nil,
        badge: String? = nil,
        track: Track? = nil,
        artistName: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.query = query
        self.artworkURL = artworkURL
        self.iconName = iconName
        self.accentHex = accentHex
        self.badge = badge
        self.track = track
        self.artistName = artistName
    }
}

public struct SearchHome: Codable, Sendable {
    public let recentSearches: [SmartSearchItem]
    public let forYouArtists: [ArtistCard]
    public let suggestedQueries: [SmartSearchItem]
    public let vibeTiles: [SmartSearchItem]

    enum CodingKeys: String, CodingKey {
        case recentSearches = "recent_searches"
        case forYouArtists = "for_you_artists"
        case suggestedQueries = "suggested_queries"
        case vibeTiles = "vibe_tiles"
    }

    public init(
        recentSearches: [SmartSearchItem] = [],
        forYouArtists: [ArtistCard] = [],
        suggestedQueries: [SmartSearchItem] = [],
        vibeTiles: [SmartSearchItem] = []
    ) {
        self.recentSearches = recentSearches
        self.forYouArtists = forYouArtists
        self.suggestedQueries = suggestedQueries
        self.vibeTiles = vibeTiles
    }
}

public struct MixDetail: Codable, Sendable {
    public let mix: MixCard
    public let tracks: [Track]
    public let mode: RadioMode?
    public let style: MixStyle?
    public let libraryRatio: Double?
    public let insightsNote: String?
    public let generatedAt: Int?

    enum CodingKeys: String, CodingKey {
        case mix, tracks, mode, style
        case libraryRatio = "library_ratio"
        case insightsNote = "insights_note"
        case generatedAt = "generated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.mix = try c.decode(MixCard.self, forKey: .mix)
        self.tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
        self.mode = try c.decodeIfPresent(RadioMode.self, forKey: .mode)
        self.style = try c.decodeIfPresent(MixStyle.self, forKey: .style)
        self.libraryRatio = try c.decodeIfPresent(Double.self, forKey: .libraryRatio)
        self.insightsNote = try c.decodeIfPresent(String.self, forKey: .insightsNote)
        self.generatedAt = try c.decodeIfPresent(Int.self, forKey: .generatedAt)
    }

    public init(
        mix: MixCard,
        tracks: [Track],
        mode: RadioMode? = nil,
        style: MixStyle? = nil,
        libraryRatio: Double? = nil,
        insightsNote: String? = nil,
        generatedAt: Int? = nil
    ) {
        self.mix = mix
        self.tracks = tracks
        self.mode = mode
        self.style = style
        self.libraryRatio = libraryRatio
        self.insightsNote = insightsNote
        self.generatedAt = generatedAt
    }
}

public struct RadioBatch: Codable, Sendable {
    public let sessionId: String
    public let mode: RadioMode
    public let seedLabel: String
    public let tracks: [Track]
    public let modeTracks: [String: [Track]]?

    enum CodingKeys: String, CodingKey {
        case mode, tracks
        case sessionId = "session_id"
        case seedLabel = "seed_label"
        case modeTracks = "mode_tracks"
    }

    public init(
        sessionId: String,
        mode: RadioMode,
        seedLabel: String,
        tracks: [Track],
        modeTracks: [String: [Track]]? = nil
    ) {
        self.sessionId = sessionId
        self.mode = mode
        self.seedLabel = seedLabel
        self.tracks = tracks
        self.modeTracks = modeTracks
    }

    public func tracks(for mode: RadioMode) -> [Track]? {
        modeTracks?[mode.rawValue]
    }
}

public struct SearchResults: Codable, Sendable {
    public let query: String
    public let libraryTracks: [Track]
    public let discoveryTracks: [Track]
    public let libraryAlbums: [AlbumCard]
    public let artists: [ArtistCard]

    enum CodingKeys: String, CodingKey {
        case query, artists
        case libraryTracks = "library_tracks"
        case discoveryTracks = "discovery_tracks"
        case libraryAlbums = "library_albums"
    }

    public init(
        query: String,
        libraryTracks: [Track],
        discoveryTracks: [Track],
        libraryAlbums: [AlbumCard],
        artists: [ArtistCard]
    ) {
        self.query = query
        self.libraryTracks = libraryTracks
        self.discoveryTracks = discoveryTracks
        self.libraryAlbums = libraryAlbums
        self.artists = artists
    }
}

public struct SearchSuggestions: Codable, Sendable {
    public let query: String
    public let suggestions: [String]
    public let topTracks: [Track]
    public let topArtists: [ArtistCard]

    enum CodingKeys: String, CodingKey {
        case query, suggestions
        case topTracks = "top_tracks"
        case topArtists = "top_artists"
    }

    public init(
        query: String,
        suggestions: [String],
        topTracks: [Track] = [],
        topArtists: [ArtistCard] = []
    ) {
        self.query = query
        self.suggestions = suggestions
        self.topTracks = topTracks
        self.topArtists = topArtists
    }
}

public struct LyricsLine: Identifiable, Codable, Hashable, Sendable {
    /// Unique within one `LyricsResult`, even when the same words repeat.
    public var id: String { "\(index)-\(timeMs ?? -1)" }
    /// Position in the song's lines, set by `LyricsResult`.
    public private(set) var index: Int
    public let timeMs: Int?
    public let text: String

    enum CodingKeys: String, CodingKey {
        case text
        case timeMs = "time_ms"
    }

    public init(timeMs: Int? = nil, text: String) {
        self.index = 0
        self.timeMs = timeMs
        self.text = text
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.index = 0
        self.timeMs = try c.decodeIfPresent(Int.self, forKey: .timeMs)
        self.text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }

    static func numbered(_ lines: [LyricsLine]) -> [LyricsLine] {
        lines.enumerated().map { offset, line in
            var copy = line
            copy.index = offset
            return copy
        }
    }
}

public struct LyricsResult: Codable, Sendable {
    public let title: String
    public let artist: String
    public let synced: Bool
    public let source: String
    public let lines: [LyricsLine]
    public let plainText: String?

    enum CodingKeys: String, CodingKey {
        case title, artist, synced, source, lines
        case plainText = "plain_text"
    }

    public init(
        title: String,
        artist: String,
        synced: Bool = false,
        source: String = "none",
        lines: [LyricsLine] = [],
        plainText: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.synced = synced
        self.source = source
        self.lines = LyricsLine.numbered(lines)
        self.plainText = plainText
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            title: try c.decodeIfPresent(String.self, forKey: .title) ?? "",
            artist: try c.decodeIfPresent(String.self, forKey: .artist) ?? "",
            synced: try c.decodeIfPresent(Bool.self, forKey: .synced) ?? false,
            source: try c.decodeIfPresent(String.self, forKey: .source) ?? "none",
            lines: try c.decodeIfPresent([LyricsLine].self, forKey: .lines) ?? [],
            plainText: try c.decodeIfPresent(String.self, forKey: .plainText)
        )
    }
}

public struct ServerCapabilities: Codable, Sendable, Equatable {
    public let service: String
    public let version: String
    public let mode: String?
    public let provider: String?
    public let discoveryEnabled: Bool
    public let fullDiscoveryStreaming: Bool
    public let saveToLibraryEnabled: Bool
    public let libraryDeleteEnabled: Bool?
    public let lyricsEnabled: Bool
    public let subsonicProxyEnabled: Bool
    /// Raw feature flags. Use `has(_:)`.
    public let features: [String]

    public func has(_ feature: ServerFeature) -> Bool {
        features.contains(feature.rawValue)
    }

    enum CodingKeys: String, CodingKey {
        case service, version, mode, provider, features
        case discoveryEnabled = "discovery_enabled"
        case fullDiscoveryStreaming = "full_discovery_streaming"
        case saveToLibraryEnabled = "save_to_library_enabled"
        case libraryDeleteEnabled = "library_delete_enabled"
        case lyricsEnabled = "lyrics_enabled"
        case subsonicProxyEnabled = "subsonic_proxy_enabled"
    }

    public init(
        service: String = "cadence",
        version: String = "0.1.0",
        mode: String? = nil,
        provider: String? = nil,
        discoveryEnabled: Bool = true,
        fullDiscoveryStreaming: Bool = false,
        saveToLibraryEnabled: Bool = false,
        libraryDeleteEnabled: Bool? = nil,
        lyricsEnabled: Bool = true,
        subsonicProxyEnabled: Bool = true,
        features: [String] = []
    ) {
        self.service = service
        self.version = version
        self.mode = mode
        self.provider = provider
        self.discoveryEnabled = discoveryEnabled
        self.fullDiscoveryStreaming = fullDiscoveryStreaming
        self.saveToLibraryEnabled = saveToLibraryEnabled
        self.libraryDeleteEnabled = libraryDeleteEnabled
        self.lyricsEnabled = lyricsEnabled
        self.subsonicProxyEnabled = subsonicProxyEnabled
        self.features = features
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        service = try c.decode(String.self, forKey: .service)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        discoveryEnabled = try c.decodeIfPresent(Bool.self, forKey: .discoveryEnabled) ?? false
        fullDiscoveryStreaming = try c.decodeIfPresent(Bool.self, forKey: .fullDiscoveryStreaming) ?? false
        saveToLibraryEnabled = try c.decodeIfPresent(Bool.self, forKey: .saveToLibraryEnabled) ?? false
        libraryDeleteEnabled = try c.decodeIfPresent(Bool.self, forKey: .libraryDeleteEnabled)
        lyricsEnabled = try c.decodeIfPresent(Bool.self, forKey: .lyricsEnabled) ?? true
        subsonicProxyEnabled = try c.decodeIfPresent(Bool.self, forKey: .subsonicProxyEnabled) ?? true
        features = try c.decodeIfPresent([String].self, forKey: .features) ?? []
    }

    public static let standaloneSubsonic = ServerCapabilities(
        service: "opensubsonic",
        version: "1.16.1",
        mode: "direct",
        provider: "opensubsonic",
        discoveryEnabled: false,
        fullDiscoveryStreaming: false,
        saveToLibraryEnabled: false,
        libraryDeleteEnabled: false,
        lyricsEnabled: true,
        subsonicProxyEnabled: true
    )
}

public struct UserAccount: Codable, Sendable, Equatable {
    public let serverURL: String
    public let username: String
    public let password: String
    public var bearerToken: String?
    public var isDemo: Bool

    public init(
        serverURL: String,
        username: String,
        password: String,
        bearerToken: String? = nil,
        isDemo: Bool = false
    ) {
        self.serverURL = serverURL
        self.username = username
        self.password = password
        self.bearerToken = bearerToken
        self.isDemo = isDemo
    }

    /// Stable identity of the signed-in user on one server. Used for per-account storage.
    public var accountKey: String {
        let base = CadenceAPIClient.normalizedBaseURL(serverURL).lowercased()
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(base)::\(user)"
    }
}
