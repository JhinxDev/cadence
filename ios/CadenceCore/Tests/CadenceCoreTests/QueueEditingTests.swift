import XCTest
@testable import CadenceCore

final class QueueEditingTests: XCTestCase {
    private func queue(_ ids: [String], startAt: Int = 0) -> QueueEngine {
        var queue = QueueEngine()
        queue.load(tracks: ids.map { Samples.track($0) }, startAt: startAt)
        return queue
    }

    private func ids(_ queue: QueueEngine) -> [String] {
        queue.tracks.map(\.id)
    }

    /// Defect 10a: shuffle must not stay lit on a new, unshuffled queue.
    func testANewQueueIsNotShuffled() {
        var engine = queue(["a", "b", "c"])
        engine.toggleShuffle()
        XCTAssertTrue(engine.isShuffled)
        engine.load(tracks: Samples.tracks("x", "y"))
        XCTAssertFalse(engine.isShuffled)
        XCTAssertNil(engine.unshuffledOrder)
        XCTAssertFalse(engine.canUndo)
    }

    /// Defect 10b: next must move on in repeat-one.
    func testNextMovesOnInRepeatOneButTheEndOfASongRepeats() {
        var engine = queue(["a", "b"])
        engine.setRepeatMode(.one)
        XCTAssertEqual(engine.advance()?.id, "a")
        XCTAssertEqual(engine.advance(userInitiated: true)?.id, "b")
        XCTAssertNil(engine.advance(userInitiated: true))
    }

    func testPlayNextAndAddToEnd() {
        var engine = queue(["a", "b"])
        engine.addToEnd(Samples.tracks("z"))
        engine.playNext(Samples.tracks("p", "q"))
        XCTAssertEqual(ids(engine), ["a", "p", "q", "b", "z"])
        XCTAssertTrue(engine.upNext[0].addedByListener)
        XCTAssertEqual(engine.lastChange, .playNext)
    }

    func testTheSameSongTwiceHasTwoEntryIds() {
        var engine = queue(["a", "b"])
        engine.addToEnd(Samples.tracks("a"))
        XCTAssertEqual(Set(engine.entries.map(\.id)).count, 3)
        engine.remove(entryId: engine.entries[2].id)
        XCTAssertEqual(ids(engine), ["a", "b"])
    }

    func testMoveRemoveAndClearCanBeUndone() {
        var engine = queue(["a", "b", "c", "d"])
        engine.move(entryId: engine.entries[3].id, toUpcomingOffset: 0)
        XCTAssertEqual(ids(engine), ["a", "d", "b", "c"])
        XCTAssertTrue(engine.undo())
        XCTAssertEqual(ids(engine), ["a", "b", "c", "d"])

        engine.remove(entryId: engine.entries[1].id)
        XCTAssertEqual(ids(engine), ["a", "c", "d"])
        XCTAssertTrue(engine.undo())
        XCTAssertEqual(ids(engine), ["a", "b", "c", "d"])

        engine.clearUpcoming()
        XCTAssertEqual(ids(engine), ["a"])
        XCTAssertTrue(engine.undo())
        XCTAssertEqual(ids(engine), ["a", "b", "c", "d"])
        XCTAssertFalse(engine.undo(), "Only the last change")
    }

    func testUndoKeepsSongsThatArrivedAfterTheEdit() {
        var engine = queue(["a", "b", "c"])
        engine.toggleShuffle()
        engine.playNext(Samples.tracks("mine"))
        XCTAssertEqual(engine.appendNew(Samples.tracks("b", "d", "e")), 2)

        XCTAssertTrue(engine.undo())

        XCTAssertEqual(Set(ids(engine)), ["a", "b", "c", "d", "e"])
        engine.setShuffled(false)
        XCTAssertEqual(ids(engine), ["a", "b", "c", "d", "e"])
    }

    func testUndoKeepsThePlayingSong() {
        var engine = queue(["a", "b", "c"])
        engine.playNext(Samples.tracks("p"))
        engine.advance()
        XCTAssertEqual(engine.currentTrack?.id, "p")
        engine.undo()
        XCTAssertEqual(engine.currentTrack?.id, "p")
        XCTAssertEqual(ids(engine), ["a", "p", "b", "c"])
    }

    func testShuffleKeepsTheCurrentSongAndCanBeTurnedOff() {
        let all = (0..<30).map { "s\($0)" }
        var engine = queue(all, startAt: 4)
        engine.setShuffled(true)
        XCTAssertEqual(engine.currentTrack?.id, "s4")
        XCTAssertEqual(Array(ids(engine).prefix(5)), Array(all.prefix(5)), "Played songs stay put")
        XCTAssertNotEqual(ids(engine), all)
        engine.setShuffled(false)
        XCTAssertEqual(ids(engine), all)
    }

    func testShufflePlayStartsWithTheChosenSong() {
        var engine = queue(["a", "b", "c", "d"], startAt: 2)
        engine.startShuffled()
        XCTAssertEqual(engine.currentIndex, 0)
        XCTAssertEqual(engine.currentTrack?.id, "c")
        XCTAssertEqual(Set(ids(engine)), ["a", "b", "c", "d"])
        engine.setShuffled(false)
        XCTAssertEqual(engine.currentTrack?.id, "c")
    }

    func testJumpByTrackIdPrefersTheNextOccurrence() {
        var engine = queue(["a", "b", "a", "c"], startAt: 1)
        engine.jump(toTrackId: "a")
        XCTAssertEqual(engine.currentIndex, 2)
        engine.jump(toTrackId: "b")
        XCTAssertEqual(engine.currentIndex, 1)
        XCTAssertNil(engine.jump(toTrackId: "missing"))
        XCTAssertEqual(engine.currentIndex, 1)
    }

    func testMovingKeepsTheCurrentSong() {
        var engine = queue(["a", "b", "c", "d"], startAt: 1)
        engine.moveUpcoming(from: IndexSet(integer: 1), to: 0)
        XCTAssertEqual(ids(engine), ["a", "b", "d", "c"])
        engine.move(entryId: engine.entries[0].id, toUpcomingOffset: 1)
        XCTAssertEqual(ids(engine), ["a", "b", "d", "c"], "Only upcoming songs move")
    }
}
