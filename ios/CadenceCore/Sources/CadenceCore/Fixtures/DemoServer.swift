import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The bundled demo: an in-memory server that answers what a Cadence server and Navidrome would,
/// so every screen runs on invented music. Requests for other hosts go to `fallback`.
public final class DemoServer: HTTPTransport {
    private struct State {
        /// Liked songs and albums, and when each was liked.
        var starred = DemoCatalog.likedSongs
        var likedAlbums = DemoCatalog.likedAlbums
        var saved: Set<String> = []
        var deleted: Set<String> = []
        var playlists = DemoCatalog.demoPlaylists
        var createdPlaylists = 0
        var blocked: [FeedbackItem] = []
        var history = DemoCatalog.searchHome.recentSearches
        var mixVersions: [String: Int] = [:]
        var covers: [String: Data] = [:]
    }

    private struct Call {
        let method: String
        let path: String
        let items: [URLQueryItem]
        let json: [String: Any]

        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        func values(_ name: String) -> [String] { items.filter { $0.name == name }.compactMap(\.value) }
        func number(_ name: String, or fallback: Int) -> Int { value(name).flatMap(Int.init) ?? fallback }
    }

    private struct Reply {
        var status = 200
        var type = "application/json"
        var data: Data

        static func encoded(_ value: some Encodable) -> Reply {
            Reply(data: (try? JSONEncoder().encode(value)) ?? Data())
        }

        static func object(_ value: [String: Any]) -> Reply {
            Reply(data: (try? JSONSerialization.data(withJSONObject: value)) ?? Data())
        }

        static func missing(_ message: String = "Not found") -> Reply {
            var reply = object(["detail": message])
            reply.status = 404
            return reply
        }
    }

    /// The download of this song fails, so the Downloads screen has a failure to show.
    static let unavailableSongId = "ext:deezer:2004"

    private let fallback: HTTPTransport?
    private let state = Locked(State())

    public init(fallback: HTTPTransport? = nil) {
        self.fallback = fallback
    }

    public func handles(_ url: URL?) -> Bool {
        url?.host == DemoCatalog.host
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, handles(url) else {
            guard let fallback else { throw CadenceAPIError.offline }
            return try await fallback.send(request)
        }
        let reply = answer(Self.call(request, url: url))
        guard let response = HTTPURLResponse(
            url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": reply.type, "Content-Length": "\(reply.data.count)"]
        ) else { throw CadenceAPIError.invalidURL }
        return (reply.data, response)
    }

