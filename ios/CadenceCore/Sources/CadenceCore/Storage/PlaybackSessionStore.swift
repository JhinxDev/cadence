import Foundation

public struct PlaybackSessionSnapshot: Codable, Sendable, Equatable {
    public let tracks: [Track]
    public let currentIndex: Int
    public let currentTime: TimeInterval
    public let duration: TimeInterval
    public let contextTitle: String?
    public let radioSessionId: String?
    public let radioMode: RadioMode
    public let isRadioActive: Bool
    public let isShuffled: Bool
    public let repeatMode: RepeatMode
    public let selectedMood: String
    public let savedAt: Date
    public let context: PlaybackContext?
    /// The play that was under way, so that a relaunch does not count it twice.
    public let openPlay: PlayRecord?
    public let unshuffledOrder: [Int]?
    public let listenerAdded: [Int]?

    public init(
        tracks: [Track],
        currentIndex: Int,
        currentTime: TimeInterval,
        duration: TimeInterval,
        contextTitle: String? = nil,
        radioSessionId: String? = nil,
        radioMode: RadioMode = .balanced,
        isRadioActive: Bool = false,
        isShuffled: Bool = false,
        repeatMode: RepeatMode = .off,
        selectedMood: String = "All",
        savedAt: Date = Date(),
        context: PlaybackContext? = nil,
        openPlay: PlayRecord? = nil,
        unshuffledOrder: [Int]? = nil,
        listenerAdded: [Int]? = nil
    ) {
        self.tracks = tracks
        self.currentIndex = currentIndex
        self.currentTime = currentTime
        self.duration = duration
        self.contextTitle = contextTitle
        self.radioSessionId = radioSessionId
        self.radioMode = radioMode
        self.isRadioActive = isRadioActive
        self.isShuffled = isShuffled
        self.repeatMode = repeatMode
        self.selectedMood = selectedMood
        self.savedAt = savedAt
        self.context = context
        self.openPlay = openPlay
        self.unshuffledOrder = unshuffledOrder
        self.listenerAdded = listenerAdded
    }

    /// The same queue at another place in it.
    func at(
        index: Int,
        time: TimeInterval,
        duration: TimeInterval,
        savedAt: Date,
        openPlay: PlayRecord?
    ) -> PlaybackSessionSnapshot {
        PlaybackSessionSnapshot(
            tracks: tracks,
            currentIndex: index,
            currentTime: time,
            duration: duration,
            contextTitle: contextTitle,
            radioSessionId: radioSessionId,
            radioMode: radioMode,
            isRadioActive: isRadioActive,
            isShuffled: isShuffled,
            repeatMode: repeatMode,
            selectedMood: selectedMood,
            savedAt: savedAt,
            context: context,
            openPlay: openPlay,
            unshuffledOrder: unshuffledOrder,
            listenerAdded: listenerAdded
        )
    }

    /// Everything that only changes when the queue is edited.
    var withoutPosition: PlaybackSessionSnapshot {
        at(index: 0, time: 0, duration: 0, savedAt: .distantPast, openPlay: nil)
    }

    /// At most `limit` songs around the current one.
    func windowed(limit: Int) -> PlaybackSessionSnapshot {
        var start = 0
        var kept = tracks
        if tracks.count > limit {
            start = max(0, min(currentIndex - 30, tracks.count - limit))
            kept = Array(tracks[start..<min(tracks.count, start + limit)])
        }
        func shifted(_ positions: [Int]?) -> [Int]? {
            positions?.map { $0 - start }.filter { kept.indices.contains($0) }
        }
        return PlaybackSessionSnapshot(
            tracks: kept,
            currentIndex: currentIndex - start,
            currentTime: max(0, currentTime),
            duration: max(1, duration),
            contextTitle: contextTitle,
            radioSessionId: radioSessionId,
            radioMode: radioMode,
            isRadioActive: isRadioActive,
            isShuffled: isShuffled,
            repeatMode: repeatMode,
            selectedMood: selectedMood,
            savedAt: savedAt,
            context: context,
            openPlay: openPlay,
            unshuffledOrder: shifted(unshuffledOrder),
            listenerAdded: shifted(listenerAdded)
        )
    }
}

/// The queue is kept in one file, written when it changes, and the place in it in a small second
/// file, written every few seconds.
public final class PlaybackSessionStore: Sendable {
    private struct Place: Codable {
        let currentIndex: Int
        /// The song at that index, so that a place never applies to another queue.
        let trackId: String
        let currentTime: TimeInterval
        let duration: TimeInterval
        let savedAt: Date
        let openPlay: PlayRecord?
    }

    private static let maxPersistedTracks = 150
    private let fileURL: URL
    private let placeURL: URL
    private let disk = DiskWriter(label: "dev.jhinx.cadence.session")
    /// The queue as it is on disk. Only touched on the disk queue.
    private let written = Locked<PlaybackSessionSnapshot?>(nil)

    public init(fileURL: URL? = nil) {
        let url = fileURL ?? AccountStorage.defaultRoot().appendingPathComponent("playback-session.json")
        self.fileURL = url
        placeURL = url.deletingPathExtension().appendingPathExtension("position.json")
    }

    /// Encodes and writes in the background.
    public func save(_ snapshot: PlaybackSessionSnapshot) {
        guard !snapshot.tracks.isEmpty, snapshot.tracks.indices.contains(snapshot.currentIndex) else { return }
        disk.run { [fileURL, placeURL, written] in
            let kept = snapshot.windowed(limit: Self.maxPersistedTracks)
            let queue = kept.withoutPosition
            if written.current != queue {
                guard let data = Self.encode(kept), DiskWriter.save(data, to: fileURL) else { return }
                written.withValue { $0 = queue }
            }
            let place = Place(
                currentIndex: kept.currentIndex,
                trackId: kept.tracks[kept.currentIndex].id,
                currentTime: kept.currentTime,
                duration: kept.duration,
                savedAt: kept.savedAt,
                openPlay: kept.openPlay
            )
            if let data = Self.encode(place) { DiskWriter.save(data, to: placeURL) }
        }
    }

    public func load() -> PlaybackSessionSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = disk.read(fileURL),
              let queue = try? decoder.decode(PlaybackSessionSnapshot.self, from: data),
              queue.tracks.indices.contains(queue.currentIndex) else {
            return nil
        }
        guard let data = disk.read(placeURL),
              let place = try? decoder.decode(Place.self, from: data),
              queue.tracks.indices.contains(place.currentIndex),
              queue.tracks[place.currentIndex].id == place.trackId else {
            return queue
        }
        return queue.at(
            index: place.currentIndex,
            time: place.currentTime,
            duration: place.duration,
            savedAt: place.savedAt,
            openPlay: place.openPlay
        )
    }

    public func clear() {
        disk.remove(fileURL)
        disk.remove(placeURL)
        written.withValue { $0 = nil }
    }

    public func flush() {
        disk.flush()
    }

    private static func encode<Value: Encodable>(_ value: Value) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(value)
    }
}
