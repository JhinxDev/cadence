import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CadenceCore

final class NetworkingTests: XCTestCase {
    private static let login = #"{"token":"fresh","username":"listener","expires_at":1,"capabilities":{"service":"cadence","version":"1","discovery_enabled":true,"full_discovery_streaming":true,"save_to_library_enabled":true,"lyrics_enabled":true,"subsonic_proxy_enabled":true}}"#
    private static let emptySearch = #"{"query":"q","suggestions":[],"top_tracks":[],"top_artists":[]}"#
    private let tricky = "Simon & Garfunkel + me=1 ?#"

    private func client(_ transport: FakeTransport, stored: UserAccount? = Samples.account) -> CadenceAPIClient {
        CadenceAPIClient(transport: transport, accountStore: MemoryAccountStore(stored))
    }

    /// Defect 9: "&" and friends must not break query strings.
    func testSpecialCharactersSurviveQueryStrings() async throws {
        let transport = FakeTransport { _ in .json(Self.emptySearch) }
        _ = try await client(transport).searchSuggest(account: Samples.account, query: tricky)

        let request = transport.requests[0]
        XCTAssertEqual(request.queryValues, ["q": tricky])
        let raw = request.url!.absoluteString
        XCTAssertTrue(raw.contains("%26"))
        XCTAssertTrue(raw.contains("%2B"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
    }

    func testLyricsAndSubsonicQueriesAreEscaped() async throws {
        let transport = FakeTransport { _ in .json(#"{"lines":[],"synced":false}"#) }
        var track = Track(id: "t", title: "Rock & Roll + 1", artist: "A&B", durationSec: 10)
        track.navidromeId = "t"
        _ = try? await client(transport).fetchLyrics(account: Samples.account, track: track)
        XCTAssertEqual(transport.requests[0].queryValues["title"], "Rock & Roll + 1")
        XCTAssertEqual(transport.requests[0].queryValues["artist"], "A&B")

        let url = try OpenSubsonicClient().buildURL(
            serverURL: "https://m.example.com/base", endpoint: "search3.view",
            username: "a&b+c", password: "pw", extra: ["query": tricky]
        )
        let values = URLRequest(url: url).queryValues
        XCTAssertEqual(values["u"], "a&b+c")
        XCTAssertEqual(values["query"], tricky)
        XCTAssertEqual(url.path, "/base/rest/search3.view")
        XCTAssertFalse(url.query!.contains("+"))
    }

    func testIdsAreOnePathSegment() {
        XCTAssertEqual(RequestBuilder.pathSegment("ext:deezer:1/2?x y"), "ext:deezer:1%2F2%3Fx%20y")
    }

    func testA401LogsInAgainAndRetriesOnce() async throws {
        let transport = FakeTransport { request in
            if request.url!.path == "/api/v1/auth/login" { return .json(Self.login) }
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh"
                ? .json(Self.emptySearch)
                : .json(#"{"detail":"expired"}"#, status: 401)
        }
        let store = MemoryAccountStore(Samples.account)
        let api = CadenceAPIClient(transport: transport, accountStore: store)
        _ = try await api.searchSuggest(account: Samples.account, query: "q")

        XCTAssertEqual(transport.paths, ["/api/v1/search/suggest", "/api/v1/auth/login", "/api/v1/search/suggest"])
        XCTAssertEqual(transport.requests[1].json["password"] as? String, "pw")
        XCTAssertEqual(store.loadAccount()?.bearerToken, "fresh")

        // A caller that still holds the old account value uses the new token straight away.
        _ = try await api.searchSuggest(account: Samples.account, query: "again")
        XCTAssertEqual(transport.paths.count, 4)
    }

    func testASecond401IsAnErrorNotALoop() async {
        let transport = FakeTransport { request in
            request.url!.path == "/api/v1/auth/login" ? .json(Self.login) : .json("{}", status: 401)
        }
        do {
            _ = try await client(transport).searchSuggest(account: Samples.account, query: "q")
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CadenceAPIError, .unauthorized)
        }
        XCTAssertEqual(transport.paths.count, 3)
    }

    func testASignedOutAccountIsNotLoggedBackIn() async {
        let transport = FakeTransport { _ in .json("{}", status: 401) }
        _ = try? await client(transport, stored: nil).searchSuggest(account: Samples.account, query: "q")
        XCTAssertEqual(transport.paths, ["/api/v1/search/suggest"])
    }

    func testErrorsCarryTheServersCode() async {
        let transport = FakeTransport { _ in .json(#"{"detail":"Offline","code":"library_offline"}"#, status: 503) }
        do {
            _ = try await client(transport).searchSuggest(account: Samples.account, query: "q")
            XCTFail("Expected an error")
        } catch {
            let typed = error as? CadenceAPIError
            XCTAssertEqual(typed?.code, "library_offline")
            XCTAssertEqual(typed?.statusCode, 503)
            XCTAssertEqual(typed?.errorDescription, "Offline")
            XCTAssertEqual(typed?.isTransient, true)
        }
    }

    func testNetworkErrorsAreTyped() async {
        let transport = FakeTransport { _ in .failure(.notConnectedToInternet) }
        do {
            _ = try await client(transport).searchSuggest(account: Samples.account, query: "q")
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CadenceAPIError, .offline)
        }
    }

    func testOptionalFeaturesAreSkippedWithoutTouchingTheNetwork() async throws {
        let transport = FakeTransport()
        let api = client(transport)
        let none = ServerCapabilities()
        let account = Samples.account
        let releases = try await api.fetchReleases(account: account, capabilities: none)
        let detail = try await api.fetchAlbumDetail(account: account, capabilities: none, albumId: "1")
        let profile = try await api.fetchArtistProfile(account: account, capabilities: none, name: "A")
        let feedback = try await api.fetchFeedback(account: account, capabilities: none)
        let blocked = try await api.block(account: account, capabilities: none, artist: "A")
        let created = try await api.createPlaylist(account: account, capabilities: none, name: "P", trackIds: [])
        let stats = try await api.fetchStats(account: account, capabilities: none, range: StatsRange.allCases[0])
        let state = try await api.fetchPlaybackState(account: account, capabilities: none)
        let batch = try await api.sendEvents(account: account, capabilities: none, events: [], device: "d")

        XCTAssertNil(releases)
        XCTAssertNil(detail)
        XCTAssertNil(profile)
        XCTAssertNil(feedback)
        XCTAssertNil(blocked)
        XCTAssertNil(created)
        XCTAssertNil(stats)
        XCTAssertNil(state)
        XCTAssertNil(batch)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testNavidromeNeverCallsTheCompanionRoutes() async throws {
        let transport = FakeTransport { _ in
            .json(#"{"subsonic-response":{"status":"ok","playlist":{"id":"p1"}}}"#)
        }
        let service = MusicService(
            account: Samples.navidrome,
            capabilities: .standaloneSubsonic,
            api: client(transport),
            subsonic: OpenSubsonicClient(transport: transport)
        )
        let releases = try await service.releases()
        XCTAssertNil(releases)
        let change = try await service.createPlaylist(
            name: "Road & Trip", tracks: Samples.tracks("a", "b", "ext:deezer:1")
        )

        XCTAssertEqual(change.playlistId, "p1")
        XCTAssertEqual(change.added, 2)
        XCTAssertEqual(change.failed, ["ext:deezer:1"])
        let request = transport.requests[0]
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url!.path, "/rest/createPlaylist.view")
        let body = String(decoding: request.httpBody!, as: UTF8.self)
        XCTAssertTrue(body.contains("name=Road%20%26%20Trip"))
        XCTAssertTrue(body.contains("songId=a&songId=b"))
        XCTAssertFalse(transport.paths.contains { $0.hasPrefix("/api/v1") })
    }

    /// Defect 15: paging and sorting.
    func testAlbumsArePaged() async throws {
        let transport = FakeTransport { _ in
            .json(#"{"subsonic-response":{"status":"ok","albumList2":{"album":[{"id":"1","name":"A","artist":"X"},{"id":"2","name":"B","artist":"X"}]}}}"#)
        }
        let subsonic = OpenSubsonicClient(transport: transport)
        let page = try await subsonic.fetchAlbums(account: Samples.navidrome, sort: .name, offset: 40, size: 2)

        XCTAssertEqual(page.items.map(\.id), ["1", "2"])
        XCTAssertEqual(page.nextOffset, 42)
        XCTAssertEqual(transport.requests[0].queryValues["offset"], "40")
        XCTAssertEqual(transport.requests[0].queryValues["type"], "alphabeticalByName")

        let last = try await subsonic.fetchAlbums(account: Samples.navidrome, sort: .genre("R&B"), size: 3)
        XCTAssertNil(last.nextOffset)
        XCTAssertEqual(transport.requests[1].queryValues["genre"], "R&B")
    }

    func testSortedSongsAreLoadedOnceAndPaged() async throws {
        let transport = FakeTransport { _ in
            .json(#"{"subsonic-response":{"status":"ok","searchResult3":{"song":[{"id":"2","title":"Beta","artist":"X"},{"id":"1","title":"Alpha","artist":"X"},{"id":"3","title":"Gamma","artist":"X"}]}}}"#)
        }
        let subsonic = OpenSubsonicClient(transport: transport)
        let first = try await subsonic.fetchSongs(account: Samples.navidrome, sort: .title, offset: 0, size: 2)
        let second = try await subsonic.fetchSongs(account: Samples.navidrome, sort: .title, offset: 2, size: 2)

        XCTAssertEqual(first.items.map(\.title), ["Alpha", "Beta"])
        XCTAssertEqual(first.nextOffset, 2)
        XCTAssertEqual(second.items.map(\.title), ["Gamma"])
        XCTAssertNil(second.nextOffset)
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testStreamProblemsAreRecognised() {
        func classify(_ status: Int, _ type: String? = "application/json", _ body: String = "{}") -> StreamProblem {
            StreamProblem.classify(status: status, contentType: type, body: Data(body.utf8))
        }
        XCTAssertEqual(classify(401), .unauthorized)
        XCTAssertEqual(classify(404, nil, #"{"detail":"gone","code":"track_unavailable"}"#), .trackUnavailable("gone"))
        XCTAssertEqual(
            classify(502, nil, #"{"detail":"x","code":"library_offline"}"#),
            .serverUnavailable("Your music library is offline.")
        )
        XCTAssertEqual(classify(206, "audio/mpeg", "ID3"), .playable)
        XCTAssertEqual(
            classify(200, "application/json", #"{"subsonic-response":{"status":"failed","error":{"code":40,"message":"Wrong password"}}}"#),
            .unauthorized
        )
        XCTAssertEqual(
            classify(200, "application/json", #"{"subsonic-response":{"status":"failed","error":{"code":70,"message":"Not found"}}}"#),
            .trackUnavailable("Not found")
        )
    }

    /// Defect 13: repeated unsynced lines need their own ids.
    func testRepeatedLyricLinesHaveUniqueIds() throws {
        let json = #"{"lines":[{"text":"la"},{"text":"la"},{"text":"la"}],"synced":false}"#
        let lyrics = try JSONDecoder().decode(LyricsResult.self, from: Data(json.utf8))
        XCTAssertEqual(Set(lyrics.lines.map(\.id)).count, 3)
    }

    func testCompanionModelsDecode() throws {
        let capabilities = try JSONDecoder().decode(
            ServerCapabilities.self,
            from: Data(#"{"service":"cadence","version":"0.6.0","features":["events_batch","loudness","later"]}"#.utf8)
        )
        XCTAssertTrue(capabilities.has(.eventsBatch))
        XCTAssertTrue(capabilities.has(.loudness))
        XCTAssertFalse(capabilities.has(.playlists))

        let track = try JSONDecoder().decode(
            Track.self, from: Data(#"{"id":"1","title":"T","artist":"A","gain_db":-4.5,"duration_sec":201.7}"#.utf8)
        )
        XCTAssertEqual(track.gainDb, -4.5)
        XCTAssertEqual(track.durationSec, 202)
    }

    /// Reordering replaces the whole list, so the order and every entry must arrive intact.
    func testNavidromePlaylistEditingGoesThroughRest() async throws {
        let transport = FakeTransport { request in
            let list = #"{"id":"p1","entry":[{"id":"a","title":"A"},{"id":"b","title":"B"}]}"#
            return .json(request.url!.path.hasSuffix("getPlaylist.view")
                ? #"{"subsonic-response":{"status":"ok","playlist":\#(list)}}"#
                : #"{"subsonic-response":{"status":"ok"}}"#)
        }
        let client = OpenSubsonicClient(transport: transport)
        let account = Samples.navidrome
        func sent(_ name: String) -> [String] {
            let request = transport.requests.last!
            var parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            var items = parts.queryItems ?? []
            if let body = request.httpBody {
                parts.percentEncodedQuery = String(decoding: body, as: UTF8.self)
                items += parts.queryItems ?? []
            }
            return items.filter { $0.name == name }.compactMap(\.value)
        }

        let change = try await client.addToPlaylist(account: account, playlistId: "p1", songIds: ["b", "c", "c", "ext:x"])
        XCTAssertEqual(change.added, 1)
        XCTAssertEqual(change.alreadyThere, 2)
        XCTAssertEqual(change.failed, ["ext:x"])
        XCTAssertEqual(sent("songIdToAdd"), ["c"])

        try await client.reorderPlaylist(account: account, playlistId: "p1", songIds: ["b", "a", "b"])
        XCTAssertEqual(transport.requests.last?.url?.path, "/rest/createPlaylist.view")
        XCTAssertEqual(sent("playlistId"), ["p1"])
        XCTAssertEqual(sent("songId"), ["b", "a", "b"])

        try await client.removeFromPlaylist(account: account, playlistId: "p1", songIndexes: [0, 2])
        XCTAssertEqual(sent("songIndexToRemove"), ["0", "2"])

        try await client.renamePlaylist(account: account, playlistId: "p1", name: "Rock & Roll + more")
        XCTAssertEqual(sent("name"), ["Rock & Roll + more"])

        let before = transport.requests.count
        try await client.reorderPlaylist(account: account, playlistId: "p1", songIds: [])
        XCTAssertEqual(transport.requests.count, before, "An empty order never empties the list")

        try await client.deletePlaylist(account: account, playlistId: "p1")
        XCTAssertEqual(transport.requests.last?.url?.path, "/rest/deletePlaylist.view")
        XCTAssertEqual(sent("id"), ["p1"])
    }
}
