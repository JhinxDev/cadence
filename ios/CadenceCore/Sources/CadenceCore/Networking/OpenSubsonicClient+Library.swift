import Foundation

/// Listings that Subsonic only returns whole, cached briefly so paging does not refetch them.
struct ListingCache: Sendable {
    static let lifetime: TimeInterval = 300

    private var songs: [String: (at: Date, list: [Track])] = [:]
    private var artists: [String: (at: Date, list: [ArtistCard])] = [:]

    func songs(_ key: String) -> [Track]? {
        songs[key].flatMap { Date().timeIntervalSince($0.at) < Self.lifetime ? $0.list : nil }
    }

    func artists(_ key: String) -> [ArtistCard]? {
        artists[key].flatMap { Date().timeIntervalSince($0.at) < Self.lifetime ? $0.list : nil }
    }

    mutating func store(songs list: [Track], key: String) {
        songs[key] = (Date(), list)
    }

    mutating func store(artists list: [ArtistCard], key: String) {
        artists[key] = (Date(), list)
    }

    mutating func clear() {
        songs = [:]
        artists = [:]
    }
}

public enum SongSorter {
    public static func sorted(_ tracks: [Track], by sort: SongSort) -> [Track] {
        func text(_ a: String, _ b: String) -> ComparisonResult { a.localizedStandardCompare(b) }
        func albumOrder(_ a: Track, _ b: Track) -> Bool {
            let album = text(a.album, b.album)
            if album != .orderedSame { return album == .orderedAscending }
            if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
            if (a.trackNumber ?? 0) != (b.trackNumber ?? 0) { return (a.trackNumber ?? 0) < (b.trackNumber ?? 0) }
            return text(a.title, b.title) == .orderedAscending
        }
        switch sort {
        case .title:
            return tracks.sorted { text($0.title, $1.title) == .orderedAscending }
        case .artist:
            return tracks.sorted {
                let artist = text($0.artist, $1.artist)
                return artist == .orderedSame ? albumOrder($0, $1) : artist == .orderedAscending
            }
        case .album:
            return tracks.sorted(by: albumOrder)
        case .recentlyAdded:
            return tracks.sorted { ($0.addedAt ?? "") > ($1.addedAt ?? "") }
        case .mostPlayed:
            return tracks.sorted { ($0.playCount ?? 0) > ($1.playCount ?? 0) }
        case .year:
            return tracks.sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        case .duration:
            return tracks.sorted { $0.durationSec < $1.durationSec }
        case .libraryOrder, .random, .starred, .genre:
            return tracks
        }
    }
}

extension OpenSubsonicClient {
    /// Forget cached listings, after a sign-out or a library change.
    public func clearCachedListings() {
        listings.withValue { $0.clear() }
    }

    // MARK: - Paged browsing

    public func fetchAlbums(
        account: UserAccount,
        sort: AlbumSort,
        offset: Int = 0,
        size: Int = 50
    ) async throws -> Page<AlbumCard> {
        let size = max(1, min(size, 500))
        var extra: [String: String] = [:]
        let type: String
        switch sort {
        case .recentlyAdded: type = "newest"
        case .recentlyPlayed: type = "recent"
        case .mostPlayed: type = "frequent"
        case .name: type = "alphabeticalByName"
        case .artist: type = "alphabeticalByArtist"
        case .random: type = "random"
        case .starred: type = "starred"
        case .topRated: type = "highest"
        case .year(let ascending):
            type = "byYear"
            extra["fromYear"] = ascending ? "0" : "9999"
            extra["toYear"] = ascending ? "9999" : "0"
        case .genre(let genre):
            type = "byGenre"
            extra["genre"] = genre
        }
        let items = try await fetchAlbums(account: account, type: type, size: size, offset: offset, extra: extra)
        return Page(items: items, nextOffset: items.count == size ? offset + items.count : nil)
    }

