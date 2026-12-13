import Foundation
import Observation

#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(MediaPlayer)
import MediaPlayer
#endif
#if canImport(UIKit)
import UIKit
#endif

public enum AudioRouteChangeKind: Sendable, Equatable {
    case oldDeviceUnavailable
    case newDeviceAvailable
    case override
    case categoryChange
    case noSuitableRouteForCategory
    case other

    #if os(iOS)
    init(avReason: AVAudioSession.RouteChangeReason) {
        switch avReason {
        case .oldDeviceUnavailable: self = .oldDeviceUnavailable
        case .newDeviceAvailable: self = .newDeviceAvailable
        case .override: self = .override
        case .categoryChange: self = .categoryChange
        case .noSuitableRouteForCategory: self = .noSuitableRouteForCategory
        default: self = .other
        }
    }
    #endif
}

public enum AudioRoutePolicy {
    public static let externalOutputPortTypes: Set<String> = [
        "BluetoothA2DPOutput",
        "BluetoothHFP",
        "BluetoothLE",
        "Headphones",
        "CarAudio",
        "USBAudio",
        "AirPlay",
        "HDMIOutput",
        "HDMI",
        "LineOut",
    ]

    public static func shouldPause(
        reason: AudioRouteChangeKind,
        previousOutputs: [String],
        currentOutputs: [String]
    ) -> Bool {
        if reason == .oldDeviceUnavailable || reason == .noSuitableRouteForCategory {
            return true
        }
        guard reason != .override else {
            return false
        }
        let hadExternal = previousOutputs.contains { externalOutputPortTypes.contains($0) }
        let hasExternal = currentOutputs.contains { externalOutputPortTypes.contains($0) }
        return hadExternal && !hasExternal
    }
}

public enum CrossfadeCurve {
    public static func gains(progress: Double) -> (outgoing: Float, incoming: Float) {
        let clamped = min(max(progress, 0.0), 1.0)
        let angle = clamped * (Double.pi / 2.0)
        return (outgoing: Float(cos(angle)), incoming: Float(sin(angle)))
    }
}

@MainActor
@Observable
public final class AudioPlaybackController {
    public var queue = QueueEngine()
    public private(set) var isPlaying: Bool = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var isBuffering: Bool = false
    public var crossfadeDuration: TimeInterval = 4.0

    public var onRequestMoreRadio: (@MainActor () async -> Void)?
    public var onScrobble: (@MainActor (Track, Bool) async -> Void)?
    public var onPlaybackEvent: (@MainActor (Track, PlaybackEventKind, TimeInterval, TimeInterval) async -> Void)?
    public var onToggleLike: (@MainActor (Track) async -> Void)?
    public var onPersistSession: (@MainActor () -> Void)?

    #if canImport(AVFoundation)
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var stalledObserver: NSObjectProtocol?
    private var nextPlayer: AVPlayer?
    private var nextTrackId: String?
    private var isPreparingNext: Bool = false
    private var outgoingPlayer: AVPlayer?
    private var crossfadeTimer: Timer?
    private var isCrossfading: Bool = false
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var backgroundObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var scrobbleSubmittedForId: String?
    private var lastNowPlayingSync: Date = .distantPast
    #endif
    private var completionSubmittedForId: String?
    private var pausedAt: Date?
    private var lastPersistSync: Date = .distantPast
    private var playbackGeneration: UInt64 = 0

    private let cacheManager: OfflineCacheManager
    private let apiClient: CadenceAPIClient
    private let subsonicClient: OpenSubsonicClient
    private var activeAccount: UserAccount?

    public init(
        cacheManager: OfflineCacheManager,
        apiClient: CadenceAPIClient = CadenceAPIClient(),
        subsonicClient: OpenSubsonicClient = OpenSubsonicClient()
    ) {
        self.cacheManager = cacheManager
        self.apiClient = apiClient
        self.subsonicClient = subsonicClient
        #if os(iOS)
        configureAudioSession()
        configureRemoteCommands()
        UIApplication.shared.beginReceivingRemoteControlEvents()
        #endif
    }

