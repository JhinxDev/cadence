import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Client for the OpenSubsonic `/rest/*` routes (Navidrome, or the Cadence server's proxy).
public final class OpenSubsonicClient: Sendable {
    private let transport: HTTPTransport
    /// Complete listings that are paged on the device, kept for a few minutes.
    let listings = Locked(ListingCache())

    public init(transport: HTTPTransport) {
        self.transport = transport
    }

    public convenience init(session: URLSession = .shared) {
        self.init(transport: URLSessionTransport(session: session))
    }

    public static func makeAuthToken(password: String, salt: String) -> String {
        MD5.hex(password + salt)
    }

    public static func randomSalt(length: Int = 12) -> String {
        let chars = "abcdefghijklmnopqrstuvwxyz0123456789"
        return String((0..<length).compactMap { _ in chars.randomElement() })
    }

    public func buildURL(
        serverURL: String,
        endpoint: String,
        username: String,
        password: String,
        extra: [String: String] = [:],
        saltOverride: String? = nil
    ) throws -> URL {
        try RequestBuilder.url(
            base: CadenceAPIClient.normalizedBaseURL(serverURL),
            path: "/rest/\(endpoint)",
            query: authItems(username: username, password: password, salt: saltOverride)
                + extra.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        )
    }

    private func authItems(username: String, password: String, salt: String? = nil) -> [URLQueryItem] {
        let salt = salt ?? Self.randomSalt()
        return [
            URLQueryItem(name: "u", value: username),
            URLQueryItem(name: "t", value: Self.makeAuthToken(password: password, salt: salt)),
            URLQueryItem(name: "s", value: salt),
            URLQueryItem(name: "v", value: "1.16.1"),
            URLQueryItem(name: "c", value: "Cadence"),
            URLQueryItem(name: "f", value: "json"),
        ]
    }

    /// The audio of one library song. A bitrate limit asks the server to convert to MP3, which
    /// every iPhone plays, and to announce the length so that the player can seek.
    public func streamURL(account: UserAccount, songId: String, quality: StreamQuality = .original) -> URL? {
        var extra = ["id": songId]
        if let kbps = quality.maxBitrate {
            extra["maxBitRate"] = "\(kbps)"
            extra["format"] = "mp3"
            extra["estimateContentLength"] = "true"
        }
        return try? buildURL(
            serverURL: account.serverURL,
            endpoint: "stream.view",
            username: account.username,
            password: account.password,
            extra: extra
        )
    }

    public func probeServer(serverURL: String) async -> Bool {
        guard let url = try? RequestBuilder.url(
            base: CadenceAPIClient.normalizedBaseURL(serverURL),
            path: "/rest/ping.view",
            query: ["v": "1.16.1", "c": "Cadence", "f": "json"]
                .sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
        ) else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 4
        guard let (data, response) = try? await transport.send(request), response.statusCode == 200,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return false
        }
        return root["subsonic-response"] is [String: Any]
    }

    func coverArtworkURL(account: UserAccount, coverId: String, size: Int = 600) -> String? {
        if account.bearerToken != nil {
            return "/api/v1/artwork/\(RequestBuilder.pathSegment(coverId))?size=\(size)"
        }
        let cleanSalt = String(coverId.filter(\.isLetter).prefix(6))
        let stableSalt = "cadence\(cleanSalt)"
        return try? buildURL(
            serverURL: account.serverURL,
            endpoint: "getCoverArt.view",
            username: account.username,
            password: account.password,
            extra: ["id": coverId, "size": "\(size)"],
            saltOverride: stableSalt
        ).absoluteString
    }

    func call(
        account: UserAccount,
        endpoint: String,
        extra: [String: String] = [:]
    ) async throws -> [String: Any] {
        try await call(
            account: account,
            endpoint: endpoint,
            items: extra.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        )
    }

    /// `asForm` sends the parameters in the body, for calls with long song lists.
    func call(
        account: UserAccount,
        endpoint: String,
        items: [URLQueryItem],
        asForm: Bool = false
    ) async throws -> [String: Any] {
        let parameters = authItems(username: account.username, password: account.password) + items
        let url = try RequestBuilder.url(
            base: CadenceAPIClient.normalizedBaseURL(account.serverURL),
            path: "/rest/\(endpoint)",
            query: asForm ? [] : parameters
        )
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        if asForm {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(RequestBuilder.encodedQuery(parameters).utf8)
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
            throw CadenceAPIError.server(CadenceAPIClient.failure(status: response.statusCode, data: data))
        }
        guard
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let sub = root["subsonic-response"] as? [String: Any]
        else {
            throw CadenceAPIError.decodingFailed
        }
        if (sub["status"] as? String) != "ok" {
            let error = sub["error"] as? [String: Any]
            let code = (error?["code"] as? Int) ?? 0
            if code == 40 || code == 41 { throw CadenceAPIError.unauthorized }
            throw CadenceAPIError.server(ServerFailure(
                status: response.statusCode,
                code: "subsonic_\(code)",
                message: (error?["message"] as? String) ?? "OpenSubsonic error"
            ))
        }
        return sub
    }

    public func ping(account: UserAccount) async throws -> Bool {
        _ = try await call(account: account, endpoint: "ping.view")
        return true
    }

    public func fetchPlaylists(account: UserAccount) async throws -> [PlaylistSummary] {
        let sub = try await call(account: account, endpoint: "getPlaylists.view")
        let playlists = parseObjectList((sub["playlists"] as? [String: Any])?["playlist"])
        let summaries: [PlaylistSummary] = playlists.compactMap { row in
            guard let id = parseId(row["id"]) else {
                return nil
            }
            let coverId = (row["coverArt"] as? String) ?? id
            let artURL = coverArtworkURL(account: account, coverId: coverId, size: 600)
            return PlaylistSummary(
                id: id,
                name: (row["name"] as? String) ?? "Playlist",
                songCount: (row["songCount"] as? Int) ?? 0,
                durationSec: (row["duration"] as? Int) ?? 0,
                artworkURL: artURL,
                changedAt: ISODate.parse(row["changed"]) ?? ISODate.parse(row["created"])
            )
        }
        // The last changed first; those without a date stay as the server listed them.
        return summaries.enumerated()
            .sorted {
                let first = $0.element.changedAt ?? .distantPast
                let second = $1.element.changedAt ?? .distantPast
                return first == second ? $0.offset < $1.offset : first > second
            }
            .map(\.element)
    }

    public func fetchPlaylistTracks(account: UserAccount, playlistId: String) async throws -> [Track] {
        let sub = try await call(account: account, endpoint: "getPlaylist.view", extra: ["id": playlistId])
        let songs = parseObjectList((sub["playlist"] as? [String: Any])?["entry"])
        return songs.compactMap { parseSong($0, account: account) }
    }

    public func fetchAlbums(
        account: UserAccount,
        type: String = "newest",
        size: Int = 30,
        offset: Int = 0,
        extra: [String: String] = [:]
    ) async throws -> [AlbumCard] {
        var parameters = extra
        parameters["type"] = type
        parameters["size"] = "\(max(1, min(size, 500)))"
        parameters["offset"] = "\(max(0, offset))"
        let sub = try await call(account: account, endpoint: "getAlbumList2.view", extra: parameters)
        let albums = parseObjectList((sub["albumList2"] as? [String: Any])?["album"])
        return albums.compactMap { parseAlbum($0, account: account) }
    }

    public func fetchAlbumTracks(account: UserAccount, albumId: String) async throws -> [Track] {
        try await fetchAlbum(account: account, albumId: albumId).tracks
    }

    /// The album itself and its songs.
    func fetchAlbum(account: UserAccount, albumId: String) async throws -> (album: AlbumCard?, tracks: [Track]) {
        let sub = try await call(account: account, endpoint: "getAlbum.view", extra: ["id": albumId])
        let row = sub["album"] as? [String: Any]
        let songs = parseObjectList(row?["song"])
        return (row.flatMap { parseAlbum($0, account: account) }, songs.compactMap { parseSong($0, account: account) })
    }

    public func fetchArtists(account: UserAccount) async throws -> [ArtistCard] {
        let sub = try await call(account: account, endpoint: "getArtists.view")
        let indexes = parseObjectList((sub["artists"] as? [String: Any])?["index"])
        var cards: [ArtistCard] = []
        for idx in indexes {
            let artists = parseObjectList(idx["artist"])
            for row in artists {
                if let card = parseArtist(row, account: account) {
                    cards.append(card)
                }
            }
        }
        return cards
    }

    public func fetchStarredTracks(account: UserAccount) async throws -> [Track] {
        try await fetchStarred(account: account).songs
    }

    /// The liked songs and albums, the latest like first.
    public func fetchStarred(account: UserAccount) async throws -> Likes {
        let sub = try await call(account: account, endpoint: "getStarred2.view")
        let starred = sub["starred2"] as? [String: Any]
        return Likes(
            songs: parseObjectList(starred?["song"]).compactMap { parseSong($0, account: account) },
            albums: parseObjectList(starred?["album"]).compactMap { parseAlbum($0, account: account) }
        ).newestFirst()
    }

    public func starTrack(account: UserAccount, songId: String, starred: Bool) async throws {
        _ = try await call(
            account: account,
            endpoint: starred ? "star.view" : "unstar.view",
            extra: ["id": songId]
        )
    }

    public func starAlbum(account: UserAccount, albumId: String, starred: Bool) async throws {
        _ = try await call(
            account: account,
            endpoint: starred ? "star.view" : "unstar.view",
            extra: ["albumId": albumId]
        )
    }

    public func fetchRandomSongs(account: UserAccount, size: Int = 25, genre: String? = nil) async throws -> [Track] {
        var extra: [String: String] = ["size": "\(max(1, min(size, 100)))"]
        if let genre, !genre.isEmpty {
            extra["genre"] = genre
        }
        let sub = try await call(account: account, endpoint: "getRandomSongs.view", extra: extra)
        let songs = parseObjectList((sub["randomSongs"] as? [String: Any])?["song"])
        return songs.compactMap { parseSong($0, account: account) }
    }

    public func fetchSimilarSongs(account: UserAccount, id: String, count: Int = 20) async throws -> [Track] {
        let extra = ["id": id, "count": "\(max(1, min(count, 50)))"]
        if let sub = try? await call(account: account, endpoint: "getSimilarSongs2.view", extra: extra) {
            let songs = parseObjectList((sub["similarSongs2"] as? [String: Any])?["song"])
            let parsed = songs.compactMap { parseSong($0, account: account) }
            if !parsed.isEmpty {
                return parsed
            }
        }
        let sub = try await call(account: account, endpoint: "getSimilarSongs.view", extra: extra)
        let songs = parseObjectList((sub["similarSongs"] as? [String: Any])?["song"])
        return songs.compactMap { parseSong($0, account: account) }
    }

    public func fetchArtistTracks(account: UserAccount, artistId: String?, artistName: String) async throws -> [Track] {
        if !artistName.isEmpty,
           let sub = try? await call(account: account, endpoint: "getTopSongs.view", extra: ["artist": artistName, "count": "25"]) {
            let songs = parseObjectList((sub["topSongs"] as? [String: Any])?["song"])
            let topTracks = songs.compactMap { parseSong($0, account: account) }
            if !topTracks.isEmpty {
                return topTracks
            }
        }

        var resolvedArtistId = artistId
        if resolvedArtistId == nil, !artistName.isEmpty {
            let found = try? await search(account: account, query: artistName, songCount: 20, albumCount: 8, artistCount: 5)
            if let exact = found?.artists.first(where: { $0.name.caseInsensitiveCompare(artistName) == .orderedSame }) {
                resolvedArtistId = exact.id
            } else if let matchingSongs = found?.libraryTracks.filter({ $0.artist.localizedCaseInsensitiveContains(artistName) }),
                      !matchingSongs.isEmpty {
                return matchingSongs
            }
        }

        if let resolvedArtistId,
           let sub = try? await call(account: account, endpoint: "getArtist.view", extra: ["id": resolvedArtistId]) {
            let albumRows = parseObjectList((sub["artist"] as? [String: Any])?["album"])
            var collected: [Track] = []
            for row in albumRows.prefix(4) {
                if let albumId = parseId(row["id"]),
                   let albumTracks = try? await fetchAlbumTracks(account: account, albumId: albumId) {
                    collected.append(contentsOf: albumTracks)
                }
            }
            if !collected.isEmpty {
                return Self.deduplicateTracks(collected)
            }
        }

        if !artistName.isEmpty {
            let results = try await search(account: account, query: artistName, songCount: 25, albumCount: 5, artistCount: 3)
            let filtered = results.libraryTracks.filter { $0.artist.localizedCaseInsensitiveContains(artistName) }
            return filtered.isEmpty ? results.libraryTracks : filtered
        }
        return []
    }

    public func search(
        account: UserAccount,
        query: String,
        songCount: Int = 20,
        albumCount: Int = 12,
        artistCount: Int = 12
    ) async throws -> SearchResults {
        let sub = try await call(
            account: account,
            endpoint: "search3.view",
            extra: [
                "query": query,
                "songCount": "\(songCount)",
                "albumCount": "\(albumCount)",
                "artistCount": "\(artistCount)",
            ]
        )
        let root = sub["searchResult3"] as? [String: Any] ?? [:]
        let songs = parseObjectList(root["song"]).compactMap { parseSong($0, account: account) }
        let albums = parseObjectList(root["album"]).compactMap { parseAlbum($0, account: account) }
        let artists = parseObjectList(root["artist"]).compactMap { parseArtist($0, account: account) }
        return SearchResults(
            query: query,
            libraryTracks: songs,
            discoveryTracks: [],
            libraryAlbums: albums,
            artists: artists
        )
    }

    public func fetchLyrics(account: UserAccount, track: Track) async throws -> LyricsResult? {
        let songId = track.navidromeId ?? track.id
        if let sub = try? await call(account: account, endpoint: "getLyricsBySongId.view", extra: ["id": songId]),
           let list = (sub["lyricsList"] as? [String: Any])?["structuredLyrics"] {
            let entries = parseObjectList(list)
            if let best = entries.first(where: { ($0["synced"] as? Bool) == true }) ?? entries.first {
                let rawLines = parseObjectList(best["line"])
                let parsedLines: [LyricsLine] = rawLines.compactMap { row in
                    guard let text = row["value"] as? String else { return nil }
                    let startMs = (row["start"] as? Int) ?? (row["start"] as? Double).map(Int.init)
                    return LyricsLine(timeMs: startMs, text: text)
                }
                if !parsedLines.isEmpty {
                    let isSynced = (best["synced"] as? Bool) ?? parsedLines.contains { $0.timeMs != nil }
                    return LyricsResult(
                        title: track.title,
                        artist: track.artist,
                        synced: isSynced,
                        source: "opensubsonic",
                        lines: parsedLines,
                        plainText: parsedLines.map(\.text).joined(separator: "\n")
                    )
                }
            }
        }

        if let sub = try? await call(
            account: account,
            endpoint: "getLyrics.view",
            extra: ["artist": track.artist, "title": track.title]
        ),
           let lyricsObj = sub["lyrics"] as? [String: Any],
           let value = lyricsObj["value"] as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let lines = trimmed
                    .components(separatedBy: .newlines)
                    .map { LyricsLine(timeMs: nil, text: $0) }
                return LyricsResult(
                    title: track.title,
                    artist: track.artist,
                    synced: false,
                    source: "opensubsonic",
                    lines: lines,
                    plainText: trimmed
                )
            }
        }
        return nil
    }

    public func fetchStandaloneHome(account: UserAccount, mood: String = "All") async throws -> HomeFeed {
        async let recentTask = fetchAlbums(account: account, type: "recent", size: 9)
        async let newestTask = fetchAlbums(account: account, type: "newest", size: 12)
        async let starredTask = fetchStarredTracks(account: account)
        async let randomTask = fetchRandomSongs(account: account, size: 30)
        async let artistsTask = fetchArtists(account: account)

        let recentList = (try? await recentTask) ?? []
        let newestList = (try? await newestTask) ?? []
        let starredList = (try? await starredTask) ?? []
        let randomList = (try? await randomTask) ?? []
        let artistList = (try? await artistsTask) ?? []

        if recentList.isEmpty && newestList.isEmpty && starredList.isEmpty && randomList.isEmpty && artistList.isEmpty {
            _ = try await ping(account: account)
        }

        let combinedPool = Self.deduplicateTracks(starredList + randomList)
        let moodFiltered = Self.filterTracks(combinedPool, forMood: mood)
        let activeQuickPicks = Array((moodFiltered.isEmpty ? combinedPool : moodFiltered).prefix(16))

        let dial = recentList.prefix(9).map {
            SpeedDialItem(
                id: "album:\($0.id)",
                kind: "album",
                title: $0.title,
                subtitle: $0.artist,
                artworkURL: $0.artworkURL,
                targetId: $0.id
            )
        }

        let supermixTracks = Self.deduplicateTracks(starredList + randomList)
        let newestArt = newestList.compactMap(\.artworkURL)
        let recentArt = recentList.compactMap(\.artworkURL)
        let likedArt = Array(starredList.compactMap(\.artworkURL).prefix(4))
        let randomArt = Array(randomList.compactMap(\.artworkURL).prefix(4))

        var mixes: [MixCard] = []
        if !supermixTracks.isEmpty {
            mixes.append(
                MixCard(
                    id: "supermix",
                    title: mood == "All" ? "Library Supermix" : "\(mood) Library Mix",
                    subtitle: "Starred favorites blended with your Navidrome rotation",
                    accentHex: "#FF3B5C",
                    trackCount: min(25, supermixTracks.count),
                    mood: mood,
                    artworkURLs: Array((likedArt + randomArt).prefix(4)),
                    badge: "LIBRARY MIX"
                )
            )
        }
        if !starredList.isEmpty {
            mixes.append(
                MixCard(
                    id: "liked-mix",
                    title: "Liked Rotation",
                    subtitle: "Your starred favorites from Navidrome",
                    accentHex: "#F59E0B",
                    trackCount: starredList.count,
                    mood: mood,
                    artworkURLs: likedArt,
                    badge: "FAVORITES"
                )
            )
        }
        if !newestList.isEmpty {
            mixes.append(
                MixCard(
                    id: "new-releases",
                    title: "Fresh in Library",
                    subtitle: "Tracks from your newest Navidrome albums",
                    accentHex: "#EC4899",
                    trackCount: min(25, newestList.reduce(0) { $0 + max(1, $1.songCount) }),
                    mood: mood,
                    artworkURLs: Array(newestArt.prefix(4)),
                    badge: "NEWLY ADDED"
                )
            )
        }
        if !randomList.isEmpty {
            mixes.append(
                MixCard(
                    id: "random-mix",
                    title: "Rediscover Library",
                    subtitle: "Deep cuts and forgotten tracks across your collection",
                    accentHex: "#14B8A6",
                    trackCount: min(25, randomList.count),
                    mood: mood,
                    artworkURLs: Array((randomArt + recentArt).prefix(4)),
                    badge: "SHUFFLE"
                )
            )
        }

        let libraryArtists = artistList.prefix(12).map { artist in
            ArtistCard(
                id: artist.id,
                name: artist.name,
                reason: artist.reason,
                artworkURL: artist.artworkURL,
                inLibrary: true,
                seedArtist: artist.name
            )
        }

        return HomeFeed(
            mood: mood,
            moods: ["All"],
            speedDial: Array(dial),
            quickPicks: activeQuickPicks,
            madeForYou: mixes,
            listenAgain: recentList,
            recommendedArtists: Array(libraryArtists),
            newInLibrary: newestList
        )
    }

    public func fetchStandaloneMixTracks(
        account: UserAccount,
        mixId: String,
        mood: String? = nil,
        mode: RadioMode = .balanced,
        starredFallback: [Track] = []
    ) async throws -> [Track] {
        switch mixId {
        case "liked-mix", "replay-mix", "forgotten-favorites":
            let starred = (try? await fetchStarredTracks(account: account)) ?? starredFallback
            if !starred.isEmpty {
                return Self.filterTracks(starred.shuffled(), forMood: mood)
            }
            return try await fetchRandomSongs(account: account, size: 25)
        case "new-releases":
            let newest = (try? await fetchAlbums(account: account, type: "newest", size: 6)) ?? []
            var collected: [Track] = []
            for album in newest.prefix(4) {
                if let songs = try? await fetchAlbumTracks(account: account, albumId: album.id) {
                    collected.append(contentsOf: songs)
                }
            }
            let deduped = Self.deduplicateTracks(collected)
            return deduped.isEmpty ? try await fetchRandomSongs(account: account, size: 25) : Array(deduped.prefix(25))
        case "random-mix", "discover-mix":
            let random = try await fetchRandomSongs(account: account, size: 30)
            let unstarredFirst = random.filter { !$0.isStarred } + random.filter(\.isStarred)
            return Array(Self.filterTracks(unstarredFirst, forMood: mood).prefix(25))
        default:
            async let starredTask = fetchStarredTracks(account: account)
            async let randomTask = fetchRandomSongs(account: account, size: 30)
            let starred = (try? await starredTask) ?? starredFallback
            let random = (try? await randomTask) ?? []
            let combined: [Track]
            switch mode {
            case .familiar:
                combined = Self.deduplicateTracks(starred.shuffled() + random)
            case .balanced:
                let interleaved = zip(starred.shuffled(), random).flatMap { [$0, $1] }
                combined = Self.deduplicateTracks(interleaved + starred + random)
            case .discover:
                let unstarred = random.filter { !$0.isStarred }
                combined = Self.deduplicateTracks(unstarred + random + starred)
            }
            let filtered = Self.filterTracks(combined, forMood: mood)
            return Array((filtered.isEmpty ? combined : filtered).prefix(25))
        }
    }

    func parseObjectList(_ raw: Any?) -> [[String: Any]] {
        if let list = raw as? [[String: Any]] {
            return list
        }
        if let single = raw as? [String: Any] {
            return [single]
        }
        return []
    }

    func parseId(_ raw: Any?) -> String? {
        if let str = raw as? String, !str.isEmpty {
            return str
        }
        if let intVal = raw as? Int {
            return String(intVal)
        }
        return nil
    }

    func parseAlbum(_ row: [String: Any], account: UserAccount) -> AlbumCard? {
        guard let id = parseId(row["id"]) else { return nil }
        let coverId = (row["coverArt"] as? String) ?? id
        let artURL = coverArtworkURL(account: account, coverId: coverId, size: 600)
        return AlbumCard(
            id: id,
            title: (row["name"] as? String) ?? (row["title"] as? String) ?? "Album",
            artist: (row["artist"] as? String) ?? "Unknown Artist",
            year: row["year"] as? Int,
            songCount: (row["songCount"] as? Int) ?? 0,
            artworkURL: artURL,
            isLiked: row["starred"] != nil,
            likedAt: ISODate.seconds(row["starred"])
        )
    }

    func parseArtist(_ row: [String: Any], account: UserAccount) -> ArtistCard? {
        guard let id = parseId(row["id"]) else { return nil }
        let coverId = row["coverArt"] as? String
        let artURL = coverId.flatMap { coverArtworkURL(account: account, coverId: $0, size: 400) }
        let albumCount = (row["albumCount"] as? Int) ?? 0
        let name = (row["name"] as? String) ?? "Artist"
        return ArtistCard(
            id: id,
            name: name,
            reason: "\(albumCount) album\(albumCount == 1 ? "" : "s") in library",
            artworkURL: artURL,
            inLibrary: true,
            seedArtist: name
        )
    }

    static func deduplicateTracks(_ tracks: [Track]) -> [Track] {
        var seen: Set<String> = []
        var result: [Track] = []
        for track in tracks where seen.insert(track.id).inserted {
            result.append(track)
        }
        return result
    }

    private static func filterTracks(_ tracks: [Track], forMood mood: String?) -> [Track] {
        guard let mood, !mood.isEmpty, mood != "All" else {
            return tracks
        }
        if mood == "Discover" {
            let unstarred = tracks.filter { !$0.isStarred }
            return unstarred.isEmpty ? tracks : unstarred
        }
        let keywords: [String]
        switch mood {
        case "Chill":
            keywords = ["chill", "ambient", "lo-fi", "lofi", "jazz", "acoustic", "soul", "r&b", "downtempo"]
        case "Energize", "Workout":
            keywords = ["rock", "pop", "dance", "electronic", "edm", "hip-hop", "hip hop", "rap", "metal", "funk", "punk", "house"]
        case "Focus":
            keywords = ["instrumental", "classical", "ambient", "lo-fi", "lofi", "soundtrack", "electronic", "piano"]
        case "Late Night":
            keywords = ["r&b", "jazz", "soul", "electronic", "ambient", "synth", "chill", "blues"]
        case "Rap & Street":
            keywords = ["rap", "hip-hop", "hip hop", "trap", "drill", "r&b"]
        default:
            keywords = [mood.lowercased()]
        }
        let matched = tracks.filter { track in
            guard let genre = track.genre?.lowercased(), !genre.isEmpty else { return false }
            return keywords.contains { genre.contains($0) }
        }
        return matched.isEmpty ? tracks : matched
    }

    public func removeFromPlaylist(account: UserAccount, playlistId: String, songIndex: Int) async throws {
        _ = try await call(
            account: account,
            endpoint: "updatePlaylist.view",
            extra: ["playlistId": playlistId, "songIndexToRemove": "\(songIndex)"]
        )
    }

    /// `time` is when the listening happened, for scrobbles sent later.
    public func scrobble(account: UserAccount, songId: String, submission: Bool, time: Date? = nil) async throws {
        var extra = ["id": songId, "submission": submission ? "true" : "false"]
        if let time {
            extra["time"] = "\(Int64(time.timeIntervalSince1970 * 1000))"
        }
        _ = try await call(account: account, endpoint: "scrobble.view", extra: extra)
    }

    public func parseSong(_ row: [String: Any], account: UserAccount) -> Track? {
        guard let id = parseId(row["id"]) else {
            return nil
        }
        let coverId = (row["coverArt"] as? String) ?? id
        let artURL = coverArtworkURL(account: account, coverId: coverId, size: 600)

        return Track(
            id: id,
            title: (row["title"] as? String) ?? "Untitled",
            artist: (row["artist"] as? String) ?? "Unknown Artist",
            album: (row["album"] as? String) ?? "",
            durationSec: (row["duration"] as? Int) ?? (row["duration"] as? Double).map { Int($0) } ?? 0,
            artworkURL: artURL,
            source: .library,
            inLibrary: true,
            isPreview: false,
            isStarred: row["starred"] != nil,
            reason: nil,
            navidromeId: id,
            year: row["year"] as? Int,
            genre: row["genre"] as? String,
            albumId: parseId(row["albumId"]),
            artistId: parseId(row["artistId"]),
            playCount: row["playCount"] as? Int,
            trackNumber: row["track"] as? Int,
            discNumber: row["discNumber"] as? Int,
            addedAt: row["created"] as? String,
            likedAt: ISODate.seconds(row["starred"])
        )
    }
}
