import Foundation

public enum DemoCatalog {
    public static let demoAccount = UserAccount(
        serverURL: "https://demo.cadence.local",
        username: "yassine",
        password: "demo",
        bearerToken: "demo-token",
        isDemo: true
    )

    public static let libraryTracks: [Track] = [
        Track(
            id: "demo-lib-1",
            title: "Iceberg",
            artist: "Zaho",
            album: "Résilience",
            durationSec: 204,
            source: .library,
            inLibrary: true,
            isPreview: false,
            isStarred: true,
            reason: "Played 14x in your rotation",
            navidromeId: "demo-lib-1",
            year: 2023,
            genre: "Pop",
            playCount: 14,
            matchScore: 98,
            affinityLabel: "Replayed 14x"
        ),
        Track(
            id: "demo-lib-2",
            title: "Bâtiment",
            artist: "Niska",
            album: "Mr Sal",
            durationSec: 210,
            source: .library,
            inLibrary: true,
            isPreview: false,
            isStarred: true,
            reason: "From your Liked songs",
            navidromeId: "demo-lib-2",
            year: 2019,
            genre: "Rap",
            playCount: 9,
            matchScore: 95,
            affinityLabel: "Replayed 9x"
        ),
        Track(
            id: "demo-lib-3",
            title: "Fairytale",
            artist: "Alexander Rybak",
            album: "Fairytales",
            durationSec: 182,
            source: .library,
            inLibrary: true,
            isPreview: false,
            isStarred: true,
            reason: "Forgotten favorite",
            navidromeId: "demo-lib-3",
            year: 2009,
            genre: "Pop",
            playCount: 5,
            matchScore: 91,
            affinityLabel: "Liked"
        ),
        Track(
            id: "demo-lib-4",
            title: "Tourner la page",
            artist: "Zaho",
            album: "Dima",
            durationSec: 225,
            source: .library,
            inLibrary: true,
            isPreview: false,
            isStarred: false,
            reason: "Late night staple from Zaho",
            navidromeId: "demo-lib-4",
            year: 2008,
            genre: "R&B",
            playCount: 6,
            matchScore: 93,
            affinityLabel: "Replayed 6x"
        ),
    ]

    public static let discoveryTracks: [Track] = [
        Track(
            id: "ext:deezer:2001",
            title: "Nuit Blanche",
            artist: "Shay",
            album: "Pourvu qu'il pleuve",
            durationSec: 190,
            source: .discovery,
            inLibrary: false,
            isPreview: false,
            isStarred: false,
            reason: "Finished 3x · Worth saving",
            year: 2024,
            genre: "Rap",
            playCount: 3,
            matchScore: 97,
            affinityLabel: "Finished 3x"
        ),
        Track(
            id: "ext:deezer:2002",
            title: "Sans Réponse",
            artist: "Tayc",
            album: "Fleur Froide",
            durationSec: 210,
            source: .discovery,
            inLibrary: false,
            isPreview: false,
            isStarred: false,
            reason: "Matched to Zaho",
            year: 2021,
            genre: "R&B",
            playCount: 2,
            matchScore: 95,
            affinityLabel: "95% match"
        ),
        Track(
            id: "ext:deezer:2003",
            title: "À fleur de toi",
            artist: "Vitaa",
            album: "À fleur de toi",
            durationSec: 235,
            source: .discovery,
            inLibrary: false,
            isPreview: false,
            isStarred: false,
            reason: "Similar to Zaho",
            year: 2007,
            genre: "R&B",
            matchScore: 92,
            affinityLabel: "92% match"
        ),
        Track(
            id: "ext:deezer:2004",
            title: "Ça fait mal",
            artist: "Orelsan & L2B",
            album: "Sorties Rap",
            durationSec: 198,
            source: .discovery,
            inLibrary: false,
            isPreview: false,
            isStarred: false,
            reason: "New Release Mix",
            year: 2026,
            genre: "Rap",
            matchScore: 90,
            affinityLabel: "90% match"
        ),
    ]

    public static let listeningPulse = ListeningPulse(
        headline: "Evening R&B & Rap pulse",
        subheadline: "24 plays · 89 min · Led by Zaho",
        timeBucket: "evening",
        timeLabel: "Evening",
        totalPlays7d: 24,
        minutesListened7d: 89,
        completionRate: 0.92,
        topArtists: [
            ArtistCard(id: "p-1", name: "Zaho", reason: "11 plays this week", inLibrary: true, seedArtist: "Zaho"),
            ArtistCard(id: "p-2", name: "Niska", reason: "7 plays this week", inLibrary: true, seedArtist: "Niska"),
            ArtistCard(id: "p-3", name: "Shay", reason: "3 plays this week", inLibrary: false, seedArtist: "Shay"),
        ],
        topGenres: ["R&B", "Rap", "Pop"],
        topTracks: Array(libraryTracks.prefix(3)),
        vibeBreakdown: ["Evening": 12, "Late Night": 8, "Afternoon": 4]
    )

