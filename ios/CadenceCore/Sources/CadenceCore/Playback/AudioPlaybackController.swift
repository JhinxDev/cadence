import Foundation
import Observation

/// Downloaded files the player prefers over streaming.
@MainActor
public protocol OfflineLibrary: AnyObject {
    func localFileURL(for trackId: String) -> URL?
    func localArtworkURL(for trackId: String) -> URL?
    func markPlayed(trackId: String)
    /// The player could not read this file; drop it so the song streams again.
    func discardUnreadableFile(trackId: String)
}

/// Whoever can add songs when the queue runs out (the `RadioCoordinator`).
@MainActor
protocol QueueExtending: AnyObject {
    /// A radio was asked for this queue and has not answered yet.
    var isStartingRadio: Bool { get }
    /// True when songs were added after the current one.
    func extendQueue() async -> Bool
}

enum PlaybackTransition: Equatable {
    case trackChanged
    case paused
    case resumed
    case queueChanged
    case ended
    case stopped
}

/// The playback state machine. It owns the queue; screens read it and call these methods.
@MainActor
@Observable
public final class AudioPlaybackController {
    public static let maxFailuresInARow = 4
    static let sleepFadeLength: TimeInterval = 10
    private static let loadTimeout: TimeInterval = 30
    private static let stallTimeout: TimeInterval = 20
    /// How far a reloaded song has to play before a later dead connection may reload it again.
    private static let reloadProvenAfter: TimeInterval = 10
    private static let serverRetryDelays: [TimeInterval] = [3, 6, 12, 24, 30, 30, 30, 30]
    /// How long the current song plays before the next one is loaded beside it, at the latest.
    private static let settleTime: TimeInterval = 3
    /// With this much audio ahead the next song can be loaded sooner.
    private static let comfortBuffer: TimeInterval = 30
    /// Quick edits of the queue end in one load and one request to the server.
    private static let settleEditsDelay: TimeInterval = 1
    /// How quickly the old song gives way when the listener skips.
    static let skipFadeLength: TimeInterval = 0.25

    public private(set) var queue = QueueEngine()
    public private(set) var state: PlaybackState = .idle
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var context: PlaybackContext?
    /// The queue is kept and playback continues by itself when the network is back.
    public private(set) var isWaitingForNetwork = false
    public private(set) var sleepTimer: SleepTimerStatus?
    /// The listener wants sound, even while it is still loading.
    public private(set) var wantsToPlay = false
    /// Changes whenever the whole queue is replaced, so late answers can be dropped.
    public private(set) var queueGeneration: UInt64 = 0
    public private(set) var account: UserAccount?
    public private(set) var capabilities: ServerCapabilities = .standaloneSubsonic

    public var settings: PlaybackSettings {
        didSet {
            guard settings != oldValue else { return }
            // The prepared song was asked for in the old quality.
            if settings.wifiQuality != oldValue.wifiQuality || settings.mobileQuality != oldValue.mobileQuality {
                discardStandby()
            }
            applyVolumes()
        }
    }

    public var crossfadeDuration: TimeInterval {
        get { settings.crossfadeDuration }
        set { settings.crossfadeDuration = newValue }
    }

    /// Recorded with listening events.
    @ObservationIgnored public var mood: String?

    /// A song could not be played and is being skipped. Show the message briefly.
    @ObservationIgnored public var onTrackUnplayable: (@MainActor (Track, String) -> Void)?
    /// The like button on the lock screen or in the car.
    @ObservationIgnored public var onToggleLike: (@MainActor (Track) async -> Void)?
    @ObservationIgnored public var onPersistSession: (@MainActor () -> Void)?
    @ObservationIgnored public var onListeningSignal: (@MainActor (ListeningSignal) -> Void)?
    @ObservationIgnored public weak var offline: OfflineLibrary?
    @ObservationIgnored weak var queueExtender: QueueExtending?
    @ObservationIgnored var onTransition: (@MainActor (PlaybackTransition) -> Void)?

    public var isPlaying: Bool {
        wantsToPlay && (state == .playing || state == .loading || state == .stalled)
    }

    public var isBuffering: Bool {
        state == .loading || state == .stalled
    }

    public var currentTrack: Track? { queue.currentTrack }

    // MARK: - Private state

    private struct Standby {
        let entryId: String
        let trackId: String
        let url: URL
        let deck: AudioDeck
        var isReady = false
    }

    private struct Fading {
        let deck: AudioDeck
        let track: Track
        let start: Date
        let length: TimeInterval
    }

    @ObservationIgnored private let apiClient: CadenceAPIClient
    @ObservationIgnored private let subsonicClient: OpenSubsonicClient
    @ObservationIgnored private let network: NetworkStatusCenter
    @ObservationIgnored private let scheduler: PlaybackScheduler
    @ObservationIgnored private let system: PlaybackSystem?
    @ObservationIgnored private let makeDeck: @MainActor () -> AudioDeck

    @ObservationIgnored private var deck: AudioDeck?
    @ObservationIgnored private var deckReady = false
    @ObservationIgnored private var loadedEntryId: String?
    @ObservationIgnored private var loadedURL: URL?
    @ObservationIgnored private var pendingSeek: TimeInterval?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var seekSerial = 0
    @ObservationIgnored private var loadSerial = 0
    @ObservationIgnored private let demoSongs: DemoSongs

    @ObservationIgnored private var standby: Standby?
    @ObservationIgnored private var failedStandbyEntryId: String?
    @ObservationIgnored private var standbyWork: ScheduledWork?
    /// Where the current song began to play without a break.
    @ObservationIgnored private var steadyFrom: TimeInterval?
    /// The current song plays well enough to load the next one beside it.
    @ObservationIgnored private var mayPrepare = false
    @ObservationIgnored private var prefetchWork: ScheduledWork?
    /// Songs the server was already asked to get ready.
    @ObservationIgnored private var prefetched: Set<String> = []
    @ObservationIgnored private var fading: Fading?
    @ObservationIgnored private var fadeProgress: Double?

    @ObservationIgnored private var fadeWork: ScheduledWork?
    @ObservationIgnored private var loadWork: ScheduledWork?
    @ObservationIgnored private var stallWork: ScheduledWork?
    @ObservationIgnored private var retryWork: ScheduledWork?
    @ObservationIgnored private var sleepWork: ScheduledWork?
    @ObservationIgnored private var pauseCheck: ScheduledWork?
    @ObservationIgnored private var sleepGain: Float = 1

    @ObservationIgnored private var tracker = PlayTracker()
    @ObservationIgnored private var consecutiveFailures = 0
    @ObservationIgnored private var serverRetries = 0
    @ObservationIgnored private var reloadedAt: TimeInterval?
    @ObservationIgnored private var didRefreshSignIn = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var systemPausedAt: Date?
    @ObservationIgnored private var isAwaitingMore = false
    @ObservationIgnored private var announcedEntryId: String?
    @ObservationIgnored private var endBackground: (@MainActor () -> Void)?
    @ObservationIgnored private var lastPersist = Date.distantPast
    @ObservationIgnored private var lastPublish = Date.distantPast
    @ObservationIgnored private var tasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var taskSerial = 0

