import XCTest
@testable import CadenceCore

/// The next song is loaded beside the current one, so that skipping to it is instant.
@MainActor
final class PlaybackSmoothnessTests: XCTestCase {
    private final class Downloads: OfflineLibrary {
        var files: [String: URL] = [:]
        func localFileURL(for trackId: String) -> URL? { files[trackId] }
        func localArtworkURL(for trackId: String) -> URL? { nil }
        func markPlayed(trackId: String) {}
        func discardUnreadableFile(trackId: String) {}
    }

    private func playing(_ ids: [String] = ["a", "b", "c"], rig: Rig = Rig()) -> Rig {
        rig.player.play(tracks: ids.map { Samples.track($0) })
        rig.start(duration: 200)
        return rig
    }

    private func song(_ deck: FakeDeck) -> String? {
        deck.url?.lastPathComponent
    }

    /// The songs of every deck that is still in use, the playing one first.
    private func loaded(_ rig: Rig) -> [String] {
        rig.decks.all.filter { !$0.isInvalidated }.compactMap(song)
    }

    // MARK: - When the next song is loaded

    func testTheNextSongIsLoadedOnceTheCurrentOnePlaysSteadily() {
        let rig = playing()
        rig.listen(to: 2)
        XCTAssertEqual(loaded(rig), ["a"])
        rig.listen(from: 2, to: 4)
        XCTAssertEqual(loaded(rig), ["a", "b"])
        XCTAssertFalse(rig.decks.all[1].isPlaying)
        rig.listen(from: 4, to: 60)
        XCTAssertEqual(rig.decks.all.count, 2, "only one song is prepared")
    }

    func testAWellBufferedSongLetsTheNextOneLoadSooner() {
        let rig = playing()
        rig.decks.live.bufferedAhead = 120
        rig.listen(to: 2)
        XCTAssertEqual(loaded(rig), ["a", "b"])
    }

    func testSkippingQuicklyDoesNotLoadSongsAhead() {
        let rig = playing(["a", "b", "c", "d", "e", "f"])
        for _ in 0..<4 {
            rig.player.next()
            rig.start(duration: 200)
            rig.scheduler.advance(by: 0.4)
        }
        XCTAssertEqual(rig.decks.all.count, 1)
        XCTAssertEqual(loaded(rig), ["e"])
    }

    // MARK: - Next

    func testNextUsesTheReadyDeckAtOnceWithAShortFade() {
        let rig = playing()
        rig.listen(to: 4)
        let old = rig.decks.all[0], prepared = rig.decks.all[1]
        prepared.ready(duration: 210)

        rig.player.next()

        XCTAssertTrue(prepared.isPlaying)
        XCTAssertEqual(rig.decks.all.count, 2, "nothing is loaded again")
        XCTAssertEqual(rig.player.currentTrack?.id, "b")
        XCTAssertEqual(rig.player.duration, 210)
        XCTAssertFalse(old.isInvalidated, "the old song fades out")
        XCTAssertEqual(prepared.volume, 0)

        prepared.emit(.playing)
        XCTAssertEqual(rig.player.state, .playing)
        rig.scheduler.advance(by: 0.3)
        XCTAssertTrue(old.isInvalidated)
        XCTAssertEqual(prepared.volume, 1)
    }

    func testNextBeforeTheNextSongIsReadyLoadsItOnTheSameDeck() {
        let rig = playing()
        rig.listen(to: 4)
        let old = rig.decks.all[0], prepared = rig.decks.all[1]

        rig.player.next()

        XCTAssertTrue(old.isInvalidated)
        XCTAssertFalse(prepared.isPlaying)
        prepared.ready(duration: 200)
        XCTAssertTrue(prepared.isPlaying)
        XCTAssertEqual(rig.decks.all.count, 2)
    }

    func testPreviousAfterTheFirstSecondsRestartsBySeekingAndKeepsTheNextSong() {
        let rig = playing()
        rig.listen(to: 10)
        rig.player.previous()
        XCTAssertEqual(rig.decks.all[0].seeks, [0])
        XCTAssertEqual(loaded(rig), ["a", "b"])
    }

