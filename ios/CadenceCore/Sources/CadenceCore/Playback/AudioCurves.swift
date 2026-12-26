import Foundation

public enum AudioRouteChangeKind: Sendable, Equatable {
    case oldDeviceUnavailable
    case newDeviceAvailable
    case override
    case categoryChange
    case noSuitableRouteForCategory
    case other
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

public enum LoudnessLeveller {
    /// AVPlayer can only turn audio down, so quieter songs simply stay at full volume. The server
    /// fills in a typical value for songs it has not measured yet.
    public static func volume(gainDb: Double?, enabled: Bool) -> Float {
        guard enabled, let gainDb else { return 1 }
        return Float(pow(10, min(gainDb, 0) / 20))
    }
}
