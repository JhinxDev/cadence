import XCTest
@testable import CadenceCore

/// Likes, artist songs and playlist order, with and without the Cadence server.
final class LibraryFeatureTests: XCTestCase {
    private func service(
        _ transport: FakeTransport,
        account: UserAccount = Samples.account,
        features: ServerFeature...
    ) -> MusicService {
        MusicService(
            account: account,
            capabilities: ServerCapabilities(features: features.map(\.rawValue)),
            api: CadenceAPIClient(transport: transport, accountStore: MemoryAccountStore(account)),
            subsonic: OpenSubsonicClient(transport: transport)
        )
    }

    private static func subsonic(_ content: String) -> Reply {
        .json(#"{"subsonic-response":{"status":"ok","version":"1.16.1",\#(content)}}"#)
    }

    private func paths(_ transport: FakeTransport) -> [String] {
        transport.paths.map { $0.replacingOccurrences(of: ".view", with: "") }
    }

    // MARK: - Likes

    func testLikesFromTheServerComeNewestFirst() async throws {
        let transport = FakeTransport { _ in
            .json("""
            {"songs": [
              {"id": "old", "title": "Old", "artist": "A", "liked_at": 100},
              {"id": "unknown", "title": "Unknown", "artist": "A", "liked_at": null},
              {"id": "ext:deezer:1", "title": "New", "artist": "B", "liked_at": 300, "in_library": false}
            ], "albums": [
              {"id": "al1", "title": "One", "artist": "A", "song_count": 3, "in_library": true, "liked_at": 200},
              {"id": "ext:deezer-album:2", "title": "Two", "artist": "B", "year": 2025,
               "in_library": false, "liked_at": 400},
              {"id": "al3", "title": "Three", "artist": "C", "liked_at": null}
            ]}
            """)
        }

        let likes = try await service(transport, features: .likes).likes()

        XCTAssertEqual(likes.songs.map(\.id), ["ext:deezer:1", "old", "unknown"])
        XCTAssertTrue(likes.songs.allSatisfy(\.isStarred))
        XCTAssertEqual(likes.songs[0].likedAt, 300)
        XCTAssertEqual(likes.albums.map(\.id), ["ext:deezer-album:2", "al1", "al3"])
        XCTAssertTrue(likes.albums.allSatisfy(\.isLiked))
        XCTAssertEqual(likes.albums.map(\.inLibrary), [false, true, true])
        XCTAssertEqual(paths(transport), ["/api/v1/library/likes"])
    }

    func testNavidromeGivesLikedSongsAndAlbumsNewestFirst() async throws {
        let transport = FakeTransport { _ in
            Self.subsonic("""
            "starred2": {
              "song": [
                {"id": "s1", "title": "Older", "starred": "2026-01-01T10:00:00.123456789Z"},
                {"id": "s2", "title": "Newer", "starred": "2026-03-01T12:00:00+02:00"}
              ],
              "album": [
                {"id": "a1", "name": "Older album", "starred": "2025-05-01T00:00:00Z"},
                {"id": "a2", "name": "Newer album", "starred": "2026-05-01T00:00:00.5Z"}
              ]
            }
            """)
        }

        let likes = try await service(transport, account: Samples.navidrome).likes()

        XCTAssertEqual(likes.songs.map(\.id), ["s2", "s1"])
        XCTAssertEqual(likes.songs[1].likedAt, 1_767_261_600)
        XCTAssertEqual(likes.albums.map(\.id), ["a2", "a1"])
        XCTAssertTrue(likes.albums.allSatisfy(\.isLiked))
        XCTAssertFalse(transport.paths.contains { $0.hasPrefix("/api/v1") })
    }

    func testAnAlbumIsLikedOnTheServerWhenItKeepsLikes() async throws {
        let transport = FakeTransport()

        try await service(transport, features: .likes).setLiked(album: "ext:deezer-album:7", liked: true)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.path, "/api/v1/library/star-album")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.json["album_id"] as? String, "ext:deezer-album:7")
        XCTAssertEqual(request.json["starred"] as? Bool, true)
    }

    func testAnAlbumIsStarredInNavidromeOtherwise() async throws {
        let transport = FakeTransport { _ in Self.subsonic(#""ok": true"#) }
        let music = service(transport, account: Samples.navidrome)

        try await music.setLiked(album: "al1", liked: true)
        try await music.setLiked(album: "al1", liked: false)

        XCTAssertEqual(paths(transport), ["/rest/star", "/rest/unstar"])
        XCTAssertEqual(transport.requests.map { $0.queryValues["albumId"] }, ["al1", "al1"])
        XCTAssertNil(transport.requests[0].queryValues["id"])

        do {
            try await music.setLiked(album: "ext:deezer-album:7", liked: true)
            XCTFail("Navidrome does not know catalog albums")
        } catch {
            XCTAssertTrue(error is AlbumNotInLibrary)
        }
        XCTAssertEqual(transport.requests.count, 2)
    }

    private static let album = """
    "album": {"id": "al1", "name": "One", "starred": "2026-01-01T00:00:00Z",
              "song": [{"id": "s1", "title": "Song", "album": "One"}]}
    """

    func testAnAlbumPageSaysWhetherItIsLiked() async throws {
        let server = FakeTransport { _ in .json(#"{"id": "al1", "title": "One", "is_starred": true}"#) }
        let withLikes = try await service(server, features: .releases, .likes).albumDetail(id: "al1")
        XCTAssertEqual(withLikes?.isStarred, true)
        XCTAssertEqual(paths(server), ["/api/v1/albums/al1"])

        // An older server does not say, so Navidrome is asked.
        let older = FakeTransport { request in
            request.url!.path.hasPrefix("/rest")
                ? Self.subsonic(Self.album) : .json(#"{"id": "al1", "title": "One"}"#)
        }
        let olderDetail = try await service(older, features: .releases).albumDetail(id: "al1")
        XCTAssertEqual(olderDetail?.isStarred, true)

        let plain = FakeTransport { _ in Self.subsonic(Self.album) }
        let plainDetail = try await service(plain, account: Samples.navidrome).albumDetail(id: "al1")
        XCTAssertEqual(plainDetail?.isStarred, true)
        XCTAssertEqual(plainDetail?.tracks.map(\.id), ["s1"])
    }

    // MARK: - Artist songs

    private static func songs(_ count: Int, complete: Bool) -> Reply {
        let list = (1...count).map { #"{"id": "t\#($0)", "title": "T", "artist": "A"}"# }.joined(separator: ",")
        return .json(#"{"name": "A", "songs": [\#(list)], "total": \#(count), "complete": \#(complete)}"#)
    }

    private func read(_ music: MusicService, waits: Locked<[TimeInterval]>) async throws -> [ArtistSongs] {
        var music = music
        music.wait = { seconds in waits.withValue { $0.append(seconds) } }
        var pages: [ArtistSongs] = []
        for try await page in music.artistSongs("A") { pages.append(page) }
        return pages
    }

    private func answers(_ replies: [Reply]) -> FakeTransport {
        let left = Locked(replies)
        return FakeTransport { _ in
            left.withValue { $0.count > 1 ? $0.removeFirst() : $0[0] }
        }
    }

    func testALongDiscographyArrivesInGrowingLists() async throws {
        let transport = answers([
            Self.songs(1, complete: false), Self.songs(3, complete: false), Self.songs(4, complete: true),
        ])
        let waits = Locked<[TimeInterval]>([])

        let pages = try await read(service(transport, features: .artistSongs), waits: waits)

        XCTAssertEqual(pages.map(\.songs.count), [1, 3, 4])
        XCTAssertEqual(pages.map(\.complete), [false, false, true])
        XCTAssertEqual(waits.current, [3, 3])
        XCTAssertEqual(transport.requests.first?.queryValues["name"], "A")
    }

    func testAnEndlessDiscographyIsAskedForFiveMoreTimes() async throws {
        let transport = answers([Self.songs(2, complete: false)])

        let pages = try await read(service(transport, features: .artistSongs), waits: Locked([]))

        XCTAssertEqual(transport.requests.count, 6)
        XCTAssertEqual(pages.count, 6)
    }

    func testWhatIsShownStaysWhenALaterRequestFails() async throws {
        let transport = answers([Self.songs(2, complete: false), .failure(.timedOut)])

        let pages = try await read(service(transport, features: .artistSongs), waits: Locked([]))

        XCTAssertEqual(pages.map(\.songs.count), [2])
    }

    func testOneFailedRequestDoesNotEndTheList() async throws {
        let transport = answers([
            Self.songs(2, complete: false), .failure(.timedOut), Self.songs(5, complete: true),
        ])

        let pages = try await read(service(transport, features: .artistSongs), waits: Locked([]))

        XCTAssertEqual(pages.map(\.songs.count), [2, 5])
        XCTAssertEqual(pages.last?.complete, true)
    }

    func testNavidromeGivesEveryAlbumOfTheArtistPopularFirst() async throws {
        let transport = FakeTransport { request in
            switch request.url!.path.replacingOccurrences(of: ".view", with: "") {
            case "/rest/search3":
                return Self.subsonic(#""searchResult3": {"artist": [{"id": "ar1", "name": "Á"}]}"#)
            case "/rest/getArtist":
                return Self.subsonic(#""artist": {"album": [{"id": "al1", "name": "One"}, {"id": "al2", "name": "Two"}]}"#)
            default:
                let first = request.queryValues["id"] == "al1"
                return Self.subsonic(first
                    ? #""album": {"song": [{"id": "quiet", "title": "Q"}, {"id": "hit", "title": "H", "playCount": 9}]}"#
                    : #""album": {"song": [{"id": "liked", "title": "L", "playCount": 4}, {"id": "new", "title": "N", "year": 2026}]}"#)
            }
        }

        let pages = try await read(service(transport, account: Samples.navidrome), waits: Locked([]))

        XCTAssertEqual(pages.map { $0.songs.map(\.id) }, [["hit", "liked", "new", "quiet"]])
        XCTAssertEqual(pages.first?.complete, true)
        XCTAssertFalse(transport.paths.contains { $0.hasPrefix("/api/v1") })
    }

    // MARK: - Playlists

    func testPlaylistsAreInTheOrderOfTheirLastChange() async throws {
        let transport = FakeTransport { _ in
            Self.subsonic("""
            "playlists": {"playlist": [
              {"id": "undated", "name": "U"},
              {"id": "made", "name": "M", "created": "2026-04-01T00:00:00Z"},
              {"id": "stale", "name": "S", "changed": "2026-01-01T00:00:00Z", "created": "2026-06-01T00:00:00Z"},
              {"id": "fresh", "name": "F", "changed": "2026-05-01T00:00:00.5Z"}
            ]}
            """)
        }

        let lists = try await service(transport, account: Samples.navidrome).playlists()

        XCTAssertEqual(lists.map(\.id), ["fresh", "made", "stale", "undated"])
        XCTAssertEqual(lists.first?.changedAt, ISODate.parse("2026-05-01T00:00:00Z"))
        XCTAssertNil(lists.last?.changedAt)
    }

    // MARK: - What older servers and caches leave out

    func testOlderAnswersAndCachesStillLoad() throws {
        let decoder = JSONDecoder()
        let track = try decoder.decode(Track.self, from: Data(#"{"id": "t", "title": "T", "artist": "A"}"#.utf8))
        XCTAssertNil(track.likedAt)
        let album = try decoder.decode(AlbumCard.self, from: Data(#"{"id": "a", "title": "T", "artist": "A"}"#.utf8))
        XCTAssertFalse(album.isLiked)
        XCTAssertTrue(album.inLibrary)
        let detail = try decoder.decode(AlbumDetail.self, from: Data(#"{"id": "a", "title": "T"}"#.utf8))
        XCTAssertFalse(detail.isStarred)
        let list = try decoder.decode(PlaylistSummary.self, from: Data("""
        {"id": "p", "name": "P", "songCount": 1, "durationSec": 2}
        """.utf8))
        XCTAssertNil(list.changedAt)
        // A cache of an earlier version is one of today's without the liked albums.
        let today = ContentCacheSnapshot(
            accountKey: "k", capabilities: ServerCapabilities(), homeFeedsByMood: [:], playlists: [],
            albums: [], artists: [], starredTracks: []
        )
        var earlier = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(today)) as? [String: Any]
        )
        earlier["likedAlbums"] = nil
        let cache = try decoder.decode(
            ContentCacheSnapshot.self, from: JSONSerialization.data(withJSONObject: earlier)
        )
        XCTAssertEqual(cache.likedAlbums, [])
    }

    func testLikedAlbumsAndDiscoveryMixesSurviveTheCache() throws {
        let file = Samples.directory().appendingPathComponent("content.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = ContentCacheStore(fileURL: file)
        let liked = AlbumCard(id: "a", title: "T", artist: "A", isLiked: true, likedAt: 5, inLibrary: false)

        store.save(ContentCacheSnapshot(
            accountKey: Samples.account.accountKey, capabilities: ServerCapabilities(),
            homeFeedsByMood: ["All": DemoCatalog.homeFeed], playlists: [], albums: [], artists: [],
            starredTracks: [], likedAlbums: [liked]
        ))

        let loaded = try XCTUnwrap(store.load(for: Samples.account))
        XCTAssertEqual(loaded.likedAlbums, [liked])
        XCTAssertEqual(loaded.homeFeedsByMood["All"]?.madeForYou.first?.kind, "discovery")
    }
}
