import Foundation

/// The invented music of the demo. Every name here is made up.
public enum DemoCatalog {
    /// `.invalid` is reserved, so demo requests can never reach a real machine.
    public static let host = "demo.cadence.invalid"

    public static let demoAccount = UserAccount(
        serverURL: "https://\(host)",
        username: "demo",
        password: "demo",
        bearerToken: "demo-token",
        isDemo: true
    )

    /// The same demo, seen as a plain Navidrome server.
    public static let directAccount = UserAccount(
        serverURL: "https://\(host)",
        username: "demo-direct",
        password: "demo",
        isDemo: true
    )

    public static let capabilities = ServerCapabilities(
        fullDiscoveryStreaming: true,
        saveToLibraryEnabled: true,
        libraryDeleteEnabled: true,
        features: ServerFeature.allCases.map(\.rawValue)
    )

    static func cover(_ id: String) -> String { "/api/v1/artwork/\(id)?size=600" }

    static func artistPicture(_ name: String) -> String {
        cover("artist-" + name.lowercased().filter { $0.isLetter })
    }

    // MARK: - Library

    private struct AlbumSpec {
        let id: String
        let title: String
        let artist: String
        let year: Int
        let genre: String
        let songs: [String]
    }

    private static let albumSpecs: [AlbumSpec] = {
        var specs = [
            AlbumSpec(id: "alb-1", title: "Harbor Lights", artist: "Marlow Vey", year: 2024, genre: "Pop",
                      songs: ["Paper Lanterns", "Tide Charts", "Window Seat", "Keel and Compass", "Last Ferry Home"]),
            AlbumSpec(id: "alb-2", title: "Block Season", artist: "Kito Amari", year: 2019, genre: "Hip-Hop",
                      songs: ["Concrete Gardens", "Corner Store Kings", "Elevator Out", "Night Shift"]),
            AlbumSpec(id: "alb-3", title: "Fieldnotes", artist: "Northfold", year: 2021, genre: "Indie",
                      songs: ["Northern Postcard", "Birchwood", "Snowline", "Cartography"]),
            AlbumSpec(id: "alb-4", title: "Afterglow", artist: "Marlow Vey", year: 2018, genre: "R&B",
                      songs: ["Slow Tide", "Amber Hallway", "Half Light", "Stay Awhile"]),
            AlbumSpec(id: "alb-5", title: "Salt and Static", artist: "Sable & Rook", year: 2023, genre: "Electronic",
                      songs: ["Signal Bloom", "Undertow", "Glass Relay", "Carrier Wave", "Daybreak Circuit"]),
            AlbumSpec(id: "alb-6", title: "Orchard Hours", artist: "Juniper Vale", year: 2022, genre: "Acoustic",
                      songs: ["Windfall", "Ladder and Basket", "Porch Light", "Cider"]),
            AlbumSpec(id: "alb-7", title: "Velvet Rooms", artist: "Odessa Bloom", year: 2020, genre: "Soul",
                      songs: ["Honey in the Wire", "Second Floor", "Rose Lamp", "Slow Dance Alone"]),
            AlbumSpec(id: "alb-8", title: "Iron Sparrow", artist: "Rivet Lane", year: 2017, genre: "Rock",
                      songs: ["Overpass", "Rust and Chrome", "Loud Weather", "Freight"]),
            AlbumSpec(id: "alb-9", title: "Low Lamps", artist: "Ines Calder", year: 2024, genre: "R&B",
                      songs: ["Quiet Kitchen", "Borrowed Coat", "Blue Hour Call", "Linen"]),
            AlbumSpec(id: "alb-10", title: "Night Ferry", artist: "Ines Calder", year: 2021, genre: "R&B",
                      songs: ["Crossing", "Deck Chairs", "Lighthouse Math"]),
        ]
        // Enough albums to show that lists keep loading past the first page.
        let adjectives = ["Amber", "Brisk", "Copper", "Dusky", "Ember", "Frost", "Gilded", "Hollow", "Indigo", "Jade"]
        let nouns = ["Avenue", "Balcony", "Compass", "Drift", "Engine", "Foxglove"]
        let artists = ["Northfold", "Sable & Rook", "Juniper Vale", "Odessa Bloom", "Rivet Lane"]
        let genres = ["Indie", "Electronic", "Acoustic", "Soul", "Rock"]
        for (first, adjective) in adjectives.enumerated() {
            for (second, noun) in nouns.enumerated() {
                let number = 11 + first * nouns.count + second
                let artist = (first + second) % artists.count
                specs.append(AlbumSpec(
                    id: "alb-\(number)", title: "\(adjective) \(noun)", artist: artists[artist],
                    year: 2008 + (number % 16), genre: genres[artist],
                    songs: ["\(noun) at Dawn", "\(adjective) Reprise"]
                ))
            }
        }
        specs.append(AlbumSpec(
            id: "alb-71", title: "Zephyr Hours", artist: "Juniper Vale", year: 2016, genre: "Acoustic",
            songs: ["Kite Weather", "Open Gate"]
        ))
        return specs
    }()

