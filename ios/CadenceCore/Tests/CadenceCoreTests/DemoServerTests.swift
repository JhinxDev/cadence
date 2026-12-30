import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CadenceCore

/// The demo stands in for a server in the app's UI tests, so it has to answer like one.
@MainActor
final class DemoServerTests: XCTestCase {
    /// Remembers which paths were asked for.
    private final class Recorder: HTTPTransport {
        private let server = DemoServer()
        private let seen = Locked<[String]>([])

        var paths: [String] { seen.current }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            seen.withValue { $0.append(request.url?.path ?? "") }
            return try await server.send(request)
        }
    }

    private func makeServices(_ transport: HTTPTransport, downloads: DownloadTransport = FakeDownloadTransport())
        -> CadenceServices {
        CadenceServices(
            transport: transport,
            accounts: MemoryAccountStore(),
            downloadTransport: downloads,
            network: NetworkStatusCenter(),
            storageRoot: Samples.directory(),
            deviceName: "Test iPhone",
            defaults: UserDefaults(suiteName: "cadence-demo-\(UUID().uuidString)")!
        )
    }

    func testACoverIsTheSamePictureAtEverySize() async throws {
        let server = DemoServer()
        func cover(_ size: Int) async throws -> (Int, Int) -> [Int] {
            let url = try XCTUnwrap(URL(string: "https://\(DemoCatalog.host)/rest/getCoverArt?id=mix&size=\(size)"))
            let data = try await server.send(URLRequest(url: url)).0
            XCTAssertEqual(data.count, 54 + (size * 3 + 3) / 4 * 4 * size)
            // The colour at a place given in hundredths of the side.
            return { x, y in
                let offset = 54 + (y * size / 100) * ((size * 3 + 3) / 4 * 4) + (x * size / 100) * 3
                return (0..<3).map { Int(data[data.startIndex + offset + $0]) }
            }
        }
        let small = try await cover(100)
        let large = try await cover(640)
        var different = 0
        for x in stride(from: 1, to: 100, by: 2) {
            for y in stride(from: 1, to: 100, by: 2)
            where zip(small(x, y), large(x, y)).contains(where: { abs($0 - $1) > 8 }) {
                different += 1
            }
        }
        // Only places right on the edge of the round shape may differ.
        XCTAssertLessThan(different, 60)
    }

    func testEveryCadenceScreenGetsAnAnswer() async throws {
        let services = makeServices(DemoServer())
        services.startDemo()
        let account = try XCTUnwrap(services.account)
        let music = try XCTUnwrap(services.musicService)

        let home = try await services.api.fetchHome(account: account)
        XCTAssertGreaterThanOrEqual(home.speedDial.count, 10)
        XCTAssertFalse(home.worthSaving.isEmpty)
        let mix = try await services.api.fetchMix(account: account, mixId: "discover-mix")
        XCTAssertFalse(mix.tracks.isEmpty)
        let newer = try await services.api.fetchMix(account: account, mixId: "discover-mix", refresh: true)
        XCTAssertNotEqual(mix.tracks.map(\.id), newer.tracks.map(\.id))

        let releases = try await music.releases()
        XCTAssertEqual(releases?.isEmpty, false)
        let catalogAlbum = try await music.albumDetail(id: "ext:deezer-album:9001")
        XCTAssertEqual(catalogAlbum?.tracks.count, 3)
        let libraryAlbum = try await music.albumDetail(id: "alb-1")
        XCTAssertEqual(libraryAlbum?.tracks.first?.id, "demo-lib-1")
        let profile = try await music.artistProfile(name: "Marlow Vey")
        XCTAssertEqual(profile?.releases.isEmpty, false)
        let stats = try await music.stats(range: .week)
        XCTAssertEqual(stats?.days.count, 7)
        let search = try await services.api.search(account: account, query: "Calla")
        XCTAssertFalse(search.discoveryTracks.isEmpty)
        let idle = try await services.api.fetchSearchHome(account: account)
        XCTAssertFalse(idle.recentSearches.isEmpty)
        await services.api.clearSearchHistory(account: account)
        let cleared = try await services.api.fetchSearchHome(account: account)
        XCTAssertTrue(cleared.recentSearches.isEmpty)
        let lyrics = try await services.api.fetchLyrics(account: account, track: DemoCatalog.libraryTracks[0])
        XCTAssertTrue(lyrics.synced)
        let offer = await services.stateSync.refreshOffer()
        XCTAssertEqual(offer?.deviceName, "Desktop")
    }

    func testBlockingAndStarringStick() async throws {
        let services = makeServices(DemoServer())
        services.startDemo()
        let account = try XCTUnwrap(services.account)
        let music = try XCTUnwrap(services.musicService)
        let track = DemoCatalog.discoveryTracks[0]

        let blocked = try await music.block(track: track)
        XCTAssertEqual(blocked?.map(\.label), [track.title])
        let home = try await services.api.fetchHome(account: account)
        XCTAssertFalse(home.quickPicks.contains { $0.id == track.id })
        let after = try await music.unblock(try XCTUnwrap(blocked?.first))
        XCTAssertEqual(after?.count, 0)

        _ = try await services.api.starTrack(account: account, trackId: "demo-lib-4", starred: true, autoSave: false)
        let starred = try await services.subsonic.fetchStarredTracks(account: account)
        XCTAssertTrue(starred.contains { $0.id == "demo-lib-4" })
    }

    func testPlaylistEditsStick() async throws {
        let services = makeServices(DemoServer())
        services.startDemo()
        let music = try XCTUnwrap(services.musicService)

        let created = try await music.createPlaylist(name: "Road", tracks: Array(DemoCatalog.libraryTracks.prefix(3)))
        var songs = try await music.playlistTracks(id: created.playlistId)
        XCTAssertEqual(songs.map(\.id), ["demo-lib-1", "demo-lib-2", "demo-lib-3"])
        try await music.removeFromPlaylist(id: created.playlistId, songIndexes: [1], basedOn: songs)
        songs = try await music.playlistTracks(id: created.playlistId)
        XCTAssertEqual(songs.map(\.id), ["demo-lib-1", "demo-lib-3"])
        try await music.reorderPlaylist(id: created.playlistId, tracks: songs.reversed(), basedOn: songs)
        songs = try await music.playlistTracks(id: created.playlistId)
        XCTAssertEqual(songs.map(\.id), ["demo-lib-3", "demo-lib-1"])
        try await music.renamePlaylist(id: created.playlistId, name: "Road Two")
        var all = try await music.playlists()
        XCTAssertTrue(all.contains { $0.name == "Road Two" })
        try await music.deletePlaylist(id: created.playlistId)
        all = try await music.playlists()
        XCTAssertFalse(all.contains { $0.id == created.playlistId })
    }

    func testAChangeMadeFromAnOldPlaylistWritesNothing() async throws {
        let services = makeServices(DemoServer())
        services.startDemo()
        let music = try XCTUnwrap(services.musicService)
        let id = try await music.createPlaylist(name: "Road", tracks: Array(DemoCatalog.libraryTracks.prefix(3))).playlistId
        let shown = try await music.playlistTracks(id: id)
        // Added on another device after this list was loaded.
        _ = try await music.addToPlaylist(id: id, tracks: [DemoCatalog.libraryTracks[3]])
        let everything = ["demo-lib-1", "demo-lib-2", "demo-lib-3", "demo-lib-4"]

        for change in 0..<2 {
            do {
                if change == 0 {
                    try await music.reorderPlaylist(id: id, tracks: shown.reversed(), basedOn: shown)
                } else {
                    try await music.removeFromPlaylist(id: id, songIndexes: [0], basedOn: shown)
                }
                XCTFail("An old list was written")
            } catch {
                XCTAssertTrue(error is PlaylistOutOfDate, "\(error)")
            }
            let kept = try await music.playlistTracks(id: id)
            XCTAssertEqual(kept.map(\.id), everything)
        }
    }

    func testSeveralRowsCanBeRemovedAndBroughtBack() async throws {
        let services = makeServices(DemoServer())
        services.startDemo()
        let music = try XCTUnwrap(services.musicService)
        let id = try await music.createPlaylist(name: "Road", tracks: Array(DemoCatalog.libraryTracks.prefix(3))).playlistId
        let full = try await music.playlistTracks(id: id)

        try await music.removeFromPlaylist(id: id, songIndexes: [0, 2], basedOn: full)
        let left = try await music.playlistTracks(id: id)
        XCTAssertEqual(left.map(\.id), ["demo-lib-2"])
        try await music.reorderPlaylist(id: id, tracks: full, basedOn: left)
        var now = try await music.playlistTracks(id: id)
        XCTAssertEqual(now.map(\.id), full.map(\.id))

        try await music.removeFromPlaylist(id: id, songIndexes: [0, 1, 2], basedOn: now)
        now = try await music.playlistTracks(id: id)
        XCTAssertTrue(now.isEmpty)
        try await music.reorderPlaylist(id: id, tracks: full, basedOn: [])
        now = try await music.playlistTracks(id: id)
        XCTAssertEqual(now.map(\.id), full.map(\.id))
    }

    func testQuickPlaylistChangesRunOneAfterAnother() async throws {
        let services = makeServices(DemoServer())
        services.startDemo()
        let music = try XCTUnwrap(services.musicService)
        let id = try await music.createPlaylist(name: "Road", tracks: Array(DemoCatalog.libraryTracks.prefix(3))).playlistId
        let first = try await music.playlistTracks(id: id)
        let second = [first[1], first[0], first[2]]
        let third = [first[2], first[1], first[0]]

        // Two quick moves: the second is made from what the first will leave.
        let one = Task {
            try await services.editPlaylist(id) {
                try await $0.reorderPlaylist(id: id, tracks: second, basedOn: first)
            }
        }
        let two = Task {
            try await services.editPlaylist(id) {
                try await $0.reorderPlaylist(id: id, tracks: third, basedOn: second)
            }
        }
        try await one.value
        try await two.value
        var now = try await music.playlistTracks(id: id)
        XCTAssertEqual(now.map(\.id), third.map(\.id))

        // A refused change does not hold back the ones after it.
        let refused = Task {
            try await services.editPlaylist(id) {
                try await $0.reorderPlaylist(id: id, tracks: first, basedOn: second)
            }
        }
        let later = Task {
            try await services.editPlaylist(id) { try await $0.renamePlaylist(id: id, name: "Road Two") }
        }
        let outcome = await refused.result
        guard case .failure(let error) = outcome, error is PlaylistOutOfDate else {
            return XCTFail("The old list was written: \(outcome)")
        }
        try await later.value
        now = try await music.playlistTracks(id: id)
        XCTAssertEqual(now.map(\.id), third.map(\.id))
        let names = try await music.playlists().map(\.name)
        XCTAssertTrue(names.contains("Road Two"))
    }

    func testLikesArtistSongsAndDiscoveryMixesAreAnswered() async throws {
        let services = makeServices(DemoServer())
        services.startDemo()
        let account = try XCTUnwrap(services.account)
        let music = try XCTUnwrap(services.musicService)

        var likes = try await music.likes()
        XCTAssertEqual(likes.albums.map(\.id), ["alb-9", "alb-1"])
        XCTAssertFalse(likes.songs.isEmpty)

        try await music.setLiked(album: "ext:deezer-album:9001", liked: true)
        try await music.setLiked(album: "alb-1", liked: false)
        likes = try await music.likes()
        XCTAssertEqual(likes.albums.map(\.id), ["ext:deezer-album:9001", "alb-9"])
        XCTAssertEqual(likes.albums.first?.inLibrary, false)
        let detail = try await music.albumDetail(id: "ext:deezer-album:9001")
        XCTAssertEqual(detail?.isStarred, true)

        var pages: [ArtistSongs] = []
        for try await page in music.artistSongs("Calla Moreau") { pages.append(page) }
        XCTAssertEqual(pages.count, 1)
        XCTAssertFalse(try XCTUnwrap(pages.first).songs.isEmpty)

        let home = try await services.api.fetchHome(account: account)
        let discovery = home.madeForYou.prefix { $0.kind == "discovery" }
        XCTAssertEqual(discovery.map(\.id), ["weekly-finds", "around-0"])
        let owned = Set(DemoCatalog.librarySongs.map(\.id))
        for card in discovery {
            let mix = try await services.api.fetchMix(account: account, mixId: card.id, mode: .familiar)
            XCTAssertEqual(mix.mode, .discover)
            XCTAssertFalse(mix.tracks.isEmpty)
            XCTAssertTrue(mix.tracks.allSatisfy { !owned.contains($0.id) && !$0.inLibrary })
        }
    }

    func testThePlainDemoKeepsLikesAndArtistSongsInNavidrome() async throws {
        let transport = Recorder()
        let services = makeServices(transport)
        services.startDemo(direct: true)
        let music = try XCTUnwrap(services.musicService)

        try await music.setLiked(album: "alb-5", liked: true)
        let likes = try await music.likes()
        XCTAssertEqual(likes.albums.map(\.id), ["alb-5", "alb-9", "alb-1"])
        let album = try await music.albumDetail(id: "alb-5")
        XCTAssertEqual(album?.isStarred, true)

        var pages: [ArtistSongs] = []
        for try await page in music.artistSongs("Ines Calder") { pages.append(page) }
        XCTAssertEqual(pages.first?.songs.count, 7)

        let names = try await music.playlists().map(\.name)
        XCTAssertEqual(names, ["Morning Drive", "Late Kitchen", "Gym"])
        XCTAssertFalse(transport.paths.contains { $0.hasPrefix("/api/v1") })
    }

    func testAlbumsGoBeyondOnePage() async throws {
        let services = makeServices(DemoServer())
        services.startDemo(direct: true)
        let account = try XCTUnwrap(services.account)

        var names: [String] = []
        var offset: Int? = 0
        while let next = offset {
            let page = try await services.subsonic.fetchAlbums(account: account, sort: .name, offset: next, size: 30)
            names += page.items.map(\.title)
            offset = page.nextOffset
        }
        XCTAssertEqual(names.count, DemoCatalog.albums.count)
        XCTAssertGreaterThan(names.count, 60)
        XCTAssertEqual(names.last, "Zephyr Hours")
    }

    func testDirectDemoNeverUsesCadenceRoutes() async throws {
        let recorder = Recorder()
        let services = makeServices(recorder)
        services.startDemo(direct: true)
        let account = try XCTUnwrap(services.account)
        let music = try XCTUnwrap(services.musicService)

        let home = try await services.subsonic.fetchStandaloneHome(account: account)
        XCTAssertFalse(home.quickPicks.isEmpty)
        let releases = try await music.releases()
        XCTAssertNil(releases)
        let stats = try await music.stats(range: .week)
        XCTAssertNil(stats)
        let album = try await music.albumDetail(id: "alb-1")
        XCTAssertEqual(album?.tracks.count, 5)
        let lyrics = try await services.subsonic.fetchLyrics(account: account, track: DemoCatalog.libraryTracks[0])
        XCTAssertEqual(lyrics?.synced, true)
        let offer = await services.stateSync.refreshOffer()
        XCTAssertNil(offer)
        await services.radio.startRadio(from: DemoCatalog.libraryTracks[0])
        XCTAssertFalse(services.player.queue.upNext.isEmpty)
        await services.settle()
        XCTAssertEqual(recorder.paths.filter { $0.hasPrefix("/api/") }, [])
    }

    func testDemoDownloadsFinishOrFailWithAReason() async throws {
        let server = DemoServer(unavailable: ["ext:deezer:2004"])
        let services = makeServices(
            server, downloads: DemoDownloadTransport(demo: server, live: FakeDownloadTransport(), delay: 0.01)
        )
        services.startDemo()
        let songs = [DemoCatalog.libraryTracks[0], DemoCatalog.discoveryTracks[3]]
        let finished = expectation(description: "group finished")
        services.downloads.onGroupFinished = { _, _ in finished.fulfill() }

        services.downloads.download(songs, groupId: "two", title: "Two songs")
        await fulfillment(of: [finished], timeout: 5)
        await services.downloads.settle()

        XCTAssertTrue(services.downloads.isDownloaded("demo-lib-1"))
        XCTAssertNotNil(services.downloads.localArtworkURL(for: "demo-lib-1"))
        guard case .failed = services.downloads.status(for: "ext:deezer:2004") else {
            return XCTFail("The unavailable song should fail")
        }
        services.downloads.removeAll()
    }

    func testOtherHostsGoToTheRealTransport() async throws {
        let real = FakeTransport { _ in .json(#"{"ok":true}"#) }
        let server = DemoServer(fallback: real)
        _ = try await server.send(URLRequest(url: URL(string: "https://music.example.com/rest/ping.view")!))
        XCTAssertEqual(real.requests.count, 1)
    }
}