    public init(
        apiClient: CadenceAPIClient,
        subsonicClient: OpenSubsonicClient,
        network: NetworkStatusCenter? = nil,
        scheduler: PlaybackScheduler? = nil,
        system: PlaybackSystem? = nil,
        makeDeck: (@MainActor () -> AudioDeck)? = nil,
        settings: PlaybackSettings = PlaybackSettings(),
        demoSongsDirectory: URL? = nil
    ) {
        let network = network ?? NetworkStatusCenter()
        self.apiClient = apiClient
        self.subsonicClient = subsonicClient
        self.network = network
        self.scheduler = scheduler ?? RunLoopScheduler()
        self.system = system
        self.makeDeck = makeDeck ?? Self.defaultDeck
        self.settings = settings
        self.demoSongs = DemoSongs(directory: demoSongsDirectory)
        network.addObserver { [weak self] status in
            self?.networkChanged(status)
        }
        system?.attach(self)
    }

    private static func defaultDeck() -> AudioDeck {
        #if canImport(AVFoundation)
        return AVPlayerDeck()
        #else
        return SilentDeck()
        #endif
    }

    /// Waits for recovery and queue-extension work. For tests.
    func settle() async {
        while let task = tasks.values.first {
            await task.value
        }
    }

    private func run(_ operation: @escaping @MainActor @Sendable () async -> Void) {
        taskSerial += 1
        let id = taskSerial
        tasks[id] = Task { @MainActor [weak self] in
            await operation()
            self?.tasks[id] = nil
        }
    }

    public func setAccount(_ account: UserAccount?, capabilities: ServerCapabilities = .standaloneSubsonic) {
        if let old = self.account, old.accountKey != account?.accountKey {
            stop()
        } else if self.account?.bearerToken != account?.bearerToken {
            // Its address carries the old token.
            discardStandby()
        }
        if self.account?.isDemo == true, account?.isDemo != true { demoSongs.removeAll() }
        self.account = account
        self.capabilities = capabilities
        applyVolumes()
    }

    // MARK: - Starting a queue

    /// Replaces the queue. With `shuffled`, the song at `index` (or a random one) plays first and
    /// all others follow in random order.
    public func play(
        tracks: [Track],
        startAt index: Int? = nil,
        context: PlaybackContext = .tracks,
        shuffled: Bool = false
    ) {
        guard !tracks.isEmpty else { return }
        let start = index ?? (shuffled ? Int.random(in: tracks.indices) : 0)
        replaceQueue(context: context) { queue in
            queue.load(tracks: tracks, startAt: start, contextTitle: context.title)
            if shuffled { queue.startShuffled() }
        }
    }

    func playRadio(tracks: [Track], sessionId: String, mode: RadioMode, context: PlaybackContext) {
        guard !tracks.isEmpty else { return }
        replaceQueue(context: context) { queue in
            queue.load(tracks: tracks, radioSessionId: sessionId, radioMode: mode, contextTitle: context.title)
        }
    }

    private func replaceQueue(
        context: PlaybackContext,
        at position: TimeInterval = 0,
        _ load: (inout QueueEngine) -> Void
    ) {
        completeFade()
        finishPlay()
        releaseDeck()
        // A prepared song stays: the new queue may start with exactly that one.
        queueGeneration &+= 1
        var next = queue
        load(&next)
        queue = next
        self.context = context
        consecutiveFailures = 0
        failedStandbyEntryId = nil
        resumeAfterInterruption = false
        wantsToPlay = true
        startCurrent(at: max(0, position))
        checkQueueRunningLow()
    }

    // MARK: - Transport

    /// Plays from the saved position. After the queue ended it starts over.
    public func resume() {
        resumeAfterInterruption = false
        systemPausedAt = nil
        guard let entry = queue.currentEntry else { return }
        if isAwaitingMore {
            wantsToPlay = true
            state = .loading
            return
        }
        if state == .ended {
            if queue.upNext.isEmpty {
                queue.jump(to: 0)
            } else {
                queue.advance(userInitiated: true)
            }
            loadedEntryId = nil
            consecutiveFailures = 0
            wantsToPlay = true
            startCurrent(at: 0)
            onTransition?(.resumed)
            return
        }
        var needsReload = deck == nil || loadedEntryId != entry.id
        if case .failed = state {
            consecutiveFailures = 0
            serverRetries = 0
            reloadedAt = nil
            didRefreshSignIn = false
            needsReload = true
        }
        // Play during a stall asks for sound now: a fresh connection is the way to get it.
        if state == .stalled, network.status.isOnline || loadedURL?.isFileURL == true {
            needsReload = true
        }
        wantsToPlay = true
        if needsReload {
            startCurrent(at: currentTime)
        } else {
            system?.activate()
            if state == .stalled {
                // Offline there is nothing to load from; `networkChanged` does that later.
                startIfWanted()
            } else if deckReady {
                state = .playing
                startIfWanted()
            } else {
                state = .loading
                armLoadWatchdog()
            }
            publishNowPlaying()
            persist(force: true)
        }
        onTransition?(.resumed)
    }

    public func pause() {
        guard queue.currentEntry != nil else { return }
        resumeAfterInterruption = false
        systemPausedAt = nil
        pauseNow()
    }

    public func togglePlayPause() {
        if wantsToPlay {
            pause()
        } else {
            resume()
        }
    }

    private func pauseNow() {
        wantsToPlay = false
        completeFade()
        cancelLoadWork()
        deck?.pause()
        switch state {
        case .ended, .failed, .idle: break
        default: state = .paused
        }
        finishBackground()
        publishNowPlaying()
        persist(force: true)
        onTransition?(.paused)
    }

    /// Goes to the next song, also in repeat-one. At the end of a radio or autoplay queue it
    /// asks for more songs.
    public func next() {
        guard queue.currentEntry != nil else { return }
        consecutiveFailures = 0
        completeFade()
        finishPlay()
        loadedEntryId = nil
        if queue.hasNext {
            let audible = state == .playing ? queue.currentTrack : nil
            queue.advance(userInitiated: true)
            wantsToPlay = true
            startCurrent(at: 0, fadingOut: audible)
            checkQueueRunningLow()
        } else if canExtend {
            waitForMore()
        } else {
            endQueue()
        }
    }

    /// Restarts the song after its first four seconds, otherwise goes back one.
    public func previous() {
        guard queue.currentEntry != nil else { return }
        if currentTime > 4 || (queue.currentIndex == 0 && queue.repeatMode != .all) {
            seek(to: 0)
            return
        }
        consecutiveFailures = 0
        completeFade()
        finishPlay()
        loadedEntryId = nil
        queue.previous()
        wantsToPlay = true
        startCurrent(at: 0)
    }

