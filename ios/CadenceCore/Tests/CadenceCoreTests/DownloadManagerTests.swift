import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CadenceCore

final class FakeDownloadTransport: DownloadTransport, Sendable {
    private struct State {
        var handler: (@Sendable (DownloadEvent) -> Void)?
        var waitForStores: (@Sendable () async -> Void)?
        var running: [String: URLRequest] = [:]
        var started: [String] = []
        var cancelled: [String] = []
        var highest = 0
    }

    private let state = Locked(State())

    var started: [String] { state.current.started.map(Self.track) }
    var running: [String] { state.current.running.keys.map(Self.track).sorted() }
    var cancelled: [String] { state.current.cancelled.map(Self.track) }
    var highestAtOnce: Int { state.current.highest }

    private static func track(_ id: String) -> String {
        String(id.split(separator: "|").last ?? "")
    }

    func request(_ trackId: String) -> URLRequest? {
        state.current.running.first { Self.track($0.key) == trackId }?.value
    }

    func setEventHandler(_ handler: @escaping @Sendable (DownloadEvent) -> Void) {
        state.withValue { $0.handler = handler }
    }

    func setStoreWaiter(_ wait: @escaping @Sendable () async -> Void) {
        state.withValue { $0.waitForStores = wait }
    }

    /// What the app does before it tells iOS that it may be suspended.
    func waitForStores() async { await state.current.waitForStores?() }

    func start(id: String, request: URLRequest) {
        state.withValue { state in
            state.running[id] = request
            state.started.append(id)
            state.highest = max(state.highest, state.running.count)
        }
    }

    func cancel(id: String) {
        state.withValue { state in
            if state.running.removeValue(forKey: id) != nil { state.cancelled.append(id) }
        }
    }

    func activeIds() async -> [String] { Array(state.current.running.keys) }

    private func take(_ trackId: String) -> String {
        state.withValue { state in
            let id = state.running.keys.first { Self.track($0) == trackId } ?? "missing|\(trackId)"
            state.running[id] = nil
            return id
        }
    }

    func finish(_ trackId: String, data: Data = Audio.mp3(), status: Int = 200, type: String = "audio/mpeg") {
        deliver(take(trackId), data: data, status: status, type: type)
    }

    /// `id` as the transport knows it, also for a transfer that an earlier launch started.
    func deliver(_ id: String, data: Data = Audio.mp3(), status: Int = 200, type: String = "audio/mpeg") {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cadence-fake-\(UUID().uuidString)")
        try? data.write(to: file)
        state.current.handler?(.finished(id: id, file: file, statusCode: status, contentType: type, expectedBytes: nil))
    }

    func fail(_ trackId: String, transient: Bool = true) {
        let id = take(trackId)
        state.current.handler?(.failed(id: id, message: "Network trouble", transient: transient))
    }
}

enum Audio {
    static func mp3(bytes: Int = 8_000) -> Data {
        Data("ID3".utf8) + Data(count: bytes - 3)
    }
}

@MainActor
final class DownloadManagerTests: XCTestCase {
    private struct Setup {
        let manager: DownloadManager
        let transport: FakeDownloadTransport
        let network: NetworkStatusCenter
        let scheduler: FakeScheduler
        let directory: URL
    }

    private func setUpDownloads(
        directory: URL = Samples.directory(),
        network: NetworkStatus = .wifi,
        legacy: URL? = nil,
        open: Bool = true
    ) -> Setup {
        let transport = FakeDownloadTransport()
        let center = NetworkStatusCenter(status: network)
        let scheduler = FakeScheduler()
        let artwork = FakeTransport { _ in Reply(headers: ["Content-Type": "image/jpeg"], body: Data([1, 2, 3])) }
        let manager = DownloadManager(
            transport: transport, artworkLoader: artwork, network: center, scheduler: scheduler
        )
        manager.makeSource = { track in
            DownloadSource(
                audioURL: URL(string: "https://m.example.com/stream/\(track.id)")!,
                artworkURL: track.artworkURL.flatMap(URL.init(string:))
            )
        }
        if open { manager.open(directory: directory, owner: "me", legacyDirectory: legacy) }
        return Setup(manager: manager, transport: transport, network: center, scheduler: scheduler, directory: directory)
    }