    /// The four songs the demo is known by. Their ids never change.
    private static let featured: [String: (id: String, plays: Int, starred: Bool, seconds: Int)] = [
        "Paper Lanterns": ("demo-lib-1", 14, true, 204),
        "Concrete Gardens": ("demo-lib-2", 9, true, 210),
        "Northern Postcard": ("demo-lib-3", 5, true, 182),
        "Slow Tide": ("demo-lib-4", 6, false, 225),
    ]

    static let librarySongs: [Track] = albumSpecs.enumerated().flatMap { albumIndex, album in
        album.songs.enumerated().map { index, title -> Track in
            let known = featured[title]
            let id = known?.id ?? "\(album.id)-\(index + 1)"
            return Track(
                id: id,
                title: title,
                artist: album.artist,
                album: album.title,
                durationSec: known?.seconds ?? 150 + (albumIndex * 17 + index * 29) % 120,
                artworkURL: cover(album.id),
                isStarred: known?.starred ?? (albumIndex < 9 && index == 1),
                navidromeId: id,
                year: album.year,
                genre: album.genre,
                albumId: album.id,
                artistId: "art-" + album.artist.lowercased().filter { $0.isLetter },
                playCount: known?.plays ?? max(0, 8 - albumIndex - index),
                trackNumber: index + 1,
                discNumber: 1,
                addedAt: String(format: "2026-%02d-%02dT10:00:00Z", max(1, 12 - albumIndex / 6), 1 + index)
            )
        }
    }

    public static let albums: [AlbumCard] = albumSpecs.map {
        AlbumCard(
            id: $0.id, title: $0.title, artist: $0.artist, year: $0.year,
            songCount: $0.songs.count, artworkURL: cover($0.id)
        )
    }

    public static let libraryTracks: [Track] = ["demo-lib-1", "demo-lib-2", "demo-lib-3", "demo-lib-4"]
        .compactMap { id in librarySongs.first { $0.id == id } }

    // MARK: - Discovery

    private static func discovery(
        _ number: Int, _ title: String, _ artist: String, album: String, albumNumber: Int,
        year: Int, genre: String, seconds: Int, reason: String, plays: Int? = nil
    ) -> Track {
        Track(
            id: "ext:deezer:\(number)",
            title: title,
            artist: artist,
            album: album,
            durationSec: seconds,
            artworkURL: cover("ext-\(albumNumber)"),
            source: .discovery,
            inLibrary: false,
            reason: reason,
            year: year,
            genre: genre,
            deezerId: "\(number)",
            albumId: "ext:deezer-album:\(albumNumber)",
            playCount: plays
        )
    }

    public static let discoveryTracks: [Track] = [
        discovery(2001, "Glass Satellites", "Calla Moreau", album: "Orbit Songs", albumNumber: 9001,
                  year: 2025, genre: "Electronic", seconds: 190, reason: "Finished 3 times", plays: 3),
        discovery(2002, "Borrowed Summer", "Dune Radio", album: "Heat Haze", albumNumber: 9002,
                  year: 2025, genre: "Indie", seconds: 210, reason: "Finished 2 times", plays: 2),
        discovery(2003, "Second Sunrise", "Echo Marsh", album: "Marsh Light", albumNumber: 9003,
                  year: 2024, genre: "Soul", seconds: 235, reason: "Because you play Ines Calder"),
        discovery(2004, "Midnight Transit", "Pilot Season", album: "Transit", albumNumber: 9004,
                  year: 2026, genre: "Hip-Hop", seconds: 198, reason: "New from an artist near Kito Amari"),
    ]