    func testTheQueueStartingWithThePreparedSongUsesIt() {
        let rig = playing()
        rig.listen(to: 4)
        let prepared = rig.decks.all[1]
        prepared.ready(duration: 200)

        rig.player.play(tracks: Samples.tracks("b", "z"))

        XCTAssertTrue(prepared.isPlaying)
        XCTAssertEqual(rig.decks.all.count, 2)
    }

    // MARK: - Changes of what comes next

    func testEditsReplaceThePreparedSongOnceTheyStop() {
        let rig = playing()
        rig.listen(to: 4)
        let old = rig.decks.all[1]

        rig.player.playNext(Samples.tracks("x"))
        XCTAssertTrue(old.isInvalidated)
        rig.scheduler.advance(by: 0.5)
        rig.player.playNext(Samples.tracks("y"))
        rig.listen(from: 4, to: 8)
        XCTAssertEqual(rig.decks.all.count, 2, "waits while the queue is still being changed")

        rig.scheduler.advance(by: 1)
        XCTAssertEqual(rig.decks.all.count, 3)
        XCTAssertEqual(loaded(rig), ["a", "y"])
    }

    func testASongAddedAfterTheLastOneIsPrepared() {
        let rig = playing(["a"])
        rig.listen(to: 4)
        rig.player.addToQueue(Samples.tracks("b"))
        rig.scheduler.advance(by: 1)
        XCTAssertEqual(loaded(rig), ["a", "b"])
        rig.player.undoLastQueueChange()
        XCTAssertEqual(loaded(rig), ["a"])
    }

    func testRepeatingTheQueuePreparesTheFirstSongAfterTheLast() {
        let rig = playing(["a", "b"])
        rig.player.next()
        rig.start(duration: 200)
        rig.listen(to: 4)
        XCTAssertEqual(loaded(rig), ["b"])
        rig.player.cycleRepeatMode()
        XCTAssertEqual(rig.player.queue.repeatMode, .all)
        rig.scheduler.advance(by: 1)
        XCTAssertEqual(loaded(rig), ["b", "a"])
    }

    func testAChangedQualityDropsThePreparedSong() {
        let rig = playing()
        rig.listen(to: 4)
        rig.player.settings.crossfadeDuration = 4
        XCTAssertEqual(loaded(rig), ["a", "b"], "a fade length does not change the download")
        rig.player.settings.wifiQuality = .limited(kbps: 128)
        XCTAssertEqual(loaded(rig), ["a"])
    }

    func testSleepAtTheEndOfTheSongKeepsNextInstantWithoutCrossfading() {
        let rig = playing(rig: Rig(settings: PlaybackSettings(crossfadeDuration: 8, autoplay: false)))
        rig.listen(to: 4)
        rig.decks.all[1].ready(duration: 200)
        rig.player.setSleepTimer(.endOfTrack)
        XCTAssertEqual(loaded(rig), ["a", "b"])
        rig.listen(from: 4, to: 198)
        XCTAssertFalse(rig.decks.all[1].isPlaying)
        XCTAssertEqual(rig.player.currentTrack?.id, "a")
    }

    // MARK: - Weak networks

    func testAStalledSongThatKeepsReceivingIsNotReloaded() {
        let rig = playing()
        let deck = rig.decks.live
        rig.listen(to: 10)
        deck.bufferedAhead = 0
        deck.emit(.stalled)
        for buffered in [3.0, 6, 9] {
            deck.bufferedAhead = buffered
            rig.scheduler.advance(by: 20)
            XCTAssertFalse(deck.isInvalidated)
            XCTAssertEqual(rig.player.state, .stalled)
        }
        deck.emit(.playing)
        XCTAssertEqual(rig.player.state, .playing)
    }

    func testAStalledSongThatReceivesNothingIsReloadedWhereItWas() {
        let rig = playing()
        rig.listen(to: 10)
        let deck = rig.decks.live
        deck.bufferedAhead = 0
        deck.emit(.stalled)
        rig.scheduler.advance(by: 20)
        XCTAssertTrue(deck.isInvalidated)
        let fresh = rig.decks.live
        XCTAssertEqual(song(fresh), "a")
        fresh.ready(duration: 200)
        XCTAssertEqual(fresh.seeks, [10])
    }