    private func song(_ id: String, artwork: String? = nil) -> Track {
        Samples.track(id, seconds: 10, artwork: artwork)
    }

    func testRowsFindTheirStateAfterTheListHasChanged() {
        let setup = setUpDownloads(network: .offline)
        setup.manager.download([song("a"), song("b"), song("c")])
        XCTAssertEqual(setup.manager.status(for: "c"), .queued)

        setup.manager.remove(trackId: "a")
        setup.manager.cancel(trackId: "c")

        XCTAssertNil(setup.manager.status(for: "a"))
        XCTAssertEqual(setup.manager.status(for: "b"), .queued)
        XCTAssertEqual(setup.manager.status(for: "c"), .cancelled)
    }

    func testACoverMissingFromDiskIsNotOfferedAfterReopening() async throws {
        let setup = setUpDownloads()
        setup.manager.download([song("a", artwork: "https://m.example.com/a.jpg")])
        await finish(setup, "a")
        await waitUntil("cover") { setup.manager.localArtworkURL(for: "a") != nil }
        await setup.manager.settle()
        try FileManager.default.removeItem(at: XCTUnwrap(setup.manager.localArtworkURL(for: "a")))

        let reopened = setUpDownloads(directory: setup.directory)

        XCTAssertTrue(reopened.manager.isDownloaded("a"))
        XCTAssertNil(reopened.manager.localArtworkURL(for: "a"))
    }

    private func finish(_ setup: Setup, _ id: String, data: Data = Audio.mp3()) async {
        await waitUntil("start of \(id)") { setup.transport.running.contains(id) }
        setup.transport.finish(id, data: data)
        await waitUntil("\(id) stored") { setup.manager.isDownloaded(id) }
        await setup.manager.settle()
    }

    /// iOS wakes the app when the running songs have arrived, and may suspend it right after.
    func testArrivedSongsAreStoredAndTheNextOnesStartedBeforeIOSMaySuspendTheApp() async {
        let setup = setUpDownloads()
        setup.manager.download([song("a"), song("b"), song("c"), song("d")])
        setup.transport.finish("a")
        setup.transport.finish("b")

        await setup.transport.waitForStores()

        XCTAssertEqual(setup.transport.running, ["c", "d"])
        let reopened = setUpDownloads(directory: setup.directory)
        XCTAssertTrue(reopened.manager.isDownloaded("a"))
        XCTAssertTrue(reopened.manager.isDownloaded("b"))
    }

    func testTheDemoPassesTheWaitOnToTheRealDownloads() async {
        let live = FakeDownloadTransport()
        let waited = Locked(false)
        DemoDownloadTransport(demo: DemoServer(), live: live).setStoreWaiter { waited.withValue { $0 = true } }
        await live.waitForStores()
        XCTAssertTrue(waited.current)
    }

    func testASongThatArrivedWhileTheAppWasClosedIsNotFetchedAgain() async {
        let first = setUpDownloads()
        first.manager.download([song("a"), song("b"), song("c")])
        first.manager.close()
        await first.manager.settle()

        let setup = setUpDownloads(directory: first.directory)
        setup.transport.deliver("me|a")
        await setup.transport.waitForStores()
        await setup.manager.settle()

        XCTAssertTrue(setup.manager.isDownloaded("a"))
        XCTAssertEqual(setup.transport.started.filter { $0 == "a" }.count, 0)
    }