    public func seek(to seconds: TimeInterval) {
        guard let entry = queue.currentEntry else { return }
        let target = max(0, duration > 0 ? min(seconds, duration) : seconds)
        completeFade()
        if isAwaitingMore {
            // The listener went back into the song instead of waiting for more.
            startCurrent(at: target)
            return
        }
        if state == .ended { state = .paused }
        if deckReady, loadedEntryId == entry.id {
            performSeek(target)
        } else {
            currentTime = target
            pendingSeek = target > 0.5 ? target : nil
            tracker.didSeek(to: target)
        }
        publishNowPlaying()
        persist(force: true)
    }

    public func jump(toEntryId entryId: String) {
        jump { $0.jump(toEntryId: entryId) }
    }

    public func jump(toTrackId trackId: String) {
        jump { $0.jump(toTrackId: trackId) }
    }

    private func jump(_ move: (inout QueueEngine) -> Track?) {
        var moved = queue
        guard move(&moved) != nil else { return }
        completeFade()
        finishPlay()
        loadedEntryId = nil
        queue = moved
        consecutiveFailures = 0
        wantsToPlay = true
        startCurrent(at: 0)
        checkQueueRunningLow()
    }

    /// Ends playback and forgets the queue. Used on sign-out.
    public func stop() {
        completeFade()
        finishPlay()
        releaseDeck()
        discardStandby()
        cancelLoadWork()
        standbyWork?.cancel()
        standbyWork = nil
        prefetchWork?.cancel()
        prefetchWork = nil
        prefetched = []
        failedStandbyEntryId = nil
        setSleepTimer(nil)
        queueGeneration &+= 1
        loadSerial += 1
        queue = QueueEngine()
        context = nil
        currentTime = 0
        duration = 0
        state = .idle
        wantsToPlay = false
        resumeAfterInterruption = false
        isWaitingForNetwork = false
        isAwaitingMore = false
        consecutiveFailures = 0
        announcedEntryId = nil
        finishBackground()
        system?.publish(nil)
        onTransition?(.stopped)
    }

    // MARK: - Queue editing

    public var canUndoQueueChange: Bool { queue.canUndo }

    /// Starts playing when nothing is queued yet.
    public func playNext(_ tracks: [Track]) {
        insert(tracks) { $0.playNext(tracks) }
    }

    public func addToQueue(_ tracks: [Track]) {
        insert(tracks) { $0.addToEnd(tracks) }
    }

    /// Songs of the playing list that arrived after it was started. Undo leaves them in.
    public func continueList(with tracks: [Track]) {
        guard !queue.entries.isEmpty, queue.appendNew(tracks) > 0 else { return }
        queueEdited()
    }

    private func insert(_ tracks: [Track], _ change: (inout QueueEngine) -> Void) {
        guard !tracks.isEmpty else { return }
        if queue.entries.isEmpty {
            play(tracks: tracks)
        } else {
            change(&queue)
            queueEdited()
        }
    }

    public func moveUpcoming(from source: IndexSet, to destination: Int) {
        queue.moveUpcoming(from: source, to: destination)
        queueEdited()
    }

    public func move(entryId: String, toUpcomingOffset offset: Int) {
        queue.move(entryId: entryId, toUpcomingOffset: offset)
        queueEdited()
    }

    public func removeUpcoming(atOffsets offsets: IndexSet) {
        queue.removeUpcoming(atOffsets: offsets)
        queueEdited()
    }

    public func remove(entryId: String) {
        remove { $0.remove(entryId: entryId) }
    }

    /// Removes a song everywhere, for example after it was deleted from the library.
    public func removeTrack(id: String) {
        remove { $0.removeTrack(id: id) }
    }

    private func remove(_ change: (inout QueueEngine) -> Void) {
        var changed = queue
        change(&changed)
        guard changed.currentEntry?.id != queue.currentEntry?.id else {
            queue = changed
            queueEdited()
            return
        }
        // The current song goes away.
        let hadNext = !queue.upNext.isEmpty
        completeFade()
        finishPlay()
        releaseDeck()
        queue = changed
        if queue.entries.isEmpty {
            queueGeneration &+= 1
            wantsToPlay = false
            state = .idle
            currentTime = 0
            duration = 0
            finishBackground()
        } else {
            if !hadNext { wantsToPlay = false }
            startCurrent(at: 0)
        }
        queueEdited()
    }

    public func clearUpcoming() {
        queue.clearUpcoming()
        queueEdited()
    }

    @discardableResult
    public func undoLastQueueChange() -> Bool {
        guard queue.undo() else { return false }
        queueEdited()
        return true
    }

    public func setShuffled(_ shuffled: Bool) {
        queue.setShuffled(shuffled)
        queueEdited()
    }

    public func toggleShuffle() {
        setShuffled(!queue.isShuffled)
    }

    public func setRepeatMode(_ mode: RepeatMode) {
        queue.setRepeatMode(mode)
        queueEdited()
    }

    /// Off, all, one.
    public func cycleRepeatMode() {
        switch queue.repeatMode {
        case .off: setRepeatMode(.all)
        case .all: setRepeatMode(.one)
        case .one: setRepeatMode(.off)
        }
    }

    public func setStarred(trackId: String, starred: Bool) {
        queue.setStarred(trackId: trackId, starred: starred)
        publishNowPlaying()
        persist(force: true)
    }

    public func markTrackSaved(extId: String, navidromeId: String) {
        queue.markTrackSaved(extId: extId, navidromeId: navidromeId)
        persist(force: true)
    }

    public func toggleLikeCurrent() {
        guard let track = queue.currentTrack, let handler = onToggleLike else { return }
        run { await handler(track) }
    }

    private func queueEdited() {
        refreshStandby()
        scheduleAhead()
        publishNowPlaying()
        persist(force: true)
        onTransition?(.queueChanged)
    }

    // MARK: - Radio hooks (only the RadioCoordinator writes radio state)

    func attachRadio(sessionId: String, mode: RadioMode, tracks: [Track], title: String?) {
        queue.attachRadio(sessionId: sessionId, mode: mode, upcomingTracks: tracks, contextTitle: title)
        context = .radio(title ?? queue.contextTitle ?? "Radio")
        queueEdited()
    }

    /// Adds radio songs after everything already queued. Returns how many were new.
    func continueWithRadio(sessionId: String, mode: RadioMode, tracks: [Track]) -> Int {
        let added = queue.appendNew(tracks)
        if added > 0 {
            queue.radioSessionId = sessionId
            queue.radioMode = mode
            queue.isRadioActive = true
            queueEdited()
        }
        return added
    }

    func replaceUpcomingRadio(tracks: [Track], mode: RadioMode) {
        queue.replaceUpcoming(with: tracks, mode: mode)
        queueEdited()
    }

    func setRadioMode(_ mode: RadioMode) {
        queue.radioMode = mode
        persist(force: true)
    }

