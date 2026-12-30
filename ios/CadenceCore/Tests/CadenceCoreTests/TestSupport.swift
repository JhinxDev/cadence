import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CadenceCore

struct Reply: Sendable {
    var status = 200
    var headers = ["Content-Type": "application/json"]
    var body = Data()
    var error: URLError.Code?

    static func json(_ text: String, status: Int = 200) -> Reply {
        Reply(status: status, body: Data(text.utf8))
    }

    static func failure(_ code: URLError.Code) -> Reply {
        Reply(error: code)
    }
}

/// Answers requests from a closure and remembers them.
final class FakeTransport: HTTPTransport, Sendable {
    private let log = Locked<[URLRequest]>([])
    private let handler: Locked<@Sendable (URLRequest) -> Reply>

    init(_ handler: @escaping @Sendable (URLRequest) -> Reply = { _ in .json("{}") }) {
        self.handler = Locked(handler)
    }

    func answer(_ handler: @escaping @Sendable (URLRequest) -> Reply) {
        self.handler.withValue { $0 = handler }
    }

    /// Runs before an answer is given, so a test can keep a request waiting.
    let hold = Locked<(@Sendable (URLRequest) async -> Void)?>(nil)

    var requests: [URLRequest] { log.current }
    var paths: [String] { requests.compactMap { $0.url?.path } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        log.withValue { $0.append(request) }
        await hold.current?(request)
        let reply = handler.current(request)
        if let code = reply.error { throw URLError(code) }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers
        )!
        return (reply.body, response)
    }
}

extension URLRequest {
    var queryValues: [String: String] {
        let items = URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    var json: [String: Any] {
        httpBody.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
    }
}

@MainActor
final class FakeDeck: AudioDeck {
    var onEvent: (@MainActor (AudioDeckEvent) -> Void)?
    var volume: Float = 1
    var currentTime: TimeInterval?
    var duration: TimeInterval?
    var bufferedAhead: TimeInterval?
    private(set) var url: URL?
    private(set) var isPlaying = false
    private(set) var isReady = false
    private(set) var seeks: [TimeInterval] = []
    private(set) var seekedBeforeReady = false
    private(set) var isInvalidated = false
    private var completions: [@MainActor @Sendable () -> Void] = []
    var holdsSeeks = false

    func load(_ url: URL) {
        self.url = url
        isPlaying = false
        isReady = false
        currentTime = 0
        bufferedAhead = nil
    }

    func play() { isPlaying = true }
    func pause() { isPlaying = false }

    func seek(to seconds: TimeInterval, completion: @escaping @MainActor @Sendable () -> Void) {
        if !isReady { seekedBeforeReady = true }
        seeks.append(seconds)
        currentTime = seconds
        if holdsSeeks {
            completions.append(completion)
        } else {
            completion()
        }
    }

    func finishSeeks() {
        let waiting = completions
        completions = []
        for completion in waiting { completion() }
    }

    func invalidate() {
        isInvalidated = true
        isPlaying = false
    }

    func ready(duration: TimeInterval? = nil) {
        isReady = true
        self.duration = duration
        onEvent?(.ready(duration: duration))
    }

    func time(_ seconds: TimeInterval) {
        currentTime = seconds
        onEvent?(.time(seconds))
    }

    func emit(_ event: AudioDeckEvent) { onEvent?(event) }
}

/// A clock the test moves by hand.
@MainActor
final class FakeScheduler: PlaybackScheduler {
    private final class Work: ScheduledWork {
        var due: Date
        let interval: TimeInterval?
        let action: @MainActor @Sendable () -> Void
        var cancelled = false

        init(due: Date, interval: TimeInterval?, action: @escaping @MainActor @Sendable () -> Void) {
            self.due = due
            self.interval = interval
            self.action = action
        }

        func cancel() { cancelled = true }
    }

    private(set) var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var work: [Work] = []

