import XCTest
@testable import CadenceCore

/// A radio source that answers only when the test says so.
final class GateSource: RadioSource, Sendable {
    struct Call: Sendable {
        let kind: String
        let seed: String?
        let mode: RadioMode
    }

    private struct State {
        var calls: [Call] = []
        var waiting: [Int: CheckedContinuation<RadioBatch, Error>] = [:]
    }

    private let state = Locked(State())

    var calls: [Call] { state.current.calls }

    private func wait(_ call: Call) async throws -> RadioBatch {
        try await withCheckedThrowingContinuation { continuation in
            state.withValue { state in
                state.waiting[state.calls.count] = continuation
                state.calls.append(call)
            }
        }
    }

    func startRadio(seed: RadioSeed, mode: RadioMode) async throws -> RadioBatch {
        try await wait(Call(kind: "start", seed: seed.track?.id ?? seed.artist ?? seed.mood, mode: mode))
    }

    func moreRadio(sessionId: String, mode: RadioMode, replace: Bool, current: Track?) async throws -> RadioBatch {
        try await wait(Call(kind: replace ? "replace" : "more", seed: current?.id, mode: mode))
    }

    func answer(
        _ index: Int,
        _ tracks: [Track],
        session: String = "session",
        mode: RadioMode = .balanced,
        modeTracks: [String: [Track]]? = nil
    ) {
        state.withValue { $0.waiting.removeValue(forKey: index) }?.resume(returning: RadioBatch(
            sessionId: session, mode: mode, seedLabel: "seed", tracks: tracks, modeTracks: modeTracks
        ))
    }

    func fail(_ index: Int) {
        state.withValue { $0.waiting.removeValue(forKey: index) }?
            .resume(throwing: CadenceAPIError.server(ServerFailure(status: 404, message: "gone")))
    }
}

@MainActor
final class RadioCoordinatorTests: XCTestCase {
    private func setUpRadio(_ settings: PlaybackSettings = PlaybackSettings(crossfadeDuration: 0, autoplay: false))
        -> (Rig, GateSource, RadioCoordinator) {
        let rig = Rig(settings: settings)
        let source = GateSource()
        return (rig, source, RadioCoordinator(player: rig.player, source: source))
    }

    private func ids(_ rig: Rig) -> [String] {
        rig.player.queue.tracks.map(\.id)
    }

    /// Defect 1: tapping song B before A's radio answers must not bring A back.
    func testLateAnswerForAnEarlierSongIsDropped() async {
        let (rig, source, radio) = setUpRadio()
        let first = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        let second = Task { await radio.startRadio(from: Samples.track("b")) }
        await waitUntil { source.calls.count == 2 }

        source.answer(1, Samples.tracks("b1", "b2"), session: "for-b")
        let appliedB = await second.value
        source.answer(0, Samples.tracks("a1"), session: "for-a")
        let appliedA = await first.value

        XCTAssertTrue(appliedB)
        XCTAssertFalse(appliedA)
        XCTAssertEqual(ids(rig), ["b", "b1", "b2"])
        XCTAssertEqual(rig.player.currentTrack?.id, "b")
        XCTAssertEqual(radio.sessionId, "for-b")
        XCTAssertFalse(radio.isLoading)
    }

    func testAnswerArrivingAfterAPlainPlayIsDropped() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        rig.player.play(tracks: Samples.tracks("x", "y"), context: .album("Album"))
        source.answer(0, Samples.tracks("a1"))
        _ = await started.value