    private var canExtend: Bool {
        guard let queueExtender, queue.repeatMode != .all else { return false }
        return queueExtender.isStartingRadio
            || queue.isRadioActive
            || (settings.autoplay && context?.kind.continuesWithAutoplay == true)
    }

    private func checkQueueRunningLow() {
        guard canExtend, let queueExtender, !queueExtender.isStartingRadio else { return }
        let remaining = queue.entries.count - 1 - queue.currentIndex
        guard remaining <= (queue.isRadioActive ? 4 : 0) else { return }
        run {
            _ = await queueExtender.extendQueue()
        }
    }

    private func waitForMore() {
        isAwaitingMore = true
        wantsToPlay = true
        state = .loading
        deck?.pause()
        beginBackground()
        publishNowPlaying()
        let generation = queueGeneration
        run { [weak self] in
            guard let self, let extender = self.queueExtender else { return }
            let added = await extender.extendQueue()
            guard generation == self.queueGeneration, self.isAwaitingMore else { return }
            self.isAwaitingMore = false
            if (added || !self.queue.upNext.isEmpty), self.queue.advance(userInitiated: true) != nil {
                self.startCurrent(at: 0)
                self.checkQueueRunningLow()
            } else {
                self.endQueue()
            }
        }
    }

    /// Asks the server to get the coming catalog songs ready. Each one is asked for once.
    public func prefetchUpcoming(limit: Int = 3) {
        guard let account else { return }
        if account.isDemo {
            let next = queue.upNextTracks.prefix(2).filter { demoSongs.file(for: $0) == nil }
            guard !next.isEmpty else { return }
            run { [weak self, demoSongs] in
                for track in next {
                    _ = await demoSongs.make(track)
                    // Written after someone left the demo, so nobody would remove it.
                    guard self?.account?.isDemo == true else { return demoSongs.removeAll() }
                }
            }
            return
        }
        guard network.status.isOnline else { return }
        var coming: [String] = []
        for track in queue.upNextTracks where !track.inLibrary && track.id.hasPrefix("ext:") {
            if offline?.localFileURL(for: track.id) != nil { continue }
            coming.append(track.id)
            if coming.count == limit { break }
        }
        let ids = coming.filter { !prefetched.contains($0) }
        guard !ids.isEmpty else { return }
        prefetched.formUnion(ids)
        let client = apiClient
        run { [weak self] in
            if await !client.prefetchStreams(account: account, trackIds: ids) {
                self?.prefetched.subtract(ids)
            }
        }
    }

    private func scheduleAhead() {
        prefetchWork?.cancel()
        prefetchWork = scheduler.after(Self.settleEditsDelay) { [weak self] in
            self?.prefetchWork = nil
            self?.prefetchUpcoming()
        }
    }

    // MARK: - Loading

    private func sourceURL(for track: Track) -> URL? {
        // Before the downloads: the demo of older versions stored silent files there.
        if account?.isDemo == true { return demoSongs.file(for: track) }
        if let local = offline?.localFileURL(for: track.id) { return local }
        guard let account else { return track.previewURL.flatMap(URL.init(string:)) }
        let quality = network.status.isExpensive ? settings.mobileQuality : settings.wifiQuality
        return apiClient.streamURL(account: account, track: track, subsonic: subsonicClient, quality: quality)
    }

    private func newDeck() -> AudioDeck {
        let created = makeDeck()
        observe(created)
        return created
    }

    private func observe(_ target: AudioDeck) {
        target.onEvent = { [weak self, weak target] event in
            guard let self, let target else { return }
            self.deck(target, sent: event)
        }
    }

    /// `fadingOut` is the song that is audible now and gives way to the next one.
    private func startCurrent(at position: TimeInterval, fadingOut outgoing: Track? = nil) {
        completeFade()
        cancelLoadWork()
        isAwaitingMore = false
        isWaitingForNetwork = false
        loadSerial += 1
        steadyFrom = nil
        mayPrepare = false
        guard let entry = queue.currentEntry else {
            releaseDeck()
            discardStandby()
            state = .idle
            return
        }
        let track = entry.track
        if tracker.entryId != entry.id {
            finishPlay()
            tracker.begin(entryId: entry.id, track: track, at: position, now: scheduler.now)
            serverRetries = 0
            reloadedAt = nil
            didRefreshSignIn = false
        }
        currentTime = position
        duration = TimeInterval(max(track.durationSec, 1))

        guard let url = sourceURL(for: track) else {
            if account?.isDemo == true {
                writeDemoSong(for: entry)
            } else {
                unplayable("This song has no audio source.")
            }
            return
        }
        if !url.isFileURL && !network.status.isOnline {
            announceTrack()
            waitForNetwork()
            return
        }
        if wantsToPlay {
            system?.activate()
            beginBackground()
        }
        state = wantsToPlay ? .loading : .paused

        // The addresses are not compared: a plain Navidrome server gets a new salt in each one.
        // Changes of network or quality have already thrown the prepared song away.
        if let prepared = standby, prepared.entryId == entry.id || prepared.trackId == track.id, position < 0.5 {
            take(prepared, fade: outgoing.map { ($0, Self.skipFadeLength) })
            if wantsToPlay { armLoadWatchdog() }
            startIfWanted()
            if fading != nil { runFade(every: 1.0 / 60.0) }
        } else {
            // What comes after this song is still good when only this one is loaded again.
            if standby?.isReady != true || standby?.entryId != queue.peekNext(userInitiated: true)?.id {
                discardStandby()
            }
            let target = deck ?? newDeck()
            deck = target
            deckReady = false
            isSeeking = false
            seekSerial += 1
            pendingSeek = position > 0.5 ? position : nil
            loadedEntryId = entry.id
            loadedURL = url
            applyVolumes()
            target.load(url)
            // After the load, so that it doesn't compare with what the song before had buffered.
            if wantsToPlay { armLoadWatchdog() }
        }
        scheduleAhead()
        announceTrack()
        publishNowPlaying()
        persist(force: true)
    }

    /// The demo's music is written when a song is played for the first time.
    private func writeDemoSong(for entry: QueueEntry) {
        releaseDeck()
        if wantsToPlay {
            system?.activate()
            beginBackground()
        }
        state = wantsToPlay ? .loading : .paused
        announceTrack()
        publishNowPlaying()
        let serial = loadSerial
        run { [weak self, demoSongs] in
            let file = await demoSongs.make(entry.track)
            guard self?.account?.isDemo == true else { return demoSongs.removeAll() }
            guard let self, serial == self.loadSerial, self.queue.currentEntry?.id == entry.id else { return }
            if file != nil {
                self.startCurrent(at: self.currentTime)
            } else {
                self.unplayable("This song could not be stored on this iPhone.")
            }
        }
    }

