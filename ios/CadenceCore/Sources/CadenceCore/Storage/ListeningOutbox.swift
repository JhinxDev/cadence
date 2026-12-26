import Foundation

/// One listening event waiting to reach the Cadence server.
public struct ListeningEvent: Codable, Sendable, Equatable, Identifiable {
    /// `event_id`: the server ignores a second copy, so resending is safe.
    public let id: String
    public let track: Track
    public let kind: PlaybackEventKind
    public let listenedSec: Double
    public let durationSec: Double
    public let occurredAt: Date
    public let mood: String?

    public init(
        id: String = UUID().uuidString,
        track: Track,
        kind: PlaybackEventKind,
        listenedSec: Double = 0,
        durationSec: Double = 0,
        occurredAt: Date = Date(),
        mood: String? = nil
    ) {
        self.id = id
        self.track = track
        self.kind = kind
        self.listenedSec = listenedSec
        self.durationSec = durationSec
        self.occurredAt = occurredAt
        self.mood = mood
    }
}

/// A Navidrome scrobble waiting to be sent, with the time it was heard.
public struct PendingScrobble: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let songId: String
    public let time: Date

    public init(id: String, songId: String, time: Date) {
        self.id = id
        self.songId = songId
        self.time = time
    }
}

public protocol OutboxSending: Sendable {
    /// Returns false when this server takes no companion events at all (plain Navidrome).
    var acceptsEvents: Bool { get }
    var acceptsBatches: Bool { get }
    func send(batch: [ListeningEvent]) async throws
    func send(event: ListeningEvent) async throws
    func send(scrobble: PendingScrobble) async throws
}

/// Keeps listening events on disk until the server has them.
public actor ListeningOutbox {
    public static let batchLimit = 200
    private static let capacity = 2_000

    private struct Stored: Codable {
        var events: [ListeningEvent] = []
        var scrobbles: [PendingScrobble] = []
    }

    private var stored = Stored()
    private var fileURL: URL?
    private var sender: (any OutboxSending)?
    private var isFlushing = false
    private var failures = 0
    private var retryAfter: Date?
    private let now: @Sendable () -> Date

    public init(fileURL: URL? = nil, sender: (any OutboxSending)? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.sender = sender
        self.now = now
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = decoded
        }
    }

    public func setSender(_ sender: (any OutboxSending)?) {
        self.sender = sender
    }

    public var pendingEvents: [ListeningEvent] { stored.events }
    public var pendingScrobbles: [PendingScrobble] { stored.scrobbles }
    public var pendingCount: Int { stored.events.count + stored.scrobbles.count }
    /// When the next automatic attempt may run after a failure.
    public var nextRetry: Date? { retryAfter }

    public func add(_ event: ListeningEvent) {
        guard !stored.events.contains(where: { $0.id == event.id }) else { return }
        stored.events.append(event)
        if stored.events.count > Self.capacity { stored.events.removeFirst(stored.events.count - Self.capacity) }
        persist()
    }

    public func add(_ scrobble: PendingScrobble) {
        guard !stored.scrobbles.contains(where: { $0.id == scrobble.id }) else { return }
        stored.scrobbles.append(scrobble)
        if stored.scrobbles.count > Self.capacity {
            stored.scrobbles.removeFirst(stored.scrobbles.count - Self.capacity)
        }
        persist()
    }

    /// Sends what is waiting, oldest first. `force` ignores the backoff (the network came back).
    public func flush(force: Bool = false) async {
        guard !isFlushing, let sender else { return }
        if !force, let retryAfter, now() < retryAfter { return }
        isFlushing = true
        defer { isFlushing = false }

        let eventsSent = await flushEvents(sender)
        let scrobblesSent = await flushScrobbles(sender)
        if eventsSent && scrobblesSent {
            failures = 0
            retryAfter = nil
        } else {
            failures += 1
            let delay = min(pow(2, Double(failures)) * 5, 3600)
            retryAfter = now().addingTimeInterval(delay)
        }
    }

    private func flushEvents(_ sender: any OutboxSending) async -> Bool {
        guard sender.acceptsEvents else { return true }
        var oneByOne = !sender.acceptsBatches
        while !stored.events.isEmpty {
            let batch = Array(stored.events.prefix(oneByOne ? 1 : Self.batchLimit))
            do {
                if oneByOne {
                    try await sender.send(event: batch[0])
                } else {
                    try await sender.send(batch: batch)
                }
                drop(events: batch)
            } catch {
                guard Self.isRejection(error) else { return false }
                if oneByOne {
                    // This event will never be accepted; let the rest through.
                    drop(events: batch)
                } else {
                    oneByOne = true
                }
            }
        }
        return true
    }

    private func flushScrobbles(_ sender: any OutboxSending) async -> Bool {
        while let scrobble = stored.scrobbles.first {
            do {
                try await sender.send(scrobble: scrobble)
            } catch {
                guard Self.isRejection(error) else { return false }
            }
            stored.scrobbles.removeAll { $0.id == scrobble.id }
            persist()
        }
        return true
    }

    /// The server understood the request and refused it, so sending it again cannot help.
    private static func isRejection(_ error: Error) -> Bool {
        guard case .server(let failure) = error as? CadenceAPIError else { return false }
        if failure.code == "subsonic_70" { return true }
        return (400..<500).contains(failure.status) && failure.status != 408 && failure.status != 429
    }

    private func drop(events: [ListeningEvent]) {
        let ids = Set(events.map(\.id))
        stored.events.removeAll { ids.contains($0.id) }
        persist()
    }

    private func persist() {
        guard let fileURL, let data = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// Sends the outbox to the signed-in server.
public struct ServerOutboxSender: OutboxSending {
    private let account: UserAccount
    private let capabilities: ServerCapabilities
    private let api: CadenceAPIClient
    private let subsonic: OpenSubsonicClient
    private let device: String

    public init(
        account: UserAccount,
        capabilities: ServerCapabilities,
        api: CadenceAPIClient,
        subsonic: OpenSubsonicClient,
        device: String
    ) {
        self.account = account
        self.capabilities = capabilities
        self.api = api
        self.subsonic = subsonic
        self.device = device
    }

    public var acceptsEvents: Bool {
        !account.isDemo && account.bearerToken != nil && capabilities.discoveryEnabled
    }

    public var acceptsBatches: Bool { capabilities.has(.eventsBatch) }

    public func send(batch: [ListeningEvent]) async throws {
        _ = try await api.sendEvents(account: account, capabilities: capabilities, events: batch, device: device)
    }

    public func send(event: ListeningEvent) async throws {
        try await api.sendEvent(account: account, capabilities: capabilities, event: event, device: device)
    }

    public func send(scrobble: PendingScrobble) async throws {
        try await subsonic.scrobble(account: account, songId: scrobble.songId, submission: true, time: scrobble.time)
    }
}
