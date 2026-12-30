#if os(iOS)
import AVFoundation
import Foundation
import MediaPlayer
import UIKit

extension AudioRouteChangeKind {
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
}

/// The audio session, interruptions, lock screen and remote commands of the iPhone.
@MainActor
public final class AppleAudioSystem: PlaybackSystem {
    private weak var player: AudioPlaybackController?
    private var observers: [NSObjectProtocol] = []
    private let artwork = KeyedArtworkCache<UIImage>()
    private var latest: NowPlayingSnapshot?
    private var isConfigured = false
    private let loader: HTTPTransport

    public init(loader: HTTPTransport = URLSessionTransport()) {
        self.loader = loader
    }

    public func attach(_ player: AudioPlaybackController) {
        self.player = player
        configureSession()
        observeSystem()
        configureRemoteCommands()
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    private func configureSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(
                .playback, mode: .default, policy: .longFormAudio, options: []
            )
            isConfigured = true
        } catch {
            isConfigured = false
        }
    }

    public func activate() {
        // Every song passes here, and setting the category again costs frames.
        if !isConfigured { configureSession() }
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    public func beginBackgroundWork(
        _ name: String,
        expired: @escaping @MainActor @Sendable () -> Void
    ) -> @MainActor () -> Void {
        final class TokenBox: @unchecked Sendable {
            var id: UIBackgroundTaskIdentifier = .invalid
        }
        let box = TokenBox()
        let end: @MainActor @Sendable () -> Void = {
            guard box.id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(box.id)
            box.id = .invalid
        }
        box.id = UIApplication.shared.beginBackgroundTask(withName: name) {
            // Called on the main thread; the task has to be ended before this returns.
            MainActor.assumeIsolated {
                expired()
                end()
            }
        }
        return end
    }

    // MARK: - Notifications

    private func observeSystem() {
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
        let session = AVAudioSession.sharedInstance()

        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
                let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                MainActor.assumeIsolated {
                    guard let player = self?.player, let rawType,
                          let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
                    switch type {
                    case .began:
                        player.handleInterruptionBegan()
                    case .ended:
                        let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                        player.handleInterruptionEnded(shouldResume: options.contains(.shouldResume))
                    @unknown default:
                        break
                    }
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
                let previousOutputs = previous?.outputs.map(\.portType.rawValue) ?? []
                MainActor.assumeIsolated {
                    guard let player = self?.player, let rawReason,
                          let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else { return }
                    player.handleRouteChange(
                        reason: AudioRouteChangeKind(avReason: reason),
                        previousOutputs: previousOutputs,
                        currentOutputs: AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue)
                    )
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.configureSession()
                    self.configureRemoteCommands()
                    UIApplication.shared.beginReceivingRemoteControlEvents()
                    self.player?.handleMediaServicesReset()
                }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.player?.handleForeground() }
            },
        ]
        for name in [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willTerminateNotification,
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.player?.handleBackground() }
            })
        }
    }

    // MARK: - Remote commands

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        let commands: [MPRemoteCommand] = [
            center.playCommand, center.pauseCommand, center.togglePlayPauseCommand,
            center.nextTrackCommand, center.previousTrackCommand, center.changePlaybackPositionCommand,
            center.likeCommand, center.changeShuffleModeCommand, center.changeRepeatModeCommand,
        ]
        for command in commands {
            command.removeTarget(nil)
            command.isEnabled = true
        }

        handle(center.playCommand) { $0.resume() }
        handle(center.pauseCommand) { $0.pause() }
        handle(center.togglePlayPauseCommand) { $0.togglePlayPause() }
        handle(center.nextTrackCommand) { $0.next() }
        handle(center.previousTrackCommand) { $0.previous() }
        handle(center.likeCommand) { $0.toggleLikeCurrent() }

        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in
                self?.player?.seek(to: position)
            }
            return .success
        }
        center.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let type = (event as? MPChangeShuffleModeCommandEvent)?.shuffleType else {
                return .commandFailed
            }
            let shuffled = type != .off
            Task { @MainActor [weak self] in
                self?.player?.setShuffled(shuffled)
            }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let type = (event as? MPChangeRepeatModeCommandEvent)?.repeatType else {
                return .commandFailed
            }
            let mode: RepeatMode = type == .one ? .one : (type == .all ? .all : .off)
            Task { @MainActor [weak self] in
                self?.player?.setRepeatMode(mode)
            }
            return .success
        }
    }

    private func handle(
        _ command: MPRemoteCommand,
        _ action: @escaping @MainActor @Sendable (AudioPlaybackController) -> Void
    ) {
        command.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let player = self?.player else { return }
                action(player)
            }
            return .success
        }
    }

    // MARK: - Now playing

    public func publish(_ nowPlaying: NowPlayingSnapshot?) {
        latest = nowPlaying
        let center = MPNowPlayingInfoCenter.default()
        guard let snapshot = nowPlaying else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        let commands = MPRemoteCommandCenter.shared()
        commands.likeCommand.isEnabled = player?.onToggleLike != nil
        commands.likeCommand.isActive = snapshot.isLiked
        commands.likeCommand.localizedTitle = "Like"
        commands.changeShuffleModeCommand.currentShuffleType = snapshot.isShuffled ? .items : .off
        switch snapshot.repeatMode {
        case .off: commands.changeRepeatModeCommand.currentRepeatType = .off
        case .all: commands.changeRepeatModeCommand.currentRepeatType = .all
        case .one: commands.changeRepeatModeCommand.currentRepeatType = .one
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: snapshot.title,
            MPMediaItemPropertyArtist: snapshot.artist,
            MPMediaItemPropertyAlbumTitle: snapshot.album,
            MPMediaItemPropertyPlaybackDuration: snapshot.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: snapshot.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: snapshot.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        // The cover is kept per artwork key, so pausing and seeking never drop it.
        if let key = snapshot.artworkKey, let url = snapshot.artworkURL {
            let loader = self.loader
            let image = artwork.image(
                for: key,
                load: { await AppleAudioSystem.loadArtwork(url, loader: loader) },
                onLoad: { [weak self] in self?.showArtwork(for: key) }
            )
            if let image {
                info[MPMediaItemPropertyArtwork] = AppleAudioSystem.mediaArtwork(image)
            }
        }
        center.nowPlayingInfo = info
        center.playbackState = snapshot.isPlaying ? .playing : .paused
    }

    private func showArtwork(for key: String) {
        guard latest?.artworkKey == key, let image = artwork.cached(key) else { return }
        let center = MPNowPlayingInfoCenter.default()
        var info = center.nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyArtwork] = AppleAudioSystem.mediaArtwork(image)
        if let elapsed = player?.currentTime {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        }
        center.nowPlayingInfo = info
    }

    /// The system asks for the image on its own queue, so this closure must not be main-actor bound.
    nonisolated private static func mediaArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    nonisolated private static func loadArtwork(_ url: URL, loader: HTTPTransport) async -> UIImage? {
        let data: Data?
        if url.isFileURL {
            data = try? Data(contentsOf: url)
        } else {
            let response = try? await loader.send(URLRequest(url: url))
            data = response.flatMap { $0.1.statusCode == 200 ? $0.0 : nil }
        }
        guard let data, let image = UIImage(data: data) else { return nil }
        return square(image)
    }

    /// Centre-crops to a square of at most 600 points.
    nonisolated private static func square(_ image: UIImage) -> UIImage {
        let width = image.size.width
        let height = image.size.height
        guard width > 0, height > 0 else { return image }
        let shortest = min(width, height)
        let side = min(shortest, 600)
        guard abs(width - height) > 2 || shortest > 600 else { return image }
        let scale = side / shortest
        let drawn = CGSize(width: width * scale, height: height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(
                x: (side - drawn.width) / 2,
                y: (side - drawn.height) / 2,
                width: drawn.width,
                height: drawn.height
            ))
        }
    }
}
#endif