    /// Makes the prepared deck the playing one. The queue already stands on its song. With `fade`
    /// the old deck is kept and turned down, which needs the new one to be ready.
    private func take(_ prepared: Standby, fade: (track: Track, length: TimeInterval)?) {
        standby = nil
        if let fade, prepared.isReady, let outgoing = deck {
            outgoing.onEvent = nil
            deck = nil
            fading = Fading(deck: outgoing, track: fade.track, start: scheduler.now, length: fade.length)
            fadeProgress = 0
        }
        releaseDeck()
        deck = prepared.deck
        deckReady = prepared.isReady
        loadedEntryId = queue.currentEntry?.id
        loadedURL = prepared.url
        if prepared.isReady, let length = prepared.deck.duration, length > 0 { duration = length }
        applyVolumes()
    }

    private func announceTrack() {
        guard let id = queue.currentEntry?.id, id != announcedEntryId else { return }
        announcedEntryId = id
        onTransition?(.trackChanged)
    }

    private func startIfWanted() {
        guard wantsToPlay else {
            finishBackground()
            return
        }
        guard deckReady, !isSeeking else { return }
        deck?.play()
    }

    private func performSeek(_ target: TimeInterval) {
        // The "paused" an item sends as it ends must not be checked against the new position.
        pauseCheck?.cancel()
        isSeeking = true
        steadyFrom = nil
        seekSerial += 1
        let serial = seekSerial
        currentTime = target
        tracker.didSeek(to: target)
        deck?.seek(to: target) { [weak self] in
            guard let self, serial == self.seekSerial else { return }
            self.isSeeking = false
            self.startIfWanted()
        }
    }

    private func releaseDeck() {
        deck?.invalidate()
        deck = nil
        deckReady = false
        loadedEntryId = nil
        loadedURL = nil
        pendingSeek = nil
        isSeeking = false
        seekSerial += 1
    }

    // MARK: - Deck events

    private func deck(_ source: AudioDeck, sent event: AudioDeckEvent) {
        if let prepared = standby, prepared.deck === source {
            switch event {
            case .ready:
                standby?.isReady = true
            case .failed:
                failedStandbyEntryId = prepared.entryId
                discardStandby()
            default:
                break
            }
            return
        }
        guard source === deck else { return }
        switch event {
        case .ready(let length):
            deckBecameReady(length)
        case .playing:
            pauseCheck?.cancel()
            guard wantsToPlay else {
                deck?.pause()
                return
            }
            guard deckReady, !isSeeking else { return }
            becamePlaying()
        case .waiting:
            // Before the first sound this is still loading.
            guard wantsToPlay, deckReady, !isSeeking, state == .playing else { return }
            enterStalled()
        case .stalled:
            guard wantsToPlay, deckReady else { return }
            system?.activate()
            enterStalled()
            deck?.play()
        case .paused:
            checkForSystemPause()
        case .time(let seconds):
            tick(seconds)
        case .ended:
            trackEnded()
        case .failed:
            deckFailed()
        }
    }

    private func deckBecameReady(_ length: TimeInterval?) {
        guard !deckReady else { return }
        deckReady = true
        if let length, length.isFinite, length > 0 { duration = length }
        if let position = pendingSeek {
            pendingSeek = nil
            performSeek(position)
        } else {
            startIfWanted()
        }
        publishNowPlaying()
    }

    private func becamePlaying() {
        loadWork?.cancel()
        loadWork = nil
        stallWork?.cancel()
        stallWork = nil
        finishBackground()
        if isWaitingForNetwork { isWaitingForNetwork = false }
        if steadyFrom == nil { steadyFrom = currentTime }
        if state != .playing {
            state = .playing
            publishNowPlaying()
        }
    }

    private func tick(_ seconds: TimeInterval) {
        guard deckReady, !isSeeking, seconds.isFinite else { return }
        let previous = currentTime
        currentTime = max(0, seconds)
        // Views are redrawn on every assignment, so only a new value is written.
        if let length = deck?.duration, length.isFinite, length > 0, length != duration { duration = length }
        guard wantsToPlay else { return }
        if seconds > previous {
            // A report from before the network dropped may still be on its way. Only the player
            // saying that it plays ends the wait.
            if !isWaitingForNetwork { becamePlaying() }
            emit(tracker.progress(to: seconds, duration: duration, now: scheduler.now))
            consecutiveFailures = 0
            serverRetries = 0
            if let reloadedAt, seconds > reloadedAt + Self.reloadProvenAfter { self.reloadedAt = nil }
        }
        guard state == .playing else { return }
        let remaining = duration - currentTime
        if !mayPrepare { mayPrepare = playsSteadily(remaining: remaining) }
        if remaining > 0.5 { prepareStandby() }
        startCrossfadeIfDue(remaining: remaining)
        persist()
        publishElapsed()
    }

    private func trackEnded() {
        guard let entry = queue.currentEntry, entry.id == loadedEntryId else { return }
        if wantsToPlay {
            emit(tracker.progress(to: duration, duration: duration, now: scheduler.now))
        }
        currentTime = duration
        if sleepTimer?.mode == .endOfTrack {
            setSleepTimer(nil)
            finishPlay()
            wantsToPlay = false
            releaseDeck()
            if queue.advance() != nil {
                startCurrent(at: 0)
            } else {
                endQueue()
            }
            onTransition?(.paused)
            return
        }
        finishPlay()
        if queue.repeatMode == .one {
            tracker.begin(entryId: entry.id, track: entry.track, at: 0, now: scheduler.now)
            performSeek(0)
            return
        }
        loadedEntryId = nil
        if queue.advance() != nil {
            startCurrent(at: 0)
            checkQueueRunningLow()
        } else if canExtend {
            waitForMore()
        } else {
            endQueue()
        }
    }

    private func endQueue() {
        wantsToPlay = false
        resumeAfterInterruption = false
        isAwaitingMore = false
        deck?.pause()
        cancelLoadWork()
        currentTime = duration
        state = .ended
        finishBackground()
        publishNowPlaying()
        persist(force: true)
        onTransition?(.ended)
    }

    /// Something outside the app paused the player. An ending or failing item also reports
    /// "paused" first, so wait a moment before believing it.
    private func checkForSystemPause() {
        guard wantsToPlay, state == .playing, !isSeeking else { return }
        let serial = loadSerial
        pauseCheck?.cancel()
        pauseCheck = scheduler.after(0.5) { [weak self] in
            guard let self, serial == self.loadSerial, self.wantsToPlay, self.state == .playing,
                  !self.isSeeking, self.currentTime < self.duration - 1.5 else { return }
            self.systemPausedAt = self.scheduler.now
            self.pauseNow()
        }
    }

    // MARK: - Stalls and failures

    private func armLoadWatchdog() {
        loadWork?.cancel()
        let serial = loadSerial
        let before = deck?.bufferedAhead
        loadWork = scheduler.after(Self.loadTimeout) { [weak self] in
            guard let self, serial == self.loadSerial, self.wantsToPlay, self.state == .loading else { return }
            self.loadWork = nil
            if self.isReceiving(since: before) {
                self.armLoadWatchdog()
            } else if self.deckReady {
                // Ready but silent: treat it like a stall, which reloads once.
                self.enterStalled()
            } else {
                self.deckFailed()
            }
        }
    }

