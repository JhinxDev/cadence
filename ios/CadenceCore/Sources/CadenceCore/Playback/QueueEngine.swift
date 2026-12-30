import Foundation

public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one
}

/// One slot in the queue. The same song can sit in the queue twice, so lists use this id.
public struct QueueEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public var track: Track
    /// Added with "play next" or "add to queue". Radio updates never drop these.
    public var addedByListener: Bool
}

/// The last thing the listener did to the queue, for an "Undo" label.
public enum QueueChange: String, Sendable {
    case playNext
    case addToQueue
    case move
    case remove
    case clearUpcoming
    case shuffle
    case repeatMode
}

public struct QueueEngine: Sendable {
    public private(set) var entries: [QueueEntry] = []
    public private(set) var currentIndex: Int = 0
    public private(set) var isShuffled: Bool = false
    public var repeatMode: RepeatMode = .off
    public var isRadioActive: Bool = false
    public var radioSessionId: String?
    public var radioMode: RadioMode = .balanced
    public var contextTitle: String?
    public private(set) var lastChange: QueueChange?

    private var unshuffledIds: [String]?
    private var nextSerial = 0
    private var undoState: UndoState?

    private struct UndoState: Sendable {
        var entries: [QueueEntry]
        var currentIndex: Int
        var isShuffled: Bool
        var unshuffledIds: [String]?
        var repeatMode: RepeatMode
        var isRadioActive: Bool
    }

    public init() {}

    // MARK: - Reading

    public var tracks: [Track] { entries.map(\.track) }

    public var currentEntry: QueueEntry? {
        entries.indices.contains(currentIndex) ? entries[currentIndex] : nil
    }

    public var currentTrack: Track? { currentEntry?.track }

    public var upNext: [QueueEntry] {
        guard currentIndex + 1 < entries.count else { return [] }
        return Array(entries[(currentIndex + 1)...])
    }

    public var upNextTracks: [Track] { upNext.map(\.track) }

    public var canUndo: Bool { undoState != nil }

    /// What `advance` would land on, without moving. Nil when that is not known yet.
    public func peekNext(userInitiated: Bool = false) -> QueueEntry? {
        guard !entries.isEmpty else { return nil }
        if repeatMode == .one && !userInitiated { return nil }
        if currentIndex + 1 < entries.count { return entries[currentIndex + 1] }
        if repeatMode == .all && !isShuffled { return entries[0] }
        return nil
    }

    public var hasNext: Bool {
        !entries.isEmpty && (currentIndex + 1 < entries.count || repeatMode == .all)
    }

    public func shouldFetchMoreRadio(lowWatermark: Int = 4) -> Bool {
        guard isRadioActive, radioSessionId != nil else { return false }
        return (entries.count - 1) - currentIndex <= lowWatermark
    }

    // MARK: - Loading

    private mutating func makeEntry(_ track: Track, addedByListener: Bool = false) -> QueueEntry {
        nextSerial += 1
        return QueueEntry(id: "q\(nextSerial)", track: track, addedByListener: addedByListener)
    }

    private mutating func makeEntries(_ tracks: [Track], addedByListener: Bool = false) -> [QueueEntry] {
        tracks.map { makeEntry($0, addedByListener: addedByListener) }
    }

    /// A new queue is never shuffled, whatever the old one was.
    public mutating func load(
        tracks: [Track],
        startAt index: Int = 0,
        radioSessionId: String? = nil,
        radioMode: RadioMode = .balanced,
        contextTitle: String? = nil
    ) {
        entries = makeEntries(tracks)
        currentIndex = tracks.indices.contains(index) ? index : 0
        self.radioSessionId = radioSessionId
        self.isRadioActive = radioSessionId != nil
        self.radioMode = radioMode
        self.contextTitle = contextTitle
        isShuffled = false
        unshuffledIds = nil
        undoState = nil
        lastChange = nil
    }

    /// Keeps the current song first and shuffles all the others, for "shuffle play".
    public mutating func startShuffled() {
        guard let current = currentEntry else { return }
        var others = entries
        others.remove(at: currentIndex)
        unshuffledIds = entries.map(\.id)
        entries = [current] + others.shuffled()
        currentIndex = 0
        isShuffled = true
        undoState = nil
        lastChange = nil
    }

    /// Puts back what a saved session knew. `order` lists positions in the current entries, in
    /// their unshuffled order.
    public mutating func restore(shuffled: Bool, order: [Int]?, listenerAdded: [Int]?) {
        for index in listenerAdded ?? [] where entries.indices.contains(index) {
            entries[index].addedByListener = true
        }
        isShuffled = shuffled
        unshuffledIds = shuffled ? order.map { positions in
            positions.compactMap { entries.indices.contains($0) ? entries[$0].id : nil }
        } : nil
    }

    public var unshuffledOrder: [Int]? {
        guard let unshuffledIds else { return nil }
        var positions: [String: Int] = [:]
        for (index, entry) in entries.enumerated() { positions[entry.id] = index }
        return unshuffledIds.compactMap { positions[$0] }
    }

