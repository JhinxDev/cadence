import XCTest
@testable import CadenceCore

@MainActor
final class PlaybackControllerTests: XCTestCase {
    private func signals(of rig: Rig) -> Locked<[ListeningSignal]> {
        let collected = Locked<[ListeningSignal]>([])
        rig.player.onListeningSignal = { signal in collected.withValue { $0.append(signal) } }
        return collected
    }

    private func unplayable(of rig: Rig) -> Locked<[String]> {
        let collected = Locked<[String]>([])
        rig.player.onTrackUnplayable = { track, _ in collected.withValue { $0.append(track.id) } }
        return collected
    }

    private func fail(_ rig: Rig) async {
        rig.decks.live.emit(.failed("broken"))
        await rig.player.settle()
    }

    // MARK: - Defect 3: resume position

    func testPlayAfterRelaunchSeeksOnlyWhenReadyAndKeepsThePosition() {
        let rig = Rig()
        rig.player.restoreSession(PlaybackSessionSnapshot(
            tracks: Samples.tracks("a", "b"), currentIndex: 1, currentTime: 90, duration: 200
        ))
        XCTAssertEqual(rig.player.state, .paused)
        XCTAssertTrue(rig.decks.all.isEmpty)

        rig.player.resume()
        let deck = rig.decks.live
        XCTAssertTrue(deck.seeks.isEmpty)
        XCTAssertFalse(deck.isPlaying)
        XCTAssertEqual(rig.player.state, .loading)

        deck.ready(duration: 200)
        XCTAssertEqual(deck.seeks, [90])
        XCTAssertFalse(deck.seekedBeforeReady)
        XCTAssertTrue(deck.isPlaying)
        XCTAssertEqual(rig.player.currentTime, 90)
    }

    func testPlayingWaitsForTheSeekToFinish() {
        let rig = Rig()
        rig.player.restoreSession(PlaybackSessionSnapshot(
            tracks: Samples.tracks("a"), currentIndex: 0, currentTime: 50, duration: 200
        ))
        rig.player.resume()
        let deck = rig.decks.live
        deck.holdsSeeks = true
        deck.ready(duration: 200)
        deck.time(0)
        XCTAssertFalse(deck.isPlaying)
        XCTAssertEqual(rig.player.currentTime, 50)

        deck.finishSeeks()
        XCTAssertTrue(deck.isPlaying)
    }