    public func setAccount(_ account: UserAccount?) {
        self.activeAccount = account
    }

    public func play(
        tracks: [Track],
        startAt index: Int = 0,
        radioSessionId: String? = nil,
        radioMode: RadioMode = .balanced,
        contextTitle: String? = nil
    ) {
        playbackGeneration &+= 1
        cancelCrossfadeAndStandby()
        queue.load(
            tracks: tracks,
            startAt: index,
            radioSessionId: radioSessionId,
            radioMode: radioMode,
            contextTitle: contextTitle
        )
        startCurrentTrack()
    }

    public func restoreSession(_ snapshot: PlaybackSessionSnapshot) {
        playbackGeneration &+= 1
        cancelCrossfadeAndStandby()
        #if canImport(AVFoundation)
        cleanupItemObservers()
        player?.pause()
        player = nil
        #endif
        queue.load(
            tracks: snapshot.tracks,
            startAt: snapshot.currentIndex,
            radioSessionId: snapshot.radioSessionId,
            radioMode: snapshot.radioMode,
            contextTitle: snapshot.contextTitle
        )
        queue.isRadioActive = snapshot.isRadioActive
        queue.isShuffled = snapshot.isShuffled
        queue.repeatMode = snapshot.repeatMode
        currentTime = max(0, snapshot.currentTime)
        duration = max(1, snapshot.duration)
        isPlaying = false
        isBuffering = false
        pausedAt = snapshot.savedAt
        updateNowPlayingInfo()
    }

    public func resume() {
        #if canImport(AVFoundation)
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif

        let needsReload: Bool
        if let player, let item = player.currentItem {
            let isFailed = item.status == .failed || item.error != nil
            let isHTTP: Bool
            if let asset = item.asset as? AVURLAsset {
                isHTTP = !asset.url.isFileURL
            } else {
                isHTTP = false
            }
            let pausedLong = pausedAt.map { Date().timeIntervalSince($0) > 90 } ?? false
            let staleRemote = isHTTP && pausedLong && !item.isPlaybackLikelyToKeepUp
            needsReload = isFailed || staleRemote
        } else {
            needsReload = true
        }

        if needsReload {
            if queue.currentTrack != nil {
                startCurrentTrack(seekTo: currentTime)
            }
            return
        }

        pausedAt = nil
        player?.play()
        isPlaying = true
        updateNowPlayingInfo()
        notifyPersistSession(force: true)
        #else
        if queue.currentTrack != nil {
            pausedAt = nil
            isPlaying = true
            notifyPersistSession(force: true)
        }
        #endif
    }

    public func togglePlayPause() {
        if activeAccount?.isDemo == true {
            if isPlaying {
                pause()
            } else {
                resume()
            }
            return
        }
        #if canImport(AVFoundation)
        guard let player else {
            if queue.currentTrack != nil {
                startCurrentTrack()
            }
            return
        }
        let activelyPlaying = player.timeControlStatus != .paused
        if activelyPlaying {
            pause()
        } else {
            resume()
        }
        #else
        if isPlaying {
            pause()
        } else {
            resume()
        }
        #endif
    }

    public func next() {
        let outgoingTrack = queue.currentTrack
        let outgoingElapsed = currentTime
        let outgoingDuration = duration
        let alreadyCompleted = outgoingTrack != nil && completionSubmittedForId == outgoingTrack?.id
        playbackGeneration &+= 1
        cancelCrossfadeAndStandby()
        let wasRepeatOne = queue.repeatMode == .one
        guard queue.advance() != nil else {
            pause()
            return
        }
        if let outgoingTrack, !alreadyCompleted, outgoingElapsed >= 2.0 {
            let ratio = outgoingDuration > 0 ? outgoingElapsed / outgoingDuration : 0
            if ratio >= 0.75 {
                completionSubmittedForId = outgoingTrack.id
                Task { await self.onPlaybackEvent?(outgoingTrack, .playComplete, outgoingElapsed, outgoingDuration) }
            } else if ratio < 0.30 {
                Task { await self.onPlaybackEvent?(outgoingTrack, .skip, outgoingElapsed, outgoingDuration) }
            }
        }
        #if canImport(AVFoundation)
        if wasRepeatOne,
           activeAccount?.isDemo != true,
           let player,
           player.currentItem?.status == .readyToPlay {
            seek(to: 0)
            pausedAt = nil
            player.play()
            isPlaying = true
            updateNowPlayingInfo()
            return
        }
        #endif
        startCurrentTrack()
        if queue.shouldFetchMoreRadio() {
            prefetchRadioInBackground()
        }
    }

