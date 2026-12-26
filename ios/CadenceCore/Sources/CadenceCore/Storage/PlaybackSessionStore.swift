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

public final class PlaybackSessionStore: Sendable {
    private static let maxPersistedTracks = 150
    private let fileURL: URL
    private let disk = DiskWriter(label: "dev.jhinx.cadence.session")

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? AccountStorage.defaultRoot().appendingPathComponent("playback-session.json")
    }

    /// Encodes and writes in the background.
    public func save(_ snapshot: PlaybackSessionSnapshot) {
        guard !snapshot.tracks.isEmpty, snapshot.tracks.indices.contains(snapshot.currentIndex) else { return }
        disk.write(to: fileURL) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return try? encoder.encode(snapshot.windowed(limit: Self.maxPersistedTracks))
        }
    }

    public func load() -> PlaybackSessionSnapshot? {
        guard let data = disk.read(fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(PlaybackSessionSnapshot.self, from: data),
              decoded.tracks.indices.contains(decoded.currentIndex) else {
            return nil
        }
        return decoded
    }

    public func clear() {
        disk.remove(fileURL)
    }

    public func flush() {
        disk.flush()
    }
}