    static let moreDiscoverySongs: [Track] = [
        discovery(2011, "Low Orbit", "Calla Moreau", album: "Orbit Songs", albumNumber: 9001,
                  year: 2025, genre: "Electronic", seconds: 176, reason: "From Orbit Songs"),
        discovery(2012, "Signal Garden", "Calla Moreau", album: "Orbit Songs", albumNumber: 9001,
                  year: 2025, genre: "Electronic", seconds: 201, reason: "From Orbit Songs"),
        discovery(2013, "Heat Lines", "Dune Radio", album: "Heat Haze", albumNumber: 9002,
                  year: 2025, genre: "Indie", seconds: 188, reason: "From Heat Haze"),
        discovery(2014, "Reed Song", "Echo Marsh", album: "Marsh Light", albumNumber: 9003,
                  year: 2024, genre: "Soul", seconds: 214, reason: "From Marsh Light"),
        discovery(2015, "Platform Nine Blues", "Pilot Season", album: "Transit", albumNumber: 9004,
                  year: 2026, genre: "Hip-Hop", seconds: 167, reason: "From Transit"),
        discovery(2016, "Porch Radio", "Harlow Pines", album: "Evening Stations", albumNumber: 9005,
                  year: 2026, genre: "Acoustic", seconds: 193, reason: "Because you play Juniper Vale"),
    ]

    public static var allDiscoverySongs: [Track] { discoveryTracks + moreDiscoverySongs }

    static var allSongs: [Track] { librarySongs + allDiscoverySongs }

    // MARK: - Artists, playlists, releases

    public static let artists: [ArtistCard] = [
        ("Calla Moreau", "Because you play Sable & Rook"),
        ("Dune Radio", "Because you play Northfold"),
        ("Echo Marsh", "Because you play Ines Calder"),
        ("Pilot Season", "Because you play Kito Amari"),
        ("Harlow Pines", "Because you play Juniper Vale"),
    ].enumerated().map { index, entry in
        ArtistCard(
            id: "disc-art-\(index + 1)", name: entry.0, reason: entry.1,
            artworkURL: artistPicture(entry.0), inLibrary: false, seedArtist: entry.0
        )
    }

    static let libraryArtists: [ArtistCard] = {
        var counts: [String: Int] = [:]
        for album in albumSpecs { counts[album.artist, default: 0] += 1 }
        return counts.keys.sorted().map { name in
            let count = counts[name] ?? 0
            return ArtistCard(
                id: "art-" + name.lowercased().filter { $0.isLetter },
                name: name,
                reason: "\(count) album\(count == 1 ? "" : "s") in library",
                artworkURL: artistPicture(name),
                inLibrary: true,
                seedArtist: name
            )
        }
    }()

    struct DemoPlaylist: Sendable {
        var id: String
        var name: String
        var songIds: [String]
        var changedAt: Int
    }

    static let demoPlaylists: [DemoPlaylist] = [
        DemoPlaylist(id: "pl-1", name: "Morning Drive",
                     songIds: ["demo-lib-1", "demo-lib-3", "alb-5-1", "alb-9-1", "alb-6-1", "alb-8-1"],
                     changedAt: likedEpoch - 86_400),
        DemoPlaylist(id: "pl-2", name: "Late Kitchen",
                     songIds: ["alb-9-1", "alb-9-3", "demo-lib-4", "alb-7-1", "alb-10-1"],
                     changedAt: likedEpoch - 172_800),
        DemoPlaylist(id: "pl-3", name: "Gym", songIds: ["demo-lib-2", "alb-8-1", "alb-8-3", "alb-2-2"],
                     changedAt: likedEpoch - 259_200),
    ]

    public static let playlists: [PlaylistSummary] = demoPlaylists.map { list in
        let songs = list.songIds.compactMap { id in librarySongs.first { $0.id == id } }
        return PlaylistSummary(
            id: list.id, name: list.name, songCount: songs.count,
            durationSec: songs.reduce(0) { $0 + $1.durationSec }, artworkURL: songs.first?.artworkURL,
            changedAt: Date(timeIntervalSince1970: TimeInterval(list.changedAt))
        )
    }

    // MARK: - Likes

    /// The demo's likes and playlists date from around this day.
    static let likedEpoch = 1_790_000_000

    /// The starred songs of the library, liked one day after the other.
    static let likedSongs: [String: Int] = Dictionary(
        uniqueKeysWithValues: librarySongs.filter(\.isStarred).enumerated().map {
            ($0.element.id, likedEpoch - $0.offset * 86_400)
        }
    )

    static let likedAlbums: [String: Int] = ["alb-9": likedEpoch, "alb-1": likedEpoch - 604_800]