    /// Slow is not dead: while audio keeps arriving the player starts again by itself.
    private func isReceiving(since before: TimeInterval?) -> Bool {
        guard let now = deck?.bufferedAhead else { return false }
        return now > (before ?? 0) + 0.5
    }

    private func cancelLoadWork() {
        loadWork?.cancel()
        loadWork = nil
        stallWork?.cancel()
        stallWork = nil
        retryWork?.cancel()
        retryWork = nil
        pauseCheck?.cancel()
        pauseCheck = nil
    }

    /// The player keeps its item and waits: a silent app without a player is soon suspended.
    private func enterStalled() {
        isWaitingForNetwork = !network.status.isOnline && loadedURL?.isFileURL == false
        steadyFrom = nil
        mayPrepare = false
        // A half loaded next song would take from the one the listener is waiting for.
        if standby?.isReady == false { discardStandby() }
        state = .stalled
        beginBackground()
        publishNowPlaying()
        if isWaitingForNetwork {
            // Nothing to reload from; `networkChanged` does it when the network is back.
            stallWork?.cancel()
            stallWork = nil
            persist(force: true)
            return
        }
        if stallWork == nil { armStallWatchdog() }
    }

    private func armStallWatchdog() {
        let serial = loadSerial
        let before = deck?.bufferedAhead
        stallWork = scheduler.after(Self.stallTimeout) { [weak self] in
            guard let self, serial == self.loadSerial else { return }
            self.stallWork = nil
            guard self.state == .stalled, self.wantsToPlay else { return }
            if self.isReceiving(since: before) {
                self.armStallWatchdog()
                return
            }
            // A dead connection can stall forever; a fresh one usually works. When that one dies
            // too, wait longer each time, as with a failing server.
            let position = self.currentTime
            let reloadNow = self.reloadedAt == nil
            self.cancelLoadWork()
            self.releaseDeck()
            if reloadNow {
                self.reloadedAt = position
                self.startCurrent(at: position)
            } else {
                self.retryLater("Your music server isn't answering.", position: position)
            }
        }
    }

    private func waitForNetwork() {
        let position = pendingSeek ?? currentTime
        cancelLoadWork()
        releaseDeck()
        discardStandby()
        currentTime = position
        isWaitingForNetwork = true
        state = wantsToPlay ? .stalled : .paused
        holdBackgroundIfWanted()
        publishNowPlaying()
        persist(force: true)
    }

    private func networkChanged(_ status: NetworkStatus) {
        // A prepared download keeps working on any network.
        if standby?.url.isFileURL != true { discardStandby() }
        guard status.isOnline else {
            guard wantsToPlay, loadedURL?.isFileURL == false else { return }
            // Before the first sound there is nothing to keep; mid-song the player stays.
            if state == .loading {
                waitForNetwork()
            } else if state == .stalled {
                enterStalled()
            }
            return
        }
        failedStandbyEntryId = nil
        scheduleAhead()
        if isWaitingForNetwork {
            isWaitingForNetwork = false
            // Its connection is likely dead by now, so the next start loads afresh.
            if wantsToPlay { startCurrent(at: currentTime) } else { releaseDeck() }
        } else if wantsToPlay, state == .stalled {
            releaseDeck()
            startCurrent(at: currentTime)
        }
    }

    private func deckFailed() {
        guard let entry = queue.currentEntry, loadedEntryId == entry.id, let url = loadedURL else { return }
        let position = pendingSeek ?? currentTime
        cancelLoadWork()
        releaseDeck()
        currentTime = position
        if !url.isFileURL && !network.status.isOnline {
            waitForNetwork()
            return
        }
        if wantsToPlay {
            state = .loading
            beginBackground()
        }
        loadSerial += 1
        let serial = loadSerial
        let client = apiClient
        run { [weak self] in
            let problem = await client.diagnoseStream(url)
            guard let self, serial == self.loadSerial, self.queue.currentEntry?.id == entry.id else { return }
            self.recover(from: problem, url: url, position: position)
        }
    }

    private func recover(from problem: StreamProblem, url: URL, position: TimeInterval) {
        guard let entry = queue.currentEntry else { return }
        // A song outside the library comes from an outside source. When that keeps refusing or
        // failing, the song is the problem, not the listener's sign-in or their server.
        let isOutside = entry.track.navidromeId == nil && !entry.track.inLibrary
        let notAvailable = "This song isn't available right now."
        switch problem {
        case .unauthorized:
            if isOutside, didRefreshSignIn {
                unplayable(notAvailable)
            } else {
                refreshSignIn(position: position)
            }
        case .offline:
            if network.status.isOnline {
                retryLater("Your music server isn't reachable.", position: position)
            } else {
                waitForNetwork()
            }
        case .sourceFailed(let message):
            if isOutside, serverRetries > 0 {
                unplayable(notAvailable)
            } else {
                retryLater(message, position: position)
            }
        case .serverUnavailable(let message):
            retryLater(message, position: position)
        case .trackUnavailable(let message):
            unplayable(message)
        case .playable:
            if reloadedAt == nil {
                reloadedAt = position
                startCurrent(at: position)
            } else if url.isFileURL, account?.isDemo != true {
                // The stored copy is broken; stream the song instead.
                offline?.discardUnreadableFile(trackId: entry.track.id)
                startCurrent(at: position)
            } else {
                unplayable("This song can't be played right now.")
            }
        }
    }

    private func refreshSignIn(position: TimeInterval) {
        let message = "Sign in again to keep listening."
        guard !didRefreshSignIn, let account, account.bearerToken != nil else {
            stopWithError(message)
            return
        }
        didRefreshSignIn = true
        let serial = loadSerial
        let client = apiClient
        run { [weak self] in
            let token = try? await client.refreshToken(for: account)
            guard let self, serial == self.loadSerial else { return }
            if token == nil {
                self.stopWithError(message)
            } else {
                self.startCurrent(at: position)
            }
        }
    }

    private func retryLater(_ message: String, position: TimeInterval) {
        guard serverRetries < Self.serverRetryDelays.count else {
            stopWithError(message)
            return
        }
        let delay = Self.serverRetryDelays[serverRetries]
        serverRetries += 1
        currentTime = position
        state = wantsToPlay ? .stalled : .paused
        holdBackgroundIfWanted()
        publishNowPlaying()
        let serial = loadSerial
        retryWork = scheduler.after(delay) { [weak self] in
            guard let self, serial == self.loadSerial, self.wantsToPlay else { return }
            self.startCurrent(at: self.currentTime)
        }
    }