    public func fetchArtists(
        account: UserAccount,
        sort: ArtistSort,
        offset: Int = 0,
        size: Int = 100
    ) async throws -> Page<ArtistCard> {
        let key = account.accountKey
        var all = offset > 0 ? listings.current.artists(key) : nil
        if all == nil {
            let fetched = try await fetchArtists(account: account)
            listings.withValue { $0.store(artists: fetched, key: key) }
            all = fetched
        }
        var list = all ?? []
        switch sort {
        case .name:
            list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .albumCount:
            // The reason line starts with the album count ("12 albums in library").
            func count(_ card: ArtistCard) -> Int { Int(card.reason.prefix { $0.isNumber }) ?? 0 }
            list.sort { count($0) > count($1) }
        }
        return Page.slice(list, offset: offset, size: size)
    }

    public func fetchArtistAlbums(
        account: UserAccount,
        artistId: String,
        sort: ArtistAlbumSort = .newestFirst,
        offset: Int = 0,
        size: Int = 100
    ) async throws -> Page<AlbumCard> {
        let sub = try await call(account: account, endpoint: "getArtist.view", extra: ["id": artistId])
        let rows = parseObjectList((sub["artist"] as? [String: Any])?["album"])
        var albums = rows.compactMap { parseAlbum($0, account: account) }
        switch sort {
        case .newestFirst: albums.sort { ($0.year ?? 0) > ($1.year ?? 0) }
        case .oldestFirst: albums.sort { ($0.year ?? 9999) < ($1.year ?? 9999) }
        case .name: albums.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return Page.slice(albums, offset: offset, size: size)
    }

    public func fetchArtistSongs(
        account: UserAccount,
        artistId: String,
        sort: SongSort = .album,
        offset: Int = 0,
        size: Int = 200
    ) async throws -> Page<Track> {
        let key = "\(account.accountKey)|artist|\(artistId)"
        var all = listings.current.songs(key)
        if all == nil {
            let albums = try await fetchArtistAlbums(account: account, artistId: artistId, size: 10_000).items
            var collected: [Track] = []
            for start in stride(from: 0, to: albums.count, by: 4) {
                let batch = Array(albums[start..<min(start + 4, albums.count)])
                let parts = try await withThrowingTaskGroup(of: (Int, [Track]).self) { group in
                    for (index, album) in batch.enumerated() {
                        group.addTask { [self] in
                            (index, try await fetchAlbumTracks(account: account, albumId: album.id))
                        }
                    }
                    var parts: [Int: [Track]] = [:]
                    for try await (index, tracks) in group { parts[index] = tracks }
                    return parts
                }
                for index in batch.indices { collected += parts[index] ?? [] }
            }
            let complete = Self.deduplicateTracks(collected)
            listings.withValue { $0.store(songs: complete, key: key) }
            all = complete
        }
        return Page.slice(SongSorter.sorted(all ?? [], by: sort), offset: offset, size: size)
    }

    /// Every song in the library. Subsonic can only page its own order, random, genre and starred
    /// songs; the other orders load the whole list once and sort it here.
    public func fetchSongs(
        account: UserAccount,
        sort: SongSort = .libraryOrder,
        offset: Int = 0,
        size: Int = 100
    ) async throws -> Page<Track> {
        let size = max(1, min(size, 500))
        switch sort {
        case .libraryOrder:
            let items = try await searchSongs(account: account, offset: offset, size: size)
            return Page(items: items, nextOffset: items.count == size ? offset + items.count : nil)
        case .random:
            let items = try await fetchRandomSongs(account: account, size: size)
            return Page(items: items, nextOffset: items.isEmpty ? nil : offset + items.count)
        case .genre(let genre):
            let sub = try await call(
                account: account,
                endpoint: "getSongsByGenre.view",
                extra: ["genre": genre, "count": "\(size)", "offset": "\(max(0, offset))"]
            )
            let rows = parseObjectList((sub["songsByGenre"] as? [String: Any])?["song"])
            let items = rows.compactMap { parseSong($0, account: account) }
            return Page(items: items, nextOffset: rows.count == size ? offset + rows.count : nil)
        case .starred:
            return Page.slice(try await fetchStarredTracks(account: account), offset: offset, size: size)
        case .title, .artist, .album, .recentlyAdded, .mostPlayed, .year, .duration:
            let key = "\(account.accountKey)|all"
            var all = listings.current.songs(key)
            if all == nil {
                var collected: [Track] = []
                while collected.count < 100_000 {
                    let batch = try await searchSongs(account: account, offset: collected.count, size: 500)
                    collected += batch
                    if batch.count < 500 { break }
                }
                listings.withValue { $0.store(songs: collected, key: key) }
                all = collected
            }
            return Page.slice(SongSorter.sorted(all ?? [], by: sort), offset: offset, size: size)
        }
    }

    private func searchSongs(account: UserAccount, offset: Int, size: Int) async throws -> [Track] {
        let sub = try await call(
            account: account,
            endpoint: "search3.view",
            extra: [
                "query": "",
                "songCount": "\(size)",
                "songOffset": "\(max(0, offset))",
                "albumCount": "0",
                "artistCount": "0",
            ]
        )
        let rows = parseObjectList((sub["searchResult3"] as? [String: Any])?["song"])
        return rows.compactMap { parseSong($0, account: account) }
    }

    // MARK: - Playlists through /rest

    private func songItems(_ name: String, _ ids: [String]) -> [URLQueryItem] {
        ids.map { URLQueryItem(name: name, value: $0) }
    }

    /// Ids of discovery tracks cannot be in a Navidrome playlist; they are reported as failed.
    public func createPlaylist(account: UserAccount, name: String, songIds: [String]) async throws -> PlaylistChange {
        let failed = songIds.filter { $0.hasPrefix("ext:") }
        let ids = songIds.filter { !$0.hasPrefix("ext:") }
        let sub = try await call(
            account: account,
            endpoint: "createPlaylist.view",
            items: [URLQueryItem(name: "name", value: name)] + songItems("songId", ids),
            asForm: true
        )
        var playlistId = (sub["playlist"] as? [String: Any]).flatMap { parseId($0["id"]) }
        if playlistId == nil {
            // Older servers answer with an empty body.
            let named = try await fetchPlaylists(account: account).filter { $0.name == name }
            // The newest comes first when the server dates them, and last when it does not.
            playlistId = (named.first { $0.changedAt != nil } ?? named.last)?.id
        }
        return PlaylistChange(playlistId: playlistId ?? "", added: ids.count, failed: failed)
    }

    public func addToPlaylist(account: UserAccount, playlistId: String, songIds: [String]) async throws -> PlaylistChange {
        let failed = songIds.filter { $0.hasPrefix("ext:") }
        var present = Set(try await fetchPlaylistTracks(account: account, playlistId: playlistId).map(\.id))
        var fresh: [String] = []
        var alreadyThere = 0
        for id in songIds where !id.hasPrefix("ext:") {
            if present.insert(id).inserted {
                fresh.append(id)
            } else {
                alreadyThere += 1
            }
        }
        if !fresh.isEmpty {
            _ = try await call(
                account: account,
                endpoint: "updatePlaylist.view",
                items: [URLQueryItem(name: "playlistId", value: playlistId)] + songItems("songIdToAdd", fresh),
                asForm: true
            )
        }
        return PlaylistChange(playlistId: playlistId, added: fresh.count, alreadyThere: alreadyThere, failed: failed)
    }

    public func renamePlaylist(account: UserAccount, playlistId: String, name: String) async throws {
        _ = try await call(
            account: account,
            endpoint: "updatePlaylist.view",
            extra: ["playlistId": playlistId, "name": name]
        )
    }

    /// Replaces the playlist's songs with the same songs in the new order. An empty list is
    /// ignored; use `removeFromPlaylist` to take songs out.
    public func reorderPlaylist(account: UserAccount, playlistId: String, songIds: [String]) async throws {
        guard !songIds.isEmpty else { return }
        _ = try await call(
            account: account,
            endpoint: "createPlaylist.view",
            items: [URLQueryItem(name: "playlistId", value: playlistId)] + songItems("songId", songIds),
            asForm: true
        )
    }

    public func removeFromPlaylist(account: UserAccount, playlistId: String, songIndexes: [Int]) async throws {
        guard !songIndexes.isEmpty else { return }
        _ = try await call(
            account: account,
            endpoint: "updatePlaylist.view",
            items: [URLQueryItem(name: "playlistId", value: playlistId)]
                + songIndexes.map { URLQueryItem(name: "songIndexToRemove", value: "\($0)") },
            asForm: true
        )
    }

    public func deletePlaylist(account: UserAccount, playlistId: String) async throws {
        _ = try await call(account: account, endpoint: "deletePlaylist.view", extra: ["id": playlistId])
    }
}
