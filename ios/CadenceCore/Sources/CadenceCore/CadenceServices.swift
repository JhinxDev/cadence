import Foundation
import Observation

/// Builds the core once and keeps it wired to the signed-in account. Screens hold one of these.
@MainActor
@Observable
public final class CadenceServices {
    private static let settingsKey = "cadence.playbackSettings"
    private static let oldCrossfadeKey = "cadence.crossfadeDuration"
    private static let wifiOnlyKey = "cadence.downloadsWifiOnly"
    private static let storageLimitKey = "cadence.downloadStorageLimit"

    public let api: CadenceAPIClient
    public let subsonic: OpenSubsonicClient
    /// Everything that is not audio goes through this, covers included.
    public let transport: HTTPTransport
    public let network: NetworkStatusCenter
    public let player: AudioPlaybackController
    public let radio: RadioCoordinator
    public let downloads: DownloadManager
    public let stateSync: PlaybackStateSync
    /// Album, artist and playlist pages opened before.
    public let pages = PageCache()

    public private(set) var account: UserAccount?
    public private(set) var capabilities: ServerCapabilities = .standaloneSubsonic
    /// The library cache of the signed-in account, for the instant start.
    public private(set) var contentCache: ContentCacheStore?
    /// Recorded with listening events and saved with the queue.
    public var selectedMood: String = "All" {
        didSet { player.mood = selectedMood }
    }

    @ObservationIgnored private let accounts: AccountStoring
    @ObservationIgnored private let storageRoot: URL
    @ObservationIgnored private let legacyDownloadsDirectory: URL?
    @ObservationIgnored private let deviceName: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var sessionStore: PlaybackSessionStore?
    @ObservationIgnored private var outbox: ListeningOutbox?
    @ObservationIgnored private var outboxes: [String: ListeningOutbox] = [:]
    @ObservationIgnored private var outboxWork: Task<Void, Never>?
    @ObservationIgnored private var outboxStore: Task<Void, Never>?
    @ObservationIgnored private var playlistEdits: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var networkWatcher: AnyObject?

    public init(
        transport: HTTPTransport,
        accounts: AccountStoring,
        downloadTransport: DownloadTransport,
        network: NetworkStatusCenter? = nil,
        scheduler: PlaybackScheduler? = nil,
        system: PlaybackSystem? = nil,
        makeDeck: (@MainActor () -> AudioDeck)? = nil,
        storageRoot: URL = AccountStorage.defaultRoot(),
        legacyDownloadsDirectory: URL? = nil,
        deviceName: String = "iPhone",
        defaults: UserDefaults = .standard
    ) {
        let network = network ?? NetworkStatusCenter()
        let scheduler = scheduler ?? RunLoopScheduler()
        let api = CadenceAPIClient(transport: transport, accountStore: accounts)
        let subsonic = OpenSubsonicClient(transport: transport)
        let player = AudioPlaybackController(
            apiClient: api,
            subsonicClient: subsonic,
            network: network,
            scheduler: scheduler,
            system: system,
            makeDeck: makeDeck,
            settings: Self.loadSettings(defaults)
        )
        self.api = api
        self.subsonic = subsonic
        self.transport = transport
        self.network = network
        self.player = player
        self.radio = RadioCoordinator(player: player)
        self.downloads = DownloadManager(
            transport: downloadTransport,
            artworkLoader: transport,
            network: network,
            scheduler: scheduler
        )
        self.stateSync = PlaybackStateSync(
            api: api,
            player: player,
            deviceId: DeviceIdentity.load(fileURL: storageRoot.appendingPathComponent("device-id")),
            deviceName: deviceName,
            scheduler: scheduler
        )
        self.accounts = accounts
        self.storageRoot = storageRoot
        self.legacyDownloadsDirectory = legacyDownloadsDirectory
        self.deviceName = deviceName
        self.defaults = defaults
        wire()
    }

    #if canImport(Darwin)
    /// The services of the running app.
    public static func live(deviceName: String) -> CadenceServices {
        let network = NetworkStatusCenter()
        let demo = DemoServer(fallback: URLSessionTransport())
        #if os(iOS)
        let system: PlaybackSystem? = AppleAudioSystem(loader: demo)
        #else
        let system: PlaybackSystem? = nil
        #endif
        let services = CadenceServices(
            transport: demo,
            accounts: KeychainStore(),
            downloadTransport: DemoDownloadTransport(demo: demo, live: BackgroundDownloadTransport.shared),
            network: network,
            system: system,
            legacyDownloadsDirectory: AccountStorage.legacyDownloadsDirectory(),
            deviceName: deviceName
        )
        #if canImport(Network)
        services.networkWatcher = NetworkPathWatcher(center: network)
        #endif
        return services
    }
    #endif