    func after(_ delay: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> ScheduledWork {
        let item = Work(due: now.addingTimeInterval(delay), interval: nil, action: action)
        work.append(item)
        return item
    }

    func every(_ interval: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> ScheduledWork {
        let item = Work(due: now.addingTimeInterval(interval), interval: interval, action: action)
        work.append(item)
        return item
    }

    func advance(by seconds: TimeInterval) {
        let end = now.addingTimeInterval(seconds)
        while let next = work.filter({ !$0.cancelled && $0.due <= end }).min(by: { $0.due < $1.due }) {
            now = next.due
            if let interval = next.interval {
                next.due = now.addingTimeInterval(interval)
            } else {
                next.cancelled = true
            }
            next.action()
        }
        now = end
        work.removeAll { $0.cancelled }
    }
}

@MainActor
final class FakeSystem: PlaybackSystem {
    private(set) var published: [NowPlayingSnapshot?] = []
    private(set) var activations = 0
    private(set) var openBackgroundWork = 0

    func attach(_ player: AudioPlaybackController) {}
    func activate() { activations += 1 }
    func publish(_ nowPlaying: NowPlayingSnapshot?) { published.append(nowPlaying) }

    private var expirations: [Int: @MainActor @Sendable () -> Void] = [:]
    private var serial = 0

    func beginBackgroundWork(
        _ name: String,
        expired: @escaping @MainActor @Sendable () -> Void
    ) -> @MainActor () -> Void {
        openBackgroundWork += 1
        serial += 1
        let id = serial
        expirations[id] = expired
        return { [weak self] in
            if self?.expirations.removeValue(forKey: id) != nil { self?.openBackgroundWork -= 1 }
        }
    }

    /// What iOS does when the time it allowed is over.
    func expireBackgroundWork() {
        let waiting = expirations.values
        expirations = [:]
        openBackgroundWork = 0
        for expired in waiting { expired() }
    }
}

/// A player with fake audio, clock and network.
@MainActor
struct Rig {
    let transport: FakeTransport
    let network: NetworkStatusCenter
    let scheduler: FakeScheduler
    let system: FakeSystem
    let player: AudioPlaybackController
    let decks: Decks
    let account: UserAccount

    @MainActor
    final class Decks {
        private(set) var all: [FakeDeck] = []
        func make() -> AudioDeck {
            let deck = FakeDeck()
            all.append(deck)
            return deck
        }
        /// The deck in use. A deck prepared for the next song is created after it.
        var live: FakeDeck { all.first { !$0.isInvalidated }! }
    }

    init(
        capabilities: ServerCapabilities = ServerCapabilities(),
        settings: PlaybackSettings = PlaybackSettings(crossfadeDuration: 0, autoplay: false),
        account: UserAccount = Samples.account,
        transport: FakeTransport = FakeTransport(),
        network: NetworkStatus = .wifi
    ) {
        let decks = Decks()
        let center = NetworkStatusCenter(status: network)
        let scheduler = FakeScheduler()
        let system = FakeSystem()
        let player = AudioPlaybackController(
            apiClient: CadenceAPIClient(transport: transport, accountStore: MemoryAccountStore(account)),
            subsonicClient: OpenSubsonicClient(transport: transport),
            network: center,
            scheduler: scheduler,
            system: system,
            makeDeck: { decks.make() },
            settings: settings,
            demoSongsDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("cadence-demo-songs-\(UUID().uuidString)")
        )
        player.setAccount(account, capabilities: capabilities)
        self.transport = transport
        self.network = center
        self.scheduler = scheduler
        self.system = system
        self.player = player
        self.decks = decks
        self.account = account
    }

    /// Ready the loaded song and let it play.
    @discardableResult
    func start(duration: TimeInterval? = nil) -> FakeDeck {
        let deck = decks.live
        deck.ready(duration: duration)
        deck.emit(.playing)
        return deck
    }

    /// Plays from `from` to `to` in two-second steps.
    func listen(from: TimeInterval = 0, to: TimeInterval) {
        var position = from
        while position < to {
            position = min(to, position + 2)
            decks.live.time(position)
        }
    }
}

enum Samples {
    static let account = UserAccount(
        serverURL: "https://cadence.example.com", username: "listener", password: "pw", bearerToken: "tok"
    )
    static let navidrome = UserAccount(serverURL: "https://music.example.com", username: "listener", password: "pw")

    static func track(_ id: String, seconds: Int = 200, gain: Double? = nil, artwork: String? = nil) -> Track {
        var track = Track(id: id, title: "Song \(id)", artist: "Artist", durationSec: seconds, artworkURL: artwork)
        track.gainDb = gain
        track.navidromeId = id.hasPrefix("ext:") ? nil : id
        return track
    }

    static func tracks(_ ids: String...) -> [Track] {
        ids.map { track($0) }
    }

    static func capabilities(_ features: ServerFeature...) -> ServerCapabilities {
        ServerCapabilities(features: features.map(\.rawValue))
    }

    static func directory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-test-\(UUID().uuidString)", isDirectory: true)
    }
}

/// Waits for work that runs on other executors.
@MainActor
func waitUntil(
    _ what: String = "condition",
    timeout: TimeInterval = 5,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @MainActor () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else {
            XCTFail("Timed out waiting for \(what)", file: file, line: line)
            return
        }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
}
