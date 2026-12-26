import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CadenceCore

@MainActor
final class CadenceServicesTests: XCTestCase {
    private struct Setup {
        let services: CadenceServices
        let transport: FakeTransport
        let store: MemoryAccountStore
        let decks: Rig.Decks
        let scheduler: FakeScheduler
        let root: URL
    }

    private static let features = Samples.capabilities(.eventsBatch, .playbackState)

    private func setUpServices(
        root: URL = Samples.directory(),
        store: MemoryAccountStore = MemoryAccountStore(),
        legacy: URL? = nil
    ) -> Setup {
        let transport = FakeTransport { _ in .json(#"{"recorded":1,"state":null}"#) }
        let decks = Rig.Decks()
        let scheduler = FakeScheduler()
        let services = CadenceServices(
            transport: transport,
            accounts: store,
            downloadTransport: FakeDownloadTransport(),
            network: NetworkStatusCenter(),
            scheduler: scheduler,
            makeDeck: { decks.make() },
            storageRoot: root,
            legacyDownloadsDirectory: legacy,
            deviceName: "Test iPhone",
            defaults: UserDefaults(suiteName: "cadence-tests-\(UUID().uuidString)")!
        )
        return Setup(
            services: services, transport: transport, store: store, decks: decks, scheduler: scheduler, root: root
        )
    }

    private func play(_ setup: Setup, seconds: TimeInterval) {
        let deck = setup.decks.live
        deck.ready(duration: 200)
        deck.emit(.playing)
        var position: TimeInterval = 0
        while position < seconds {
            position += 2
            deck.time(position)
        }
    }

    private func events(_ setup: Setup) -> [[String: Any]] {
        setup.transport.requests
            .filter { $0.url!.path == "/api/v1/events/batch" }
            .flatMap { ($0.json["events"] as? [[String: Any]]) ?? [] }
    }

    func testOnePlayIsSentAsOneStartAndOneEnding() async {
        let setup = setUpServices()
        setup.services.signIn(account: Samples.account, capabilities: Self.features)
        setup.services.player.play(tracks: Samples.tracks("a", "b"))
        play(setup, seconds: 30)
        setup.services.player.next()
        await setup.services.settle()

        let sent = events(setup)
        XCTAssertEqual(sent.compactMap { $0["event_type"] as? String }, ["play_start", "skip"])
        let ids = sent.compactMap { $0["event_id"] as? String }
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertTrue(ids.allSatisfy { $0.count <= 64 })
    }

    /// Defect 14: nothing of the old account stays usable.
    func testSignOutForgetsQueueLoginAndFiles() async throws {
        let setup = setUpServices()
        setup.services.signIn(account: Samples.account, capabilities: Self.features)
        setup.services.player.play(tracks: Samples.tracks("a", "b"))
        let deck = setup.decks.live
        await setup.services.settle()

        setup.services.signOut()

        XCTAssertTrue(deck.isInvalidated)
        XCTAssertNil(setup.services.account)
        XCTAssertNil(setup.store.loadAccount())
        XCTAssertTrue(setup.services.player.queue.entries.isEmpty)
        XCTAssertNil(setup.services.player.account)
        XCTAssertNil(setup.services.musicService)
        XCTAssertNil(setup.services.contentCache)
        XCTAssertTrue(setup.services.downloads.tracks.isEmpty)
        setup.services.player.resume()
        XCTAssertFalse(setup.services.player.isPlaying)
    }

    func testAListeningEventIsStoredWhileAnUploadIsStillRunning() async throws {
        let setup = setUpServices()
        let (gate, release) = AsyncStream<Void>.makeStream()
        setup.transport.hold.withValue {
            $0 = { request in
                if request.url!.path == "/api/v1/events/batch" { for await _ in gate {} }
            }
        }
        setup.services.signIn(account: Samples.account, capabilities: Self.features)
        setup.services.record(.save, track: Samples.track("a"))
        await waitUntil("the first upload") { setup.transport.paths.contains("/api/v1/events/batch") }
        setup.services.record(.star, track: Samples.track("b"))

        let outbox = try XCTUnwrap(setup.services.currentOutbox)
        let deadline = Date().addingTimeInterval(5)
        var waiting = await outbox.pendingEvents
        while waiting.count < 2, Date() < deadline {
            try await Task.sleep(nanoseconds: 2_000_000)
            waiting = await outbox.pendingEvents
        }
        XCTAssertEqual(waiting.map(\.track.id), ["a", "b"])
        release.finish()
        await setup.services.settle()
    }

    func testOldDownloadsComeBackAfterASignInButNotInTheDemo() throws {
        let legacy = Samples.directory()
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Audio.mp3().write(to: legacy.appendingPathComponent("a.m4a"))
        struct Old: Encodable {
            let track: Track
            let filename: String
            let bytes: Int64
            let savedAt: Date
        }
        let old = ["a": Old(track: Samples.track("a", seconds: 10), filename: "a.m4a", bytes: 8_000, savedAt: Date())]
        try JSONEncoder().encode(old).write(to: legacy.appendingPathComponent("manifest.json"))

        let setup = setUpServices(legacy: legacy)
        setup.services.startDemo()
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("a.m4a").path))

        setup.services.signIn(account: Samples.account, capabilities: Self.features)
        XCTAssertTrue(setup.services.downloads.isDownloaded("a"))
    }