    public func previous() {
        if currentTime > 4 {
            seek(to: 0)
            return
        }
        playbackGeneration &+= 1
        cancelCrossfadeAndStandby()
        guard queue.previous() != nil else { return }
        startCurrentTrack()
    }

    public func jump(to index: Int) {
        playbackGeneration &+= 1
        cancelCrossfadeAndStandby()
        guard queue.jump(to: index) != nil else { return }
        startCurrentTrack()
        if queue.shouldFetchMoreRadio() {
            prefetchRadioInBackground()
        }
    }

    public func seek(to seconds: TimeInterval) {
        cancelCrossfadeAndStandby()
        let clamped = max(0, seconds)
        #if canImport(AVFoundation)
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player?.seek(to: target)
        #endif
        currentTime = clamped
        updateNowPlayingInfo()
        notifyPersistSession(force: true)
    }

    public func pause() {
        playbackGeneration &+= 1
        cancelCrossfadeAndStandby()
        #if canImport(AVFoundation)
        player?.pause()
        #endif
        pausedAt = Date()
        isPlaying = false
        isBuffering = false
        updateNowPlayingInfo()
        notifyPersistSession(force: true)
    }

    private func notifyPersistSession(force: Bool = false) {
        if !force, Date().timeIntervalSince(lastPersistSync) < 10.0 {
            return
        }
        lastPersistSync = Date()
        onPersistSession?()
    }

    private func runWithBackgroundTask(name: String, _ operation: @escaping @MainActor () async -> Void) {
        #if os(iOS)
        final class TokenBox: @unchecked Sendable {
            var id: UIBackgroundTaskIdentifier = .invalid
        }
        let box = TokenBox()
        box.id = UIApplication.shared.beginBackgroundTask(withName: name) {
            DispatchQueue.main.async {
                if box.id != .invalid {
                    UIApplication.shared.endBackgroundTask(box.id)
                    box.id = .invalid
                }
            }
        }
        Task { @MainActor in
            defer {
                if box.id != .invalid {
                    UIApplication.shared.endBackgroundTask(box.id)
                    box.id = .invalid
                }
            }
            await operation()
        }
        #else
        Task { await operation() }
        #endif
    }

    private func prefetchRadioInBackground() {
        runWithBackgroundTask(name: "CadenceRadioPrefetch") { [weak self] in
            await self?.onRequestMoreRadio?()
        }
    }

    public func prefetchUpcoming(limit: Int = 3) {
        guard let account = activeAccount else { return }
        let ids = Array(
            queue.upNextTracks
                .filter { !$0.inLibrary && $0.id.hasPrefix("ext:") }
                .prefix(limit)
                .map(\.id)
        )
        guard !ids.isEmpty else { return }
        Task {
            await apiClient.prefetchStreams(account: account, trackIds: ids)
        }
    }