        XCTAssertEqual(ids(rig), ["x", "y"])
        XCTAssertNil(radio.sessionId)
    }

    /// Defect 1: songs from an extension must not land in an album started meanwhile.
    func testExtensionAfterANewQueueIsDropped() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        source.answer(0, Samples.tracks("a1", "a2", "a3", "a4", "a5"))
        _ = await started.value

        rig.player.next()
        await waitUntil { source.calls.count == 2 }
        XCTAssertEqual(source.calls[1].kind, "more")
        rig.player.play(tracks: Samples.tracks("x", "y"), context: .album("Album"))
        source.answer(1, Samples.tracks("late1", "late2"))
        await rig.player.settle()

        XCTAssertEqual(ids(rig), ["x", "y"])
        XCTAssertFalse(rig.player.queue.isRadioActive)
    }

    func testClearingUpcomingDropsAPendingExtension() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        source.answer(0, Samples.tracks("a1", "a2", "a3", "a4", "a5"))
        _ = await started.value
        rig.player.next()
        await waitUntil { source.calls.count == 2 }

        rig.player.clearUpcoming()
        source.answer(1, Samples.tracks("late"))
        await rig.player.settle()

        XCTAssertEqual(ids(rig), ["a", "a1"])
    }

    func testArtistRadioDoesNotReplaceAQueueStartedMeanwhile() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startArtistRadio("Someone") }
        await waitUntil { source.calls.count == 1 }
        rig.player.play(tracks: Samples.tracks("x"))
        source.answer(0, Samples.tracks("r1", "r2"))
        let applied = await started.value

        XCTAssertFalse(applied)
        XCTAssertEqual(ids(rig), ["x"])
    }

    /// Defect 6: next on the last radio song asks for more instead of pausing for good.
    func testNextOnTheLastRadioSongAsksForMore() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        source.answer(0, Samples.tracks("a1"))
        _ = await started.value

        rig.player.next()
        rig.player.next()
        XCTAssertEqual(rig.player.state, .loading)
        XCTAssertTrue(rig.player.wantsToPlay)
        await waitUntil { source.calls.count == 2 }
        source.answer(1, Samples.tracks("a2", "a3"))
        await waitUntil { rig.player.currentTrack?.id == "a2" }

        XCTAssertEqual(ids(rig), ["a", "a1", "a2", "a3"])
        XCTAssertTrue(rig.player.isPlaying)
    }

    func testSongEndingBeforeTheRadioAnswersWaitsForIt() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        rig.start().emit(.ended)
        XCTAssertEqual(rig.player.state, .loading)

        source.answer(0, Samples.tracks("a1", "a2", "a3", "a4", "a5", "a6"))
        _ = await started.value
        await rig.player.settle()

        XCTAssertEqual(rig.player.currentTrack?.id, "a1")
        XCTAssertEqual(source.calls.count, 1, "It waits for the request in flight instead of asking again")
    }

    func testAShortRadioThatWasWaitedForAsksForMoreAtOnce() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        rig.start().emit(.ended)

        source.answer(0, Samples.tracks("a1"))
        _ = await started.value
        await waitUntil { source.calls.count == 2 }
        XCTAssertEqual(rig.player.currentTrack?.id, "a1")
        source.answer(1, Samples.tracks("a2", "a3"))
        await rig.player.settle()

        XCTAssertEqual(ids(rig), ["a", "a1", "a2", "a3"])
    }

    func testStartingARadioFromThePlayingSongDoesNotRestartIt() async {
        let (rig, source, radio) = setUpRadio()
        rig.player.play(tracks: Samples.tracks("a", "b"), context: .album("Album"))
        let deck = rig.start()
        rig.listen(to: 20)

        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        source.answer(0, Samples.tracks("a1"))
        _ = await started.value

        XCTAssertEqual(rig.player.currentTime, 20)
        XCTAssertTrue(deck.isPlaying)
        XCTAssertEqual(ids(rig), ["a", "a1"])
    }

    /// A new token must not throw away the answer that is on its way.
    func testANewSourceForTheSameAccountKeepsTheRequestInFlight() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        radio.setSource(GateSource())
        source.answer(0, Samples.tracks("a1"))
        let applied = await started.value

        XCTAssertTrue(applied)
        XCTAssertEqual(ids(rig), ["a", "a1"])
    }

    func testSwitchingModeWhilePausedDoesNotStartPlaying() async {
        let (rig, source, radio) = setUpRadio()
        rig.player.play(tracks: Samples.tracks("a", "b"), context: .album("Album"))
        rig.start()
        rig.player.pause()
        let switched = Task { await radio.switchMode(.discover) }
        await waitUntil { source.calls.count == 1 }
        source.answer(0, Samples.tracks("n1"), mode: .discover)
        await switched.value

        XCTAssertFalse(rig.player.isPlaying)
        XCTAssertEqual(ids(rig), ["a", "n1"])
    }

    func testSeekingWhileWaitingForMoreStaysOnTheSong() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        source.answer(0, [Samples.track("a1")])
        _ = await started.value
        rig.player.next()
        rig.player.next()
        XCTAssertEqual(rig.player.state, .loading)

        rig.player.seek(to: 0)
        await waitUntil { source.calls.count == 2 }
        source.answer(1, Samples.tracks("a2"))
        await rig.player.settle()

        XCTAssertEqual(rig.player.currentTrack?.id, "a1")
        XCTAssertEqual(ids(rig), ["a", "a1", "a2"])
    }

    func testListenerQueuedSongsSurviveARadioAnswer() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        rig.player.addToQueue(Samples.tracks("mine"))
        source.answer(0, Samples.tracks("a1"))
        _ = await started.value

        XCTAssertEqual(ids(rig), ["a", "mine", "a1"])
    }

    func testSwitchingModeKeepsTheSongAndUsesTheCache() async {
        let (rig, source, radio) = setUpRadio()
        let started = Task { await radio.startRadio(from: Samples.track("a")) }
        await waitUntil { source.calls.count == 1 }
        source.answer(0, Samples.tracks("a1"), modeTracks: ["discover": Samples.tracks("new1", "new2")])
        _ = await started.value

        let switched = Task { await radio.switchMode(.discover) }
        await waitUntil { source.calls.count >= 2 && self.ids(rig) == ["a", "new1", "new2"] }
        XCTAssertEqual(rig.player.currentTrack?.id, "a")
        XCTAssertEqual(radio.mode, .discover)
        XCTAssertFalse(radio.isLoading)
        source.answer(source.calls.count - 1, Samples.tracks("new3"), mode: .discover)
        await switched.value
    }

    /// Defect 6 and the autoplay feature: an album continues with radio when the setting is on.
    func testAutoplayContinuesAnAlbumWithRadio() async {
        let (rig, source, radio) = setUpRadio(PlaybackSettings(crossfadeDuration: 0, autoplay: true))
        rig.player.play(tracks: Samples.tracks("x", "y"), context: .album("Album"))
        XCTAssertTrue(source.calls.isEmpty)
        rig.player.next()
        await waitUntil { source.calls.count == 1 }
        XCTAssertEqual(source.calls[0].seed, "y")
        source.answer(0, Samples.tracks("r1"))
        await rig.player.settle()

        XCTAssertEqual(ids(rig), ["x", "y", "r1"])
        XCTAssertTrue(rig.player.queue.isRadioActive)
        XCTAssertNotNil(radio.sessionId)
    }

    func testAutoplayOffEndsAfterTheAlbum() async {
        let (rig, source, _) = setUpRadio()
        rig.player.play(tracks: Samples.tracks("x"), context: .album("Album"))
        rig.start().emit(.ended)
        await rig.player.settle()

        XCTAssertEqual(rig.player.state, .ended)
        XCTAssertTrue(source.calls.isEmpty)
    }

    func testNavidromeRadioUsesSimilarSongs() async throws {
        let transport = FakeTransport { request in
            func songs(_ key: String, _ id: String) -> Reply {
                .json(#"{"subsonic-response":{"status":"ok","\#(key)":{"song":[{"id":"\#(id)","title":"T","artist":"A"}]}}}"#)
            }
            switch request.url!.lastPathComponent {
            case "getSimilarSongs2.view": return songs("similarSongs2", "similar")
            case "getStarred2.view": return songs("starred2", "starred")
            case "getRandomSongs.view": return songs("randomSongs", "random")
            default: return .json(#"{"subsonic-response":{"status":"ok"}}"#)
            }
        }
        let source = SubsonicRadioSource(
            subsonic: OpenSubsonicClient(transport: transport), account: Samples.navidrome
        )
        let batch = try await source.startRadio(seed: RadioSeed(track: Samples.track("seed")), mode: .balanced)

        XCTAssertEqual(batch.tracks.first?.id, "similar")
        XCTAssertTrue(batch.tracks.contains { $0.id == "random" })
        XCTAssertLessThanOrEqual(batch.sessionId.count, 64)
        XCTAssertFalse(transport.paths.contains { $0.hasPrefix("/api/v1") })
    }
}
