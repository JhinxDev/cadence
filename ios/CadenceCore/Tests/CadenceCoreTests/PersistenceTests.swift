import XCTest
@testable import CadenceCore

/// Only what changed is written and reported.
@MainActor
final class PersistenceTests: XCTestCase {
    private let folder = Samples.directory()

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func snapshot(
        _ ids: [String], index: Int = 0, time: TimeInterval = 0
    ) -> PlaybackSessionSnapshot {
        PlaybackSessionSnapshot(
            tracks: ids.map { Samples.track($0) }, currentIndex: index, currentTime: time, duration: 200,
            savedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    // MARK: - The queue on disk

    func testOnlyThePlaceIsWrittenWhileTheQueueStaysTheSame() throws {
        let file = folder.appendingPathComponent("session.json")
        let store = PlaybackSessionStore(fileURL: file)
        store.save(snapshot(["a", "b"]))
        store.flush()
        // Tells apart a file that was written again from one that was left alone.
        let marked = try Data(contentsOf: file) + Data(" ".utf8)
        try marked.write(to: file)

        store.save(snapshot(["a", "b"], index: 1, time: 70))
        store.flush()

        XCTAssertEqual(try Data(contentsOf: file), marked)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.currentIndex, 1)
        XCTAssertEqual(loaded.currentTime, 70)

        store.save(snapshot(["a", "c"], time: 3))
        store.flush()
        XCTAssertNotEqual(try Data(contentsOf: file), marked)
        XCTAssertEqual(store.load()?.tracks.map(\.id), ["a", "c"])
    }

    func testAPlaceThatBelongsToAnotherQueueIsIgnored() throws {
        let file = folder.appendingPathComponent("session.json")
        let store = PlaybackSessionStore(fileURL: file)
        store.save(snapshot(["a", "b"], index: 1, time: 70))
        store.flush()
        let place = try Data(contentsOf: folder.appendingPathComponent("session.position.json"))

        store.save(snapshot(["x", "y"], time: 5))
        store.flush()
        try place.write(to: folder.appendingPathComponent("session.position.json"))

        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.currentIndex, 0)
        XCTAssertEqual(loaded.currentTime, 5)
    }

    func testClearingRemovesTheQueueAndItsPlaceAndWritesAgainAfterwards() {
        let store = PlaybackSessionStore(fileURL: folder.appendingPathComponent("session.json"))
        store.save(snapshot(["a"]))
        store.clear()
        XCTAssertNil(store.load())
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [], [])

        store.save(snapshot(["a"]))
        store.flush()
        XCTAssertEqual(store.load()?.tracks.map(\.id), ["a"])
    }

    // MARK: - The content cache

    private func cache(_ starred: [String], day: Int = 0) -> ContentCacheSnapshot {
        ContentCacheSnapshot(
            accountKey: Samples.account.accountKey, capabilities: ServerCapabilities(), homeFeedsByMood: [:],
            playlists: [], albums: [], artists: [], starredTracks: starred.map { Samples.track($0) },
            savedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(day) * 86_400)
        )
    }

    func testAContentCacheWithNothingNewIsNotWrittenAgain() {
        let file = folder.appendingPathComponent("content.json")
        let store = ContentCacheStore(fileURL: file)
        func written(_ snapshot: ContentCacheSnapshot) -> Bool {
            try? FileManager.default.removeItem(at: file)
            store.save(snapshot)
            store.flush()
            return FileManager.default.fileExists(atPath: file.path)
        }

        XCTAssertTrue(written(cache(["a"])))
        XCTAssertFalse(written(cache(["a"])))
        XCTAssertTrue(written(cache(["a", "b"])))
        XCTAssertTrue(written(cache(["a", "b"], day: 3)), "the app asks whether it is from today")
        store.clear()
        XCTAssertTrue(written(cache(["a", "b"], day: 3)))
    }

    // MARK: - Reports to the server

    private func sync(_ rig: Rig) -> PlaybackStateSync {
        let sync = PlaybackStateSync(
            api: CadenceAPIClient(transport: rig.transport, accountStore: MemoryAccountStore(rig.account)),
            player: rig.player, deviceId: "phone", deviceName: "Phone", scheduler: rig.scheduler
        )
        sync.setAccount(rig.account, capabilities: Samples.capabilities(.playbackState))
        return sync
    }

    private func reports(_ rig: Rig) -> Int {
        rig.transport.paths.filter { $0 == "/api/v1/playback/state" }.count
    }

    func testAStateThatDidNotChangeIsNotReportedAgain() async {
        let rig = Rig()
        let sync = sync(rig)
        rig.player.play(tracks: Samples.tracks("a", "b"))
        rig.start(duration: 200)

        sync.report()
        rig.scheduler.advance(by: 5)
        sync.report()
        await sync.settle()
        XCTAssertEqual(reports(rig), 1)

        rig.listen(to: 4)
        sync.report()
        await sync.settle()
        XCTAssertEqual(reports(rig), 2)
    }

    func testAReportThatDidNotGetThroughIsSentAgain() async {
        let transport = FakeTransport { _ in .failure(.timedOut) }
        let rig = Rig(transport: transport)
        let sync = sync(rig)
        rig.player.play(tracks: Samples.tracks("a"))

        sync.report()
        await sync.settle()
        transport.answer { _ in .json("{}") }
        sync.report()
        await sync.settle()

        XCTAssertEqual(reports(rig), 2)
    }
}