    // MARK: - Listener edits (each can be undone)

    private mutating func remember(_ change: QueueChange) {
        undoState = UndoState(
            entries: entries,
            currentIndex: currentIndex,
            isShuffled: isShuffled,
            unshuffledIds: unshuffledIds,
            repeatMode: repeatMode,
            isRadioActive: isRadioActive
        )
        lastChange = change
    }

    public mutating func playNext(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        remember(.playNext)
        let added = makeEntries(tracks, addedByListener: true)
        let anchor = currentEntry?.id
        let position = entries.isEmpty ? 0 : currentIndex + 1
        entries.insert(contentsOf: added, at: position)
        if var order = unshuffledIds {
            let after = anchor.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? order.count
            order.insert(contentsOf: added.map(\.id), at: after)
            unshuffledIds = order
        }
    }

    public mutating func addToEnd(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        remember(.addToQueue)
        let added = makeEntries(tracks, addedByListener: true)
        entries.append(contentsOf: added)
        unshuffledIds?.append(contentsOf: added.map(\.id))
    }

    /// Offsets count from the first upcoming song; `destination` follows SwiftUI's `onMove`.
    public mutating func moveUpcoming(from source: IndexSet, to destination: Int) {
        let base = currentIndex + 1
        guard base < entries.count else { return }
        var upcoming = Array(entries[base...])
        let valid = source.filter { upcoming.indices.contains($0) }.sorted()
        guard !valid.isEmpty else { return }
        let moving = valid.map { upcoming[$0] }
        for index in valid.reversed() { upcoming.remove(at: index) }
        let removedBefore = valid.filter { $0 < destination }.count
        upcoming.insert(contentsOf: moving, at: min(max(0, destination - removedBefore), upcoming.count))
        guard upcoming.map(\.id) != entries[base...].map(\.id) else { return }
        remember(.move)
        entries = Array(entries.prefix(base)) + upcoming
    }

    /// Moves an upcoming entry so that it ends up `offset` places after the current song.
    public mutating func move(entryId: String, toUpcomingOffset offset: Int) {
        let base = currentIndex + 1
        guard let index = entries.firstIndex(where: { $0.id == entryId }), index >= base else { return }
        var upcoming = Array(entries[base...])
        let moving = upcoming.remove(at: index - base)
        upcoming.insert(moving, at: min(max(0, offset), upcoming.count))
        guard upcoming.map(\.id) != entries[base...].map(\.id) else { return }
        remember(.move)
        entries = Array(entries.prefix(base)) + upcoming
    }

    public mutating func removeUpcoming(atOffsets offsets: IndexSet) {
        let base = currentIndex + 1
        let ids = offsets.compactMap { entries.indices.contains(base + $0) ? entries[base + $0].id : nil }
        remove(ids: Set(ids))
    }

    public mutating func remove(entryId: String) {
        remove(ids: [entryId])
    }

    public mutating func removeTrack(id: String) {
        remove(ids: Set(entries.filter { $0.track.id == id }.map(\.id)))
    }

    /// Removing the current entry makes the following one current.
    private mutating func remove(ids: Set<String>) {
        guard entries.contains(where: { ids.contains($0.id) }) else { return }
        remember(.remove)
        let removedBefore = entries.prefix(currentIndex).filter { ids.contains($0.id) }.count
        entries.removeAll { ids.contains($0.id) }
        unshuffledIds?.removeAll { ids.contains($0) }
        currentIndex = entries.isEmpty ? 0 : min(max(0, currentIndex - removedBefore), entries.count - 1)
    }

    /// Also stops the radio, which would otherwise refill the queue at once.
    public mutating func clearUpcoming() {
        guard currentIndex + 1 < entries.count || isRadioActive else { return }
        remember(.clearUpcoming)
        entries = Array(entries.prefix(currentIndex + 1))
        isRadioActive = false
    }

    public mutating func setShuffled(_ shuffled: Bool) {
        guard shuffled != isShuffled else { return }
        remember(.shuffle)
        isShuffled = shuffled
        let head = Array(entries.prefix(currentIndex + 1))
        let tail = Array(entries.dropFirst(currentIndex + 1))
        if shuffled {
            unshuffledIds = entries.map(\.id)
            entries = head + tail.shuffled()
        } else if let order = unshuffledIds {
            var rank: [String: Int] = [:]
            for (index, id) in order.enumerated() { rank[id] = index }
            let restored = tail.enumerated().sorted { lhs, rhs in
                (rank[lhs.element.id] ?? order.count + lhs.offset) < (rank[rhs.element.id] ?? order.count + rhs.offset)
            }.map(\.element)
            entries = head + restored
            unshuffledIds = nil
        }
    }

    public mutating func toggleShuffle() {
        setShuffled(!isShuffled)
    }

    public mutating func setRepeatMode(_ mode: RepeatMode) {
        guard mode != repeatMode else { return }
        remember(.repeatMode)
        repeatMode = mode
    }