    func testAStallDropsAHalfLoadedNextSong() {
        let rig = playing()
        rig.listen(to: 4)
        let prepared = rig.decks.all[1]
        rig.decks.all[0].emit(.stalled)
        XCTAssertTrue(prepared.isInvalidated)
    }

    func testASlowStartThatKeepsReceivingIsNotGivenUp() {
        let rig = Rig()
        rig.player.play(tracks: Samples.tracks("a", "b"))
        let deck = rig.decks.live
        deck.bufferedAhead = 2
        rig.scheduler.advance(by: 30)
        XCTAssertFalse(deck.isInvalidated)
        XCTAssertEqual(rig.player.state, .loading)
    }

    func testASlowSongIsNotComparedWithWhatTheSongBeforeHadBuffered() {
        let rig = playing()
        rig.listen(to: 2)
        rig.decks.live.bufferedAhead = 180
        rig.player.jump(toTrackId: "c")
        let deck = rig.decks.live
        XCTAssertEqual(song(deck), "c")
        deck.bufferedAhead = 2
        rig.scheduler.advance(by: 30)
        XCTAssertFalse(deck.isInvalidated)
        XCTAssertEqual(rig.player.state, .loading)
    }

    // MARK: - Asking the server ahead

    private func asked(_ rig: Rig) -> [[String]] {
        rig.transport.requests
            .filter { $0.url?.path == "/api/v1/stream/prefetch" }
            .map { $0.json["track_ids"] as? [String] ?? [] }
    }

    private func catalog(_ numbers: ClosedRange<Int>) -> [Track] {
        numbers.map { number in
            var track = Samples.track("ext:\(number)")
            track.inLibrary = false
            return track
        }
    }

    func testTheServerIsAskedForEachComingCatalogSongOnce() async {
        let rig = Rig()
        rig.player.play(tracks: catalog(1...6))
        rig.scheduler.advance(by: 1)
        await rig.player.settle()
        XCTAssertEqual(asked(rig), [["ext:2", "ext:3", "ext:4"]])

        rig.player.next()
        rig.player.next()
        rig.scheduler.advance(by: 1)
        await rig.player.settle()
        XCTAssertEqual(asked(rig), [["ext:2", "ext:3", "ext:4"], ["ext:5", "ext:6"]])

        rig.player.previous()
        rig.scheduler.advance(by: 1)
        await rig.player.settle()
        XCTAssertEqual(asked(rig).count, 2)
    }

    func testDownloadedAndLibrarySongsAreNotAskedFor() async {
        let rig = Rig()
        let downloads = Downloads()
        downloads.files["ext:2"] = URL(fileURLWithPath: "/tmp/two.mp3")
        rig.player.offline = downloads
        rig.player.play(tracks: catalog(1...2) + Samples.tracks("mine") + catalog(3...3))
        rig.scheduler.advance(by: 1)
        await rig.player.settle()
        XCTAssertEqual(asked(rig), [["ext:3"]])
    }

    func testARequestThatDidNotGetThroughIsMadeAgain() async {
        let transport = FakeTransport { _ in .failure(.timedOut) }
        let rig = Rig(transport: transport)
        rig.player.play(tracks: catalog(1...3))
        rig.scheduler.advance(by: 1)
        await rig.player.settle()

        transport.answer { _ in .json("{}") }
        rig.player.playNext(Samples.tracks("mine"))
        rig.scheduler.advance(by: 1)
        await rig.player.settle()

        XCTAssertEqual(asked(rig), [["ext:2", "ext:3"], ["ext:2", "ext:3"]])
    }

    func testAPlainNavidromeServerIsNotAsked() async {
        let rig = Rig(account: Samples.navidrome)
        rig.player.play(tracks: catalog(1...4))
        rig.scheduler.advance(by: 1)
        await rig.player.settle()
        XCTAssertTrue(asked(rig).isEmpty)
    }
}
