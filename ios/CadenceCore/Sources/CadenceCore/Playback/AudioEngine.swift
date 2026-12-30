import Foundation

/// What a player reports back.
public enum AudioDeckEvent: Equatable, Sendable {
    /// The item is ready to play (`AVPlayerItem.status == .readyToPlay`); seeking is safe now.
    case ready(duration: TimeInterval?)
    case playing
    case waiting
    case paused
    case stalled
    case time(TimeInterval)
    case ended
    case failed(String)
}

/// The small slice of `AVPlayer` the state machine needs, so it can be tested without audio.
@MainActor
public protocol AudioDeck: AnyObject {
    var onEvent: (@MainActor (AudioDeckEvent) -> Void)? { get set }
    var volume: Float { get set }
    var currentTime: TimeInterval? { get }
    var duration: TimeInterval? { get }
    /// Seconds of audio loaded beyond the current position. Nil when that is not known.
    var bufferedAhead: TimeInterval? { get }
    /// Replaces whatever was loaded. Must not start playing.
    func load(_ url: URL)
    func play()
    func pause()
    /// Only called after `.ready`.
    func seek(to seconds: TimeInterval, completion: @escaping @MainActor @Sendable () -> Void)
    /// Releases the item and stops reporting.
    func invalidate()
}

extension AudioDeck {
    public var bufferedAhead: TimeInterval? { nil }
}

@MainActor
public protocol ScheduledWork: AnyObject {
    func cancel()
}

/// Timers, behind a protocol so that tests can move the clock by hand.
@MainActor
public protocol PlaybackScheduler: AnyObject {
    var now: Date { get }
    func after(_ delay: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> ScheduledWork
    func every(_ interval: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> ScheduledWork
}

/// Main run loop timers in `.common` mode, so they keep firing while a list is scrolling.
@MainActor
public final class RunLoopScheduler: PlaybackScheduler {
    private final class Work: ScheduledWork {
        var timer: Timer?

        func cancel() {
            timer?.invalidate()
            timer = nil
        }
    }

    public init() {}

    public var now: Date { Date() }

    public func after(_ delay: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> ScheduledWork {
        schedule(delay, repeats: false, action)
    }

    public func every(_ interval: TimeInterval, _ action: @escaping @MainActor @Sendable () -> Void) -> ScheduledWork {
        schedule(interval, repeats: true, action)
    }

    private func schedule(
        _ interval: TimeInterval,
        repeats: Bool,
        _ action: @escaping @MainActor @Sendable () -> Void
    ) -> ScheduledWork {
        let work = Work()
        let timer = Timer(timeInterval: interval, repeats: repeats) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        work.timer = timer
        return work
    }
}

public struct NetworkStatus: Equatable, Sendable {
    public var isOnline: Bool
    /// Mobile data or a personal hotspot.
    public var isExpensive: Bool

    public init(isOnline: Bool, isExpensive: Bool) {
        self.isOnline = isOnline
        self.isExpensive = isExpensive
    }

    public static let wifi = NetworkStatus(isOnline: true, isExpensive: false)
    public static let mobile = NetworkStatus(isOnline: true, isExpensive: true)
    public static let offline = NetworkStatus(isOnline: false, isExpensive: false)
}

/// Current network state, fed by `NWPathMonitor` in the app and by hand in tests.
@MainActor
public final class NetworkStatusCenter {
    public private(set) var status: NetworkStatus
    private var observers: [@MainActor (NetworkStatus) -> Void] = []

    public init(status: NetworkStatus = .wifi) {
        self.status = status
    }

    /// Observers live as long as the center; capture owners weakly.
    public func addObserver(_ observer: @escaping @MainActor (NetworkStatus) -> Void) {
        observers.append(observer)
    }

    public func update(_ status: NetworkStatus) {
        guard status != self.status else { return }
        self.status = status
        for observer in observers { observer(status) }
    }
}

/// What the lock screen, Control Centre and CarPlay show.
public struct NowPlayingSnapshot: Equatable, Sendable {
    public var trackId: String
    public var title: String
    public var artist: String
    public var album: String
    public var duration: TimeInterval
    public var elapsed: TimeInterval
    public var isPlaying: Bool
    /// Changes only when the cover does.
    public var artworkKey: String?
    public var artworkURL: URL?
    public var isLiked: Bool
    public var isShuffled: Bool
    public var repeatMode: RepeatMode
}

/// The operating system around the player.
@MainActor
public protocol PlaybackSystem: AnyObject {
    func attach(_ player: AudioPlaybackController)
    /// Takes the audio session, before playing.
    func activate()
    func publish(_ nowPlaying: NowPlayingSnapshot?)
    /// Keeps the app running across a track change or a short outage. Call the returned closure
    /// when done. `expired` runs instead when the system ends the work first.
    func beginBackgroundWork(
        _ name: String,
        expired: @escaping @MainActor @Sendable () -> Void
    ) -> @MainActor () -> Void
}

/// Holds the current cover so that pausing or seeking never drops and refetches it.
@MainActor
public final class KeyedArtworkCache<Image: Sendable> {
    private var images: [(key: String, image: Image)] = []
    private var loading: Set<String> = []
    private let capacity: Int

    public init(capacity: Int = 4) {
        self.capacity = capacity
    }

    public func cached(_ key: String) -> Image? {
        images.first { $0.key == key }?.image
    }

    /// Returns the image if it is here. Otherwise starts one load per key and calls `onLoad` when
    /// it arrives. A failed load may be tried again on the next call.
    @discardableResult
    public func image(
        for key: String,
        load: @escaping @Sendable () async -> Image?,
        onLoad: @escaping @MainActor () -> Void
    ) -> Image? {
        if let image = cached(key) { return image }
        guard loading.insert(key).inserted else { return nil }
        Task { @MainActor [weak self] in
            let image = await load()
            guard let self else { return }
            self.loading.remove(key)
            guard let image else { return }
            self.images.insert((key, image), at: 0)
            if self.images.count > self.capacity { self.images.removeLast() }
            onLoad()
        }
        return nil
    }
}

/// Stands in where there is no audio hardware (demo screenshots and non-Apple builds).
@MainActor
public final class SilentDeck: AudioDeck {
    public var onEvent: (@MainActor (AudioDeckEvent) -> Void)?
    public var volume: Float = 1
    public var currentTime: TimeInterval?
    public var duration: TimeInterval?

    public init() {}

    public func load(_ url: URL) {}
    public func play() {}
    public func pause() {}
    public func seek(to seconds: TimeInterval, completion: @escaping @MainActor @Sendable () -> Void) {
        completion()
    }
    public func invalidate() { onEvent = nil }
}
