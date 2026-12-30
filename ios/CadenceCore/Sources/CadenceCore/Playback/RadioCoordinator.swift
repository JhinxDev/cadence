import Foundation
import Observation

/// What a radio grows from.
public struct RadioSeed: Equatable, Sendable {
    public var track: Track?
    public var artist: String?
    public var mood: String?

    public init(track: Track? = nil, artist: String? = nil, mood: String? = nil) {
        self.track = track
        self.artist = artist
        self.mood = mood
    }
}

/// Where radio songs come from.
public protocol RadioSource: Sendable {
    func startRadio(seed: RadioSeed, mode: RadioMode) async throws -> RadioBatch
    /// More songs for a session that exists. `current` is the song playing now.
    func moreRadio(sessionId: String, mode: RadioMode, replace: Bool, current: Track?) async throws -> RadioBatch
}

/// The Cadence server's radio.
public struct CompanionRadioSource: RadioSource {
    private let api: CadenceAPIClient
    private let account: UserAccount

    public init(api: CadenceAPIClient, account: UserAccount) {
        self.api = api
        self.account = account
    }

    public func startRadio(seed: RadioSeed, mode: RadioMode) async throws -> RadioBatch {
        try await api.startRadio(
            account: account, seedTrack: seed.track, seedArtist: seed.artist, mood: seed.mood, mode: mode
        )
    }

    public func moreRadio(sessionId: String, mode: RadioMode, replace: Bool, current: Track?) async throws -> RadioBatch {
        try await api.nextRadio(account: account, sessionId: sessionId, mode: mode, replace: replace)
    }
}

/// Radio for plain Navidrome: similar songs, topped up from starred and random songs.
public struct SubsonicRadioSource: RadioSource {
    private let subsonic: OpenSubsonicClient
    private let account: UserAccount

    public init(subsonic: OpenSubsonicClient, account: UserAccount) {
        self.subsonic = subsonic
        self.account = account
    }

    public func startRadio(seed: RadioSeed, mode: RadioMode) async throws -> RadioBatch {
        let label = seed.track?.title ?? seed.artist ?? seed.mood ?? "Your library"
        return RadioBatch(
            sessionId: "navidrome-\(UUID().uuidString)",
            mode: mode,
            seedLabel: label,
            tracks: try await songs(seed: seed, mode: mode)
        )
    }

    public func moreRadio(sessionId: String, mode: RadioMode, replace: Bool, current: Track?) async throws -> RadioBatch {
        RadioBatch(
            sessionId: sessionId,
            mode: mode,
            seedLabel: current?.title ?? "Your library",
            tracks: try await songs(seed: RadioSeed(track: current), mode: mode)
        )
    }

    private func songs(seed: RadioSeed, mode: RadioMode) async throws -> [Track] {
        var pool: [Track] = []
        if let artist = seed.artist {
            pool = try await subsonic.fetchArtistTracks(account: account, artistId: nil, artistName: artist)
            if let first = pool.first {
                pool += (try? await subsonic.fetchSimilarSongs(
                    account: account, id: first.navidromeId ?? first.id, count: 15
                )) ?? []
            }
        } else {
            if let track = seed.track, mode != .discover {
                pool = (try? await subsonic.fetchSimilarSongs(
                    account: account, id: track.navidromeId ?? track.id, count: 15
                )) ?? []
            }
            pool += try await subsonic.fetchStandaloneMixTracks(
                account: account, mixId: "supermix", mood: seed.mood, mode: mode
            )
        }
        var seen: Set<String> = []
        if let id = seed.track?.id { seen.insert(id) }
        return pool.filter { seen.insert($0.id).inserted }
    }
}

/// Radio from the bundled demo songs.
public struct DemoRadioSource: RadioSource {
    public init() {}

    public func startRadio(seed: RadioSeed, mode: RadioMode) async throws -> RadioBatch {
        batch(sessionId: "demo-radio", mode: mode, excluding: seed.track?.id)
    }

    public func moreRadio(sessionId: String, mode: RadioMode, replace: Bool, current: Track?) async throws -> RadioBatch {
        batch(sessionId: sessionId, mode: mode, excluding: current?.id)
    }

    private func batch(sessionId: String, mode: RadioMode, excluding: String?) -> RadioBatch {
        let pool: [Track]
        switch mode {
        case .discover:
            pool = DemoCatalog.discoveryTracks
        case .balanced:
            pool = zip(DemoCatalog.libraryTracks, DemoCatalog.discoveryTracks).flatMap { [$0, $1] }
        case .familiar:
            pool = DemoCatalog.libraryTracks + Array(DemoCatalog.discoveryTracks.prefix(1))
        }
        return RadioBatch(
            sessionId: sessionId, mode: mode, seedLabel: "Demo",
            tracks: pool.filter { $0.id != excluding }
        )
    }
}

