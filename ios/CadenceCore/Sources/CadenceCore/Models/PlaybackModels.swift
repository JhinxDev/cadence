import Foundation

/// What the player is doing right now.
public enum PlaybackState: Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    /// Waiting for audio data, the network or the server. The queue is kept.
    case stalled
    case failed(String)
    /// The queue played to its end.
    case ended
}

public enum PlaybackContextKind: String, Codable, Sendable {
    case tracks
    case album
    case playlist
    case mix
    case radio

    /// Autoplay continues with radio after these.
    public var continuesWithAutoplay: Bool {
        self == .album || self == .playlist || self == .mix
    }
}

/// Where the queue came from.
public struct PlaybackContext: Codable, Hashable, Sendable {
    public var kind: PlaybackContextKind
    public var title: String?
    public var id: String?

    public init(kind: PlaybackContextKind, title: String? = nil, id: String? = nil) {
        self.kind = kind
        self.title = title
        self.id = id
    }

    public static let tracks = PlaybackContext(kind: .tracks)
    public static func album(_ title: String, id: String? = nil) -> PlaybackContext {
        PlaybackContext(kind: .album, title: title, id: id)
    }
    public static func playlist(_ title: String, id: String? = nil) -> PlaybackContext {
        PlaybackContext(kind: .playlist, title: title, id: id)
    }
    public static func mix(_ title: String, id: String? = nil) -> PlaybackContext {
        PlaybackContext(kind: .mix, title: title, id: id)
    }
    public static func radio(_ title: String) -> PlaybackContext {
        PlaybackContext(kind: .radio, title: title)
    }
}

public enum StreamQuality: Codable, Hashable, Sendable {
    case original
    case limited(kbps: Int)

    public var maxBitrate: Int? {
        if case .limited(let kbps) = self { return max(32, min(kbps, 320)) }
        return nil
    }
}

public struct PlaybackSettings: Codable, Equatable, Sendable {
    /// Seconds of overlap between songs. 0 turns the crossfade off.
    public var crossfadeDuration: TimeInterval
    public var loudnessLevelling: Bool
    /// Continue with radio when an album, playlist or mix runs out.
    public var autoplay: Bool
    public var wifiQuality: StreamQuality
    public var mobileQuality: StreamQuality

    public init(
        crossfadeDuration: TimeInterval = 4,
        loudnessLevelling: Bool = true,
        autoplay: Bool = true,
        wifiQuality: StreamQuality = .original,
        mobileQuality: StreamQuality = .original
    ) {
        self.crossfadeDuration = crossfadeDuration
        self.loudnessLevelling = loudnessLevelling
        self.autoplay = autoplay
        self.wifiQuality = wifiQuality
        self.mobileQuality = mobileQuality
    }
}

public enum SleepTimerMode: Equatable, Sendable {
    case minutes(Int)
    case endOfTrack
}

public struct SleepTimerStatus: Equatable, Sendable {
    public let mode: SleepTimerMode
    /// Nil for `endOfTrack`.
    public let endsAt: Date?

    public init(mode: SleepTimerMode, endsAt: Date?) {
        self.mode = mode
        self.endsAt = endsAt
    }
}