    private func startCurrentTrack(seekTo initialSeek: TimeInterval = 0) {
        guard let track = queue.currentTrack else { return }
        let startSeconds = max(0, initialSeek)
        currentTime = startSeconds
        duration = TimeInterval(max(track.durationSec, 1))
        completionSubmittedForId = nil
        #if canImport(AVFoundation)
        scrobbleSubmittedForId = nil
        #endif
        pausedAt = nil
        notifyPersistSession(force: true)

        if initialSeek < 1.0 {
            Task { await self.onPlaybackEvent?(track, .playStart, 0, self.duration) }
        }

        if activeAccount?.isDemo == true {
            isPlaying = true
            isBuffering = false
            return
        }

        isBuffering = true
        let generation = playbackGeneration
        prefetchUpcoming(limit: 3)
        runWithBackgroundTask(name: "CadenceTrackTransition") { [weak self] in
            guard let self else { return }
            guard let streamURL = await self.resolveStreamURL(for: track) else {
                if self.playbackGeneration == generation {
                    self.isBuffering = false
                    self.isPlaying = false
                }
                return
            }
            guard self.playbackGeneration == generation,
                  self.queue.currentTrack?.id == track.id else {
                return
            }

            await self.loadAndPlay(url: streamURL, track: track, seekTo: startSeconds)
        }
    }

    private func resolveStreamURL(for track: Track) async -> URL? {
        if let localURL = await cacheManager.localFileURL(for: track.id) {
            return localURL
        }
        if let account = activeAccount {
            return apiClient.streamURL(account: account, track: track, subsonic: subsonicClient)
        }
        if let preview = track.previewURL {
            return URL(string: preview)
        }
        return nil
    }

    private func cancelCrossfadeAndStandby() {
        #if canImport(AVFoundation)
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        outgoingPlayer?.pause()
        outgoingPlayer?.volume = 1.0
        outgoingPlayer = nil
        isCrossfading = false
        player?.volume = 1.0
        nextPlayer?.pause()
        nextPlayer = nil
        nextTrackId = nil
        isPreparingNext = false
        #endif
    }

    private func peekNextTrack() -> Track? {
        guard queue.repeatMode != .one else { return nil }
        let nextIndex = queue.currentIndex + 1
        if nextIndex < queue.tracks.count {
            return queue.tracks[nextIndex]
        }
        if queue.repeatMode == .all, !queue.tracks.isEmpty, !queue.isShuffled {
            return queue.tracks[0]
        }
        return nil
    }

