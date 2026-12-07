import Foundation

public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one
}

public struct QueueEngine: Sendable {
    public private(set) var tracks: [Track] = []
    public private(set) var currentIndex: Int = 0
    public var isShuffled: Bool = false
    public var repeatMode: RepeatMode = .off
    public var isRadioActive: Bool = false
    public var radioSessionId: String?
    public var radioMode: RadioMode = .balanced
    public var contextTitle: String?
    private var unshuffledIds: [String]?

    public init() {}

    public var currentTrack: Track? {
        guard tracks.indices.contains(currentIndex) else { return nil }
        return tracks[currentIndex]
    }

    public var upNextTracks: [Track] {
        guard currentIndex + 1 < tracks.count else { return [] }
        return Array(tracks[(currentIndex + 1)...])
    }

    public mutating func load(
        tracks: [Track],
        startAt index: Int = 0,
        radioSessionId: String? = nil,
        radioMode: RadioMode = .balanced,
        contextTitle: String? = nil
    ) {
        self.tracks = tracks
        self.currentIndex = tracks.indices.contains(index) ? index : 0
        self.radioSessionId = radioSessionId
        self.isRadioActive = radioSessionId != nil
        self.radioMode = radioMode
        self.contextTitle = contextTitle
        self.unshuffledIds = nil
    }

    public mutating func appendRadioTracks(_ more: [Track]) {
        let existingIds = Set(tracks.map(\.id))
        let fresh = more.filter { !existingIds.contains($0.id) }
        tracks.append(contentsOf: fresh)
    }

    public mutating func attachRadio(
        sessionId: String,
        mode: RadioMode,
        upcomingTracks: [Track],
        contextTitle: String? = nil
    ) {
        guard !tracks.isEmpty else {
            load(
                tracks: upcomingTracks,
                startAt: 0,
                radioSessionId: sessionId,
                radioMode: mode,
                contextTitle: contextTitle
            )
            return
        }
        let head = Array(tracks.prefix(currentIndex + 1))
        let seen = Set(head.map(\.id))
        let fresh = upcomingTracks.filter { !seen.contains($0.id) }
        tracks = head + fresh
        self.radioSessionId = sessionId
        self.isRadioActive = true
        self.radioMode = mode
        if let contextTitle {
            self.contextTitle = contextTitle
        }
    }

    public mutating func toggleShuffle() {
        isShuffled.toggle()
        guard currentIndex + 1 < tracks.count else {
            if !isShuffled { unshuffledIds = nil }
            return
        }
        let head = Array(tracks.prefix(currentIndex + 1))
        let tail = Array(tracks[(currentIndex + 1)...])
        if isShuffled {
            if unshuffledIds == nil {
                unshuffledIds = tracks.map(\.id)
            }
            tracks = head + tail.shuffled()
        } else if let order = unshuffledIds {
            var rank: [String: Int] = [:]
            for (idx, id) in order.enumerated() where rank[id] == nil {
                rank[id] = idx
            }
            let restoredTail = tail.enumerated().sorted { lhs, rhs in
                let r1 = rank[lhs.element.id] ?? (order.count + lhs.offset)
                let r2 = rank[rhs.element.id] ?? (order.count + rhs.offset)
                return r1 < r2
            }.map(\.element)
            tracks = head + restoredTail
            unshuffledIds = nil
        }
    }

    public mutating func replaceUpcoming(with more: [Track], mode: RadioMode) {
        guard !tracks.isEmpty else {
            load(tracks: more, radioSessionId: radioSessionId, radioMode: mode)
            return
        }
        let head = Array(tracks.prefix(currentIndex + 1))
        let existingIds = Set(head.map(\.id))
        let filtered = more.filter { !existingIds.contains($0.id) }
        tracks = head + filtered
        self.radioMode = mode
    }

    public mutating func advance() -> Track? {
        guard !tracks.isEmpty else { return nil }
        if repeatMode == .one {
            return currentTrack
        }
        if currentIndex + 1 < tracks.count {
            currentIndex += 1
            return currentTrack
        }
        if repeatMode == .all {
            if isShuffled, tracks.count > 2 {
                let lastId = currentTrack?.id
                tracks.shuffle()
                if tracks.first?.id == lastId {
                    tracks.swapAt(0, tracks.count - 1)
                }
            }
            currentIndex = 0
            return currentTrack
        }
        return nil
    }

    public mutating func previous() -> Track? {
        guard !tracks.isEmpty else { return nil }
        if currentIndex > 0 {
            currentIndex -= 1
        } else if repeatMode == .all {
            currentIndex = tracks.count - 1
        }
        return currentTrack
    }

    public mutating func jump(to index: Int) -> Track? {
        guard tracks.indices.contains(index) else { return nil }
        currentIndex = index
        return currentTrack
    }

    public mutating func removeUpcoming(atOffsets offsets: IndexSet) {
        let baseOffset = currentIndex + 1
        for offset in offsets.sorted(by: >) {
            let absolute = baseOffset + offset
            if tracks.indices.contains(absolute) {
                tracks.remove(at: absolute)
            }
        }
    }

    public mutating func moveUpcoming(from source: IndexSet, to destination: Int) {
        let baseOffset = currentIndex + 1
        guard baseOffset < tracks.count else { return }
        var upcoming = Array(tracks[baseOffset...])
        let validSource = source.filter { upcoming.indices.contains($0) }.sorted()
        guard !validSource.isEmpty else { return }
        let moving = validSource.map { upcoming[$0] }
        for index in validSource.reversed() {
            upcoming.remove(at: index)
        }
        let removedBeforeDest = validSource.filter { $0 < destination }.count
        let adjustedDest = min(max(0, destination - removedBeforeDest), upcoming.count)
        upcoming.insert(contentsOf: moving, at: adjustedDest)
        tracks = Array(tracks.prefix(baseOffset)) + upcoming
    }

    public mutating func markTrackSaved(extId: String, navidromeId: String) {
        for idx in tracks.indices where tracks[idx].id == extId {
            tracks[idx].inLibrary = true
            tracks[idx].isPreview = false
            tracks[idx].navidromeId = navidromeId
        }
    }

    public mutating func setStarred(trackId: String, starred: Bool) {
        for idx in tracks.indices where tracks[idx].id == trackId {
            tracks[idx].isStarred = starred
        }
    }

    public mutating func removeTrack(id: String) {
        let removedBeforeCurrent = tracks.enumerated().reduce(0) { count, pair in
            (pair.offset < currentIndex && pair.element.id == id) ? count + 1 : count
        }
        tracks.removeAll { $0.id == id }
        if tracks.isEmpty {
            currentIndex = 0
        } else {
            currentIndex = min(max(0, currentIndex - removedBeforeCurrent), tracks.count - 1)
        }
    }

    public func shouldFetchMoreRadio(lowWatermark: Int = 4) -> Bool {
        guard isRadioActive, radioSessionId != nil else { return false }
        let remaining = (tracks.count - 1) - currentIndex
        return remaining <= lowWatermark
    }
}