    private static func day(daysAgo: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date().addingTimeInterval(-Double(daysAgo) * 86_400))
    }

    static var releases: [Release] {
        [
            Release(id: "ext:deezer-album:9004", title: "Transit", artist: "Pilot Season", kind: .album,
                    releaseDate: day(daysAgo: 4), artworkURL: cover("ext-9004"), trackCount: 2),
            Release(id: "ext:deezer-album:9005", title: "Evening Stations", artist: "Harlow Pines", kind: .ep,
                    releaseDate: day(daysAgo: 11), artworkURL: cover("ext-9005"), trackCount: 1),
            Release(id: "alb-9", title: "Low Lamps", artist: "Ines Calder", kind: .album,
                    releaseDate: day(daysAgo: 23), artworkURL: cover("alb-9"), trackCount: 4, inLibrary: true),
            Release(id: "ext:deezer-album:9001", title: "Orbit Songs", artist: "Calla Moreau", kind: .album,
                    releaseDate: day(daysAgo: 38), artworkURL: cover("ext-9001"), trackCount: 3),
            Release(id: "ext:deezer-album:9002", title: "Heat Haze", artist: "Dune Radio", kind: .single,
                    releaseDate: day(daysAgo: 61), artworkURL: cover("ext-9002"), trackCount: 2),
        ]
    }

    // MARK: - Home and search

    public static var listeningPulse: ListeningPulse {
        ListeningPulse(
            headline: "Your week in music",
            subheadline: "41 plays and 148 minutes, mostly Marlow Vey",
            timeBucket: "evening",
            timeLabel: "Evening",
            totalPlays7d: 41,
            minutesListened7d: 148,
            completionRate: 0.86,
            topArtists: Array(libraryArtists.prefix(3)),
            topGenres: ["Pop", "R&B", "Electronic"],
            topTracks: Array(libraryTracks.prefix(3)),
            vibeBreakdown: ["Evening": 21, "Night": 12, "Afternoon": 8]
        )
    }

    public static var searchHome: SearchHome {
        SearchHome(
            recentSearches: [
                SmartSearchItem(id: "rec-1", kind: "recent", title: "Marlow Vey", subtitle: "Artist",
                                query: "Marlow Vey", iconName: "clock"),
                SmartSearchItem(id: "rec-2", kind: "recent", title: "Glass Satellites", subtitle: "Song",
                                query: "Glass Satellites", iconName: "clock"),
            ],
            forYouArtists: artists,
            suggestedQueries: [
                SmartSearchItem(id: "sq-1", kind: "artist", title: "Calla Moreau", subtitle: "New to you",
                                query: "Calla Moreau", artistName: "Calla Moreau"),
                SmartSearchItem(id: "sq-2", kind: "artist", title: "Northfold", subtitle: "Played this week",
                                query: "Northfold", artistName: "Northfold"),
                SmartSearchItem(id: "sq-3", kind: "track", title: "Paper Lanterns", subtitle: "Marlow Vey",
                                query: "Paper Lanterns", track: libraryTracks[0], artistName: "Marlow Vey"),
            ],
            vibeTiles: [
                SmartSearchItem(id: "vt-1", kind: "vibe", title: "Chill", subtitle: "Calm songs", query: "Chill"),
                SmartSearchItem(id: "vt-2", kind: "vibe", title: "Energize", subtitle: "Upbeat songs", query: "Energize"),
                SmartSearchItem(id: "vt-3", kind: "vibe", title: "Discover", subtitle: "New to you", query: "Discover"),
                SmartSearchItem(id: "vt-4", kind: "genre", title: "R&B", subtitle: "Genre", query: "R&B"),
                SmartSearchItem(id: "vt-5", kind: "genre", title: "Electronic", subtitle: "Genre", query: "Electronic"),
                SmartSearchItem(id: "vt-6", kind: "genre", title: "Rock", subtitle: "Genre", query: "Rock"),
            ]
        )
    }

    private static func mix(
        _ id: String, _ title: String, _ subtitle: String, reason: String, covers: [String], count: Int = 25,
        kind: String = "editorial"
    ) -> MixCard {
        MixCard(
            id: id, title: title, subtitle: subtitle, accentHex: "#7C3AED", trackCount: count,
            artworkURLs: covers.map(cover), kind: kind, reason: reason
        )
    }

    static var mixes: [MixCard] {
        [
            mix("weekly-finds", "Weekly Finds", "New songs from every corner of your taste",
                reason: "Made from what you played lately", covers: ["ext-9001", "ext-9004", "ext-9002", "ext-9005"],
                count: allDiscoverySongs.count, kind: "discovery"),
            mix("around-0", "Around Glass Satellites", "New songs close to what you love right now",
                reason: "You finish these often", covers: ["ext-9003", "ext-9001", "ext-9005", "ext-9002"],
                count: allDiscoverySongs.count, kind: "discovery"),
            mix("supermix", "My Supermix", "Your favorites with some new songs",
                reason: "Built from Marlow Vey and Northfold", covers: ["alb-1", "alb-3", "ext-9001", "alb-5"]),
            mix("discover-mix", "Discover Mix", "New artists picked for you",
                reason: "Artists near the ones you play", covers: ["ext-9001", "ext-9002", "ext-9003", "ext-9004"]),
            mix("replay-mix", "Replay Mix", "The songs you keep coming back to",
                reason: "Your most played this month", covers: ["alb-2", "alb-1", "alb-4", "alb-9"]),
            mix("new-releases", "New Release Mix", "Recent songs from artists you know",
                reason: "Released in the last two months", covers: ["ext-9004", "ext-9005", "alb-9", "ext-9001"]),
            mix("forgotten-favorites", "Forgotten Favorites", "Liked songs you have not played lately",
                reason: "Liked, then left alone", covers: ["alb-6", "alb-7", "alb-8", "alb-10"]),
            mix("artist-mix-0", "Ines Calder Mix", "Ines Calder and similar artists",
                reason: "You play Ines Calder often", covers: ["alb-9", "alb-10", "ext-9003", "alb-7"], kind: "artist"),
        ]
    }

    public static var homeFeed: HomeFeed { homeFeed(for: "All") }

    public static func homeFeed(for mood: String) -> HomeFeed {
        let library = librarySongs
        let discovery = discoveryTracks
        func dial(_ song: Track) -> SpeedDialItem {
            SpeedDialItem(id: "sd-\(song.id)", kind: "track", title: song.title, subtitle: song.artist,
                          artworkURL: song.artworkURL, targetId: song.id, tracks: [song])
        }
        func dial(_ album: AlbumCard) -> SpeedDialItem {
            SpeedDialItem(id: "sd-\(album.id)", kind: "album", title: album.title, subtitle: album.artist,
                          artworkURL: album.artworkURL, targetId: album.id)
        }
        var shortcuts = libraryTracks.map { dial($0) }
        shortcuts += [albums[0], albums[4], albums[8]].map { dial($0) }
        shortcuts += playlists.map { playlist in
            SpeedDialItem(id: "sd-\(playlist.id)", kind: "playlist", title: playlist.name,
                          subtitle: "\(playlist.songCount) songs", artworkURL: playlist.artworkURL,
                          targetId: playlist.id)
        }
        shortcuts += [albums[5], albums[6], albums[7], albums[1]].map { dial($0) }

        let picks: [Track]
        switch mood {
        case "Chill":
            picks = Array(library.filter { ["R&B", "Acoustic", "Soul"].contains($0.genre ?? "") }.prefix(14))
                + Array(discovery.suffix(2))
        case "Energize":
            picks = Array(library.filter { ["Hip-Hop", "Rock", "Electronic"].contains($0.genre ?? "") }.prefix(14))
                + Array(discovery.prefix(2))
        case "Discover":
            picks = allDiscoverySongs + Array(library.prefix(4))
        default:
            picks = libraryTracks + discovery + Array(library.dropFirst(5).prefix(8))
        }
        return HomeFeed(
            mood: mood,
            moods: ["All", "Chill", "Energize", "Discover"],
            speedDial: mood == "All" ? shortcuts : picks.prefix(9).map { dial($0) },
            quickPicks: picks,
            madeForYou: mood == "Discover"
                ? mixes.filter {
                    $0.kind == "discovery" || ["discover-mix", "new-releases", "artist-mix-0"].contains($0.id)
                }
                : mixes,
            listenAgain: Array(albums.prefix(8)),
            recommendedArtists: artists,
            newInLibrary: [albums[8], albums[0], albums[4], albums[5], albums[9]],
            worthSaving: Array(discovery.prefix(3)),
            listeningPulse: listeningPulse,
            generatedAt: Int(Date().timeIntervalSince1970),
            timeBucket: "evening",
            newReleases: releases
        )
    }

    public static let sampleLyrics = LyricsResult(
        title: "Paper Lanterns",
        artist: "Marlow Vey",
        synced: true,
        source: "demo",
        lines: [
            (0, "We hung the lanterns by the water"),
            (12_000, "Paper moons above the pier"),
            (24_000, "You counted boats out in the harbor"),
            (37_000, "I counted reasons to stay here"),
            (52_000, "And the night went slow and yellow"),
            (66_000, "Every window kept its glow"),
            (81_000, "If the tide forgets to turn now"),
            (96_000, "Nobody would have to know"),
            (112_000, "Paper lanterns, paper lanterns"),
            (128_000, "Burning quiet, burning low"),
            (146_000, "Paper lanterns on the water"),
            (166_000, "Let them drift before they go"),
        ].map { LyricsLine(timeMs: $0.0, text: $0.1) }
    )
}