    func testRunsAtMostTwoAtATimeAndStoresAudioWithArtwork() async throws {
        let setup = setUpDownloads()
        setup.manager.download([song("a", artwork: "https://m.example.com/cover"), song("b"), song("c")])
        XCTAssertEqual(setup.transport.running, ["a", "b"])
        XCTAssertEqual(setup.manager.status(for: "c"), .queued)

        await finish(setup, "a")
        XCTAssertEqual(setup.transport.running, ["b", "c"])
        XCTAssertEqual(setup.transport.highestAtOnce, 2)
        XCTAssertEqual(setup.manager.status(for: "a"), .completed)

        let file = try XCTUnwrap(setup.manager.localFileURL(for: "a"))
        XCTAssertEqual(file.pathExtension, "mp3")
        XCTAssertTrue(file.path.hasPrefix(setup.directory.path))
        XCTAssertNotNil(setup.manager.localArtworkURL(for: "a"))
        XCTAssertEqual(setup.manager.totalBytes, 8_000)
    }

    /// Defect 4: a 200 answer holding a JSON error is not audio.
    func testAnErrorAnswerIsNeverStoredAsAudio() async {
        let setup = setUpDownloads()
        setup.manager.download([song("a")])
        let error = Data(#"{"subsonic-response":{"status":"failed"}}"#.utf8) + Data(count: 6_000)
        for attempt in 1...3 {
            await waitUntil { setup.transport.running == ["a"] }
            setup.transport.finish("a", data: error, type: "application/json")
            await waitUntil("attempt \(attempt)") { setup.transport.running.isEmpty && self.settled(setup, "a", attempt) }
            setup.scheduler.advance(by: 200)
        }

        XCTAssertFalse(setup.manager.isDownloaded("a"))
        guard case .failed = setup.manager.status(for: "a") else {
            return XCTFail("Status is \(String(describing: setup.manager.status(for: "a")))")
        }
        XCTAssertEqual(setup.transport.started.count, 3)
    }

    private func settled(_ setup: Setup, _ id: String, _ attempt: Int) -> Bool {
        guard let item = setup.manager.items.first(where: { $0.id == id }) else { return false }
        return item.attempts == attempt && item.status != .downloading
    }

    func testFileChecksLookAtTypeAndSize() {
        func problem(_ data: Data, type: String? = "audio/mpeg", expected: Int64? = nil, seconds: Int = 10) -> String? {
            AudioFileCheck.problem(
                statusCode: 200, contentType: type, header: Data(data.prefix(64)), fileSize: Int64(data.count),
                expectedBytes: expected, durationSec: seconds, isPreview: false
            )
        }
        XCTAssertNil(problem(Audio.mp3()))
        XCTAssertNotNil(problem(Audio.mp3(), type: "application/json"))
        XCTAssertNotNil(problem(Audio.mp3(), type: "text/html"))
        XCTAssertNotNil(problem(Data("  <html>".utf8) + Data(count: 9_000), type: "audio/mpeg"))
        XCTAssertNotNil(problem(Audio.mp3(bytes: 100)))
        XCTAssertNotNil(problem(Audio.mp3(), expected: 9_000))
        XCTAssertNotNil(problem(Audio.mp3(), seconds: 200))
    }

    func testCancelRetryAndHonestGroupCounts() async {
        let setup = setUpDownloads()
        let finished = Locked<[DownloadProgress]>([])
        setup.manager.onGroupFinished = { _, progress in finished.withValue { $0.append(progress) } }
        setup.manager.download([song("a"), song("b"), song("c")], groupId: "al", title: "Album", kind: .album)

        setup.manager.cancel(trackId: "c")
        await finish(setup, "a")
        XCTAssertTrue(finished.current.isEmpty)
        setup.transport.fail("b", transient: false)
        await waitUntil { !finished.current.isEmpty }

        let progress = setup.manager.progress(groupId: "al")!
        XCTAssertEqual(progress.total, 3)
        XCTAssertEqual(progress.completed, 1)
        XCTAssertEqual(progress.failed, 1)
        XCTAssertEqual(progress.cancelled, 1)
        XCTAssertTrue(progress.isFinished)
        XCTAssertEqual(finished.current.last, progress)

        setup.manager.retryFailed(groupId: "al")
        XCTAssertEqual(setup.transport.running, ["b"], "A cancelled song stays cancelled")
        XCTAssertEqual(setup.manager.status(for: "c"), .cancelled)
        setup.manager.retry(trackId: "c")
        XCTAssertEqual(setup.transport.running, ["b", "c"])
        await finish(setup, "b")
        await finish(setup, "c")
        XCTAssertEqual(setup.manager.progress(groupId: "al")?.completed, 3)

        setup.manager.removeGroup(id: "al")
        XCTAssertTrue(setup.manager.tracks.isEmpty)
        XCTAssertTrue(setup.manager.groups.isEmpty)
    }

    func testRemovingADownloadKeepsSongsThatAnotherOneHolds() async {
        let setup = setUpDownloads()
        setup.manager.download([song("a"), song("b")], groupId: "al", title: "Album", kind: .album)
        setup.manager.download([song("b")], groupId: "list", title: "List", kind: .playlist)
        setup.manager.download([song("c")])
        await finish(setup, "a")
        await finish(setup, "b")
        await finish(setup, "c")

        setup.manager.removeGroup(id: "al", trackIds: ["a", "b"])
        XCTAssertEqual(Set(setup.manager.tracks.keys), ["b", "c"])
        XCTAssertEqual(setup.manager.groups.map(\.id), ["list"])

        // A mix that was never downloaded as a group: only what no group holds goes.
        setup.manager.removeGroup(id: "mix", trackIds: ["b", "c"])
        XCTAssertEqual(Array(setup.manager.tracks.keys), ["b"])
    }

    func testATransientFailureIsRetriedAfterAPause() async {
        let setup = setUpDownloads()
        setup.manager.download([song("a")])
        setup.transport.fail("a")
        await waitUntil { setup.manager.status(for: "a") == .queued }
        XCTAssertTrue(setup.transport.running.isEmpty)
        setup.scheduler.advance(by: 5)
        XCTAssertEqual(setup.transport.running, ["a"])
    }

    func testA401AfterRelaunchSignsInAndCarriesOn() async {
        let setup = setUpDownloads()
        setup.manager.refreshSignIn = { true }
        setup.manager.download([song("a")])
        setup.transport.finish("a", data: Data(), status: 401)
        await waitUntil("a second try") { setup.transport.running == ["a"] }
        XCTAssertEqual(setup.transport.started, ["a", "a"])
    }

    func testTheStorageLimitOnlyRemovesLeastRecentlyPlayedAutomaticSongs() async {
        let setup = setUpDownloads()
        setup.manager.download([song("asked")])
        await finish(setup, "asked")
        setup.scheduler.advance(by: 10)
        setup.manager.downloadAutomatically([song("old")])
        await finish(setup, "old")
        setup.scheduler.advance(by: 10)
        setup.manager.downloadAutomatically([song("newer")])
        await finish(setup, "newer")
        setup.scheduler.advance(by: 10)
        setup.manager.markPlayed(trackId: "old")

        setup.manager.storageLimitBytes = 17_000
        XCTAssertEqual(Set(setup.manager.tracks.keys), ["asked", "old"])

        setup.manager.storageLimitBytes = 1_000
        XCTAssertEqual(Set(setup.manager.tracks.keys), ["asked"], "Never one the listener asked for")

        setup.manager.downloadAutomatically([song("more")])
        XCTAssertNil(setup.manager.status(for: "more"))
    }

    func testWiFiOnlyWaitsOnMobileData() {
        let setup = setUpDownloads(network: .mobile)
        setup.manager.wifiOnly = true
        setup.manager.download([song("a")])
        XCTAssertTrue(setup.transport.running.isEmpty)
        XCTAssertEqual(setup.manager.status(for: "a"), .waitingForWiFi)

        setup.network.update(.wifi)
        XCTAssertEqual(setup.transport.running, ["a"])
        XCTAssertEqual(setup.transport.request("a")?.allowsCellularAccess, false)
    }

    func testDownloadsAndTheQueueSurviveARelaunch() async {
        let setup = setUpDownloads()
        setup.manager.download([song("a"), song("b")], groupId: "al", title: "Album", kind: .album)
        await finish(setup, "a")
        setup.manager.close()
        XCTAssertNil(setup.manager.localFileURL(for: "a"))

        let again = setUpDownloads(directory: setup.directory)
        XCTAssertNotNil(again.manager.localFileURL(for: "a"))
        XCTAssertEqual(again.manager.groups.map(\.id), ["al"])
        await waitUntil { again.transport.running == ["b"] }
    }

    /// Defect 4: files in Caches move to Application Support once; stored errors are dropped.
    func testLegacyFilesAreMovedOnce() throws {
        let legacy = Samples.directory()
        let manager = FileManager.default
        try manager.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Audio.mp3().write(to: legacy.appendingPathComponent("good.m4a"))
        try Data(#"{"detail":"error"}"#.utf8).write(to: legacy.appendingPathComponent("bad.m4a"))
        struct Old: Encodable {
            let track: Track
            let filename: String
            let bytes: Int64
            let savedAt: Date
        }
        let old = [
            "good": Old(track: song("good"), filename: "good.m4a", bytes: 8_000, savedAt: Date()),
            "bad": Old(track: song("bad"), filename: "bad.m4a", bytes: 18, savedAt: Date()),
        ]
        try JSONEncoder().encode(old).write(to: legacy.appendingPathComponent("manifest.json"))

        let setup = setUpDownloads(legacy: legacy)
        XCTAssertEqual(Array(setup.manager.tracks.keys), ["good"])
        XCTAssertEqual(setup.manager.tracks["good"]?.origin, .requested)
        XCTAssertEqual(setup.manager.localFileURL(for: "good")?.pathExtension, "mp3")
        XCTAssertFalse(manager.fileExists(atPath: legacy.path))
        XCTAssertEqual(setup.manager.items.map(\.id), ["bad"], "A broken file is fetched again")

        setup.manager.open(directory: setup.directory, owner: "me", legacyDirectory: legacy)
        XCTAssertEqual(Array(setup.manager.tracks.keys), ["good"])
    }

    func testATakeOverCutShortIsFinishedByTheNextStart() throws {
        let legacy = Samples.directory()
        let directory = Samples.directory()
        let manager = FileManager.default
        try manager.createDirectory(at: legacy, withIntermediateDirectories: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        // The file was moved, but the app was killed before the new list was written.
        try Audio.mp3().write(to: directory.appendingPathComponent("\(MD5.hex("a")).mp3"))
        struct Old: Encodable {
            let track: Track
            let filename: String
            let bytes: Int64
            let savedAt: Date
        }
        let old = ["a": Old(track: song("a"), filename: "a.m4a", bytes: 8_000, savedAt: Date())]
        try JSONEncoder().encode(old).write(to: legacy.appendingPathComponent("manifest.json"))

        let setup = setUpDownloads(directory: directory, legacy: legacy)
        XCTAssertTrue(setup.manager.isDownloaded("a"))
        XCTAssertEqual(setup.manager.totalBytes, 8_000)
        XCTAssertFalse(manager.fileExists(atPath: legacy.path))
    }

    func testAnUnreadableOldListKeepsTheOldFiles() throws {
        let legacy = Samples.directory()
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Audio.mp3().write(to: legacy.appendingPathComponent("good.m4a"))
        try Data("not a list".utf8).write(to: legacy.appendingPathComponent("manifest.json"))

        let setup = setUpDownloads(legacy: legacy)
        XCTAssertTrue(setup.manager.tracks.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("good.m4a").path))
    }

    func testEventsForAnotherAccountAreIgnored() async {
        let setup = setUpDownloads()
        setup.manager.download([song("a")])
        let other = Samples.directory()
        setup.manager.open(directory: other, owner: "them")
        setup.transport.finish("a")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(setup.manager.tracks.isEmpty)
        XCTAssertTrue(setup.manager.items.isEmpty)
    }
}
