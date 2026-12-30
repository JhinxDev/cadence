import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum DownloadOrigin: String, Codable, Sendable {
    /// The listener asked for it. Never removed to free space.
    case requested
    /// Kept by the app on its own. Removed first when space runs out.
    case automatic
}

public enum DownloadGroupKind: String, Codable, Sendable {
    case album
    case playlist
    case tracks
}

public struct DownloadedTrack: Codable, Equatable, Sendable, Identifiable {
    public var id: String { track.id }
    public var track: Track
    public var filename: String
    public var artworkFilename: String?
    public var bytes: Int64
    public var savedAt: Date
    public var lastPlayedAt: Date?
    public var origin: DownloadOrigin

    public init(
        track: Track,
        filename: String,
        artworkFilename: String? = nil,
        bytes: Int64,
        savedAt: Date,
        lastPlayedAt: Date? = nil,
        origin: DownloadOrigin
    ) {
        self.track = track
        self.filename = filename
        self.artworkFilename = artworkFilename
        self.bytes = bytes
        self.savedAt = savedAt
        self.lastPlayedAt = lastPlayedAt
        self.origin = origin
    }
}

/// An album or playlist that was downloaded as a whole.
public struct DownloadGroup: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var kind: DownloadGroupKind
    public var trackIds: [String]

    public init(id: String, title: String, kind: DownloadGroupKind, trackIds: [String]) {
        self.id = id
        self.title = title
        self.kind = kind
        self.trackIds = trackIds
    }
}

public enum DownloadStatus: Equatable, Sendable {
    case queued
    case waitingForWiFi
    case downloading
    case completed
    case failed(String)
    case cancelled

    var isWaitingOrRunning: Bool {
        self == .queued || self == .downloading || self == .waitingForWiFi
    }
}

/// A download that has not finished (or did not succeed).
public struct DownloadItem: Identifiable, Equatable, Sendable {
    public var id: String { track.id }
    public let track: Track
    public var origin: DownloadOrigin
    public var status: DownloadStatus
    /// 0 to 1, when the server announced a length.
    public var progress: Double = 0
    public var attempts: Int = 0
}

public struct DownloadProgress: Equatable, Sendable {
    public let total: Int
    public let completed: Int
    public let failed: Int
    public let cancelled: Int
    public let fraction: Double

    public var remaining: Int { max(0, total - completed - failed - cancelled) }
    public var isFinished: Bool { remaining == 0 }
}

/// Where to fetch one track and its cover.
public struct DownloadSource: Equatable, Sendable {
    public let audioURL: URL
    public let artworkURL: URL?

    public init(audioURL: URL, artworkURL: URL? = nil) {
        self.audioURL = audioURL
        self.artworkURL = artworkURL
    }
}

public enum DownloadEvent: Sendable {
    case progress(id: String, received: Int64, expected: Int64?)
    /// `file` is a temporary file the receiver now owns.
    case finished(id: String, file: URL, statusCode: Int, contentType: String?, expectedBytes: Int64?)
    case failed(id: String, message: String, transient: Bool)
}

/// Moves bytes. The app uses a background `URLSession`; tests use a fake.
public protocol DownloadTransport: AnyObject, Sendable {
    /// Events that arrived before the handler was set are delivered to it.
    func setEventHandler(_ handler: @escaping @Sendable (DownloadEvent) -> Void)
    func start(id: String, request: URLRequest)
    func cancel(id: String)
    func activeIds() async -> [String]
    /// `wait` returns once every song handed over is stored and the next ones are started. A
    /// transport that iOS woke up for them waits for it before it lets iOS suspend the app.
    func setStoreWaiter(_ wait: @escaping @Sendable () async -> Void)
}