    public static let searchHome = SearchHome(
        recentSearches: [
            SmartSearchItem(id: "rec-1", kind: "recent", title: "Zaho", subtitle: "Artist · Zaho", query: "Zaho", iconName: "clock"),
            SmartSearchItem(id: "rec-2", kind: "recent", title: "Nuit Blanche", subtitle: "Recent search", query: "Nuit Blanche", iconName: "clock"),
        ],
        forYouArtists: artists,
        suggestedQueries: [
            SmartSearchItem(id: "sq-1", kind: "track", title: "Iceberg", subtitle: "More like Zaho", query: "Zaho Iceberg", iconName: "sparkles", badge: "RECENT", track: libraryTracks[0], artistName: "Zaho"),
            SmartSearchItem(id: "sq-2", kind: "artist", title: "Shay", subtitle: "Similar to Zaho", query: "Shay", iconName: "music", badge: "DISCOVER", artistName: "Shay"),
            SmartSearchItem(id: "sq-3", kind: "genre", title: "R&B rotation", subtitle: "From your listening taste", query: "R&B", iconName: "headphones", badge: "YOUR GENRE"),
            SmartSearchItem(id: "sq-4", kind: "artist", title: "Niska", subtitle: "7 plays this week", query: "Niska", iconName: "flame", badge: "TOP ARTIST", artistName: "Niska"),
        ],
        vibeTiles: [
            SmartSearchItem(id: "vt-1", kind: "vibe", title: "Evening", subtitle: "Sounds for evening", query: "Evening", iconName: "clock", accentHex: "#FF5E3A"),
            SmartSearchItem(id: "vt-2", kind: "vibe", title: "Discover", subtitle: "Fresh artists outside your library", query: "Zaho", iconName: "compass", accentHex: "#EC4899"),
            SmartSearchItem(id: "vt-3", kind: "vibe", title: "Energize", subtitle: "High-tempo & workout cuts", query: "Energize", iconName: "bolt", accentHex: "#FF5E3A"),
            SmartSearchItem(id: "vt-4", kind: "vibe", title: "Chill", subtitle: "Laid-back R&B, acoustic & soft", query: "Chill", iconName: "headphones", accentHex: "#3B82F6"),
            SmartSearchItem(id: "vt-5", kind: "vibe", title: "Focus", subtitle: "Instrumental & deep work flow", query: "Focus", iconName: "sparkles", accentHex: "#14B8A6"),
            SmartSearchItem(id: "vt-6", kind: "genre", title: "R&B", subtitle: "Top genre in your library", query: "R&B", iconName: "flame", accentHex: "#7C5CFF"),
        ]
    )

    public static let albums: [AlbumCard] = [
        AlbumCard(id: "alb-1", title: "Résilience", artist: "Zaho", year: 2023, songCount: 21),
        AlbumCard(id: "alb-2", title: "Mr Sal", artist: "Niska", year: 2019, songCount: 18),
        AlbumCard(id: "alb-3", title: "VERSATILE", artist: "Zaho", year: 2017, songCount: 13),
        AlbumCard(id: "alb-4", title: "Hypnotic LoFi", artist: "Various Artists", year: 2025, songCount: 10),
    ]

    public static let playlists: [PlaylistSummary] = [
        PlaylistSummary(id: "pl-1", name: "Liked Music", songCount: 472, durationSec: 94200),
        PlaylistSummary(id: "pl-2", name: "On Repeat", songCount: 25, durationSec: 5100),
        PlaylistSummary(id: "pl-3", name: "Rediscover Favorites", songCount: 25, durationSec: 4950),
        PlaylistSummary(id: "pl-4", name: "New in Navidrome", songCount: 17, durationSec: 3200),
    ]

    public static let artists: [ArtistCard] = [
        ArtistCard(id: "art-1", name: "Shay", reason: "Similar to Zaho", inLibrary: false, seedArtist: "Zaho"),
        ArtistCard(id: "art-2", name: "Tayc", reason: "Similar to Zaho", inLibrary: false, seedArtist: "Zaho"),
        ArtistCard(id: "art-3", name: "SDM", reason: "Similar to Niska", inLibrary: false, seedArtist: "Niska"),
        ArtistCard(id: "art-4", name: "Vitaa", reason: "Similar to Zaho", inLibrary: false, seedArtist: "Zaho"),
    ]

    public static let homeFeed = homeFeed(for: "All")