/// The only owner of radio. Every request carries an id and the queue it was made for; an answer
/// that is no longer wanted is dropped.
@MainActor
@Observable
public final class RadioCoordinator: QueueExtending {
    /// A radio is being started or its mode switched.
    public private(set) var isLoading = false
    public private(set) var isExtending = false
    public private(set) var lastError: String?

    public var sessionId: String? { player.queue.radioSessionId }
    public var mode: RadioMode { player.queue.radioMode }

    @ObservationIgnored private let player: AudioPlaybackController
    @ObservationIgnored private var source: RadioSource?
    @ObservationIgnored private var latestRequest: UInt64 = 0
    @ObservationIgnored private var startGeneration: UInt64?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var runningExtension: (generation: UInt64, task: Task<Bool, Never>)?
    @ObservationIgnored private var modeCache: [String: [RadioMode: [Track]]] = [:]
    @ObservationIgnored private var cachedSessions: [String] = []

    private static let cachedSessionLimit = 6
    private static let emptyMessage = "No songs found for this radio yet."

    public init(player: AudioPlaybackController, source: RadioSource? = nil) {
        self.player = player
        self.source = source
        player.queueExtender = self
    }

    /// Replaces where songs come from, for example after a new token. Requests in flight stay
    /// valid; call `reset()` when the account changes.
    public func setSource(_ source: RadioSource?) {
        self.source = source
    }

    public func reset() {
        latestRequest &+= 1
        startTask = nil
        startGeneration = nil
        runningExtension = nil
        modeCache = [:]
        cachedSessions = []
        isLoading = false
        isExtending = false
        lastError = nil
    }

    var isStartingRadio: Bool {
        isLoading && startGeneration == player.queueGeneration
    }

    // MARK: - Starting

    /// Plays the song at once (or carries on with it when it is already current) and adds the
    /// radio behind it when the answer arrives.
    @discardableResult
    public func startRadio(from track: Track, mode: RadioMode = .balanced, title: String? = nil) async -> Bool {
        let title = title ?? "\(track.title) Mix"
        var isCurrent = player.currentTrack?.id == track.id
        switch player.state {
        case .idle, .ended, .failed: isCurrent = false
        default: break
        }
        if !isCurrent {
            player.play(tracks: [track], context: .radio(title))
        } else if !player.wantsToPlay {
            player.resume()
        }
        return await attachRadio(to: track, mode: mode, title: title)
    }

    /// Adds a radio behind the current song without touching playback.
    private func attachRadio(to track: Track, mode: RadioMode, title: String) async -> Bool {
        await request(RadioSeed(track: track), mode: mode) { [player] batch in
            player.attachRadio(sessionId: batch.sessionId, mode: batch.mode, tracks: batch.tracks, title: title)
        }
    }

    /// Replaces the queue only if nothing else was started while the server was answering.
    @discardableResult
    public func startArtistRadio(_ artist: String, mode: RadioMode = .balanced, title: String? = nil) async -> Bool {
        await startQueueRadio(RadioSeed(artist: artist), mode: mode, title: title ?? "\(artist) Mix")
    }

    @discardableResult
    public func startMoodRadio(_ mood: String, mode: RadioMode = .balanced, title: String? = nil) async -> Bool {
        let title = title ?? (mood == "All" ? "Personal Radio" : "\(mood) Mix")
        // "All" and "Discover" are not moods the server filters by.
        let filter = mood == "All" || mood == "Discover" ? nil : mood
        return await startQueueRadio(RadioSeed(mood: filter), mode: mode, title: title)
    }

    private func startQueueRadio(_ seed: RadioSeed, mode: RadioMode, title: String) async -> Bool {
        await request(seed, mode: mode) { [player] batch in
            player.playRadio(
                tracks: batch.tracks, sessionId: batch.sessionId, mode: batch.mode, context: .radio(title)
            )
        }
    }

    private func request(
        _ seed: RadioSeed,
        mode: RadioMode,
        apply: @escaping @MainActor @Sendable (RadioBatch) -> Void
    ) async -> Bool {
        latestRequest &+= 1
        let id = latestRequest
        lastError = nil
        guard let source else {
            isLoading = false
            return false
        }
        let generation = player.queueGeneration
        startGeneration = generation
        isLoading = true
        var applied = false
        let task = Task { @MainActor [weak self] in
            // Before anyone who waits for the radio carries on, so that they all find it started.
            defer { self?.startEnded(id) }
            do {
                let batch = try await source.startRadio(seed: seed, mode: mode)
                guard let self, id == self.latestRequest, generation == self.player.queueGeneration else { return }
                if batch.tracks.isEmpty {
                    self.lastError = Self.emptyMessage
                } else {
                    self.remember(batch)
                    apply(batch)
                    applied = true
                }
            } catch {
                guard let self, id == self.latestRequest, generation == self.player.queueGeneration else { return }
                self.lastError = error.localizedDescription
            }
        }
        startTask = task
        await task.value
        return applied
    }