    func testSeekingWhileLoadingIsAppliedWhenReady() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.player.seek(to: 30)
        XCTAssertTrue(rig.decks.live.seeks.isEmpty)
        rig.decks.live.ready(duration: 200)
        XCTAssertEqual(rig.decks.live.seeks, [30])
        XCTAssertFalse(rig.decks.live.seekedBeforeReady)
    }

    func testPausingWhileLoadingDoesNotStartWhenReady() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.player.pause()
        rig.decks.live.ready()
        XCTAssertFalse(rig.decks.live.isPlaying)
        XCTAssertEqual(rig.player.state, .paused)
        XCTAssertFalse(rig.player.isPlaying)
    }

    // MARK: - Defect 2: failures, stalls, network

    func testStateFollowsThePlayer() {
        let rig = Rig()
        XCTAssertEqual(rig.player.state, .idle)
        rig.player.play(tracks: Samples.tracks("a"))
        XCTAssertEqual(rig.player.state, .loading)
        rig.start(duration: 200)
        XCTAssertEqual(rig.player.state, .playing)
        rig.decks.live.emit(.stalled)
        XCTAssertEqual(rig.player.state, .stalled)
        XCTAssertTrue(rig.player.isPlaying, "The listener still wants sound")
        rig.decks.live.time(2)
        XCTAssertEqual(rig.player.state, .playing)
        rig.player.pause()
        XCTAssertEqual(rig.player.state, .paused)
        rig.player.resume()
        rig.decks.live.emit(.ended)
        XCTAssertEqual(rig.player.state, .ended)
    }

    func testMissingTrackIsReportedAndSkipped() async {
        let rig = Rig()
        let reported = unplayable(of: rig)
        rig.transport.answer { request in
            request.url!.path.hasSuffix("/a")
                ? .json(#"{"detail":"Track not found","code":"track_unavailable"}"#, status: 404)
                : .json("{}")
        }
        rig.player.play(tracks: Samples.tracks("a", "b"))
        await fail(rig)

        XCTAssertEqual(reported.current, ["a"])
        XCTAssertEqual(rig.player.currentTrack?.id, "b")
        XCTAssertTrue(rig.decks.live.url!.path.hasSuffix("/b"))
        XCTAssertTrue(rig.player.wantsToPlay)
    }

    func testStopsAfterFourFailuresInARow() async {
        let rig = Rig()
        let reported = unplayable(of: rig)
        rig.transport.answer { _ in .json(#"{"detail":"Track not found"}"#, status: 404) }
        rig.player.play(tracks: Samples.tracks("a", "b", "c", "d", "e", "f"))
        for _ in 0..<4 { await fail(rig) }

        XCTAssertEqual(reported.current, ["a", "b", "c", "d"])
        guard case .failed = rig.player.state else { return XCTFail("State is \(rig.player.state)") }
        XCTAssertFalse(rig.player.wantsToPlay)
        XCTAssertEqual(rig.player.queue.tracks.count, 6, "The queue is kept")
        XCTAssertEqual(rig.player.currentTrack?.id, "d", "The song the message is about stays current")
    }

    func testAPlayingSongResetsTheFailureCount() async {
        let rig = Rig()
        rig.transport.answer { _ in .json(#"{"detail":"Track not found"}"#, status: 404) }
        rig.player.play(tracks: Samples.tracks("a", "b", "c", "d", "e", "f", "g", "h"))
        for _ in 0..<3 { await fail(rig) }
        rig.start()
        rig.listen(to: 4)
        rig.player.next()
        for _ in 0..<3 { await fail(rig) }

        XCTAssertEqual(rig.player.currentTrack?.id, "h")
        XCTAssertTrue(rig.player.wantsToPlay)
    }

    func testOfflineLibraryKeepsTheQueueAndRetries() async {
        let rig = Rig()
        let reported = unplayable(of: rig)
        rig.transport.answer { _ in .json(#"{"detail":"Navidrome is down","code":"library_offline"}"#, status: 503) }
        rig.player.play(tracks: Samples.tracks("a", "b"))
        let first = rig.decks.live
        await fail(rig)

        XCTAssertEqual(rig.player.state, .stalled)
        XCTAssertEqual(rig.player.currentTrack?.id, "a")
        XCTAssertTrue(reported.current.isEmpty)
        rig.scheduler.advance(by: 3)
        XCTAssertFalse(rig.decks.live === first)
        XCTAssertEqual(rig.player.state, .loading)
    }

    func testNetworkLossWaitsAndContinuesAtTheSamePlace() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a", "b"))
        rig.start(duration: 200)
        rig.listen(to: 30)

        rig.network.update(.offline)
        XCTAssertEqual(rig.player.state, .playing, "Buffered audio keeps playing")
        rig.decks.live.emit(.stalled)
        XCTAssertEqual(rig.player.state, .stalled)
        XCTAssertTrue(rig.player.isWaitingForNetwork)
        XCTAssertEqual(rig.player.queue.tracks.count, 2)

        rig.network.update(.wifi)
        XCTAssertFalse(rig.player.isWaitingForNetwork)
        let deck = rig.decks.live
        deck.ready(duration: 200)
        XCTAssertEqual(deck.seeks, [30])
        XCTAssertTrue(deck.isPlaying)
    }

    func testBackgroundTimeIsHeldWhileSoundIsWantedAndNoneComes() async {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a", "b"))
        rig.start(duration: 200)
        rig.listen(to: 30)
        XCTAssertEqual(rig.system.openBackgroundWork, 0)

        // Mid-song: the player is kept, also past the stall timeout.
        let deck = rig.decks.live
        rig.network.update(.offline)
        deck.emit(.stalled)
        XCTAssertEqual(rig.system.openBackgroundWork, 1)
        rig.scheduler.advance(by: 60)
        XCTAssertFalse(deck.isInvalidated)
        XCTAssertTrue(rig.player.isWaitingForNetwork)

        // iOS ends the time it gave; the next outage asks again.
        rig.system.expireBackgroundWork()
        deck.emit(.stalled)
        XCTAssertEqual(rig.system.openBackgroundWork, 1)

        rig.player.pause()
        XCTAssertEqual(rig.system.openBackgroundWork, 0)

        // Waiting before the first sound, and between retries of a failing server.
        rig.player.next()
        XCTAssertEqual(rig.player.state, .stalled)
        XCTAssertEqual(rig.system.openBackgroundWork, 1)
        rig.transport.answer { _ in .json("{}", status: 503) }
        rig.network.update(.wifi)
        await fail(rig)
        XCTAssertEqual(rig.system.openBackgroundWork, 1)
        rig.scheduler.advance(by: 3)
        rig.start()
        XCTAssertEqual(rig.system.openBackgroundWork, 0)
    }

    func testEveryDeadConnectionInASongIsReloadedOnce() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.start(duration: 200)
        rig.listen(to: 30)
        rig.decks.live.emit(.stalled)
        rig.scheduler.advance(by: 20)
        XCTAssertEqual(rig.player.state, .loading, "Reloaded")

        rig.start(duration: 200)
        rig.listen(from: 30, to: 50)
        let first = rig.decks.live
        first.emit(.stalled)
        rig.scheduler.advance(by: 20)
        XCTAssertFalse(rig.decks.live === first, "Reloaded again")

        // One that dies again at once is tried again after a pause, like a failing server.
        rig.start(duration: 200)
        rig.listen(from: 50, to: 52)
        let third = rig.decks.live
        third.emit(.stalled)
        rig.scheduler.advance(by: 20)
        XCTAssertTrue(third.isInvalidated)
        XCTAssertEqual(rig.player.state, .stalled)
        XCTAssertTrue(rig.player.wantsToPlay)
        XCTAssertEqual(rig.system.openBackgroundWork, 1)
        rig.scheduler.advance(by: 3)
        XCTAssertEqual(rig.player.state, .loading)
        rig.start(duration: 200)
        XCTAssertEqual(rig.decks.live.seeks.last, 52)
    }

    func testPlayDuringAStallLoadsAfreshAndKeepsTheRescue() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.start(duration: 200)
        rig.listen(to: 30)
        rig.decks.live.emit(.stalled)
        // The lock screen shows Play while stalled.
        rig.player.resume()
        XCTAssertEqual(rig.player.state, .loading)

        rig.start(duration: 200)
        rig.listen(from: 30, to: 45)
        rig.decks.live.emit(.stalled)
        rig.scheduler.advance(by: 20)
        XCTAssertEqual(rig.player.state, .loading, "A later stall is still rescued")

        rig.start(duration: 200)
        rig.listen(from: 45, to: 60)
        rig.network.update(.offline)
        rig.decks.live.emit(.stalled)
        let waiting = rig.decks.live
        rig.player.resume()
        XCTAssertEqual(rig.player.state, .stalled)
        XCTAssertTrue(rig.player.isWaitingForNetwork)
        XCTAssertFalse(waiting.isInvalidated)
    }

    func testALateTimeReportDoesNotEndTheWaitForTheNetwork() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.start(duration: 200)
        rig.listen(to: 30)
        rig.network.update(.offline)
        rig.decks.live.emit(.stalled)
        rig.decks.live.time(30.4)
        XCTAssertEqual(rig.player.state, .stalled)
        XCTAssertTrue(rig.player.isWaitingForNetwork)
        XCTAssertEqual(rig.system.openBackgroundWork, 1)

        // The player itself carrying on from what it had does end it.
        rig.decks.live.emit(.playing)
        XCTAssertEqual(rig.player.state, .playing)
        XCTAssertFalse(rig.player.isWaitingForNetwork)
    }

    func testRepeatOneIsNotPausedByTheEndOfTheSong() {
        let rig = Rig()
        rig.player.play(tracks: [Samples.track("a", seconds: 20)])
        rig.player.setRepeatMode(.one)
        rig.start(duration: 20)
        rig.listen(to: 20)
        rig.decks.live.emit(.paused)
        rig.decks.live.emit(.ended)
        rig.scheduler.advance(by: 1)
        XCTAssertTrue(rig.player.isPlaying)

        // "Paused" arriving after the end, with the jump back still under way.
        rig.listen(to: 20)
        let deck = rig.decks.live
        deck.holdsSeeks = true
        deck.emit(.ended)
        deck.emit(.paused)
        rig.scheduler.advance(by: 1)
        XCTAssertTrue(rig.player.isPlaying)
        deck.finishSeeks()
        XCTAssertTrue(deck.isPlaying)
    }

    func testThePreparedSongIsUsedWhenEveryStreamAddressDiffers() {
        let rig = Rig(capabilities: .standaloneSubsonic, account: Samples.navidrome)
        rig.player.play(tracks: Samples.tracks("a", "b"))
        let outgoing = rig.start(duration: 200)
        outgoing.time(190)
        XCTAssertEqual(rig.decks.all.count, 2, "The next song is prepared")
        let prepared = rig.decks.all[1]
        prepared.ready(duration: 200)
        outgoing.emit(.ended)

        XCTAssertEqual(rig.player.currentTrack?.id, "b")
        XCTAssertTrue(rig.decks.live === prepared)
        XCTAssertTrue(prepared.isPlaying)
    }

    private func discovery(_ id: String) -> Track {
        var track = Samples.track("ext:\(id)")
        track.inLibrary = false
        return track
    }

    private static let loginReply = #"{"token":"fresh","username":"listener","expires_at":1,"capabilities":{"service":"cadence","version":"1","discovery_enabled":true,"full_discovery_streaming":true,"save_to_library_enabled":true,"lyrics_enabled":true,"subsonic_proxy_enabled":true}}"#

    func testARefusedDiscoverySongIsSkippedAfterTheSignInIsRenewed() async {
        let rig = Rig()
        let reported = unplayable(of: rig)
        let login = Self.loginReply
        rig.transport.answer { request in
            if request.url!.path == "/api/v1/auth/login" { return .json(login) }
            // What an expired preview link looks like when the server passes it on.
            return Reply(status: 403, headers: ["Content-Type": "text/html"], body: Data("<html></html>".utf8))
        }
        rig.player.play(tracks: [discovery("a"), Samples.track("b")])
        await fail(rig)
        XCTAssertTrue(reported.current.isEmpty)
        await fail(rig)

        XCTAssertEqual(reported.current, ["ext:a"])
        XCTAssertEqual(rig.player.currentTrack?.id, "b")
        XCTAssertTrue(rig.player.isPlaying)
    }

    func testADiscoverySongItsSourceCannotDeliverIsSkippedAfterOneRetry() async {
        let rig = Rig()
        let reported = unplayable(of: rig)
        rig.transport.answer { _ in .json(#"{"detail":"Unable to resolve discovery stream"}"#, status: 502) }
        rig.player.play(tracks: [discovery("a"), Samples.track("b")])
        await fail(rig)
        XCTAssertEqual(rig.player.state, .stalled)
        rig.scheduler.advance(by: 3)
        await fail(rig)
        XCTAssertEqual(reported.current, ["ext:a"])
        XCTAssertEqual(rig.player.currentTrack?.id, "b")

        // A library song keeps being retried.
        await fail(rig)
        rig.scheduler.advance(by: 3)
        await fail(rig)
        XCTAssertEqual(reported.current, ["ext:a"])
        XCTAssertEqual(rig.player.currentTrack?.id, "b")
        XCTAssertEqual(rig.player.state, .stalled)
    }

    func testExpiredSignInIsRefreshedOnce() async {
        let rig = Rig()
        rig.transport.answer { request in
            if request.url!.path == "/api/v1/auth/login" {
                return .json(#"{"token":"fresh","username":"listener","expires_at":1,"capabilities":{"service":"cadence","version":"1","discovery_enabled":true,"full_discovery_streaming":true,"save_to_library_enabled":true,"lyrics_enabled":true,"subsonic_proxy_enabled":true}}"#)
            }
            return .json(#"{"detail":"Session expired"}"#, status: 401)
        }
        rig.player.play(tracks: Samples.tracks("a"))
        await fail(rig)
        XCTAssertTrue(rig.decks.live.url!.absoluteString.contains("token=fresh"))

        await fail(rig)
        guard case .failed = rig.player.state else { return XCTFail("State is \(rig.player.state)") }
        XCTAssertEqual(rig.transport.paths.filter { $0 == "/api/v1/auth/login" }.count, 1)
    }

    func testAStreamThatNeverLoadsIsInvestigated() async {
        let rig = Rig()
        let reported = unplayable(of: rig)
        rig.transport.answer { _ in .json(#"{"detail":"Track not found"}"#, status: 404) }
        rig.player.play(tracks: Samples.tracks("a", "b"))
        rig.scheduler.advance(by: 30)
        await rig.player.settle()

        XCTAssertEqual(reported.current, ["a"])
        XCTAssertEqual(rig.player.currentTrack?.id, "b")
    }

    func testBufferingBeforeTheFirstSoundIsStillLoading() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.decks.live.ready()
        rig.decks.live.emit(.waiting)
        XCTAssertEqual(rig.player.state, .loading)
        rig.decks.live.emit(.playing)
        rig.decks.live.emit(.waiting)
        XCTAssertEqual(rig.player.state, .stalled)
    }

    func testAPauseFromTheSystemIsNoticed() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.start(duration: 200)
        rig.decks.live.emit(.paused)
        XCTAssertTrue(rig.player.isPlaying)
        rig.scheduler.advance(by: 0.5)
        XCTAssertFalse(rig.player.isPlaying)

        // The interruption notice arriving just after still allows a resume.
        rig.player.handleInterruptionBegan()
        rig.player.handleInterruptionEnded(shouldResume: true)
        XCTAssertTrue(rig.player.isPlaying)
    }

    func testABrokenDownloadIsOnlyDroppedAfterASecondFailure() async {
        final class Library: OfflineLibrary {
            var dropped: [String] = []
            func localFileURL(for trackId: String) -> URL? {
                dropped.contains(trackId) ? nil : URL(fileURLWithPath: "/downloads/\(trackId).mp3")
            }
            func localArtworkURL(for trackId: String) -> URL? { nil }
            func markPlayed(trackId: String) {}
            func discardUnreadableFile(trackId: String) { dropped.append(trackId) }
        }
        let library = Library()
        let rig = Rig()
        rig.player.offline = library
        rig.player.play(tracks: Samples.tracks("a"))
        XCTAssertTrue(rig.decks.live.url!.isFileURL)
        await fail(rig)
        XCTAssertTrue(library.dropped.isEmpty)
        XCTAssertTrue(rig.decks.live.url!.isFileURL)
        await fail(rig)
        XCTAssertEqual(library.dropped, ["a"])
        XCTAssertFalse(rig.decks.live.url!.isFileURL, "It streams instead")
    }

    func testTheDemoPlaysItsOwnMusicAndNotAnOldDownload() async {
        final class Library: OfflineLibrary {
            var dropped: [String] = []
            func localFileURL(for trackId: String) -> URL? { URL(fileURLWithPath: "/downloads/\(trackId).wav") }
            func localArtworkURL(for trackId: String) -> URL? { nil }
            func markPlayed(trackId: String) {}
            func discardUnreadableFile(trackId: String) { dropped.append(trackId) }
        }
        let library = Library()
        let demo = UserAccount(serverURL: "https://demo.example.com", username: "demo", password: "", isDemo: true)
        let rig = Rig(account: demo)
        rig.player.offline = library
        rig.player.play(tracks: [Samples.track("a", seconds: 20)])
        await waitUntil("the song is written", timeout: 20) { rig.decks.all.contains { $0.url != nil } }
        let file = rig.decks.live.url!
        XCTAssertFalse(file.path.contains("/downloads/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        // A file that can't be played ends with a message, not with one more try after the other.
        await fail(rig)
        XCTAssertEqual(rig.decks.live.url, file, "It is tried once more")
        await fail(rig)
        XCTAssertEqual(rig.player.state, .failed("This song can't be played right now."))
        XCTAssertTrue(library.dropped.isEmpty)

        rig.player.setAccount(nil)
        await waitUntil("the demo's files are gone") { !FileManager.default.fileExists(atPath: file.path) }
    }

    // MARK: - Defect 5: crossfade

    func testCrossfadeRampsWithEqualPowerAndHandsOver() {
        let rig = Rig(settings: PlaybackSettings(crossfadeDuration: 4, autoplay: false))
        rig.player.play(tracks: Samples.tracks("a", "b"))
        let outgoing = rig.start(duration: 200)
        outgoing.time(188)
        XCTAssertEqual(rig.decks.all.count, 2, "The next song is prepared")
        let incoming = rig.decks.all[1]
        XCTAssertEqual(incoming.volume, 0)
        incoming.ready(duration: 200)
        outgoing.time(196.5)

        XCTAssertEqual(rig.player.currentTrack?.id, "b")
        XCTAssertTrue(incoming.isPlaying)
        XCTAssertFalse(outgoing.isInvalidated)
        rig.scheduler.advance(by: 2)
        XCTAssertEqual(incoming.volume * incoming.volume + outgoing.volume * outgoing.volume, 1, accuracy: 0.01)
        rig.scheduler.advance(by: 2.1)
        XCTAssertTrue(outgoing.isInvalidated)
        XCTAssertEqual(incoming.volume, 1)
    }

    // MARK: - Defect 6: end of queue

    func testPlayAfterTheQueueEndedStartsAgain() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a", "b"))
        rig.player.next()
        rig.start().emit(.ended)
        XCTAssertEqual(rig.player.state, .ended)
        XCTAssertFalse(rig.player.isPlaying)

        rig.player.resume()
        XCTAssertEqual(rig.player.currentTrack?.id, "a")
        rig.start()
        XCTAssertEqual(rig.player.state, .playing)
    }

    // MARK: - Defect 7: interruptions and route changes

    func testACallDoesNotRestartPausedMusic() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.start()
        rig.player.pause()
        rig.player.handleInterruptionBegan()
        rig.player.handleInterruptionEnded(shouldResume: true)
        XCTAssertFalse(rig.player.isPlaying)
        XCTAssertFalse(rig.decks.live.isPlaying)
    }

    func testACallResumesMusicThatWasPlaying() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.start()
        rig.player.handleInterruptionBegan()
        rig.player.handleInterruptionBegan()
        XCTAssertFalse(rig.decks.live.isPlaying)
        rig.player.handleInterruptionEnded(shouldResume: true)
        XCTAssertTrue(rig.decks.live.isPlaying)
    }

    func testUnpluggingHeadphonesPausesAndStaysPaused() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.start()
        rig.player.handleInterruptionBegan()
        rig.player.handleRouteChange(
            reason: .oldDeviceUnavailable, previousOutputs: ["Headphones"], currentOutputs: ["Speaker"]
        )
        rig.player.handleInterruptionEnded(shouldResume: true)
        XCTAssertFalse(rig.player.isPlaying)
    }

    // MARK: - Defect 8: one ending per play

    private func count(_ signals: [ListeningSignal]) -> (started: Int, counted: Int, endings: [PlaybackEventKind]) {
        var started = 0, counted = 0
        var endings: [PlaybackEventKind] = []
        for signal in signals {
            switch signal {
            case .started: started += 1
            case .counted: counted += 1
            case .ended(_, let kind): endings.append(kind)
            }
        }
        return (started, counted, endings)
    }

    func testPauseAndReloadCountOnePlay() {
        let rig = Rig()
        let collected = signals(of: rig)
        rig.player.play(tracks: Samples.tracks("a"))
        rig.start(duration: 200)
        rig.listen(to: 60)
        rig.player.pause()
        rig.player.handleMediaServicesReset()
        rig.player.resume()
        rig.start(duration: 200)
        rig.listen(from: 60, to: 150)
        rig.decks.live.emit(.ended)

        let result = count(collected.current)
        XCTAssertEqual(result.started, 1)
        XCTAssertEqual(result.counted, 1)
        XCTAssertEqual(result.endings, [.playComplete])
    }

    func testThirtySecondsOfALongSongIsOnlyASkip() {
        let rig = Rig()
        let collected = signals(of: rig)
        rig.player.play(tracks: Samples.tracks("a", "b"))
        rig.start(duration: 200)
        rig.listen(to: 30)
        rig.player.next()

        let result = count(collected.current)
        XCTAssertEqual(result.counted, 0)
        XCTAssertEqual(result.endings, [.skip])
    }

    func testThirtySecondsOfAShortSongIsOnlyAPlay() {
        let rig = Rig()
        let collected = signals(of: rig)
        rig.player.play(tracks: [Samples.track("a", seconds: 50), Samples.track("b")])
        rig.start(duration: 50)
        rig.listen(to: 30)
        rig.player.next()

        let result = count(collected.current)
        XCTAssertEqual(result.counted, 1)
        XCTAssertEqual(result.endings, [.playComplete])
    }

    func testSeekingDoesNotCountAsListening() {
        let rig = Rig()
        let collected = signals(of: rig)
        rig.player.play(tracks: Samples.tracks("a", "b"))
        rig.start(duration: 200)
        rig.listen(to: 4)
        rig.player.seek(to: 190)
        rig.listen(from: 190, to: 200)
        rig.decks.live.emit(.ended)

        XCTAssertEqual(count(collected.current).endings, [.skip])
    }

    func testRepeatOneCountsEachRound() {
        let rig = Rig()
        let collected = signals(of: rig)
        rig.player.play(tracks: [Samples.track("a", seconds: 20)])
        rig.player.setRepeatMode(.one)
        rig.start(duration: 20)
        rig.listen(to: 20)
        rig.decks.live.emit(.ended)
        XCTAssertEqual(rig.decks.live.seeks, [0])
        rig.listen(to: 20)
        rig.decks.live.emit(.ended)

        let result = count(collected.current)
        XCTAssertEqual(result.started, 2)
        XCTAssertEqual(result.endings, [.playComplete, .playComplete])
    }

    func testARelaunchDoesNotStartASecondPlay() throws {
        let first = Rig()
        first.player.play(tracks: Samples.tracks("a"))
        first.start(duration: 200)
        first.listen(to: 60)
        first.player.pause()
        let saved = try XCTUnwrap(first.player.sessionSnapshot())
        XCTAssertEqual(saved.currentTime, 60)

        let second = Rig()
        let collected = signals(of: second)
        second.player.restoreSession(saved)
        second.player.resume()
        second.start(duration: 200)
        second.listen(from: 60, to: 130)
        second.decks.live.emit(.ended)

        let result = count(collected.current)
        XCTAssertEqual(result.started, 0)
        XCTAssertEqual(result.endings, [.playComplete])
        guard case .ended(let play, _) = collected.current.last else { return XCTFail("No ending") }
        XCTAssertEqual(play.playId, saved.openPlay?.playId)
        XCTAssertEqual(play.listenedSec, 130, accuracy: 0.001)
    }

    // MARK: - Defect 11: lock screen cover

    func testPausingAndSeekingKeepTheSameCover() {
        let rig = Rig()
        rig.player.play(tracks: [Samples.track("a", artwork: "/api/v1/artwork/cover")])
        rig.start(duration: 200)
        rig.player.pause()
        rig.player.seek(to: 20)
        rig.player.resume()

        let keys = Set(rig.system.published.compactMap { $0?.artworkKey })
        XCTAssertEqual(keys, ["/api/v1/artwork/cover"])
    }

    func testCoverIsLoadedOncePerKey() async {
        let cache = KeyedArtworkCache<String>()
        let loads = Locked(0)
        let arrived = Locked(false)
        func request() -> String? {
            cache.image(for: "k", load: {
                loads.withValue { $0 += 1 }
                return "cover"
            }, onLoad: { arrived.withValue { $0 = true } })
        }
        XCTAssertNil(request())
        XCTAssertNil(request())
        await waitUntil { arrived.current }
        XCTAssertEqual(request(), "cover")
        XCTAssertEqual(request(), "cover")
        XCTAssertEqual(loads.current, 1)
    }

    // MARK: - Features

    func testLoudnessLevellingOnlyTurnsDown() {
        XCTAssertEqual(LoudnessLeveller.volume(gainDb: 6, enabled: true), 1, accuracy: 0.001)
        XCTAssertEqual(LoudnessLeveller.volume(gainDb: 0, enabled: true), 1, accuracy: 0.001)
        XCTAssertEqual(LoudnessLeveller.volume(gainDb: -6, enabled: true), 0.501, accuracy: 0.001)
        XCTAssertEqual(LoudnessLeveller.volume(gainDb: 12, enabled: true), 1, accuracy: 0.001)
        XCTAssertEqual(LoudnessLeveller.volume(gainDb: nil, enabled: true), 1, accuracy: 0.001)
        XCTAssertEqual(LoudnessLeveller.volume(gainDb: -6, enabled: false), 1)

        let rig = Rig(capabilities: Samples.capabilities(.loudness))
        rig.player.play(tracks: [Samples.track("a", gain: -6)])
        XCTAssertEqual(rig.decks.live.volume, 0.501, accuracy: 0.001)
        rig.player.settings.loudnessLevelling = false
        XCTAssertEqual(rig.decks.live.volume, 1)
    }

    func testSleepTimerFadesPausesAndRestoresTheVolume() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a"))
        rig.start(duration: 200)
        rig.player.setSleepTimer(.minutes(1))
        rig.scheduler.advance(by: 45)
        XCTAssertEqual(rig.decks.live.volume, 1)
        rig.scheduler.advance(by: 10)
        XCTAssertLessThan(rig.decks.live.volume, 0.8)
        XCTAssertGreaterThan(rig.decks.live.volume, 0)
        rig.scheduler.advance(by: 6)
        XCTAssertNil(rig.player.sleepTimer)
        XCTAssertFalse(rig.player.isPlaying)
        XCTAssertEqual(rig.decks.live.volume, 1)
    }

    func testSleepAtTheEndOfTheSongStopsOnTheNextOne() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a", "b"))
        rig.start(duration: 200)
        rig.player.setSleepTimer(.endOfTrack)
        rig.decks.live.time(195)
        XCTAssertEqual(rig.decks.live.volume, 1)
        rig.scheduler.advance(by: 0.5)
        XCTAssertLessThan(rig.decks.live.volume, 1)
        rig.decks.live.emit(.ended)

        XCTAssertEqual(rig.player.currentTrack?.id, "b")
        XCTAssertFalse(rig.player.isPlaying)
        XCTAssertEqual(rig.player.state, .paused)
        XCTAssertNil(rig.player.sleepTimer)
    }

    func testStreamQualityFollowsTheNetwork() {
        let settings = PlaybackSettings(autoplay: false, mobileQuality: .limited(kbps: 128))
        let wifi = Rig(settings: settings)
        wifi.player.play(tracks: Samples.tracks("a"))
        XCTAssertFalse(wifi.decks.live.url!.absoluteString.contains("max_bitrate"))

        let mobile = Rig(settings: settings, network: .mobile)
        mobile.player.play(tracks: Samples.tracks("a"))
        XCTAssertTrue(mobile.decks.live.url!.absoluteString.contains("max_bitrate=128"))

        let direct = Rig(
            capabilities: .standaloneSubsonic, settings: settings, account: Samples.navidrome, network: .mobile
        )
        direct.player.play(tracks: Samples.tracks("a"))
        let url = direct.decks.live.url!.absoluteString
        XCTAssertTrue(url.contains("/rest/stream.view"))
        XCTAssertTrue(url.contains("maxBitRate=128"))
        XCTAssertTrue(url.contains("format=mp3"))
    }

    // MARK: - Defect 14: stop

    func testStopForgetsEverything() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a", "b"))
        let deck = rig.start()
        rig.player.setSleepTimer(.minutes(5))
        rig.player.stop()

        XCTAssertTrue(deck.isInvalidated)
        XCTAssertTrue(rig.player.queue.entries.isEmpty)
        XCTAssertEqual(rig.player.state, .idle)
        XCTAssertNil(rig.player.sleepTimer)
        XCTAssertNil(rig.system.published.last!)
        XCTAssertEqual(rig.system.openBackgroundWork, 0)
        rig.player.resume()
        XCTAssertEqual(rig.player.state, .idle)
    }
}
