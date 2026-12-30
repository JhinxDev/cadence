#if canImport(AVFoundation)
import AVFoundation
import Foundation

/// `AVPlayer` behind the `AudioDeck` protocol.
@MainActor
public final class AVPlayerDeck: AudioDeck {
    /// Enough for a prepared song to start at once, without taking all of it over mobile data.
    private static let standbyBuffer: TimeInterval = 25
    /// Longer than any song: the playing one is fetched whole, so that a weak signal cannot stop it.
    private static let playingBuffer: TimeInterval = 3_600

    public var onEvent: (@MainActor (AudioDeckEvent) -> Void)?

    private let player = AVPlayer()
    private var item: AVPlayerItem?
    private var itemObservation: NSKeyValueObservation?
    private var controlObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var tokens: [NSObjectProtocol] = []
    private var serial = 0
    private var reportedReady = false

    public init() {
        player.automaticallyWaitsToMinimizeStalling = true
        player.allowsExternalPlayback = true
        #if os(iOS)
        player.usesExternalPlaybackWhileExternalScreenIsActive = false
        #endif
        controlObservation = player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.controlStatusChanged()
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            MainActor.assumeIsolated {
                // The observer also fires when playback stops; that is not progress.
                guard let self, self.item != nil, seconds.isFinite,
                      self.player.timeControlStatus == .playing else { return }
                self.onEvent?(.time(seconds))
            }
        }
    }

    public var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    public var currentTime: TimeInterval? {
        guard item != nil else { return nil }
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? seconds : nil
    }

    public var duration: TimeInterval? {
        guard let seconds = item?.duration.seconds, seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    public var bufferedAhead: TimeInterval? {
        guard let item else { return nil }
        let now = player.currentTime()
        for value in item.loadedTimeRanges where value.timeRangeValue.containsTime(now) {
            let seconds = CMTimeSubtract(value.timeRangeValue.end, now).seconds
            return seconds.isFinite ? seconds : nil
        }
        return 0
    }

    /// Returns at once: the item reads the file or stream in the background and reports when ready.
    public func load(_ url: URL) {
        serial += 1
        let serial = self.serial
        removeItemObservers()
        player.pause()
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = Self.standbyBuffer
        self.item = item
        reportedReady = false
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.itemStatusChanged(serial)
            }
        }
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.send(.ended, serial: serial) }
            },
            center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
                let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?
                    .localizedDescription ?? "Playback failed"
                MainActor.assumeIsolated { self?.send(.failed(message), serial: serial) }
            },
            center.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.send(.stalled, serial: serial) }
            },
        ]
        player.replaceCurrentItem(with: item)
    }

    public func play() {
        item?.preferredForwardBufferDuration = Self.playingBuffer
        player.play()
    }

    public func pause() {
        player.pause()
    }

    public func seek(to seconds: TimeInterval, completion: @escaping @MainActor @Sendable () -> Void) {
        guard item != nil else {
            completion()
            return
        }
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        ) { _ in
            Task { @MainActor in completion() }
        }
    }

    public func invalidate() {
        serial += 1
        onEvent = nil
        removeItemObservers()
        controlObservation?.invalidate()
        controlObservation = nil
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        item = nil
    }

    private func removeItemObservers() {
        itemObservation?.invalidate()
        itemObservation = nil
        for token in tokens { NotificationCenter.default.removeObserver(token) }
        tokens = []
    }

    private func send(_ event: AudioDeckEvent, serial: Int) {
        guard serial == self.serial else { return }
        onEvent?(event)
    }

    private func itemStatusChanged(_ serial: Int) {
        guard serial == self.serial, let item else { return }
        switch item.status {
        case .readyToPlay:
            guard !reportedReady else { return }
            reportedReady = true
            onEvent?(.ready(duration: duration))
        case .failed:
            onEvent?(.failed(item.error?.localizedDescription ?? "Playback failed"))
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func controlStatusChanged() {
        guard item != nil else { return }
        switch player.timeControlStatus {
        case .playing: onEvent?(.playing)
        case .paused: onEvent?(.paused)
        case .waitingToPlayAtSpecifiedRate: onEvent?(.waiting)
        @unknown default: break
        }
    }
}
#endif