    private func unplayable(_ message: String) {
        guard let entry = queue.currentEntry else { return }
        consecutiveFailures += 1
        emit(tracker.abandon())
        releaseDeck()
        onTrackUnplayable?(entry.track, message)
        if consecutiveFailures >= Self.maxFailuresInARow {
            consecutiveFailures = 0
            stopWithError("Playback stopped after \(Self.maxFailuresInARow) songs in a row couldn't be played.")
        } else if queue.advance(userInitiated: true) != nil {
            startCurrent(at: 0)
        } else if canExtend, wantsToPlay {
            waitForMore()
        } else {
            stopWithError(message)
        }
    }

    private func stopWithError(_ message: String) {
        wantsToPlay = false
        cancelLoadWork()
        releaseDeck()
        state = .failed(message)
        finishBackground()
        publishNowPlaying()
        persist(force: true)
        onTransition?(.paused)
    }

    // MARK: - Gapless and crossfade

    static func effectiveFade(duration: TimeInterval, setting: TimeInterval) -> TimeInterval {
        guard setting > 0.25, duration > setting * 2.5 else { return 0 }
        return min(setting, max(0, (duration - 6) / 3))
    }

    private func playsSteadily(remaining: TimeInterval) -> Bool {
        if remaining <= max(18, settings.crossfadeDuration + 10) { return true }
        guard let steadyFrom else { return false }
        let played = currentTime - steadyFrom
        if played >= Self.settleTime { return true }
        guard played >= 1, let ahead = deck?.bufferedAhead else { return false }
        return ahead >= min(Self.comfortBuffer, remaining - 1)
    }

    /// Loads the song that comes next, so that skipping to it and the change between two songs
    /// are instant. Only ever one song.
    private func prepareStandby() {
        guard mayPrepare, standbyWork == nil, standby == nil, fading == nil,
              state == .playing || state == .paused,
              deckReady, loadedEntryId == queue.currentEntry?.id,
              let next = queue.peekNext(userInitiated: true),
              next.id != loadedEntryId, next.id != failedStandbyEntryId,
              let url = sourceURL(for: next.track), url.isFileURL || network.status.isOnline
        else { return }
        let prepared = newDeck()
        prepared.volume = 0
        standby = Standby(entryId: next.id, trackId: next.track.id, url: url, deck: prepared)
        prepared.load(url)
    }

    private func discardStandby() {
        standby?.deck.invalidate()
        standby = nil
    }

    /// Drops a prepared song that an edit moved away, and loads the new one once the edits stop.
    private func refreshStandby() {
        let wanted = queue.peekNext(userInitiated: true)?.id
        if let wanted, standby?.entryId == wanted { return }
        discardStandby()
        standbyWork?.cancel()
        standbyWork = wanted.map { _ in
            scheduler.after(Self.settleEditsDelay) { [weak self] in
                self?.standbyWork = nil
                self?.prepareStandby()
            }
        }
    }

    private func startCrossfadeIfDue(remaining: TimeInterval) {
        let length = Self.effectiveFade(duration: duration, setting: settings.crossfadeDuration)
        guard length > 0.25, remaining <= length, remaining > 0.2, fading == nil,
              sleepTimer?.mode != .endOfTrack,
              let prepared = standby, prepared.isReady, prepared.entryId == queue.peekNext()?.id,
              let outgoingTrack = queue.currentTrack
        else { return }
        finishPlay()
        queue.advance()
        guard let entry = queue.currentEntry else { return }
        loadSerial += 1
        tracker.begin(entryId: entry.id, track: entry.track, at: 0, now: scheduler.now)
        serverRetries = 0
        reloadedAt = nil
        didRefreshSignIn = false
        steadyFrom = nil
        mayPrepare = false
        currentTime = 0
        duration = TimeInterval(max(entry.track.durationSec, 1))
        take(prepared, fade: (outgoingTrack, length))
        prepared.deck.play()
        runFade(every: 1.0 / 30.0)
        announceTrack()
        scheduleAhead()
        publishNowPlaying()
        persist(force: true)
        checkQueueRunningLow()
    }

    private func runFade(every interval: TimeInterval) {
        fadeWork = scheduler.every(interval) { [weak self] in
            self?.stepFade()
        }
    }

    private func stepFade() {
        guard let fading else { return }
        let progress = scheduler.now.timeIntervalSince(fading.start) / fading.length
        fadeProgress = min(1, progress)
        applyVolumes()
        if progress >= 1 { completeFade() }
    }

    private func completeFade() {
        fadeWork?.cancel()
        fadeWork = nil
        guard let finished = fading else { return }
        finished.deck.invalidate()
        fading = nil
        fadeProgress = nil
        applyVolumes()
    }

    private func level(_ track: Track?) -> Float {
        LoudnessLeveller.volume(
            gainDb: track?.gainDb,
            enabled: settings.loudnessLevelling && capabilities.has(.loudness)
        )
    }

    private func applyVolumes() {
        let gains = fadeProgress.map { CrossfadeCurve.gains(progress: $0) }
        deck?.volume = level(queue.currentTrack) * (gains?.incoming ?? 1) * sleepGain
        if let fading {
            fading.deck.volume = level(fading.track) * (gains?.outgoing ?? 0) * sleepGain
        }
    }

    // MARK: - Sleep timer

    /// Nil turns the timer off. The last ten seconds fade out.
    public func setSleepTimer(_ mode: SleepTimerMode?) {
        sleepWork?.cancel()
        sleepWork = nil
        sleepGain = 1
        guard let mode else {
            sleepTimer = nil
            applyVolumes()
            return
        }
        switch mode {
        case .minutes(let minutes):
            let endsAt = scheduler.now.addingTimeInterval(TimeInterval(max(1, minutes) * 60))
            sleepTimer = SleepTimerStatus(mode: mode, endsAt: endsAt)
        case .endOfTrack:
            // A prepared song stays for Next; only the crossfade into it is held back.
            completeFade()
            sleepTimer = SleepTimerStatus(mode: mode, endsAt: nil)
        }
        applyVolumes()
        sleepWork = scheduler.every(0.25) { [weak self] in
            self?.sleepTick()
        }
    }

    private func sleepTick() {
        guard let timer = sleepTimer else { return }
        let remaining: TimeInterval
        if let endsAt = timer.endsAt {
            remaining = endsAt.timeIntervalSince(scheduler.now)
            if remaining <= 0 {
                resumeAfterInterruption = false
                if wantsToPlay { pauseNow() }
                setSleepTimer(nil)
                return
            }
        } else {
            guard state == .playing else { return }
            remaining = duration - (deck?.currentTime ?? currentTime)
        }
        let fade = Self.sleepFadeLength
        sleepGain = remaining >= fade ? 1 : CrossfadeCurve.gains(progress: 1 - remaining / fade).outgoing
        applyVolumes()
    }

    // MARK: - The system around us