    private func wire() {
        player.offline = downloads
        player.onPersistSession = { [weak self] in self?.persistSession() }
        player.onListeningSignal = { [weak self] signal in self?.record(signal) }
        player.onTransition = { [weak self] transition in self?.stateSync.handle(transition) }
        downloads.makeSource = { [weak self] track in self?.downloadSource(for: track) }
        downloads.refreshSignIn = { [weak self] in await self?.refreshSignIn() ?? false }
        downloads.wifiOnly = defaults.bool(forKey: Self.wifiOnlyKey)
        downloads.storageLimitBytes = (defaults.object(forKey: Self.storageLimitKey) as? NSNumber)?.int64Value
        api.setAccountRefreshHandler { [weak self] refreshed in
            Task { @MainActor [weak self] in self?.accountRefreshed(refreshed) }
        }
        network.addObserver { [weak self] status in
            if status.isOnline { self?.flushOutbox(force: true) }
        }
    }

    // MARK: - Settings

    public var playbackSettings: PlaybackSettings {
        get { player.settings }
        set {
            player.settings = newValue
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.settingsKey)
        }
    }

    public var downloadsWifiOnly: Bool {
        get { downloads.wifiOnly }
        set {
            downloads.wifiOnly = newValue
            defaults.set(newValue, forKey: Self.wifiOnlyKey)
        }
    }

    public var downloadStorageLimit: Int64? {
        get { downloads.storageLimitBytes }
        set {
            downloads.storageLimitBytes = newValue
            if let newValue {
                defaults.set(NSNumber(value: newValue), forKey: Self.storageLimitKey)
            } else {
                defaults.removeObject(forKey: Self.storageLimitKey)
            }
        }
    }

    private static func loadSettings(_ defaults: UserDefaults) -> PlaybackSettings {
        if let data = defaults.data(forKey: settingsKey),
           let saved = try? JSONDecoder().decode(PlaybackSettings.self, from: data) {
            return saved
        }
        var settings = PlaybackSettings()
        if defaults.object(forKey: oldCrossfadeKey) != nil {
            settings.crossfadeDuration = defaults.double(forKey: oldCrossfadeKey)
        }
        return settings
    }

    // MARK: - Account

    public var musicService: MusicService? {
        account.map { MusicService(account: $0, capabilities: capabilities, api: api, subsonic: subsonic) }
    }

    /// Call at launch. Signs the stored account back in with its saved queue, and returns the
    /// cached library so that screens can fill at once.
    @discardableResult
    public func restore() -> ContentCacheSnapshot? {
        guard let stored = accounts.loadAccount() else { return nil }
        let storage = AccountStorage(account: stored, root: storageRoot)
        storage.adoptLegacyFiles()
        let cached = ContentCacheStore(fileURL: storage.contentCacheURL).load(for: stored)
        activate(
            stored,
            capabilities: cached?.capabilities ?? .standaloneSubsonic,
            legacyDownloads: legacyDownloadsDirectory
        )
        if let snapshot = sessionStore?.load() {
            selectedMood = snapshot.selectedMood
            player.restoreSession(snapshot)
        }
        return cached
    }

    /// Signs in to a Cadence server or a plain OpenSubsonic server.
    @discardableResult
    public func signIn(serverURL: String, username: String, password: String) async throws -> UserAccount {
        let base = CadenceAPIClient.normalizedBaseURL(serverURL)
        if let found = await api.probeCapabilities(serverURL: base) {
            let result = try await api.login(serverURL: base, username: username, password: password)
            let signedIn = UserAccount(
                serverURL: base, username: result.username, password: password, bearerToken: result.token
            )
            signIn(account: signedIn, capabilities: result.capabilities.features.isEmpty ? found : result.capabilities)
            return signedIn
        }
        let signedIn = UserAccount(serverURL: base, username: username, password: password)
        _ = try await subsonic.ping(account: signedIn)
        signIn(account: signedIn, capabilities: .standaloneSubsonic)
        return signedIn
    }

    public func signIn(account: UserAccount, capabilities: ServerCapabilities) {
        if !account.isDemo { accounts.saveAccount(account) }
        // Someone who was signed out when the app was updated gets old downloads back here.
        activate(account, capabilities: capabilities, legacyDownloads: account.isDemo ? nil : legacyDownloadsDirectory)
    }

    /// The bundled demo, answered by `DemoServer`. Nothing is stored or sent. `direct` shows it as
    /// a plain Navidrome server.
    public func startDemo(direct: Bool = false) {
        signIn(
            account: direct ? DemoCatalog.directAccount : DemoCatalog.demoAccount,
            capabilities: direct ? .standaloneSubsonic : DemoCatalog.capabilities
        )
    }

    public func updateCapabilities(_ capabilities: ServerCapabilities) {
        guard let account else { return }
        self.capabilities = capabilities
        connect(account)
    }

    /// Asks the server for its features again, and adds a token when a server that gained the
    /// Cadence companion has none yet.
    public func refreshCapabilities() async {
        guard let account, !account.isDemo else { return }
        guard let found = await api.probeCapabilities(serverURL: account.serverURL) else { return }
        var updated = account
        if updated.bearerToken == nil,
           let result = try? await api.login(
            serverURL: account.serverURL, username: account.username, password: account.password
           ) {
            updated.bearerToken = result.token
        }
        guard self.account?.accountKey == account.accountKey else { return }
        if updated != account {
            accounts.saveAccount(updated)
            self.account = updated
        }
        updateCapabilities(found)
    }

    /// Stops playback, forgets the login and closes the account's files. Downloads stay for the
    /// next sign-in of the same account unless `removeDownloads` is set.
    public func signOut(removeDownloads: Bool = false) {
        player.stop()
        radio.reset()
        radio.setSource(nil)
        stateSync.setAccount(nil, capabilities: .standaloneSubsonic)
        if removeDownloads { downloads.removeAll() }
        downloads.close()
        sessionStore?.clear()
        contentCache?.clear()
        sessionStore = nil
        contentCache = nil
        if let outbox { Task { await outbox.setSender(nil) } }
        outbox = nil
        pages.removeAll()
        accounts.clearAccount()
        api.resetSession()
        subsonic.clearCachedListings()
        player.setAccount(nil)
        account = nil
        capabilities = .standaloneSubsonic
    }

    private func activate(_ new: UserAccount, capabilities: ServerCapabilities, legacyDownloads: URL?) {
        let changed = account?.accountKey != new.accountKey
        if changed {
            player.stop()
            radio.reset()
            pages.removeAll()
        }
        let storage = AccountStorage(account: new, root: storageRoot)
        storage.prepare()
        account = new
        self.capabilities = capabilities
        if changed {
            sessionStore = PlaybackSessionStore(fileURL: storage.sessionURL)
            contentCache = ContentCacheStore(fileURL: storage.contentCacheURL)
            let box = outboxes[storage.folderName] ?? ListeningOutbox(fileURL: storage.outboxURL)
            outboxes[storage.folderName] = box
            outbox = box
            downloads.open(
                directory: storage.downloadsDirectory,
                owner: storage.folderName,
                legacyDirectory: legacyDownloads
            )
        }
        connect(new)
    }

    /// Points everything that talks to the server at this account and these features.
    private func connect(_ account: UserAccount) {
        player.setAccount(account, capabilities: capabilities)
        stateSync.setAccount(account, capabilities: capabilities)
        if account.isDemo && account.bearerToken != nil {
            radio.setSource(DemoRadioSource())
        } else if account.bearerToken != nil && capabilities.discoveryEnabled {
            radio.setSource(CompanionRadioSource(api: api, account: account))
        } else {
            radio.setSource(SubsonicRadioSource(subsonic: subsonic, account: account))
        }
        guard let outbox, !account.isDemo else { return }
        let sender = ServerOutboxSender(
            account: account, capabilities: capabilities, api: api, subsonic: subsonic, device: deviceName
        )
        queueOutboxWork {
            await outbox.setSender(sender)
            await outbox.flush()
        }
    }

    private func accountRefreshed(_ refreshed: UserAccount) {
        guard account?.accountKey == refreshed.accountKey, account != refreshed else { return }
        account = refreshed
        connect(refreshed)
    }

    private func refreshSignIn() async -> Bool {
        guard let account, !account.isDemo else { return false }
        let token = try? await api.refreshToken(for: account)
        return token != nil
    }

    // MARK: - Playlists

    /// Changes to one playlist run one after another, so each is checked against what the one
    /// before it left. Throws `CancellationError` when nobody is signed in.
    public func editPlaylist<T: Sendable>(
        _ id: String,
        _ edit: @escaping @MainActor @Sendable (MusicService) async throws -> T
    ) async throws -> T {
        guard let music = musicService else { throw CancellationError() }
        let previous = playlistEdits[id]
        let task = Task<T, Error> { @MainActor in
            await previous?.value
            return try await edit(music)
        }
        playlistEdits[id] = Task { _ = await task.result }
        return try await task.value
    }

    // MARK: - App events

    /// Call when a scene becomes active.
    public func sceneBecameActive() {
        player.handleForeground()
        flushOutbox(force: false)
    }

    /// Writes everything that is still in memory. Call when the app goes to the background.
    public func sceneEnteredBackground() {
        persistSession()
        flushOutbox(force: false)
    }

    // MARK: - Session and listening events

    private func persistSession() {
        guard account?.isDemo == false, let snapshot = player.sessionSnapshot(selectedMood: selectedMood) else {
            return
        }
        sessionStore?.save(snapshot)
    }

    private var sendsEvents: Bool {
        guard let account, !account.isDemo else { return false }
        return account.bearerToken != nil && capabilities.discoveryEnabled
    }

    /// Records something the listener did to a track, such as saving or liking it.
    public func record(_ kind: PlaybackEventKind, track: Track) {
        guard sendsEvents else { return }
        add(ListeningEvent(
            track: track, kind: kind, durationSec: Double(track.durationSec), mood: selectedMood
        ))
    }

    private func record(_ signal: ListeningSignal) {
        guard let account, !account.isDemo else { return }
        switch signal {
        case .started(let play):
            if let songId = play.track.navidromeId {
                // "Now playing" is only true right now, so it is not queued.
                let subsonic = self.subsonic
                Task { try? await subsonic.scrobble(account: account, songId: songId, submission: false) }
            }
            guard sendsEvents else { return }
            add(ListeningEvent(
                id: "\(play.playId):start", track: play.track, kind: .playStart,
                durationSec: play.durationSec, occurredAt: play.startedAt, mood: player.mood
            ))
        case .counted(let play):
            guard let songId = play.track.navidromeId, let outbox else { return }
            let scrobble = PendingScrobble(id: play.playId, songId: songId, time: play.startedAt)
            storeAndSend(in: outbox) { await $0.add(scrobble) }
        case .ended(let play, let kind):
            guard sendsEvents else { return }
            add(ListeningEvent(
                id: "\(play.playId):end", track: play.track, kind: kind,
                listenedSec: play.listenedSec, durationSec: play.durationSec, mood: player.mood
            ))
        }
    }

    private func add(_ event: ListeningEvent) {
        guard let outbox else { return }
        storeAndSend(in: outbox) { await $0.add(event) }
    }

    /// Writes to disk at once, also while an upload is still running (the app may be suspended
    /// before that one ends), then sends.
    private func storeAndSend(
        in outbox: ListeningOutbox,
        _ add: @escaping @Sendable (ListeningOutbox) async -> Void
    ) {
        let previous = outboxStore
        let stored = Task {
            await previous?.value
            await add(outbox)
        }
        outboxStore = stored
        queueOutboxWork {
            await stored.value
            await outbox.flush()
        }
    }

    private func flushOutbox(force: Bool) {
        guard let outbox else { return }
        queueOutboxWork { await outbox.flush(force: force) }
    }

    /// One after the other, so events keep their order.
    private func queueOutboxWork(_ work: @escaping @Sendable () async -> Void) {
        let previous = outboxWork
        outboxWork = Task {
            await previous?.value
            await work()
        }
    }

    /// Waits for queued event and file work. For tests.
    func settle() async {
        await outboxWork?.value
        await player.settle()
        await downloads.settle()
        sessionStore?.flush()
        contentCache?.flush()
    }

    var currentOutbox: ListeningOutbox? { outbox }

    // MARK: - Downloads

    private func downloadSource(for track: Track) -> DownloadSource? {
        guard let account,
              let audio = api.streamURL(account: account, track: track, subsonic: subsonic) else { return nil }
        return DownloadSource(
            audioURL: audio,
            artworkURL: api.resolveURL(account: account, rawPathOrURL: track.artworkURL)
        )
    }
}