    private func prepareUpcomingTrack() {
        #if canImport(AVFoundation)
        guard !isPreparingNext, !isCrossfading, let next = peekNextTrack(), nextTrackId != next.id else {
            return
        }
        isPreparingNext = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isPreparingNext = false }
            guard let url = await self.resolveStreamURL(for: next) else { return }
            guard self.peekNextTrack()?.id == next.id, !self.isCrossfading else { return }
            let item = AVPlayerItem(url: url)
            item.preferredForwardBufferDuration = 15.0
            let upcoming = AVPlayer(playerItem: item)
            upcoming.automaticallyWaitsToMinimizeStalling = true
            upcoming.allowsExternalPlayback = true
            #if os(iOS)
            upcoming.usesExternalPlaybackWhileExternalScreenIsActive = false
            #endif
            upcoming.volume = 0
            self.nextPlayer?.pause()
            self.nextPlayer = upcoming
            self.nextTrackId = next.id
        }
        #endif
    }

    private func loadAndPlay(url: URL, track: Track, seekTo initialSeek: TimeInterval = 0) async {
        #if canImport(AVFoundation)
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif

        cleanupItemObservers()
        let item = AVPlayerItem(url: url)
        let activePlayer: AVPlayer
        if let existing = player {
            existing.replaceCurrentItem(with: item)
            activePlayer = existing
        } else {
            let created = AVPlayer(playerItem: item)
            created.automaticallyWaitsToMinimizeStalling = true
            created.allowsExternalPlayback = true
            #if os(iOS)
            created.usesExternalPlaybackWhileExternalScreenIsActive = false
            #endif
            player = created
            attachPlayerStatusObserver(created)
            activePlayer = created
        }
        activePlayer.volume = 1.0
        if initialSeek > 0.5 {
            activePlayer.seek(to: CMTime(seconds: initialSeek, preferredTimescale: 600), completionHandler: { _ in })
        }

        attachItemAndTimeObservers(player: activePlayer, item: item, track: track)

        activePlayer.play()
        isPlaying = true
        isBuffering = false
        updateNowPlayingInfo()
        await onScrobble?(track, false)
        #endif
    }

    #if canImport(AVFoundation)
    private func promotePreparedNext(_ upcoming: AVPlayer, fadeDuration: TimeInterval?) {
        guard queue.advance() != nil, let newTrack = queue.currentTrack else { return }
        playbackGeneration &+= 1
        let oldPlayer = self.player
        cleanupItemObservers()
        nextPlayer = nil
        nextTrackId = nil
        isPreparingNext = false

        player = upcoming
        attachPlayerStatusObserver(upcoming)
        currentTime = 0
        duration = TimeInterval(max(newTrack.durationSec, 1))
        scrobbleSubmittedForId = nil
        completionSubmittedForId = nil
        pausedAt = nil

        if let item = upcoming.currentItem {
            attachItemAndTimeObservers(player: upcoming, item: item, track: newTrack)
        }

        if let fadeDuration, fadeDuration > 0.2, let oldPlayer {
            outgoingPlayer?.pause()
            outgoingPlayer = oldPlayer
            isCrossfading = true
            upcoming.volume = 0
            upcoming.play()
            crossfadeTimer?.invalidate()
            let startDate = Date()
            crossfadeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
                Task { @MainActor [weak self] in
                    guard let self else {
                        timer.invalidate()
                        return
                    }
                    self.stepCrossfade(timer: timer, startDate: startDate, duration: fadeDuration)
                }
            }
        } else {
            oldPlayer?.pause()
            outgoingPlayer?.pause()
            outgoingPlayer = nil
            isCrossfading = false
            upcoming.volume = 1.0
            upcoming.play()
        }

        isPlaying = true
        isBuffering = false
        updateNowPlayingInfo()
        prefetchUpcoming(limit: 3)
        if queue.shouldFetchMoreRadio() {
            prefetchRadioInBackground()
        }
        notifyPersistSession(force: true)
        Task {
            await self.onScrobble?(newTrack, false)
            await self.onPlaybackEvent?(newTrack, .playStart, 0, self.duration)
        }
    }

    private func stepCrossfade(timer: Timer, startDate: Date, duration fadeDuration: TimeInterval) {
        guard isCrossfading else {
            timer.invalidate()
            return
        }
        let elapsed = Date().timeIntervalSince(startDate)
        let progress = fadeDuration > 0 ? min(1.0, elapsed / fadeDuration) : 1.0
        let gains = CrossfadeCurve.gains(progress: progress)
        outgoingPlayer?.volume = gains.outgoing
        player?.volume = gains.incoming
        if progress >= 1.0 {
            timer.invalidate()
            crossfadeTimer = nil
            outgoingPlayer?.pause()
            outgoingPlayer?.volume = 1.0
            outgoingPlayer = nil
            player?.volume = 1.0
            isCrossfading = false
        }
    }

    private func attachItemAndTimeObservers(player targetPlayer: AVPlayer, item: AVPlayerItem, track _: Track) {
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let finished = self.queue.currentTrack, self.completionSubmittedForId != finished.id {
                    self.completionSubmittedForId = finished.id
                    await self.onPlaybackEvent?(finished, .playComplete, self.duration, self.duration)
                }
                if let upcoming = self.nextPlayer,
                   self.nextTrackId == self.peekNextTrack()?.id,
                   upcoming.currentItem?.status != .failed {
                    self.promotePreparedNext(upcoming, fadeDuration: nil)
                } else {
                    self.next()
                }
            }
        }

        failedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isBuffering = false
                if self.queue.currentIndex + 1 < self.queue.tracks.count {
                    self.next()
                } else {
                    self.isPlaying = false
                    self.updateNowPlayingInfo()
                }
            }
        }

        stalledObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                #if os(iOS)
                try? AVAudioSession.sharedInstance().setActive(true)
                #endif
                self.isBuffering = true
                if self.isPlaying {
                    self.player?.play()
                }
                self.updateNowPlayingInfo()
            }
        }

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = targetPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let sec = time.seconds
                if sec.isFinite {
                    self.currentTime = sec
                }
                if let itemDur = self.player?.currentItem?.duration.seconds, itemDur.isFinite, itemDur > 0 {
                    self.duration = itemDur
                    let remaining = itemDur - sec
                    if remaining > 0.5 && remaining <= max(18.0, self.crossfadeDuration + 10.0) {
                        self.prepareUpcomingTrack()
                    }
                    let effectiveFade = self.crossfadeDuration > 0.25 && itemDur > self.crossfadeDuration * 2.5
                        ? min(self.crossfadeDuration, max(0, (itemDur - 6.0) / 3.0))
                        : 0.0
                    if effectiveFade > 0.25,
                       self.isPlaying,
                       !self.isCrossfading,
                       remaining <= effectiveFade,
                       remaining > 0.2,
                       let upcoming = self.nextPlayer,
                       self.nextTrackId == self.peekNextTrack()?.id,
                       upcoming.currentItem?.status == .readyToPlay {
                        self.promotePreparedNext(upcoming, fadeDuration: effectiveFade)
                        return
                    }
                }
                self.isBuffering = self.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
                if Date().timeIntervalSince(self.lastNowPlayingSync) >= 5.0 {
                    self.updateNowPlayingElapsedOnly()
                }
                self.notifyPersistSession()
                if let cur = self.queue.currentTrack,
                   self.scrobbleSubmittedForId != cur.id,
                   sec >= min(30, max(10, self.duration * 0.45)) {
                    self.scrobbleSubmittedForId = cur.id
                    await self.onScrobble?(cur, true)
                }
                if let cur = self.queue.currentTrack,
                   self.completionSubmittedForId != cur.id,
                   self.duration > 10,
                   sec >= max(15, self.duration * 0.75) {
                    self.completionSubmittedForId = cur.id
                    await self.onPlaybackEvent?(cur, .playComplete, sec, self.duration)
                }
            }
        }
    }
    #endif

    #if canImport(AVFoundation)
    private func attachPlayerStatusObserver(_ avPlayer: AVPlayer) {
        statusObserver?.invalidate()
        statusObserver = avPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self, player === self.player else { return }
                switch player.timeControlStatus {
                case .playing:
                    self.isPlaying = true
                    self.isBuffering = false
                case .paused:
                    self.isPlaying = false
                    self.isBuffering = false
                case .waitingToPlayAtSpecifiedRate:
                    self.isBuffering = true
                @unknown default:
                    break
                }
                self.updateNowPlayingElapsedOnly()
            }
        }
    }
    #endif

    private func cleanupItemObservers() {
        #if canImport(AVFoundation)
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failedObserver {
            NotificationCenter.default.removeObserver(failedObserver)
            self.failedObserver = nil
        }
        if let stalledObserver {
            NotificationCenter.default.removeObserver(stalledObserver)
            self.stalledObserver = nil
        }
        #endif
    }

    #if os(iOS)
    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])

        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            guard
                let info = notification.userInfo,
                let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                let type = AVAudioSession.InterruptionType(rawValue: rawType)
            else { return }
            let optionsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if type == .began {
                    self.cancelCrossfadeAndStandby()
                    self.player?.pause()
                    self.pausedAt = Date()
                    self.isPlaying = false
                    self.updateNowPlayingInfo()
                    self.notifyPersistSession(force: true)
                } else if type == .ended, options.contains(.shouldResume) {
                    self.resume()
                }
            }
        }

        if let routeChangeObserver { NotificationCenter.default.removeObserver(routeChangeObserver) }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let info = notification.userInfo
            let rawReason = info?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let prevRoute = info?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            let previousOutputs = prevRoute?.outputs.map(\.portType.rawValue) ?? []
            MainActor.assumeIsolated {
                guard let self,
                      let rawReason,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else {
                    return
                }
                let currentOutputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue)
                let kind = AudioRouteChangeKind(avReason: reason)
                if AudioRoutePolicy.shouldPause(
                    reason: kind,
                    previousOutputs: previousOutputs,
                    currentOutputs: currentOutputs
                ), (self.isPlaying || self.player?.timeControlStatus != .paused) {
                    self.pause()
                }
            }
        }

        if let mediaResetObserver { NotificationCenter.default.removeObserver(mediaResetObserver) }
        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasPlaying = self.isPlaying
                self.configureAudioSession()
                self.configureRemoteCommands()
                UIApplication.shared.beginReceivingRemoteControlEvents()
                if wasPlaying {
                    self.resume()
                } else {
                    self.updateNowPlayingInfo()
                }
            }
        }

        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let player = self.player {
                    self.isPlaying = player.timeControlStatus == .playing
                    self.isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                    let sec = player.currentTime().seconds
                    if sec.isFinite {
                        self.currentTime = sec
                    }
                }
                self.updateNowPlayingInfo()
            }
        }

        if let resignActiveObserver { NotificationCenter.default.removeObserver(resignActiveObserver) }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.notifyPersistSession(force: true)
            }
        }

        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.notifyPersistSession(force: true)
            }
        }

        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.notifyPersistSession(force: true)
            }
        }
    }

    private func configureRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()
        for cmd in [
            cc.playCommand,
            cc.pauseCommand,
            cc.togglePlayPauseCommand,
            cc.nextTrackCommand,
            cc.previousTrackCommand,
            cc.changePlaybackPositionCommand,
        ] {
            cmd.removeTarget(nil)
            cmd.isEnabled = true
        }

        cc.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runWithBackgroundTask(name: "CadenceRemotePlay") { [weak self] in
                    self?.resume()
                }
            }
            return .success
        }
        cc.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runWithBackgroundTask(name: "CadenceRemotePause") { [weak self] in
                    self?.pause()
                }
            }
            return .success
        }
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runWithBackgroundTask(name: "CadenceRemoteToggle") { [weak self] in
                    self?.togglePlayPause()
                }
            }
            return .success
        }
        cc.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runWithBackgroundTask(name: "CadenceRemoteNext") { [weak self] in
                    self?.next()
                }
            }
            return .success
        }
        cc.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runWithBackgroundTask(name: "CadenceRemotePrevious") { [weak self] in
                    self?.previous()
                }
            }
            return .success
        }
        cc.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let pos = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in
                self?.seek(to: pos)
            }
            return .success
        }
    }
    #endif

    private func updateNowPlayingElapsedOnly() {
        #if os(iOS)
        lastNowPlayingSync = Date()
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        #endif
    }

    private func updateNowPlayingInfo() {
        #if os(iOS)
        lastNowPlayingSync = Date()
        guard let track = queue.currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused

        if let account = activeAccount,
           let artURL = apiClient.resolveURL(account: account, rawPathOrURL: track.artworkURL) {
            let trackId = track.id
            Task { @MainActor [weak self] in
                guard let self,
                      let (data, _) = try? await URLSession.shared.data(from: artURL),
                      let rawImage = UIImage(data: data),
                      self.queue.currentTrack?.id == trackId else { return }
                let square = self.squareArtworkImage(rawImage)
                var updated = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                updated[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: square.size) { _ in square }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
            }
        }
        #endif
    }

    #if os(iOS)
    private func squareArtworkImage(_ image: UIImage) -> UIImage {
        let w = image.size.width
        let h = image.size.height
        guard w > 0, h > 0 else { return image }
        let minDim = min(w, h)
        let targetSide = min(minDim, 600)
        guard abs(w - h) > 2 || minDim > 600 else { return image }
        let scaleFactor = targetSide / minDim
        let drawW = w * scaleFactor
        let drawH = h * scaleFactor
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: targetSide, height: targetSide), format: format).image { _ in
            let x = (targetSide - drawW) / 2.0
            let y = (targetSide - drawH) / 2.0
            image.draw(in: CGRect(x: x, y: y, width: drawW, height: drawH))
        }
    }
    #endif
}
