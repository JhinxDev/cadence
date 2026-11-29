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
        savedAt: Date = Date()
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
    }
}

public final class PlaybackSessionStore: Sendable {
    private static let maxPersistedTracks = 150
    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Cadence", isDirectory: true)
            self.fileURL = appSupport.appendingPathComponent("playback-session.json")
        }
    }

    public func save(_ snapshot: PlaybackSessionSnapshot) {
        guard !snapshot.tracks.isEmpty, snapshot.tracks.indices.contains(snapshot.currentIndex) else {
            return
        }

        let windowedTracks: [Track]
        let adjustedIndex: Int
        if snapshot.tracks.count > Self.maxPersistedTracks {
            let halfBefore = 30
            let start = max(0, min(snapshot.currentIndex - halfBefore, snapshot.tracks.count - Self.maxPersistedTracks))
            let end = min(snapshot.tracks.count, start + Self.maxPersistedTracks)
            windowedTracks = Array(snapshot.tracks[start..<end])
            adjustedIndex = snapshot.currentIndex - start
        } else {
            windowedTracks = snapshot.tracks
            adjustedIndex = snapshot.currentIndex
        }

        let compact = PlaybackSessionSnapshot(
            tracks: windowedTracks,
            currentIndex: adjustedIndex,
            currentTime: max(0, snapshot.currentTime),
            duration: max(1, snapshot.duration),
            contextTitle: snapshot.contextTitle,
            radioSessionId: snapshot.radioSessionId,
            radioMode: snapshot.radioMode,
            isRadioActive: snapshot.isRadioActive,
            isShuffled: snapshot.isShuffled,
            repeatMode: snapshot.repeatMode,
            selectedMood: snapshot.selectedMood,
            savedAt: snapshot.savedAt
        )

        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(compact) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public func load() -> PlaybackSessionSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(PlaybackSessionSnapshot.self, from: data),
              !decoded.tracks.isEmpty,
              decoded.tracks.indices.contains(decoded.currentIndex) else {
            return nil
        }
        return decoded
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