    private static func call(_ request: URLRequest, url: URL) -> Call {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var items = components?.queryItems ?? []
        var json: [String: Any] = [:]
        if let body = request.httpBody {
            if request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded" {
                var form = URLComponents()
                form.percentEncodedQuery = String(data: body, encoding: .utf8)
                items += form.queryItems ?? []
            } else {
                json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            }
        }
        return Call(method: request.httpMethod ?? "GET", path: components?.path ?? "", items: items, json: json)
    }

    private func answer(_ call: Call) -> Reply {
        let parts = call.path.split(separator: "/").map(String.init)
        if parts.first == "rest", parts.count > 1 {
            return subsonic(parts[1].replacingOccurrences(of: ".view", with: ""), call)
        }
        if parts.count > 2, parts[0] == "api", parts[1] == "v1" {
            return companion(Array(parts.dropFirst(2)), call)
        }
        return .missing()
    }

    // MARK: - Songs as they are now

    private func current(_ track: Track, in state: State) -> Track {
        var track = track
        track.likedAt = state.starred[track.id]
        track.isStarred = track.likedAt != nil
        if state.saved.contains(track.id) {
            track.inLibrary = true
            track.navidromeId = "saved-\(track.id)"
        }
        return track
    }

    private func isHidden(_ track: Track, in state: State) -> Bool {
        state.deleted.contains(track.id) || state.blocked.contains {
            ($0.kind == .track && $0.key == track.id) || ($0.kind == .artist && $0.label == track.artist)
        }
    }

    private func visible(_ tracks: [Track], in state: State) -> [Track] {
        tracks.filter { !isHidden($0, in: state) }.map { current($0, in: state) }
    }

    private func librarySongs(_ state: State) -> [Track] {
        DemoCatalog.librarySongs.filter { !state.deleted.contains($0.id) }.map { current($0, in: state) }
    }

    private func song(_ id: String, _ state: State) -> Track? {
        DemoCatalog.allSongs.first { $0.id == id }.map { current($0, in: state) }
    }

    // MARK: - Cadence routes

    private func companion(_ parts: [String], _ call: Call) -> Reply {
        let snapshot = state.current
        let second = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "capabilities":
            return .encoded(DemoCatalog.capabilities)
        case "auth":
            return .encoded(LoginResult(
                token: "demo-token", username: "demo",
                expiresAt: Int(Date().timeIntervalSince1970) + 86_400, capabilities: DemoCatalog.capabilities
            ))
        case "home":
            return .encoded(home(mood: call.value("mood") ?? "All", snapshot))
        case "mixes":
            return mix(second, call)
        case "search":
            return search(second, call)
        case "lyrics":
            return lyrics(title: call.value("title") ?? "", artist: call.value("artist") ?? "")
        case "library":
            return library(parts, call)
        case "releases":
            return .encoded(["releases": DemoCatalog.releases])
        case "albums":
            return album(parts.dropFirst().joined(separator: "/"), snapshot)
        case "artists":
            let name = call.value("name") ?? ""
            return second == "songs" ? artistSongs(name, snapshot) : artist(name, snapshot)
        case "feedback":
            return feedback(second, call)
        case "playlists":
            return playlistRoute(parts, call)
        case "stats":
            return stats(call.value("range") ?? "week", snapshot)
        case "playback":
            return call.method == "GET" ? playbackState(snapshot) : .object(["status": "ok"])
        case "events":
            let events = call.json["events"] as? [Any]
            return .object(["recorded": events?.count ?? 1, "status": "ok"])
        case "insights":
            return .encoded(DemoCatalog.listeningPulse)
        case "artwork":
            return cover(second, size: call.number("size", or: 320))
        case "stream":
            return second == "prefetch" ? .object(["status": "ok"]) : audio(parts.dropFirst().joined(separator: "/"))
        default:
            return .missing()
        }
    }

    private func home(mood: String, _ state: State) -> HomeFeed {
        let feed = DemoCatalog.homeFeed(for: mood)
        return HomeFeed(
            mood: feed.mood,
            moods: feed.moods,
            speedDial: feed.speedDial.filter { item in !item.tracks.contains { isHidden($0, in: state) } },
            quickPicks: visible(feed.quickPicks, in: state),
            madeForYou: feed.madeForYou,
            listenAgain: feed.listenAgain,
            recommendedArtists: feed.recommendedArtists,
            newInLibrary: feed.newInLibrary,
            worthSaving: visible(feed.worthSaving, in: state).filter { !$0.inLibrary },
            listeningPulse: feed.listeningPulse,
            generatedAt: feed.generatedAt,
            timeBucket: feed.timeBucket,
            newReleases: feed.newReleases
        )
    }

    private func mix(_ id: String, _ call: Call) -> Reply {
        let refresh = call.value("refresh") == "true"
        let version = state.withValue { state -> Int in
            if refresh { state.mixVersions[id, default: 0] += 1 }
            return state.mixVersions[id] ?? 0
        }
        let snapshot = state.current
        let card = DemoCatalog.mixes.first { $0.id == id }
            ?? MixCard(id: id, title: "Mix", subtitle: "", accentHex: "#7C3AED", trackCount: 0)
        // A discovery playlist holds only new songs, whatever is asked for.
        let isDiscovery = card.kind == "discovery"
        let mode = isDiscovery ? .discover : call.value("mode").flatMap(RadioMode.init(rawValue:))
            ?? (id == "discover-mix" || id == "new-releases" ? .discover : .balanced)
        let library = visible(librarySongs(snapshot), in: snapshot)
        let fresh = visible(DemoCatalog.allDiscoverySongs, in: snapshot)
        let known: [Track]
        switch id {
        case "replay-mix": known = library.sorted { ($0.playCount ?? 0) > ($1.playCount ?? 0) }
        case "forgotten-favorites": known = library.filter(\.isStarred).reversed()
        case "artist-mix-0": known = library.filter { $0.artist == "Ines Calder" }
        default: known = library.filter(\.isStarred) + library.filter { !$0.isStarred }
        }
        var tracks: [Track]
        switch mode {
        case .familiar:
            tracks = Array(known.prefix(14))
        case .discover:
            let unplayed = library.filter { ($0.playCount ?? 0) == 0 }.prefix(4)
            tracks = isDiscovery ? fresh.filter { !$0.inLibrary } : fresh + Array(unplayed)
        case .balanced:
            tracks = zip(known, fresh).flatMap { [$0, $1] } + Array(known.dropFirst(fresh.count).prefix(4))
        }
        if version > 0, !tracks.isEmpty {
            let shift = (version * 3) % tracks.count
            tracks = Array(tracks[shift...] + tracks[..<shift])
        }
        return .encoded(MixDetail(
            mix: card, tracks: tracks, mode: mode, style: .natural,
            generatedAt: Int(Date().timeIntervalSince1970)
        ))
    }

    private func search(_ route: String, _ call: Call) -> Reply {
        if route == "history" {
            state.withValue { state in
                if call.method == "DELETE" {
                    if let query = call.value("q") {
                        state.history.removeAll { $0.query.caseInsensitiveCompare(query) == .orderedSame }
                    } else {
                        state.history = []
                    }
                } else if let query = call.json["query"] as? String {
                    state.history.removeAll { $0.query.caseInsensitiveCompare(query) == .orderedSame }
                    state.history.insert(SmartSearchItem(
                        id: "rec-\(query)", kind: "recent", title: query,
                        subtitle: call.json["subtitle"] as? String ?? "Recent search", query: query
                    ), at: 0)
                }
            }
            return .object(["status": "ok"])
        }
        let snapshot = state.current
        if route == "home" {
            let home = DemoCatalog.searchHome
            return .encoded(SearchHome(
                recentSearches: snapshot.history,
                forYouArtists: home.forYouArtists,
                suggestedQueries: home.suggestedQueries,
                vibeTiles: home.vibeTiles
            ))
        }
        let query = call.value("q") ?? ""
        let fresh = visible(DemoCatalog.allDiscoverySongs, in: snapshot).filter { matches($0, query) }
        let library = librarySongs(snapshot).filter { matches($0, query) }
        let artists = (DemoCatalog.libraryArtists + DemoCatalog.artists).filter { contains($0.name, query) }
        if route == "suggest" {
            return .encoded(SearchSuggestions(
                query: query, suggestions: artists.map(\.name), topTracks: Array(library.prefix(3)),
                topArtists: artists
            ))
        }
        return .encoded(SearchResults(
            query: query,
            libraryTracks: library,
            discoveryTracks: fresh,
            libraryAlbums: DemoCatalog.albums.filter { contains($0.title, query) || contains($0.artist, query) },
            artists: artists
        ))
    }

    private func contains(_ text: String, _ query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private func matches(_ track: Track, _ query: String) -> Bool {
        contains(track.title, query) || contains(track.artist, query) || contains(track.album, query)
    }

    private func lyrics(title: String, artist: String) -> Reply {
        if title == DemoCatalog.sampleLyrics.title {
            return .encoded(DemoCatalog.sampleLyrics)
        }
        if title == "Concrete Gardens" {
            let lines = ["Grew up where the sidewalk cracks", "Planted something anyway",
                         "Concrete gardens at my back", "Green is pushing through the gray"]
            return .encoded(LyricsResult(
                title: title, artist: artist, synced: false, source: "demo",
                lines: lines.map { LyricsLine(text: $0) }, plainText: lines.joined(separator: "\n")
            ))
        }
        return .encoded(LyricsResult(title: title, artist: artist))
    }

    private func library(_ parts: [String], _ call: Call) -> Reply {
        if parts.last == "likes" { return likes(state.current) }
        if parts.last == "star-album" {
            guard let id = call.json["album_id"] as? String else { return .missing() }
            let starred = call.json["starred"] as? Bool ?? true
            likeAlbum(id, starred)
            return .object(["album_id": id, "starred": starred])
        }
        if call.method == "DELETE" {
            let id = parts.dropFirst(2).joined(separator: "/")
            state.withValue { _ = $0.deleted.insert(id) }
            return .encoded(DeleteTrackResult(status: "deleted", trackId: id, deletedPath: nil))
        }
        guard let id = call.json["track_id"] as? String else { return .missing() }
        if parts.last == "save" {
            state.withValue { _ = $0.saved.insert(id) }
            return .encoded(SaveTrackResult(status: "saved", trackId: id, navidromeId: "saved-\(id)"))
        }
        let starred = call.json["starred"] as? Bool ?? true
        likeSong(id, starred)
        return .encoded(StarTrackResult(trackId: id, starred: starred, savedNavidromeId: nil))
    }

    // MARK: - Likes

    private func likeSong(_ id: String, _ liked: Bool) {
        state.withValue { $0.starred[id] = liked ? Int(Date().timeIntervalSince1970) : nil }
    }

    private func likeAlbum(_ id: String, _ liked: Bool) {
        state.withValue { $0.likedAlbums[id] = liked ? Int(Date().timeIntervalSince1970) : nil }
    }

    private func likedSongs(_ state: State) -> [Track] {
        visible(DemoCatalog.allSongs.filter { state.starred[$0.id] != nil }, in: state)
    }

    /// Library albums and catalog releases, with when each was liked.
    private func likedAlbums(_ state: State) -> [AlbumCard] {
        let catalog = DemoCatalog.releases.filter { !$0.inLibrary }.map {
            AlbumCard(
                id: $0.id, title: $0.title, artist: $0.artist, year: Int($0.releaseDate.prefix(4)),
                songCount: $0.trackCount, artworkURL: $0.artworkURL, inLibrary: false
            )
        }
        return (DemoCatalog.albums + catalog)
            .compactMap { card -> AlbumCard? in
                guard let likedAt = state.likedAlbums[card.id] else { return nil }
                var card = card
                card.isLiked = true
                card.likedAt = likedAt
                return card
            }
            .sorted { ($0.likedAt ?? 0) > ($1.likedAt ?? 0) }
    }

    private func likes(_ state: State) -> Reply {
        let songs = likedSongs(state).sorted { ($0.likedAt ?? 0) > ($1.likedAt ?? 0) }
        return .encoded(Likes(songs: songs, albums: likedAlbums(state)))
    }

    private func album(_ id: String, _ state: State) -> Reply {
        if let card = DemoCatalog.albums.first(where: { $0.id == id }) {
            let songs = librarySongs(state).filter { $0.albumId == id }
            return .encoded(AlbumDetail(
                id: id, title: card.title, artist: card.artist, year: card.year,
                artworkURL: card.artworkURL, genre: songs.first?.genre, tracks: songs,
                isStarred: state.likedAlbums[id] != nil
            ))
        }
        let songs = visible(DemoCatalog.allDiscoverySongs, in: state).filter { $0.albumId == id }
        guard let first = songs.first else { return .missing("This album is not available.") }
        let release = DemoCatalog.releases.first { $0.id == id }
        return .encoded(AlbumDetail(
            id: id, title: first.album, artist: first.artist, kind: release?.kind ?? .album,
            releaseDate: release?.releaseDate, year: first.year, artworkURL: first.artworkURL,
            genre: first.genre, inLibrary: false, tracks: songs, isStarred: state.likedAlbums[id] != nil
        ))
    }

    private func artistSongs(_ name: String, _ state: State) -> Reply {
        let own = librarySongs(state).filter { $0.artist == name }
        let fresh = visible(DemoCatalog.allDiscoverySongs, in: state).filter { $0.artist == name && !$0.inLibrary }
        // The most popular first, then the newest.
        let songs = (own + fresh).sorted {
            ($0.playCount ?? 0, $0.year ?? 0) > ($1.playCount ?? 0, $1.year ?? 0)
        }
        return .encoded(ArtistSongs(name: name, songs: songs))
    }

    private func artist(_ name: String, _ state: State) -> Reply {
        let own = librarySongs(state).filter { $0.artist == name }
        let fresh = visible(DemoCatalog.allDiscoverySongs, in: state).filter { $0.artist == name }
        let top = Array(own.sorted { ($0.playCount ?? 0) > ($1.playCount ?? 0) }.prefix(5)) + fresh
        let albums = DemoCatalog.albums.filter { $0.artist == name }.map {
            Release(
                id: $0.id, title: $0.title, artist: $0.artist, releaseDate: $0.year.map { "\($0)-03-01" } ?? "",
                artworkURL: $0.artworkURL, trackCount: $0.songCount, inLibrary: true
            )
        }
        let releases = DemoCatalog.releases.filter { $0.artist == name && !$0.inLibrary } + albums
        let related = (DemoCatalog.artists + DemoCatalog.libraryArtists).filter { $0.name != name }.prefix(6)
        return .object([
            "name": name,
            "picture_url": DemoCatalog.artistPicture(name),
            "genres": Array(Set((own + fresh).compactMap(\.genre))).sorted(),
            "fans": 12_000,
            "in_library": !own.isEmpty,
            "blocked": state.blocked.contains { $0.kind == .artist && $0.label == name },
            "plays": own.reduce(0) { $0 + ($1.playCount ?? 0) },
            "library_tracks": json(own),
            "top_tracks": json(Array(top)),
            "releases": json(releases),
            "related_artists": json(Array(related)),
        ])
    }

    private func json(_ value: some Encodable) -> Any {
        let data = (try? JSONEncoder().encode(value)) ?? Data()
        return (try? JSONSerialization.jsonObject(with: data)) ?? []
    }

    private func feedback(_ kind: String, _ call: Call) -> Reply {
        let items = state.withValue { state -> [FeedbackItem] in
            let now = Int(Date().timeIntervalSince1970)
            switch call.method {
            case "POST":
                if let artist = call.json["artist"] as? String {
                    state.blocked.insert(
                        FeedbackItem(kind: .artist, key: artist.lowercased(), label: artist, createdAt: now), at: 0
                    )
                } else if let track = call.json["track"] as? [String: Any],
                          let id = track["id"] as? String, let title = track["title"] as? String {
                    state.blocked.insert(FeedbackItem(
                        kind: .track, key: id, label: title, subtitle: track["artist"] as? String,
                        artworkURL: track["artwork_url"] as? String, createdAt: now
                    ), at: 0)
                }
            case "DELETE":
                let key = call.value("key")
                state.blocked.removeAll { $0.kind.rawValue == kind && $0.key == key }
            default:
                break
            }
            return state.blocked
        }
        return .encoded(["items": items])
    }

    private func playlistRoute(_ parts: [String], _ call: Call) -> Reply {
        let ids = call.json["track_ids"] as? [String] ?? []
        if parts.count == 1 {
            let id = addPlaylist(name: call.json["name"] as? String ?? "Playlist", songIds: ids)
            return .encoded(PlaylistChange(playlistId: id, added: ids.count))
        }
        let change = state.withValue { state -> PlaylistChange? in
            guard let index = state.playlists.firstIndex(where: { $0.id == parts[1] }) else { return nil }
            let fresh = ids.filter { !state.playlists[index].songIds.contains($0) }
            state.playlists[index].songIds += fresh
            state.playlists[index].changedAt = Int(Date().timeIntervalSince1970)
            return PlaylistChange(playlistId: parts[1], added: fresh.count, alreadyThere: ids.count - fresh.count)
        }
        return change.map { .encoded($0) } ?? .missing("That playlist is gone.")
    }

    private func addPlaylist(name: String, songIds: [String]) -> String {
        state.withValue { state in
            state.createdPlaylists += 1
            let id = "pl-new-\(state.createdPlaylists)"
            state.playlists.append(DemoCatalog.DemoPlaylist(
                id: id, name: name, songIds: songIds, changedAt: Int(Date().timeIntervalSince1970)
            ))
            return id
        }
    }

    private func stats(_ range: String, _ state: State) -> Reply {
        let songs = librarySongs(state).sorted { ($0.playCount ?? 0) > ($1.playCount ?? 0) }
        let (scale, dayCount): (Int, Int) = switch range {
        case "month": (4, 30)
        case "year": (31, 12)
        case "all": (52, 24)
        default: (1, 7)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let step: Double = range == "year" || range == "all" ? 30 : 1
        let days: [[String: Any]] = (0..<dayCount).reversed().map { back in
            let minutes = 12 + (back * 37) % 41
            let date = Date().addingTimeInterval(-Double(back) * step * 86_400)
            return ["date": formatter.string(from: date), "minutes": minutes, "plays": minutes / 3]
        }
        func entry(_ name: String, _ subtitle: String?, _ art: String?, _ plays: Int, _ track: Track?) -> [String: Any] {
            var row: [String: Any] = ["name": name, "plays": plays, "minutes": plays * 3]
            if let subtitle { row["subtitle"] = subtitle }
            if let art { row["artwork_url"] = art }
            if let track { row["track"] = json(track) }
            return row
        }
        let artists = ["Marlow Vey", "Northfold", "Kito Amari", "Ines Calder", "Sable & Rook"]
        var result: [String: Any] = [
            "range": range,
            "plays": 41 * scale,
            "minutes": 148 * scale,
            "distinct_tracks": 23 * min(scale, 6),
            "distinct_artists": min(8, 5 + scale),
            "new_artists": 2,
            "finished_share": 0.86,
            "streak_days": 6,
            "days": days,
            "top_artists": artists.enumerated().map { index, name in
                entry(name, nil, DemoCatalog.artistPicture(name), (14 - index * 2) * scale, nil)
            },
            "top_tracks": songs.prefix(5).map {
                entry($0.title, $0.artist, $0.artworkURL, ($0.playCount ?? 1) * scale, $0)
            },
            "top_genres": ["Pop", "R&B", "Electronic", "Indie"].enumerated().map { index, name in
                entry(name, nil, nil, (16 - index * 3) * scale, nil)
            },
        ]
        if range != "all" { result["previous_minutes"] = 131 * scale }
        return .object(result)
    }

    private func playbackState(_ state: State) -> Reply {
        let queue = [song("demo-lib-2", state), song("demo-lib-1", state)].compactMap { $0 }
        let report = PlaybackStateReport(
            deviceId: "demo-desktop", deviceName: "Desktop", queue: queue, index: 0, positionSec: 42,
            isPlaying: false, contextLabel: "Replay Mix", updatedAt: Int(Date().timeIntervalSince1970) - 600
        )
        return .object(["state": json(report)])
    }

    // MARK: - Subsonic routes

    private func subsonic(_ endpoint: String, _ call: Call) -> Reply {
        let snapshot = state.current
        let id = call.value("id") ?? ""
        switch endpoint {
        case "ping", "scrobble":
            return ok([:])
        case "star", "unstar":
            if let albumId = call.value("albumId") {
                likeAlbum(albumId, endpoint == "star")
            } else {
                likeSong(id, endpoint == "star")
            }
            return ok([:])
        case "getAlbumList2":
            return ok(["albumList2": ["album": albumList(call, snapshot).map { row($0, snapshot) }]])
        case "getAlbum":
            guard let card = DemoCatalog.albums.first(where: { $0.id == id }) else { return failed("Album not found") }
            var album = row(card, snapshot)
            album["song"] = librarySongs(snapshot).filter { $0.albumId == id }.map(row)
            return ok(["album": album])
        case "getArtists":
            let index = Dictionary(grouping: DemoCatalog.libraryArtists) { String($0.name.prefix(1)) }
            return ok(["artists": ["index": index.keys.sorted().map { letter -> [String: Any] in
                ["name": letter, "artist": (index[letter] ?? []).map(row)]
            }]])
        case "getArtist":
            guard let artist = DemoCatalog.libraryArtists.first(where: { $0.id == id }) else {
                return failed("Artist not found")
            }
            var result = row(artist)
            result["album"] = DemoCatalog.albums.filter { $0.artist == artist.name }.map { row($0, snapshot) }
            return ok(["artist": result])
        case "search3":
            return ok(["searchResult3": searchResult(call, snapshot)])
        case "getStarred2":
            // Navidrome only knows what is in the library.
            return ok(["starred2": [
                "song": likedSongs(snapshot).filter(\.inLibrary).map(row),
                "album": likedAlbums(snapshot).filter(\.inLibrary).map { row($0, snapshot) },
            ]])
        case "getRandomSongs":
            let songs = librarySongs(snapshot)
            let mixed = songs.indices.map { songs[($0 * 37) % songs.count] }
            return ok(["randomSongs": ["song": mixed.prefix(call.number("size", or: 20)).map(row)]])
        case "getSongsByGenre":
            let songs = librarySongs(snapshot).filter { $0.genre == call.value("genre") }
                .dropFirst(call.number("offset", or: 0)).prefix(call.number("count", or: 100))
            return ok(["songsByGenre": ["song": songs.map(row)]])
        case "getSimilarSongs2", "getSimilarSongs":
            let genre = song(id, snapshot)?.genre
            let songs = librarySongs(snapshot).filter { $0.genre == genre && $0.id != id }
            let key = endpoint == "getSimilarSongs" ? "similarSongs" : "similarSongs2"
            return ok([key: ["song": songs.prefix(call.number("count", or: 20)).map(row)]])
        case "getTopSongs":
            let songs = librarySongs(snapshot).filter { $0.artist == call.value("artist") }
                .sorted { ($0.playCount ?? 0) > ($1.playCount ?? 0) }
            return ok(["topSongs": ["song": songs.prefix(call.number("count", or: 25)).map(row)]])
        case "getPlaylists":
            return ok(["playlists": ["playlist": snapshot.playlists.map { row($0, snapshot) }]])
        case "getPlaylist":
            guard let list = snapshot.playlists.first(where: { $0.id == id }) else { return failed("Playlist not found") }
            var result = row(list, snapshot)
            result["entry"] = list.songIds.compactMap { song($0, snapshot) }.map(row)
            return ok(["playlist": result])
        case "createPlaylist":
            if let existing = call.value("playlistId") {
                state.withValue { state in
                    guard let index = state.playlists.firstIndex(where: { $0.id == existing }) else { return }
                    state.playlists[index].songIds = call.values("songId")
                    state.playlists[index].changedAt = Int(Date().timeIntervalSince1970)
                }
                return ok([:])
            }
            let created = addPlaylist(name: call.value("name") ?? "Playlist", songIds: call.values("songId"))
            return ok(["playlist": ["id": created]])
        case "updatePlaylist":
            state.withValue { state in
                guard let index = state.playlists.firstIndex(where: { $0.id == call.value("playlistId") }) else {
                    return
                }
                if let name = call.value("name") { state.playlists[index].name = name }
                let removed = Set(call.values("songIndexToRemove").compactMap(Int.init))
                state.playlists[index].songIds = state.playlists[index].songIds.enumerated()
                    .filter { !removed.contains($0.offset) }.map(\.element)
                state.playlists[index].songIds += call.values("songIdToAdd")
                state.playlists[index].changedAt = Int(Date().timeIntervalSince1970)
            }
            return ok([:])
        case "deletePlaylist":
            state.withValue { state in state.playlists.removeAll { $0.id == id } }
            return ok([:])
        case "getLyricsBySongId":
            guard let track = song(id, snapshot) else { return failed("Song not found") }
            let reply = lyrics(title: track.title, artist: track.artist)
            let found = try? JSONDecoder().decode(LyricsResult.self, from: reply.data)
            let lines: [[String: Any]] = (found?.lines ?? []).map { line in
                var row: [String: Any] = ["value": line.text]
                if let time = line.timeMs { row["start"] = time }
                return row
            }
            let structured: [[String: Any]] = lines.isEmpty ? [] : [["synced": found?.synced ?? false, "line": lines]]
            return ok(["lyricsList": ["structuredLyrics": structured]])
        case "getLyrics":
            return ok(["lyrics": [String: Any]()])
        case "getCoverArt":
            return cover(id, size: call.number("size", or: 320))
        case "stream", "download":
            return audio(id)
        default:
            return failed("Unknown request")
        }
    }

    private func ok(_ content: [String: Any]) -> Reply {
        var body: [String: Any] = ["status": "ok", "version": "1.16.1"]
        body.merge(content) { _, new in new }
        return .object(["subsonic-response": body])
    }

    private func failed(_ message: String) -> Reply {
        .object(["subsonic-response": [
            "status": "failed", "version": "1.16.1", "error": ["code": 70, "message": message],
        ] as [String: Any]])
    }

    private func albumList(_ call: Call, _ state: State) -> ArraySlice<AlbumCard> {
        let all = DemoCatalog.albums
        let list: [AlbumCard]
        switch call.value("type") ?? "newest" {
        case "newest":
            let newest = ["alb-9", "alb-1", "alb-5", "alb-6", "alb-10"]
            list = newest.compactMap { id in all.first { $0.id == id } } + all.filter { !newest.contains($0.id) }
        case "alphabeticalByName":
            list = all.sorted { $0.title < $1.title }
        case "alphabeticalByArtist":
            list = all.sorted { ($0.artist, $0.title) < ($1.artist, $1.title) }
        case "byYear":
            let from = call.number("fromYear", or: 0)
            let to = call.number("toYear", or: 9999)
            list = all.filter { (min(from, to)...max(from, to)).contains($0.year ?? 0) }
                .sorted { from > to ? ($0.year ?? 0) > ($1.year ?? 0) : ($0.year ?? 0) < ($1.year ?? 0) }
        case "byGenre":
            let ids = Set(librarySongs(state).filter { $0.genre == call.value("genre") }.compactMap(\.albumId))
            list = all.filter { ids.contains($0.id) }
        default:
            list = all
        }
        return list.dropFirst(call.number("offset", or: 0)).prefix(call.number("size", or: 30))
    }

    private func searchResult(_ call: Call, _ state: State) -> [String: Any] {
        let query = (call.value("query") ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let songs = librarySongs(state).filter { query.isEmpty || matches($0, query) }
            .dropFirst(call.number("songOffset", or: 0)).prefix(call.number("songCount", or: 20))
        let albums = DemoCatalog.albums.filter { query.isEmpty || contains($0.title, query) || contains($0.artist, query) }
            .prefix(call.number("albumCount", or: 12))
        let artists = DemoCatalog.libraryArtists.filter { query.isEmpty || contains($0.name, query) }
            .prefix(call.number("artistCount", or: 12))
        return ["song": songs.map(row), "album": albums.map { row($0, state) }, "artist": artists.map(row)]
    }

    private func row(_ track: Track) -> [String: Any] {
        var row: [String: Any] = [
            "id": track.id, "title": track.title, "artist": track.artist, "album": track.album,
            "duration": track.durationSec, "coverArt": track.albumId ?? track.id,
        ]
        row["albumId"] = track.albumId
        row["artistId"] = track.artistId
        row["year"] = track.year
        row["genre"] = track.genre
        row["track"] = track.trackNumber
        row["discNumber"] = track.discNumber
        row["playCount"] = track.playCount
        row["created"] = track.addedAt
        if track.isStarred { row["starred"] = date(track.likedAt ?? DemoCatalog.likedEpoch) }
        return row
    }

    private func date(_ seconds: Int) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    private func row(_ album: AlbumCard, _ state: State) -> [String: Any] {
        var row: [String: Any] = [
            "id": album.id, "name": album.title, "artist": album.artist,
            "songCount": album.songCount, "coverArt": album.id,
        ]
        row["year"] = album.year
        row["starred"] = state.likedAlbums[album.id].map(date)
        return row
    }

    private func row(_ artist: ArtistCard) -> [String: Any] {
        [
            "id": artist.id, "name": artist.name,
            "albumCount": DemoCatalog.albums.filter { $0.artist == artist.name }.count,
            "coverArt": "artist-" + artist.name.lowercased().filter { $0.isLetter },
        ]
    }

    private func row(_ list: DemoCatalog.DemoPlaylist, _ state: State) -> [String: Any] {
        let songs = list.songIds.compactMap { song($0, state) }
        var row: [String: Any] = [
            "id": list.id, "name": list.name, "songCount": songs.count,
            "duration": songs.reduce(0) { $0 + $1.durationSec },
            "changed": date(list.changedAt),
        ]
        row["coverArt"] = songs.first?.albumId
        return row
    }

    // MARK: - Files

    private func audio(_ id: String) -> Reply {
        if id == Self.unavailableSongId {
            return .missing("This song is not available on the server right now.")
        }
        let seconds = DemoCatalog.allSongs.first { $0.id == id }?.durationSec ?? 180
        return Reply(type: "audio/wav", data: Self.silence(seconds: seconds))
    }

    /// An 8-bit mono WAV at 1 kHz: small, and long enough to pass as the song.
    private static func silence(seconds: Int) -> Data {
        let count = max(2, seconds) * 1000
        var data = Data("RIFF".utf8)
        data.append(little: UInt32(36 + count))
        data.append(Data("WAVEfmt ".utf8))
        data.append(little: UInt32(16))
        data.append(little: UInt16(1))
        data.append(little: UInt16(1))
        data.append(little: UInt32(1000))
        data.append(little: UInt32(1000))
        data.append(little: UInt16(1))
        data.append(little: UInt16(8))
        data.append(Data("data".utf8))
        data.append(little: UInt32(count))
        data.append(Data(repeating: 128, count: count))
        return data
    }

    private func cover(_ id: String, size: Int) -> Reply {
        let side = max(64, min(size, 640))
        let key = "\(id)-\(side)"
        if let known = state.current.covers[key] {
            return Reply(type: "image/bmp", data: known)
        }
        let image = Self.picture(id, side: side)
        state.withValue { $0.covers[key] = image }
        return Reply(type: "image/bmp", data: image)
    }

    /// A made-up cover: two colors running into each other and one round shape, chosen by the id.
    /// The shape is placed in shares of the side, so that every size shows the same picture.
    private static func picture(_ id: String, side: Int) -> Data {
        var seed: UInt64 = 1_469_598_103_934_665_603
        for byte in id.utf8 { seed = (seed ^ UInt64(byte)) &* 1_099_511_628_211 }
        let palette: [(Int, Int, Int)] = [
            (214, 93, 67), (238, 180, 88), (73, 122, 118), (41, 64, 102), (176, 74, 108),
            (116, 92, 160), (92, 141, 89), (33, 33, 46), (226, 214, 190), (60, 110, 170),
        ]
        func pick(_ shift: UInt64) -> Int { Int((seed >> shift) % UInt64(palette.count)) }
        let from = pick(0)
        var to = pick(8)
        if to == from { to = (from + 3) % palette.count }
        var spot = pick(16)
        if spot == from || spot == to { spot = 8 }
        let (a, b, c) = (palette[from], palette[to], palette[spot])
        func share(_ shift: UInt64) -> Double { Double((seed >> shift) % 1000) / 1000 }
        let centerX = Double(side) * (0.25 + share(24) / 2)
        let centerY = Double(side) * (0.25 + share(40) / 2)
        let radius = Double(side) * (0.2 + share(52) / 5)

        let rowBytes = (side * 3 + 3) / 4 * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * side)
        for y in 0..<side {
            for x in 0..<side {
                let step = x + y
                var red = a.0 + (b.0 - a.0) * step / (2 * side)
                var green = a.1 + (b.1 - a.1) * step / (2 * side)
                var blue = a.2 + (b.2 - a.2) * step / (2 * side)
                let dx = Double(x) + 0.5 - centerX
                let dy = Double(y) + 0.5 - centerY
                // How much of this pixel the shape covers, so that its edge is smooth.
                let covered = min(1, max(0, radius - (dx * dx + dy * dy).squareRoot() + 0.5))
                if covered > 0 {
                    red += Int(Double((red + c.0 * 3) / 4 - red) * covered)
                    green += Int(Double((green + c.1 * 3) / 4 - green) * covered)
                    blue += Int(Double((blue + c.2 * 3) / 4 - blue) * covered)
                }
                let offset = y * rowBytes + x * 3
                pixels[offset] = UInt8(blue)
                pixels[offset + 1] = UInt8(green)
                pixels[offset + 2] = UInt8(red)
            }
        }

        var data = Data("BM".utf8)
        data.append(little: UInt32(54 + pixels.count))
        data.append(little: UInt32(0))
        data.append(little: UInt32(54))
        data.append(little: UInt32(40))
        data.append(little: UInt32(side))
        data.append(little: UInt32(side))
        data.append(little: UInt16(1))
        data.append(little: UInt16(24))
        data.append(little: UInt32(0))
        data.append(little: UInt32(pixels.count))
        data.append(little: UInt32(2835))
        data.append(little: UInt32(2835))
        data.append(little: UInt32(0))
        data.append(little: UInt32(0))
        data.append(contentsOf: pixels)
        return data
    }
}

private extension Data {
    mutating func append(little value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

/// Downloads of demo songs are made on the spot; everything else goes to `live`.
public final class DemoDownloadTransport: DownloadTransport {
    private struct State {
        var handler: (@Sendable (DownloadEvent) -> Void)?
        var running: [String: Task<Void, Never>] = [:]
    }

    private let demo: DemoServer
    private let live: DownloadTransport
    private let delay: TimeInterval
    private let state = Locked(State())

    /// `delay` keeps a demo download on screen long enough to be seen.
    public init(demo: DemoServer, live: DownloadTransport, delay: TimeInterval = 1.5) {
        self.demo = demo
        self.live = live
        self.delay = delay
    }

    public func setEventHandler(_ handler: @escaping @Sendable (DownloadEvent) -> Void) {
        state.withValue { $0.handler = handler }
        live.setEventHandler(handler)
    }

    public func setStoreWaiter(_ wait: @escaping @Sendable () async -> Void) {
        live.setStoreWaiter(wait)
    }

    public func start(id: String, request: URLRequest) {
        guard demo.handles(request.url) else {
            live.start(id: id, request: request)
            return
        }
        let demo = self.demo
        let delay = self.delay
        state.withValue { state in
            state.running[id] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let reply = try? await demo.send(request) else { return }
                self?.deliver(id: id, data: reply.0, response: reply.1)
            }
        }
    }

    private func deliver(id: String, data: Data, response: HTTPURLResponse) {
        let handler = state.withValue { state -> (@Sendable (DownloadEvent) -> Void)? in
            guard state.running.removeValue(forKey: id) != nil else { return nil }
            return state.handler
        }
        guard let handler else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cadence-demo-\(UUID().uuidString)")
        do {
            try data.write(to: file)
        } catch {
            handler(.failed(id: id, message: "The song could not be saved.", transient: false))
            return
        }
        handler(.finished(
            id: id, file: file, statusCode: response.statusCode,
            contentType: response.value(forHTTPHeaderField: "Content-Type"), expectedBytes: Int64(data.count)
        ))
    }

    public func cancel(id: String) {
        state.withValue { $0.running.removeValue(forKey: id) }?.cancel()
        live.cancel(id: id)
    }

    public func activeIds() async -> [String] {
        let demoIds = Array(state.current.running.keys)
        return demoIds + (await live.activeIds())
    }
}