    public static func homeFeed(for mood: String) -> HomeFeed {
        let baseMoods = ["All", "Chill", "Energize", "Discover"]
        if mood == "Discover" {
            let dial = discoveryTracks.enumerated().map { idx, t in
                SpeedDialItem(id: "sd-disc-\(idx)", kind: "track", title: t.title, subtitle: t.artist, targetId: t.id, tracks: [t])
            }
            let mixes = [
                MixCard(id: "discover-mix", title: "Discover Mix", subtitle: "New artists & tracks tailored to your taste", accentHex: "#7C5CFF", trackCount: 25, mood: mood, badge: "NEW MUSIC"),
                MixCard(id: "new-releases", title: "New Release Mix", subtitle: "Recent drops from artists in your orbit", accentHex: "#EC4899", trackCount: 20, mood: mood, badge: "FRESH DROPS"),
                MixCard(id: "supermix", title: "My Supermix", subtitle: "Discovery-heavy blend picked for your taste", accentHex: "#FF3B5C", trackCount: 25, mood: mood, badge: "PERSONALIZED"),
            ]
            return HomeFeed(
                mood: "Discover",
                moods: baseMoods,
                speedDial: dial,
                quickPicks: discoveryTracks + Array(discoveryTracks.reversed()),
                madeForYou: mixes,
                listenAgain: albums,
                recommendedArtists: artists,
                newInLibrary: Array(albums.reversed())
            )
        }

        if mood != "All" {
            let isChill = mood == "Chill" || mood == "Late Night" || mood == "Focus"
            let filteredLib = isChill ? [libraryTracks[0], libraryTracks[2], libraryTracks[3]] : [libraryTracks[1], libraryTracks[0]]
            let filteredDisc = isChill ? [discoveryTracks[1], discoveryTracks[2]] : [discoveryTracks[0], discoveryTracks[3]]
            let dial = (filteredLib + filteredDisc).enumerated().map { idx, t in
                SpeedDialItem(id: "sd-\(mood)-\(idx)", kind: "track", title: t.title, subtitle: t.artist, targetId: t.id, tracks: [t])
            }
            let mixes = [
                MixCard(id: "supermix", title: "\(mood) Mix", subtitle: "Your \(mood.lowercased()) rotation with fresh finds", accentHex: "#FF3B5C", trackCount: 25, mood: mood, badge: "PERSONALIZED"),
                MixCard(id: "discover-mix", title: "\(mood) Discovery", subtitle: "Fresh \(mood.lowercased()) artists & tracks", accentHex: "#7C5CFF", trackCount: 20, mood: mood, badge: "NEW MUSIC"),
                MixCard(id: "replay-mix", title: "\(mood) Replay", subtitle: "Your \(mood.lowercased()) favorites on repeat", accentHex: "#F59E0B", trackCount: 20, mood: mood, badge: "ON REPEAT"),
            ]
            return HomeFeed(
                mood: mood,
                moods: baseMoods,
                speedDial: dial,
                quickPicks: filteredLib + filteredDisc,
                madeForYou: mixes,
                listenAgain: albums,
                recommendedArtists: artists,
                newInLibrary: Array(albums.reversed())
            )
        }

        return HomeFeed(
            mood: "All",
            moods: baseMoods,
            speedDial: [
                SpeedDialItem(id: "sd-1", kind: "track", title: "Iceberg", subtitle: "Zaho", targetId: "demo-lib-1", tracks: [libraryTracks[0]], badge: "RECENT", reason: "Just played"),
                SpeedDialItem(id: "sd-2", kind: "track", title: "Bâtiment", subtitle: "Niska", targetId: "demo-lib-2", tracks: [libraryTracks[1]], badge: "RECENT", reason: "Back in rotation"),
                SpeedDialItem(id: "sd-3", kind: "album", title: "Résilience", subtitle: "Zaho", targetId: "alb-1", tracks: [libraryTracks[0]], badge: "RECENT", reason: "Recently played"),
                SpeedDialItem(id: "sd-4", kind: "playlist", title: "On Repeat", subtitle: "25 tracks", targetId: "pl-2", tracks: libraryTracks, badge: "ON REPEAT", reason: "Your staple rotation"),
                SpeedDialItem(id: "sd-5", kind: "album", title: "Mr Sal", subtitle: "Niska", targetId: "alb-2", tracks: [libraryTracks[1]], badge: "ON REPEAT", reason: "Frequent album"),
                SpeedDialItem(id: "sd-6", kind: "playlist", title: "Liked Music", subtitle: "472 tracks", targetId: "pl-1", tracks: libraryTracks, badge: "ON REPEAT", reason: "Saved favorites"),
                SpeedDialItem(id: "sd-7", kind: "track", title: "Tourner la page", subtitle: "Zaho", targetId: "demo-lib-4", tracks: [libraryTracks[3]], badge: "EVENING", reason: "Fits your evening listening"),
                SpeedDialItem(id: "sd-8", kind: "album", title: "VERSATILE", subtitle: "Zaho", targetId: "alb-3", tracks: [libraryTracks[0]], badge: "FOR YOU", reason: "Tailored pick"),
                SpeedDialItem(id: "sd-9", kind: "album", title: "Hypnotic LoFi", subtitle: "Various Artists", targetId: "alb-4", tracks: [libraryTracks[2]], badge: "FRESH", reason: "Recently added"),
                SpeedDialItem(id: "sd-10", kind: "track", title: "Fairytale", subtitle: "Alexander Rybak", targetId: "demo-lib-3", tracks: [libraryTracks[2]], badge: "REDISCOVER", reason: "Liked favorite"),
                SpeedDialItem(id: "sd-11", kind: "playlist", title: "Rediscover Favorites", subtitle: "25 tracks", targetId: "pl-3", tracks: libraryTracks, badge: "PLAYLIST", reason: "Your playlist"),
                SpeedDialItem(id: "sd-12", kind: "playlist", title: "New in Navidrome", subtitle: "17 tracks", targetId: "pl-4", tracks: libraryTracks, badge: "PLAYLIST", reason: "Your playlist"),
            ],
            quickPicks: libraryTracks + discoveryTracks + libraryTracks + discoveryTracks,
            madeForYou: [
                MixCard(id: "supermix", title: "My Supermix", subtitle: "Your heavy rotation blended with fresh finds", accentHex: "#FF3B5C", trackCount: 25, badge: "PERSONALIZED", kind: "editorial", reason: "Blends Zaho & Niska", featuredArtists: ["Zaho", "Niska", "Shay"], updatedLabel: "Updated live"),
                MixCard(id: "discover-mix", title: "Discover Mix", subtitle: "New artists & tracks tailored to your taste", accentHex: "#7C5CFF", trackCount: 25, badge: "NEW MUSIC", kind: "editorial", reason: "Built around Shay & similar", featuredArtists: ["Shay", "Tayc", "Vitaa"], updatedLabel: "Updated live"),
                MixCard(id: "replay-mix", title: "Replay Mix", subtitle: "The songs and albums you keep coming back to", accentHex: "#F59E0B", trackCount: 25, badge: "ON REPEAT", kind: "editorial", reason: "Driven by your completions", featuredArtists: ["Zaho", "Niska"], updatedLabel: "Updated live"),
                MixCard(id: "new-releases", title: "New Release Mix", subtitle: "Recent drops from artists in your orbit", accentHex: "#EC4899", trackCount: 20, badge: "FRESH DROPS", kind: "editorial", reason: "Fresh drops near your top artists", featuredArtists: ["Orelsan & L2B", "Zaho"], updatedLabel: "Updated live"),
                MixCard(id: "forgotten-favorites", title: "Forgotten Favorites", subtitle: "Starred tracks ready for a comeback", accentHex: "#14B8A6", trackCount: 25, badge: "REDISCOVER", kind: "editorial", reason: "Starred gems due for another spin", featuredArtists: ["Alexander Rybak", "Zaho"], updatedLabel: "Updated live"),
                MixCard(id: "time-mix", title: "Evening Unwind", subtitle: "Warm rotation for winding down", accentHex: "#FF5E3A", trackCount: 20, badge: "EVENING", kind: "time", reason: "Tuned for evening", featuredArtists: ["Zaho", "Tayc"], updatedLabel: "Time-aware"),
                MixCard(id: "artist-mix-0", title: "Zaho Mix", subtitle: "Zaho, Tayc, Vitaa and similar artists", accentHex: "#FF3B5C", trackCount: 20, badge: "ARTIST MIX", kind: "artist", reason: "Inspired by Zaho", featuredArtists: ["Zaho", "Tayc", "Vitaa"], updatedLabel: "Adaptive"),
            ],
            listenAgain: albums,
            recommendedArtists: artists,
            newInLibrary: Array(albums.reversed()),
            worthSaving: Array(discoveryTracks.prefix(3)),
            listeningPulse: listeningPulse,
            generatedAt: 1_765_610_000,
            timeBucket: "evening"
        )
    }

    public static let sampleLyrics = LyricsResult(
        title: "Iceberg",
        artist: "Zaho",
        synced: true,
        source: "lrclib",
        lines: [
            LyricsLine(timeMs: 0, text: "Sous la surface, tout est calme"),
            LyricsLine(timeMs: 4200, text: "Mais l'iceberg cache ses failles"),
            LyricsLine(timeMs: 9100, text: "On avance dans la nuit froide"),
            LyricsLine(timeMs: 14500, text: "Sans jamais tourner la page"),
        ]
    )
}
