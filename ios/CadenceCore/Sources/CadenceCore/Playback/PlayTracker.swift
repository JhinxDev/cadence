import Foundation

/// One play of one song, from the first sound to its single ending.
public struct PlayRecord: Codable, Sendable, Equatable {
    public let playId: String
    public let track: Track
    public var startedAt: Date
    /// Seconds actually heard; seeking does not count.
    public var listenedSec: TimeInterval
    public var durationSec: TimeInterval
    public var lastPosition: TimeInterval
    /// `play_start` has been reported.
    public var started: Bool
    public var reachedPlayPoint: Bool

    public init(
        playId: String = UUID().uuidString,
        track: Track,
        startedAt: Date,
        durationSec: TimeInterval,
        position: TimeInterval = 0
    ) {
        self.playId = playId
        self.track = track
        self.startedAt = startedAt
        self.listenedSec = 0
        self.durationSec = durationSec
        self.lastPosition = position
        self.started = false
        self.reachedPlayPoint = false
    }

    /// docs/API.md: a play counts when half the track or four minutes was heard.
    public var isComplete: Bool {
        listenedSec >= 240 || (durationSec > 0 && listenedSec >= durationSec * 0.5)
    }
}

public enum ListeningSignal: Sendable, Equatable {
    case started(PlayRecord)
    /// Enough was heard to count as a play (the moment to scrobble).
    case counted(PlayRecord)
    /// `playComplete` or `skip`. Exactly one per started play.
    case ended(PlayRecord, PlaybackEventKind)
}

struct PlayTracker: Sendable {
    private(set) var record: PlayRecord?
    private(set) var entryId: String?

    mutating func begin(entryId: String, track: Track, at position: TimeInterval, now: Date) {
        self.entryId = entryId
        record = PlayRecord(
            track: track,
            startedAt: now,
            durationSec: TimeInterval(track.durationSec),
            position: position
        )
    }

    /// Continues a play that was saved with the playback session.
    mutating func adopt(_ saved: PlayRecord, entryId: String?) {
        self.entryId = entryId
        record = saved
    }

    /// Call while audio is audible.
    mutating func progress(to position: TimeInterval, duration: TimeInterval, now: Date) -> [ListeningSignal] {
        guard var current = record else { return [] }
        if duration > 0 { current.durationSec = duration }
        let step = position - current.lastPosition
        current.lastPosition = position
        // A larger step is a jump, not listening.
        if step > 0 && step <= 10 { current.listenedSec += step }
        var signals: [ListeningSignal] = []
        if !current.started && current.listenedSec > 0 {
            current.started = true
            current.startedAt = now.addingTimeInterval(-current.listenedSec)
            signals.append(.started(current))
        }
        if current.started && !current.reachedPlayPoint && current.isComplete {
            current.reachedPlayPoint = true
            signals.append(.counted(current))
        }
        record = current
        return signals
    }

    mutating func didSeek(to position: TimeInterval) {
        record?.lastPosition = position
    }

    /// The listener or the queue ended the play.
    mutating func finish() -> ListeningSignal? {
        defer { record = nil; entryId = nil }
        guard let record, record.started else { return nil }
        return .ended(record, record.isComplete ? .playComplete : .skip)
    }

    /// The system ended the play (the stream broke). That is no skip by the listener, so only a
    /// play that already counts gets an ending.
    mutating func abandon() -> ListeningSignal? {
        defer { record = nil; entryId = nil }
        guard let record, record.started, record.isComplete else { return nil }
        return .ended(record, .playComplete)
    }
}