    private func startEnded(_ id: UInt64) {
        guard id == latestRequest else { return }
        isLoading = false
        startGeneration = nil
        startTask = nil
    }

    // MARK: - Mode

    public func cachedTracks(for mode: RadioMode) -> [Track]? {
        sessionId.flatMap { modeCache[$0]?[mode] }
    }

    /// Changes what comes next. The current song keeps playing.
    public func switchMode(_ mode: RadioMode) async {
        guard let current = player.currentTrack, let source else { return }
        guard let session = player.queue.radioSessionId, player.queue.isRadioActive else {
            _ = await attachRadio(to: current, mode: mode, title: player.queue.contextTitle ?? "\(current.title) Mix")
            return
        }
        latestRequest &+= 1
        let id = latestRequest
        let generation = player.queueGeneration
        lastError = nil

        if let cached = modeCache[session]?[mode], !cached.isEmpty {
            isLoading = false
            player.replaceUpcomingRadio(tracks: cached, mode: mode)
            // Let the server know, and keep the fresh answer for next time.
            if let batch = try? await source.moreRadio(sessionId: session, mode: mode, replace: true, current: current),
               generation == player.queueGeneration {
                remember(batch)
            }
            return
        }

        player.setRadioMode(mode)
        isLoading = true
        do {
            let batch = try await source.moreRadio(sessionId: session, mode: mode, replace: true, current: current)
            guard id == latestRequest else { return }
            isLoading = false
            guard generation == player.queueGeneration else { return }
            remember(batch)
            if batch.tracks.isEmpty {
                lastError = Self.emptyMessage
            } else {
                player.replaceUpcomingRadio(tracks: batch.tracks, mode: mode)
            }
        } catch {
            guard id == latestRequest else { return }
            isLoading = false
            guard generation == player.queueGeneration, let playing = player.currentTrack else { return }
            // The server forgot the session: grow a new one from the song that plays now.
            _ = await attachRadio(to: playing, mode: mode, title: player.queue.contextTitle ?? "\(playing.title) Mix")
        }
    }

    // MARK: - Extending

    func extendQueue() async -> Bool {
        let generation = player.queueGeneration
        if isStartingRadio, let startTask {
            await startTask.value
            return generation == player.queueGeneration && !player.queue.upNext.isEmpty
        }
        if let running = runningExtension, running.generation == generation {
            return await running.task.value
        }
        let task = Task { @MainActor [weak self] in
            await self?.extend(generation: generation) ?? false
        }
        runningExtension = (generation, task)
        isExtending = true
        let added = await task.value
        if runningExtension?.task == task {
            runningExtension = nil
            isExtending = false
        }
        return added
    }

    private func extend(generation: UInt64) async -> Bool {
        guard let source else { return false }
        let wasActive = player.queue.isRadioActive
        // Dropped when the queue was replaced or the listener cleared it meanwhile.
        func stillWanted() -> Bool {
            generation == player.queueGeneration && player.queue.isRadioActive == wasActive
        }
        if wasActive, let session = player.queue.radioSessionId {
            let batch = try? await source.moreRadio(
                sessionId: session, mode: player.queue.radioMode, replace: false, current: player.currentTrack
            )
            guard stillWanted() else { return false }
            if let batch {
                remember(batch)
                if player.continueWithRadio(sessionId: batch.sessionId, mode: batch.mode, tracks: batch.tracks) > 0 {
                    return true
                }
            }
        }
        guard let seed = player.queue.entries.last?.track else { return false }
        let batch = try? await source.startRadio(seed: RadioSeed(track: seed), mode: player.queue.radioMode)
        guard let batch, stillWanted() else { return false }
        remember(batch)
        return player.continueWithRadio(sessionId: batch.sessionId, mode: batch.mode, tracks: batch.tracks) > 0
    }

    private func remember(_ batch: RadioBatch) {
        var entry = modeCache[batch.sessionId] ?? [:]
        entry[batch.mode] = batch.tracks
        for mode in RadioMode.allCases {
            if let list = batch.tracks(for: mode), !list.isEmpty { entry[mode] = list }
        }
        modeCache[batch.sessionId] = entry
        cachedSessions.removeAll { $0 == batch.sessionId }
        cachedSessions.append(batch.sessionId)
        while cachedSessions.count > Self.cachedSessionLimit {
            modeCache[cachedSessions.removeFirst()] = nil
        }
    }
}