    func testEachAccountHasItsOwnFolder() {
        let other = UserAccount(serverURL: "https://cadence.example.com", username: "other", password: "pw")
        let root = Samples.directory()
        let mine = AccountStorage(account: Samples.account, root: root)
        let theirs = AccountStorage(account: other, root: root)
        XCTAssertNotEqual(mine.directory, theirs.directory)
        XCTAssertNotEqual(mine.downloadsDirectory, theirs.downloadsDirectory)
    }

    func testTheQueueComesBackAfterARelaunch() async {
        let first = setUpServices()
        first.services.signIn(account: Samples.account, capabilities: Self.features)
        first.services.player.play(tracks: Samples.tracks("a", "b"))
        play(first, seconds: 40)
        first.services.sceneEnteredBackground()
        await first.services.settle()

        let second = setUpServices(root: first.root, store: first.store)
        second.services.restore()

        XCTAssertEqual(second.services.account?.username, "listener")
        XCTAssertEqual(second.services.player.queue.tracks.map(\.id), ["a", "b"])
        XCTAssertEqual(second.services.player.currentTime, 40)
        XCTAssertEqual(second.services.player.state, .paused)
        XCTAssertEqual(second.services.stateSync.deviceId, first.services.stateSync.deviceId)
    }

    func testPlaybackStateIsReportedOnTrackChangePauseAndEveryThirtySeconds() async {
        let setup = setUpServices()
        setup.services.signIn(account: Samples.account, capabilities: Self.features)
        func reports() -> [URLRequest] {
            setup.transport.requests.filter { $0.url!.path == "/api/v1/playback/state" && $0.httpMethod == "PUT" }
        }
        setup.services.player.play(tracks: Samples.tracks("a"))
        play(setup, seconds: 10)
        setup.scheduler.advance(by: 30)
        setup.services.player.pause()
        await setup.services.stateSync.settle()

        XCTAssertEqual(reports().count, 3)
        XCTAssertEqual(reports().last?.json["is_playing"] as? Bool, false)
        XCTAssertEqual(reports().last?.json["position_sec"] as? Double, 10)
        XCTAssertEqual(reports().last?.json["device_name"] as? String, "Test iPhone")
    }

    func testAnotherDevicesStateIsOfferedAndCarriedOnOnlyWhenAccepted() async throws {
        let setup = setUpServices()
        setup.services.signIn(account: Samples.account, capabilities: Self.features)
        let report = PlaybackStateReport(
            deviceId: "desktop", deviceName: "PC", queue: Samples.tracks("x", "y"), index: 1,
            positionSec: 75, isPlaying: true, updatedAt: Int(setup.scheduler.now.timeIntervalSince1970) - 60
        )
        let body = try JSONEncoder().encode(["state": report])
        setup.transport.answer { _ in Reply(body: body) }

        let offer = await setup.services.stateSync.refreshOffer()
        XCTAssertEqual(offer?.deviceName, "PC")
        XCTAssertTrue(setup.decks.all.isEmpty, "Nothing starts by itself")

        setup.services.stateSync.acceptOffer()
        XCTAssertEqual(setup.services.player.currentTrack?.id, "y")
        setup.decks.live.ready(duration: 200)
        XCTAssertEqual(setup.decks.live.seeks, [75])
    }

    /// Defect 12: the cache is encoded and written away from the main thread.
    func testFilesAreEncodedOffTheMainThread() {
        let writer = DiskWriter(label: "test")
        let url = Samples.directory().appendingPathComponent("file")
        let onMain = Locked(true)
        writer.write(to: url) {
            onMain.withValue { $0 = Thread.isMainThread }
            return Data("x".utf8)
        }
        XCTAssertEqual(writer.read(url), Data("x".utf8))
        XCTAssertFalse(onMain.current)
    }
}
