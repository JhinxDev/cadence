import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CadenceCore

final class ListeningOutboxTests: XCTestCase {
    private final class Clock: Sendable {
        private let value = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        var now: Date { value.current }
        func advance(_ seconds: TimeInterval) { value.withValue { $0 += seconds } }
    }

    private func sender(_ transport: FakeTransport, _ capabilities: ServerCapabilities) -> ServerOutboxSender {
        let account = capabilities.discoveryEnabled ? Samples.account : Samples.navidrome
        return ServerOutboxSender(
            account: account,
            capabilities: capabilities,
            api: CadenceAPIClient(transport: transport, accountStore: MemoryAccountStore(account)),
            subsonic: OpenSubsonicClient(transport: transport),
            device: "Test iPhone"
        )
    }

    private func event(_ id: String, kind: PlaybackEventKind = .skip) -> ListeningEvent {
        ListeningEvent(id: id, track: Samples.track("t"), kind: kind, listenedSec: 12.5, durationSec: 200.25)
    }

    private func file() -> URL {
        Samples.directory().appendingPathComponent("outbox.json")
    }

    private static let ok = #"{"recorded":1}"#

    /// Defect 8: offline plays are not lost, and resending uses the same id.
    func testEventsStayOnDiskUntilTheServerHasThem() async {
        let url = file()
        let transport = FakeTransport { _ in .failure(.notConnectedToInternet) }
        let capabilities = Samples.capabilities(.eventsBatch)
        let outbox = ListeningOutbox(fileURL: url, sender: sender(transport, capabilities))
        await outbox.add(event("one"))
        await outbox.add(event("one"))
        await outbox.flush()
        let kept = await outbox.pendingCount
        XCTAssertEqual(kept, 1)

        transport.answer { _ in .json(Self.ok) }
        let relaunched = ListeningOutbox(fileURL: url, sender: sender(transport, capabilities))
        await relaunched.flush()
        let left = await relaunched.pendingCount
        XCTAssertEqual(left, 0)

        let sent = transport.requests.last!
        XCTAssertEqual(sent.url!.path, "/api/v1/events/batch")
        let events = sent.json["events"] as? [[String: Any]]
        XCTAssertEqual(events?.count, 1)
        XCTAssertEqual(events?.first?["event_id"] as? String, "one")
        XCTAssertEqual(events?.first?["device"] as? String, "Test iPhone")
        XCTAssertNotNil(events?.first?["occurred_at"] as? Int)
        XCTAssertEqual(events?.first?["duration_sec"] as? Double, 200.25)
    }

    func testBatchesHoldAtMostTwoHundredOldestFirst() async {
        let transport = FakeTransport { _ in .json(Self.ok) }
        let outbox = ListeningOutbox(sender: sender(transport, Samples.capabilities(.eventsBatch)))
        for index in 0..<250 { await outbox.add(event("e\(index)")) }
        await outbox.flush()

        let sizes = transport.requests.map { ($0.json["events"] as? [[String: Any]])?.count ?? 0 }
        XCTAssertEqual(sizes, [200, 50])
        let first = (transport.requests[0].json["events"] as? [[String: Any]])?.first
        XCTAssertEqual(first?["event_id"] as? String, "e0")
    }

    func testOlderServersGetOneEventAtATimeWithoutNewFields() async {
        let transport = FakeTransport()
        let outbox = ListeningOutbox(sender: sender(transport, ServerCapabilities()))
        await outbox.add(event("one"))
        await outbox.add(event("two"))
        await outbox.flush()

        XCTAssertEqual(transport.paths, ["/api/v1/events/play", "/api/v1/events/play"])
        XCTAssertNil(transport.requests[0].json["event_id"])
        XCTAssertNil(transport.requests[0].json["device"])
        XCTAssertEqual(transport.requests[0].json["duration_sec"] as? Double, 200)
    }

    func testFailuresBackOffLongerEachTime() async {
        let clock = Clock()
        let transport = FakeTransport { _ in .json("{}", status: 503) }
        let outbox = ListeningOutbox(sender: sender(transport, ServerCapabilities()), now: { clock.now })
        await outbox.add(event("one"))

        await outbox.flush()
        await outbox.flush()
        XCTAssertEqual(transport.requests.count, 1, "Too soon to try again")
        let first = await outbox.nextRetry
        XCTAssertEqual(first, clock.now.addingTimeInterval(10))

        clock.advance(11)
        await outbox.flush()
        XCTAssertEqual(transport.requests.count, 2)
        let second = await outbox.nextRetry
        XCTAssertEqual(second, clock.now.addingTimeInterval(20))

        await outbox.flush(force: true)
        XCTAssertEqual(transport.requests.count, 3, "The network came back")
    }

    func testARefusedEventDoesNotBlockTheRest() async {
        let transport = FakeTransport { request in
            let events = request.json["events"] as? [[String: Any]]
            let ids = events?.compactMap { $0["event_id"] as? String } ?? [request.json["event_id"] as? String ?? ""]
            return ids.contains("bad") ? .json(#"{"detail":"invalid"}"#, status: 422) : .json(Self.ok)
        }
        let outbox = ListeningOutbox(sender: sender(transport, Samples.capabilities(.eventsBatch)))
        await outbox.add(event("bad"))
        await outbox.add(event("good"))
        await outbox.flush()

        let left = await outbox.pendingCount
        XCTAssertEqual(left, 0)
        XCTAssertEqual(transport.paths.last, "/api/v1/events/play")
        XCTAssertEqual(transport.requests.last?.json["event_id"] as? String, "good")
    }

    func testNavidromeScrobblesKeepTheirTime() async {
        let url = file()
        let transport = FakeTransport { _ in .failure(.timedOut) }
        let navidrome = ServerCapabilities.standaloneSubsonic
        let outbox = ListeningOutbox(fileURL: url, sender: sender(transport, navidrome))
        await outbox.add(PendingScrobble(id: "p", songId: "song&1", time: Date(timeIntervalSince1970: 1_700_000_000)))
        await outbox.flush()

        transport.answer { _ in .json(#"{"subsonic-response":{"status":"ok"}}"#) }
        let relaunched = ListeningOutbox(fileURL: url, sender: sender(transport, navidrome))
        await relaunched.flush()

        let values = transport.requests.last!.queryValues
        XCTAssertEqual(values["id"], "song&1")
        XCTAssertEqual(values["submission"], "true")
        XCTAssertEqual(values["time"], "1700000000000")
        let left = await relaunched.pendingCount
        XCTAssertEqual(left, 0)
    }
}
