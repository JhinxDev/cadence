import CadenceCore
import SwiftUI
import UIKit

/// The root of the app: the core services, the screen models and navigation. The phone screens and
/// CarPlay read the same instance.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let services: CadenceServices
    let router = Router()
    let messages = MessageCenter()
    let artwork: ArtworkLoader
    let home: HomeModel
    let discover: DiscoverModel
    let library: LibraryModel
    let search: SearchModel
    let actions: LibraryActions
    let artistSongs: ArtistSongsModel

    private(set) var isOnline = true
    /// The song that is playing. Rows and bars follow this, so that a change to the rest of the
    /// queue does not draw them again.
    private(set) var currentTrackId: String?

    /// How familiar a new radio or mix is.
    var radioMode: RadioMode {
        didSet { UserDefaults.standard.set(radioMode.rawValue, forKey: Self.radioModeKey) }
    }

    @ObservationIgnored private var started = false
    /// `start` is still reading, so coming to the front asks for nothing more.
    @ObservationIgnored private var isLaunching = false
    /// iOS can pause a launch in the background. What it asked for then fails, so it asks once more.
    @ObservationIgnored private var cameBackWhileLaunching = false
    @ObservationIgnored private var isInBackground = false
    private static let radioModeKey = "cadence.radioMode"
    /// Where 0.5 kept the same choice.
    private static let oldRadioModeKey = "cadence.preferredRadioMode"

    private init() {
        let services = CadenceServices.live(deviceName: UIDevice.current.name)
        self.services = services
        artwork = ArtworkLoader(transport: services.transport)
        home = HomeModel(services: services)
        discover = DiscoverModel(services: services)
        library = LibraryModel(services: services)
        search = SearchModel(services: services)
        actions = LibraryActions(services: services, messages: messages, router: router, library: library)
        artistSongs = ArtistSongsModel(services: services, actions: actions)
        let defaults = UserDefaults.standard
        if let old = defaults.string(forKey: Self.oldRadioModeKey) {
            if defaults.string(forKey: Self.radioModeKey) == nil { defaults.set(old, forKey: Self.radioModeKey) }
            defaults.removeObject(forKey: Self.oldRadioModeKey)
        }
        radioMode = defaults.string(forKey: Self.radioModeKey).flatMap(RadioMode.init(rawValue:)) ?? .balanced
    }

    /// Restores the signed-in account and fills the screens from the cache. Safe to call again.
    func start() {
        guard !started else { return }
        started = true
        wire()
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--demo-mode") || arguments.contains("--demo-direct") {
            services.startDemo(direct: arguments.contains("--demo-direct"))
        } else if let cached = services.restore() {
            home.seed(cached)
            library.seed(cached)
        }
        guard services.account != nil else { return }
        isLaunching = true
        isInBackground = UIApplication.shared.applicationState == .background
        Task {
            await services.refreshCapabilities()
            await refresh()
            if cameBackWhileLaunching, home.problem != nil || library.problem != nil { await refresh() }
            isLaunching = false
        }
    }

    private func wire() {
        services.player.onToggleLike = { [weak self] track in
            await self?.actions.toggleLike(track)
        }
        services.player.onTrackUnplayable = { [weak self] track, reason in
            self?.messages.show("\(track.title): \(reason)", isError: true)
        }
        followCurrentTrack()
        isOnline = services.network.status.isOnline
        services.network.addObserver { [weak self] status in
            guard let self, self.isOnline != status.isOnline else { return }
            self.isOnline = status.isOnline
            if status.isOnline {
                Task { await self.refresh() }
            }
        }
        home.onLoad = { [weak self] in self?.saveCache() }
        library.onLoad = { [weak self] in self?.saveCache() }
    }

    private func followCurrentTrack() {
        let id = withObservationTracking {
            services.player.currentTrack?.id
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followCurrentTrack() }
        }
        if id != currentTrackId { currentTrackId = id }
    }

    func refresh() async {
        async let feed: Void = home.load()
        async let lists: Void = library.loadOverview()
        _ = await (feed, lists)
        await services.stateSync.refreshOffer()
    }

    func becameActive() {
        services.sceneBecameActive()
        if isLaunching, isInBackground { cameBackWhileLaunching = true }
        isInBackground = false
        guard started, !isLaunching, services.account != nil else { return }
        Task { await refresh() }
    }

    func enteredBackground() {
        isInBackground = true
        home.applyPending()
        saveCache()
        services.sceneEnteredBackground()
    }

    private func saveCache() {
        guard let account = services.account, !account.isDemo else { return }
        services.contentCache?.save(ContentCacheSnapshot(
            accountKey: account.accountKey,
            capabilities: services.capabilities,
            homeFeedsByMood: home.feeds,
            playlists: library.playlists,
            albums: Array(library.albums.items.prefix(120)),
            artists: library.artists.items,
            starredTracks: library.liked,
            likedAlbums: library.likedAlbums
        ))
    }

    // MARK: - Account

    func signIn(server: String, username: String, password: String) async throws {
        try await services.signIn(serverURL: server, username: username, password: password)
        await refresh()
    }

    func startDemo() {
        services.startDemo()
        Task { await refresh() }
    }

    func signOut(removeDownloads: Bool) {
        services.signOut(removeDownloads: removeDownloads)
        home.reset()
        discover.reset()
        library.reset()
        search.reset()
        actions.reset()
        artistSongs.reset()
        router.reset()
        messages.dismiss()
        artwork.clear()
    }
}

extension CadenceServices {
    /// False after a sign-out or another sign-in: what was asked for before is nobody's now.
    func isStill(_ account: UserAccount) -> Bool { self.account?.accountKey == account.accountKey }

    /// Signed in to a Cadence server with discovery, not only a music server.
    var isCompanion: Bool { account?.bearerToken != nil && capabilities.discoveryEnabled }
    var canSave: Bool { isCompanion && capabilities.saveToLibraryEnabled }
    var canDelete: Bool { isCompanion && capabilities.libraryDeleteEnabled == true }

    func has(_ feature: ServerFeature) -> Bool { musicService?.has(feature) ?? false }
}

extension RadioMode {
    var label: String { self == .discover ? "New" : displayTitle }
}

extension Error {
    /// What to tell the listener. Core errors already read as sentences.
    var readableMessage: String {
        switch self as? CadenceAPIError {
        case .offline: "You're offline."
        case .unauthorized: "Sign in again."
        default: localizedDescription
        }
    }
}

enum Format {
    static func time(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let (hours, minutes, secs) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// "12 songs, 47 minutes"
    static func summary(_ tracks: [Track]) -> String {
        let minutes = tracks.reduce(0) { $0 + $1.durationSec } / 60
        return "\(songs(tracks.count)), \(minutes) \(minutes == 1 ? "minute" : "minutes")"
    }

    static func songs(_ count: Int) -> String {
        "\(count) \(count == 1 ? "song" : "songs")"
    }

    static func bytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static let isoDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func day(_ text: String) -> Date? { isoDay.date(from: text) }
}