    /// Takes back the last listener edit. The song that is playing now stays current.
    @discardableResult
    public mutating func undo() -> Bool {
        guard let state = undoState else { return false }
        let playing = currentEntry
        entries = state.entries
        currentIndex = state.currentIndex
        if let playing {
            if let index = entries.firstIndex(where: { $0.id == playing.id }) {
                currentIndex = index
            } else {
                // The current song was only added by the edit being undone.
                currentIndex = min(entries.isEmpty ? 0 : state.currentIndex + 1, entries.count)
                entries.insert(playing, at: currentIndex)
            }
        }
        currentIndex = entries.isEmpty ? 0 : min(currentIndex, entries.count - 1)
        isShuffled = state.isShuffled
        unshuffledIds = state.unshuffledIds
        repeatMode = state.repeatMode
        isRadioActive = state.isRadioActive
        undoState = nil
        lastChange = nil
        return true
    }

    // MARK: - Songs that come later

    /// Appends songs that are not queued yet. Returns how many were added.
    @discardableResult
    public mutating func appendNew(_ more: [Track]) -> Int {
        var known = Set(entries.map(\.track.id))
        let fresh = makeEntries(more.filter { known.insert($0.id).inserted })
        entries.append(contentsOf: fresh)
        unshuffledIds?.append(contentsOf: fresh.map(\.id))
        // Undo takes back the listener's edit, not the songs that were added since.
        undoState?.entries.append(contentsOf: fresh)
        undoState?.unshuffledIds?.append(contentsOf: fresh.map(\.id))
        return fresh.count
    }

    // MARK: - Radio

    /// Replaces what comes next with radio songs, keeping what the listener queued.
    public mutating func attachRadio(
        sessionId: String,
        mode: RadioMode,
        upcomingTracks: [Track],
        contextTitle: String? = nil
    ) {
        radioSessionId = sessionId
        isRadioActive = true
        if let contextTitle { self.contextTitle = contextTitle }
        replaceUpcoming(with: upcomingTracks, mode: mode)
    }

    public mutating func replaceUpcoming(with more: [Track], mode: RadioMode) {
        radioMode = mode
        let head = Array(entries.prefix(currentIndex + 1))
        let kept = upNext.filter(\.addedByListener)
        var known = Set((head + kept).map(\.track.id))
        let fresh = makeEntries(more.filter { known.insert($0.id).inserted })
        entries = head + kept + fresh
        isShuffled = false
        unshuffledIds = nil
        undoState = nil
        lastChange = nil
    }

    // MARK: - Moving

    /// The next song. At the end of a track repeat-one stays put; a listener's "next" moves on.
    @discardableResult
    public mutating func advance(userInitiated: Bool = false) -> Track? {
        guard !entries.isEmpty else { return nil }
        if repeatMode == .one && !userInitiated { return currentTrack }
        if currentIndex + 1 < entries.count {
            currentIndex += 1
            return currentTrack
        }
        guard repeatMode == .all else { return nil }
        if isShuffled, entries.count > 2 {
            let lastId = currentEntry?.id
            entries.shuffle()
            if entries.first?.id == lastId {
                entries.swapAt(0, entries.count - 1)
            }
        }
        currentIndex = 0
        return currentTrack
    }

    @discardableResult
    public mutating func previous() -> Track? {
        guard !entries.isEmpty else { return nil }
        if currentIndex > 0 {
            currentIndex -= 1
        } else if repeatMode == .all {
            currentIndex = entries.count - 1
        }
        return currentTrack
    }

    @discardableResult
    public mutating func jump(to index: Int) -> Track? {
        guard entries.indices.contains(index) else { return nil }
        currentIndex = index
        return currentTrack
    }

    @discardableResult
    public mutating func jump(toEntryId entryId: String) -> Track? {
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return nil }
        return jump(to: index)
    }

    /// Prefers the next time the song comes up, then anywhere in the queue.
    @discardableResult
    public mutating func jump(toTrackId trackId: String) -> Track? {
        let upcoming = entries.indices.dropFirst(currentIndex + 1).first { entries[$0].track.id == trackId }
        guard let index = upcoming ?? entries.firstIndex(where: { $0.track.id == trackId }) else { return nil }
        return jump(to: index)
    }

    // MARK: - Track updates

    private mutating func update(where matches: (Track) -> Bool, _ change: (inout Track) -> Void) {
        for index in entries.indices where matches(entries[index].track) {
            change(&entries[index].track)
        }
        if var state = undoState {
            for index in state.entries.indices where matches(state.entries[index].track) {
                change(&state.entries[index].track)
            }
            undoState = state
        }
    }

    public mutating func markTrackSaved(extId: String, navidromeId: String) {
        update(where: { $0.id == extId }) { track in
            track.inLibrary = true
            track.isPreview = false
            track.navidromeId = navidromeId
        }
    }

    public mutating func setStarred(trackId: String, starred: Bool) {
        update(where: { $0.id == trackId }) { $0.isStarred = starred }
    }
}
