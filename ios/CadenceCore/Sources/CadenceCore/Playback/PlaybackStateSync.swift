import Foundation
import Observation

/// A random id for this installation, so the server can tell the listener's devices apart.
public enum DeviceIdentity {
    public static func load(fileURL: URL? = nil) -> String {
        let url = fileURL ?? AccountStorage.defaultRoot().appendingPathComponent("device-id")
        if let data = try? Data(contentsOf: url), let saved = String(data: data, encoding: .utf8), !saved.isEmpty {
            return saved
        }
        let created = UUID().uuidString
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? Data(created.utf8).write(to: url, options: .atomic)
        return created
    }
}

/// "Carry on from another device" (docs/API.md). Reports what plays here and offers what played
/// elsewhere. It never starts playback by itself.
@MainActor
@Observable
public final class PlaybackStateSync {
    public static let reportInterval: TimeInterval = 30

    /// State from another device that is recent enough to offer.
    public private(set) var offer: PlaybackStateReport?

    public let deviceId: String
    public let deviceName: String

    @ObservationIgnored private let api: CadenceAPIClient
    @ObservationIgnored private let player: AudioPlaybackController
    @ObservationIgnored private let scheduler: PlaybackScheduler
    @ObservationIgnored private var account: UserAccount?
    @ObservationIgnored private var capabilities: ServerCapabilities = .standaloneSubsonic
    @ObservationIgnored private var timer: ScheduledWork?
    @ObservationIgnored private var sending: Task<Void, Never>?
    /// The last report sent, without its time.
    @ObservationIgnored private var sent: PlaybackStateReport?

    public init(
        api: CadenceAPIClient,
        player: AudioPlaybackController,
        deviceId: String,
        deviceName: String,
        scheduler: PlaybackScheduler? = nil
    ) {
        self.api = api
        self.player = player
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.scheduler = scheduler ?? RunLoopScheduler()
    }

    public var isAvailable: Bool {
        guard let account, account.bearerToken != nil else { return false }
        return capabilities.has(.playbackState)
    }

    public func setAccount(_ account: UserAccount?, capabilities: ServerCapabilities) {
        if account?.accountKey != self.account?.accountKey {
            stopTimer()
            offer = nil
            sent = nil
        }
        self.account = account
        self.capabilities = capabilities
    }

    func handle(_ transition: PlaybackTransition) {
        switch transition {
        case .trackChanged, .resumed:
            offer = nil
            report()
            startTimer()
        case .paused, .ended:
            stopTimer()
            report()
        case .stopped:
            stopTimer()
            sent = nil
        case .queueChanged:
            break
        }
    }

    /// Sends the current state when it differs from the last one sent. Reports go out one after
    /// the other, so an old one never wins.
    public func report() {
        guard isAvailable, let account,
              let report = PlaybackStateReport.make(
                deviceId: deviceId,
                deviceName: deviceName,
                tracks: player.queue.tracks,
                index: player.queue.currentIndex,
                position: player.currentTime,
                isPlaying: player.isPlaying,
                contextLabel: player.queue.contextTitle,
                radioSessionId: player.queue.radioSessionId,
                now: scheduler.now
              ) else { return }
        let content = report.updated(at: 0)
        guard content != sent else { return }
        sent = content
        let api = self.api
        let capabilities = self.capabilities
        let previous = sending
        sending = Task { [weak self] in
            await previous?.value
            do {
                _ = try await api.savePlaybackState(account: account, capabilities: capabilities, report: report)
            } catch {
                self?.sent = nil
            }
        }
    }

    /// Asks the server what another device was playing.
    @discardableResult
    public func refreshOffer() async -> PlaybackStateReport? {
        guard isAvailable, let account else { return nil }
        let report = (try? await api.fetchPlaybackState(account: account, capabilities: capabilities)) ?? nil
        guard account.accountKey == self.account?.accountKey else { return nil }
        offer = report.flatMap { $0.isOffer(forDevice: deviceId, now: scheduler.now) ? $0 : nil }
        return offer
    }

    public func acceptOffer() {
        guard let offer else { return }
        self.offer = nil
        player.continuePlaying(from: offer)
    }

    public func dismissOffer() {
        offer = nil
    }

    /// Waits for reports in flight. For tests.
    func settle() async {
        await sending?.value
    }

    private func startTimer() {
        guard timer == nil, isAvailable else { return }
        timer = scheduler.every(Self.reportInterval) { [weak self] in
            guard let self, self.player.isPlaying else { return }
            self.report()
        }
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }
}