    /// A call or another app took the audio.
    public func handleInterruptionBegan() {
        // The system may have paused the player just before telling us why.
        let justPaused = systemPausedAt.map { scheduler.now.timeIntervalSince($0) < 2 } ?? false
        systemPausedAt = nil
        resumeAfterInterruption = resumeAfterInterruption || wantsToPlay || justPaused
        if wantsToPlay { pauseNow() }
    }

    /// Resumes only if music was playing when the interruption began.
    public func handleInterruptionEnded(shouldResume: Bool) {
        let resumeNow = resumeAfterInterruption && shouldResume
        resumeAfterInterruption = false
        if resumeNow { resume() }
    }

    /// Pauses when headphones or the car disconnect.
    public func handleRouteChange(
        reason: AudioRouteChangeKind,
        previousOutputs: [String],
        currentOutputs: [String]
    ) {
        guard AudioRoutePolicy.shouldPause(
            reason: reason,
            previousOutputs: previousOutputs,
            currentOutputs: currentOutputs
        ) else { return }
        resumeAfterInterruption = false
        if wantsToPlay { pause() }
    }

    /// The system restarted its audio services; every player object is dead.
    public func handleMediaServicesReset() {
        let position = pendingSeek ?? currentTime
        completeFade()
        discardStandby()
        releaseDeck()
        guard queue.currentEntry != nil else { return }
        if wantsToPlay {
            startCurrent(at: position)
        } else {
            currentTime = position
            if state != .ended { state = .paused }
            publishNowPlaying()
        }
    }

    /// Call when the app comes back to the front.
    public func handleForeground() {
        if deckReady, !isSeeking, let seconds = deck?.currentTime, seconds.isFinite {
            currentTime = seconds
        }
        publishNowPlaying()
    }

    public func handleBackground() {
        persist(force: true)
    }

    private func beginBackground() {
        guard endBackground == nil else { return }
        // iOS may end the task itself; the next call then has to take a new one.
        endBackground = system?.beginBackgroundWork("CadenceTrackTransition") { [weak self] in
            self?.endBackground = nil
        }
    }

    /// While sound is wanted but none is coming, iOS must not suspend the app.
    private func holdBackgroundIfWanted() {
        if wantsToPlay { beginBackground() } else { finishBackground() }
    }

    private func finishBackground() {
        endBackground?()
        endBackground = nil
    }

    public var nowPlaying: NowPlayingSnapshot? {
        guard let track = queue.currentTrack else { return nil }
        let artwork = offline?.localArtworkURL(for: track.id)
            ?? account.flatMap { apiClient.resolveURL(account: $0, rawPathOrURL: track.artworkURL) }
        return NowPlayingSnapshot(
            trackId: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: duration,
            elapsed: currentTime,
            isPlaying: state == .playing,
            artworkKey: track.artworkURL,
            artworkURL: artwork,
            isLiked: track.isStarred,
            isShuffled: queue.isShuffled,
            repeatMode: queue.repeatMode
        )
    }

    private func publishNowPlaying() {
        guard let system else { return }
        lastPublish = scheduler.now
        system.publish(nowPlaying)
    }

    private func publishElapsed() {
        if scheduler.now.timeIntervalSince(lastPublish) >= 5 { publishNowPlaying() }
    }

    // MARK: - Listening events

    private func emit(_ signals: [ListeningSignal]) {
        for signal in signals { emit(signal) }
    }

    private func emit(_ signal: ListeningSignal?) {
        guard let signal, account?.isDemo != true else { return }
        if case .started(let play) = signal { offline?.markPlayed(trackId: play.track.id) }
        onListeningSignal?(signal)
    }

    private func finishPlay() {
        emit(tracker.finish())
    }

    // MARK: - Session

    private func persist(force: Bool = false) {
        if !force, scheduler.now.timeIntervalSince(lastPersist) < 10 { return }
        lastPersist = scheduler.now
        onPersistSession?()
    }

    public func sessionSnapshot(selectedMood: String = "All") -> PlaybackSessionSnapshot? {
        guard !queue.entries.isEmpty else { return nil }
        // A finished queue starts over after a relaunch.
        let finished = state == .ended && queue.upNext.isEmpty
        return PlaybackSessionSnapshot(
            tracks: queue.tracks,
            currentIndex: finished ? 0 : queue.currentIndex,
            currentTime: finished ? 0 : (pendingSeek ?? currentTime),
            duration: duration,
            contextTitle: queue.contextTitle,
            radioSessionId: queue.radioSessionId,
            radioMode: queue.radioMode,
            isRadioActive: queue.isRadioActive,
            isShuffled: queue.isShuffled,
            repeatMode: queue.repeatMode,
            selectedMood: selectedMood,
            savedAt: scheduler.now,
            context: context,
            openPlay: tracker.record.flatMap { $0.started ? $0 : nil },
            unshuffledOrder: queue.unshuffledOrder,
            listenerAdded: queue.entries.indices.filter { queue.entries[$0].addedByListener }
        )
    }

    /// Carries on the queue another device was playing, from its position.
    public func continuePlaying(from report: PlaybackStateReport) {
        guard report.queue.indices.contains(report.index) else { return }
        let title = report.contextLabel
        replaceQueue(context: PlaybackContext(kind: .tracks, title: title), at: report.positionSec) { queue in
            queue.load(
                tracks: report.queue,
                startAt: report.index,
                radioSessionId: report.radioSessionId,
                contextTitle: title
            )
        }
    }

    /// Shows a saved queue, paused at its saved position. Nothing is loaded until Play.
    public func restoreSession(_ snapshot: PlaybackSessionSnapshot) {
        guard snapshot.tracks.indices.contains(snapshot.currentIndex) else { return }
        completeFade()
        finishPlay()
        releaseDeck()
        discardStandby()
        cancelLoadWork()
        finishBackground()
        queueGeneration &+= 1
        loadSerial += 1
        var restored = queue
        restored.load(
            tracks: snapshot.tracks,
            startAt: snapshot.currentIndex,
            radioSessionId: snapshot.radioSessionId,
            radioMode: snapshot.radioMode,
            contextTitle: snapshot.contextTitle
        )
        restored.isRadioActive = snapshot.isRadioActive
        restored.repeatMode = snapshot.repeatMode
        restored.restore(
            shuffled: snapshot.isShuffled,
            order: snapshot.unshuffledOrder,
            listenerAdded: snapshot.listenerAdded
        )
        queue = restored
        context = snapshot.context
        currentTime = max(0, snapshot.currentTime)
        duration = max(1, snapshot.duration)
        wantsToPlay = false
        isAwaitingMore = false
        isWaitingForNetwork = false
        state = .paused
        announcedEntryId = queue.currentEntry?.id
        if let play = snapshot.openPlay {
            if play.track.id == queue.currentTrack?.id {
                tracker.adopt(play, entryId: queue.currentEntry?.id)
            } else {
                emit(.ended(play, play.isComplete ? .playComplete : .skip))
            }
        }
        publishNowPlaying()
    }
}
