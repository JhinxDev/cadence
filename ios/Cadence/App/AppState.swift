import Foundation
import Observation
import SwiftUI
import CadenceCore

@MainActor
@Observable
public final class AppState {
    public static let shared = AppState()

    public let apiClient = CadenceAPIClient()
    public let subsonicClient = OpenSubsonicClient()
    public let keychain = KeychainStore()
    public let cacheManager: OfflineCacheManager
    public let sessionStore = PlaybackSessionStore()
    public let contentCache = ContentCacheStore()
    public let player: AudioPlaybackController

    public var account: UserAccount?
    public var capabilities: ServerCapabilities = .standaloneSubsonic
    public var isCheckingAuth: Bool = false
    public var authError: String?

    public var homeFeed: HomeFeed?
    public var searchHome: SearchHome?
    public var selectedMood: String = "All"
    public var isLoadingHome: Bool = false
    public var homeError: String?

    public var playlists: [PlaylistSummary] = []
    public var albums: [AlbumCard] = []
    public var artists: [ArtistCard] = []
    public var starredTracks: [Track] = []
    public var downloadedRecords: [CachedTrackRecord] = []
    public var isLoadingLibrary: Bool = false
    public var libraryError: String?
    public var lastCacheSavedAt: Date?

    private var homeFeedsByMood: [String: HomeFeed] = [:]
    private var lastHomeRefreshAt: [String: Date] = [:]
    private var lastLibraryRefreshAt: Date?
    private var isRefreshingSession: Bool = false
    private var activeHomeRequests: Int = 0
    private var telemetryRefreshTask: Task<Void, Never>?
    private var lastSearchHomeRefreshAt: Date?
    private var radioModeCache: [String: [RadioMode: [Track]]] = [:]
    private var radioSessionOrder: [String] = []
    private var mixDetailCache: [String: [Track]] = [:]
    private var mixDetailMetaCache: [String: MixDetail] = [:]
    private var albumTracksCache: [String: [Track]] = [:]
    private var playlistTracksCache: [String: [Track]] = [:]

    public var isSwitchingRadioMode: Bool = false
    public var savingTrackIds: Set<String> = []
    public var deletedTrackIds: Set<String> = []
    public var trackPendingDeletion: Track?
    public var activeToast: String?
    public var isNowPlayingPresented: Bool = false

    private static let autoSaveOnLikeKey = "cadence.autoSaveOnLike"
    public var autoSaveOnLike: Bool = true {
        didSet {
            UserDefaults.standard.set(autoSaveOnLike, forKey: Self.autoSaveOnLikeKey)
        }
    }

    private static let preferredRadioModeKey = "cadence.preferredRadioMode"
    public var preferredRadioMode: RadioMode = .balanced {
        didSet {
            UserDefaults.standard.set(preferredRadioMode.rawValue, forKey: Self.preferredRadioModeKey)
        }
    }

    public var isDiscoveryCompanionActive: Bool {
        account?.isDemo == true || (capabilities.discoveryEnabled && account?.bearerToken != nil)
    }

    public var canSaveToLibrary: Bool {
        account?.isDemo == true || capabilities.saveToLibraryEnabled
    }

    public var canDeleteFromLibrary: Bool {
        account?.isDemo == true || (capabilities.libraryDeleteEnabled ?? capabilities.saveToLibraryEnabled)
    }

    private static let crossfadeDurationKey = "cadence.crossfadeDuration"
    public var crossfadeDuration: TimeInterval = 4.0 {
        didSet {
            UserDefaults.standard.set(crossfadeDuration, forKey: Self.crossfadeDurationKey)
            player.crossfadeDuration = crossfadeDuration
        }
    }

    public static let allOptionalMoods = [
        "Chill",
        "Energize",
        "Discover",
        "Focus",
        "Late Night",
        "Workout",
        "Rap & Street",
    ]
    private static let defaultEnabledMoods = ["Chill", "Energize", "Discover"]
    private static let enabledMoodsKey = "cadence.enabledMoods"
    public var enabledMoods: [String] = []

    public var visibleMoods: [String] {
        let active = enabledMoods.isEmpty ? Self.defaultEnabledMoods : enabledMoods
        return ["All"] + active
    }

    public init() {
        let savedMoods = UserDefaults.standard.stringArray(forKey: Self.enabledMoodsKey) ?? Self.defaultEnabledMoods
        let validMoods = savedMoods.filter { Self.allOptionalMoods.contains($0) }
        self.enabledMoods = validMoods.isEmpty ? Self.defaultEnabledMoods : validMoods

        let savedCrossfade: TimeInterval
        if UserDefaults.standard.object(forKey: Self.crossfadeDurationKey) != nil {
            savedCrossfade = UserDefaults.standard.double(forKey: Self.crossfadeDurationKey)
        } else {
            savedCrossfade = 4.0
        }
        self.crossfadeDuration = savedCrossfade

        if UserDefaults.standard.object(forKey: Self.autoSaveOnLikeKey) != nil {
            self.autoSaveOnLike = UserDefaults.standard.bool(forKey: Self.autoSaveOnLikeKey)
        }
        if let rawRadioMode = UserDefaults.standard.string(forKey: Self.preferredRadioModeKey),
           let parsedMode = RadioMode(rawValue: rawRadioMode) {
            self.preferredRadioMode = parsedMode
        }

        let cache = OfflineCacheManager()
        self.cacheManager = cache
        self.player = AudioPlaybackController(cacheManager: cache, apiClient: apiClient, subsonicClient: subsonicClient)
        self.player.crossfadeDuration = savedCrossfade
        wirePlayerCallbacks()

        if ProcessInfo.processInfo.arguments.contains("--demo-mode") {
            loadDemoSession()
        } else if let saved = keychain.loadAccount() {
            self.account = saved
            self.player.setAccount(saved)
            if let snapshot = sessionStore.load() {
                if self.visibleMoods.contains(snapshot.selectedMood) {
                    self.selectedMood = snapshot.selectedMood
                }
                self.player.restoreSession(snapshot)
            }
            if let cached = contentCache.load(for: saved) {
                self.capabilities = cached.capabilities
                self.homeFeedsByMood = cached.homeFeedsByMood
                self.homeFeed = cached.homeFeedsByMood[self.selectedMood] ?? cached.homeFeedsByMood["All"]
                self.playlists = cached.playlists
                self.albums = cached.albums
                self.artists = cached.artists
                self.starredTracks = cached.starredTracks
                self.lastCacheSavedAt = cached.savedAt
            }
            Task { await refreshSessionAndHome(force: false) }
        }
    }

    public func persistContentCache() {
        guard let account, !account.isDemo else { return }
        guard !homeFeedsByMood.isEmpty || !playlists.isEmpty || !albums.isEmpty else { return }
        let now = Date()
        let snapshot = ContentCacheSnapshot(
            accountKey: ContentCacheStore.accountKey(for: account),
            capabilities: capabilities,
            homeFeedsByMood: homeFeedsByMood,
            playlists: playlists,
            albums: albums,
            artists: artists,
            starredTracks: starredTracks,
            savedAt: now
        )
        contentCache.save(snapshot)
        lastCacheSavedAt = now
    }

    public func handleSceneBecameActive() async {
        guard let account, !account.isDemo else { return }
        await refreshSessionAndHome(force: false)
    }

    private func wirePlayerCallbacks() {
        player.onRequestMoreRadio = { [weak self] in
            await self?.appendMoreRadio()
        }
        player.onScrobble = { [weak self] track, isSubmission in
            guard let self, let account = self.account, !account.isDemo, let navId = track.navidromeId else { return }
            await self.subsonicClient.scrobble(account: account, songId: navId, submission: isSubmission)
        }
        player.onPlaybackEvent = { [weak self] track, kind, listened, totalDuration in
            await self?.handlePlaybackEvent(track: track, kind: kind, listenedSec: listened, durationSec: totalDuration)
        }
        player.onPersistSession = { [weak self] in
            self?.persistPlaybackSession()
        }
    }

    private func handlePlaybackEvent(
        track: Track,
        kind: PlaybackEventKind,
        listenedSec: TimeInterval,
        durationSec: TimeInterval
    ) async {
        applyOptimisticSpeedDialUpdate(for: track, kind: kind)
        guard let account, !account.isDemo, isDiscoveryCompanionActive else { return }
        let dur = Int(max(0, durationSec.rounded()))
        await apiClient.recordPlaybackEvent(
            account: account,
            track: track,
            eventType: kind,
            listenedSec: listenedSec,
            durationSec: dur > 0 ? dur : track.durationSec,
            mood: selectedMood
        )
        scheduleSilentHomeRefresh()
    }

    private func scheduleSilentHomeRefresh() {
        telemetryRefreshTask?.cancel()
        let mood = selectedMood
        telemetryRefreshTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await loadHome(mood: mood, force: true)
            await loadSearchHome(force: true)
        }
    }

    private func applyOptimisticSpeedDialUpdate(for track: Track, kind: PlaybackEventKind) {
        guard let feed = homeFeed else { return }
        var items = feed.speedDial
        let itemId = "track:\(track.id)"
        items.removeAll { $0.id == itemId || $0.targetId == track.id }
        if kind != .skip {
            let promoted = SpeedDialItem(
                id: itemId,
                kind: "track",
                title: track.title,
                subtitle: track.artist,
                artworkURL: track.artworkURL,
                targetId: track.id,
                tracks: [track],
                badge: "RECENT",
                reason: "Just played"
            )
            items.insert(promoted, at: 0)
        }
        let updated = HomeFeed(
            mood: feed.mood,
            moods: feed.moods,
            speedDial: Array(items.prefix(18)),
            quickPicks: feed.quickPicks,
            madeForYou: feed.madeForYou,
            listenAgain: feed.listenAgain,
            recommendedArtists: feed.recommendedArtists,
            newInLibrary: feed.newInLibrary,
            worthSaving: feed.worthSaving,
            listeningPulse: feed.listeningPulse,
            generatedAt: feed.generatedAt,
            timeBucket: feed.timeBucket
        )
        homeFeed = updated
        homeFeedsByMood[feed.mood] = updated
    }

    public func persistPlaybackSession() {
        guard let account, !account.isDemo, !player.queue.tracks.isEmpty else { return }
        let snapshot = PlaybackSessionSnapshot(
            tracks: player.queue.tracks,
            currentIndex: player.queue.currentIndex,
            currentTime: player.currentTime,
            duration: player.duration,
            contextTitle: player.queue.contextTitle,
            radioSessionId: player.queue.radioSessionId,
            radioMode: player.queue.radioMode,
            isRadioActive: player.queue.isRadioActive,
            isShuffled: player.queue.isShuffled,
            repeatMode: player.queue.repeatMode,
            selectedMood: selectedMood,
            savedAt: Date()
        )
        sessionStore.save(snapshot)
    }

    public func loadDemoSession() {
        account = DemoCatalog.demoAccount
        capabilities = ServerCapabilities(
            service: "cadence",
            version: "0.5.1",
            discoveryEnabled: true,
            fullDiscoveryStreaming: true,
            saveToLibraryEnabled: true,
            lyricsEnabled: true,
            subsonicProxyEnabled: true
        )
        player.setAccount(DemoCatalog.demoAccount)
        homeFeed = DemoCatalog.homeFeed
        searchHome = DemoCatalog.searchHome
        playlists = DemoCatalog.playlists
        albums = DemoCatalog.albums
        artists = DemoCatalog.artists
        starredTracks = DemoCatalog.libraryTracks.filter(\.isStarred)
        player.play(
            tracks: DemoCatalog.libraryTracks + DemoCatalog.discoveryTracks,
            startAt: 0,
            radioSessionId: "demo-radio",
            radioMode: .balanced
        )
    }

    public func signIn(serverURL: String, username: String, password: String) async {
        isCheckingAuth = true
        authError = nil
        let normalized = CadenceAPIClient.normalizedBaseURL(serverURL)
        defer { isCheckingAuth = false }

        if let caps = await apiClient.probeCapabilities(serverURL: normalized) {
            do {
                let res = try await apiClient.login(serverURL: normalized, username: username, password: password)
                let acct = UserAccount(
                    serverURL: normalized,
                    username: res.username,
                    password: password,
                    bearerToken: res.token,
                    isDemo: false
                )
                self.capabilities = res.capabilities
                self.account = acct
                self.keychain.saveAccount(acct)
                self.player.setAccount(acct)
                await loadAllData()
                return
            } catch {
                self.authError = error.localizedDescription
                return
            }
        }

        // Fallback: Standard OpenSubsonic / Navidrome server
        let acct = UserAccount(serverURL: normalized, username: username, password: password, bearerToken: nil)
        do {
            _ = try await subsonicClient.ping(account: acct)
            self.capabilities = .standaloneSubsonic
            self.account = acct
            self.keychain.saveAccount(acct)
            self.player.setAccount(acct)
            await loadAllData()
        } catch {
            self.authError = error.localizedDescription
        }
    }

    public func signOut() {
        player.pause()
        sessionStore.clear()
        contentCache.clear()
        keychain.clearAccount()
        account = nil
        homeFeed = nil
        searchHome = nil
        homeFeedsByMood = [:]
        lastHomeRefreshAt = [:]
        lastLibraryRefreshAt = nil
        lastSearchHomeRefreshAt = nil
        telemetryRefreshTask?.cancel()
        lastCacheSavedAt = nil
        radioModeCache = [:]
        radioSessionOrder = []
        mixDetailCache = [:]
        albumTracksCache = [:]
        playlistTracksCache = [:]
        deletedTrackIds = []
        trackPendingDeletion = nil
        playlists = []
        albums = []
        artists = []
        starredTracks = []
    }

    public func refreshSessionAndHome(force: Bool = false) async {
        guard let account else { return }
        if account.isDemo {
            loadDemoSession()
            return
        }
        if isRefreshingSession && !force {
            return
        }
        isRefreshingSession = true
        defer { isRefreshingSession = false }

        if account.bearerToken != nil && capabilities.discoveryEnabled {
            async let capsTask = apiClient.probeCapabilities(serverURL: account.serverURL)
            async let allDataTask: Void = loadAllData(force: force)
            if let caps = await capsTask {
                capabilities = caps
            }
            await allDataTask
            persistContentCache()
            return
        }

        if force || homeFeed == nil {
            if let caps = await apiClient.probeCapabilities(serverURL: account.serverURL) {
                capabilities = caps
                if account.bearerToken == nil,
                   let login = try? await apiClient.login(
                       serverURL: account.serverURL,
                       username: account.username,
                       password: account.password
                   ) {
                    var updated = account
                    updated.bearerToken = login.token
                    self.account = updated
                    keychain.saveAccount(updated)
                    player.setAccount(updated)
                }
            } else {
                capabilities = .standaloneSubsonic
            }
        }
        await loadAllData(force: force)
        persistContentCache()
    }

    public func loadAllData(force: Bool = false) async {
        async let homeTask: Void = loadHome(mood: selectedMood, force: force)
        async let libraryTask: Void = loadLibrary(force: force)
        async let searchTask: Void = loadSearchHome(force: force)
        _ = await (homeTask, libraryTask, searchTask)
    }

    public func loadSearchHome(force: Bool = false) async {
        guard let account else { return }
        if account.isDemo {
            searchHome = DemoCatalog.searchHome
            return
        }
        if !force,
           searchHome != nil,
           let last = lastSearchHomeRefreshAt,
           Date().timeIntervalSince(last) < 60 {
            return
        }
        if isDiscoveryCompanionActive {
            if let fetched = try? await apiClient.fetchSearchHome(account: account) {
                searchHome = fetched
                lastSearchHomeRefreshAt = Date()
            }
        }
    }

    public func recordSearch(query: String, kind: String = "recent", artworkURL: String? = nil, subtitle: String? = nil) async {
        guard let account, !account.isDemo, isDiscoveryCompanionActive else { return }
        await apiClient.recordSearchHistory(account: account, query: query, kind: kind, artworkURL: artworkURL, subtitle: subtitle)
        await loadSearchHome(force: true)
    }

    public func clearSearchHistory(query: String? = nil) async {
        guard let account else { return }
        if !account.isDemo, isDiscoveryCompanionActive {
            await apiClient.clearSearchHistory(account: account, query: query)
            await loadSearchHome(force: true)
        } else if let current = searchHome {
            let remaining = query == nil ? [] : current.recentSearches.filter { $0.query != query }
            searchHome = SearchHome(
                recentSearches: remaining,
                forYouArtists: current.forYouArtists,
                suggestedQueries: current.suggestedQueries,
                vibeTiles: current.vibeTiles
            )
        }
    }

    public func toggleMood(_ mood: String) {
        guard Self.allOptionalMoods.contains(mood) else { return }
        if let idx = enabledMoods.firstIndex(of: mood) {
            if enabledMoods.count > 1 {
                enabledMoods.remove(at: idx)
            }
        } else {
            enabledMoods = Self.allOptionalMoods.filter { $0 == mood || enabledMoods.contains($0) }
        }
        UserDefaults.standard.set(enabledMoods, forKey: Self.enabledMoodsKey)
        if selectedMood != "All" && !enabledMoods.contains(selectedMood) {
            Task { await loadHome(mood: "All") }
        }
    }

    public func loadHome(mood: String, force: Bool = false) async {
        guard let account else { return }
        selectedMood = mood
        if account.isDemo {
            let demo = DemoCatalog.homeFeed(for: mood)
            homeFeedsByMood[mood] = demo
            homeFeed = demo
            return
        }

        if let memCached = homeFeedsByMood[mood] {
            homeFeed = memCached
            if !force,
               let refreshedAt = lastHomeRefreshAt[mood],
               Date().timeIntervalSince(refreshedAt) < 45 {
                return
            }
        }

        activeHomeRequests += 1
        isLoadingHome = true
        homeError = nil
        defer {
            activeHomeRequests = max(0, activeHomeRequests - 1)
            isLoadingHome = activeHomeRequests > 0
        }

        do {
            let fetched: HomeFeed
            if capabilities.discoveryEnabled, account.bearerToken != nil {
                do {
                    fetched = try await apiClient.fetchHome(account: account, mood: mood, refresh: force)
                } catch CadenceAPIError.unauthorized {
                    let login = try await apiClient.login(
                        serverURL: account.serverURL,
                        username: account.username,
                        password: account.password
                    )
                    var updated = account
                    updated.bearerToken = login.token
                    self.account = updated
                    self.capabilities = login.capabilities
                    keychain.saveAccount(updated)
                    player.setAccount(updated)
                    fetched = try await apiClient.fetchHome(account: updated, mood: mood, refresh: force)
                }
            } else {
                fetched = try await subsonicClient.fetchStandaloneHome(account: account, mood: mood)
            }
            homeFeedsByMood[mood] = fetched
            lastHomeRefreshAt[mood] = Date()
            if selectedMood == mood {
                homeFeed = fetched
            }
            persistContentCache()
        } catch {
            if homeFeed == nil {
                homeError = error.localizedDescription
            } else {
                showToast(error.localizedDescription)
            }
        }
    }

    public func playMixImmediately(_ mix: MixCard) async {
        guard let account else { return }
        if account.isDemo {
            let demoPool: [Track]
            if mix.id == "discover-mix" || mix.id == "new-releases" {
                demoPool = DemoCatalog.discoveryTracks
            } else if mix.id == "replay-mix" || mix.id == "forgotten-favorites" {
                demoPool = DemoCatalog.libraryTracks
            } else {
                demoPool = DemoCatalog.libraryTracks + DemoCatalog.discoveryTracks
            }
            player.play(tracks: demoPool, startAt: 0, contextTitle: mix.title)
            return
        }
        if !isDiscoveryCompanionActive {
            let tracks = await loadMixTracks(mixId: mix.id, mood: selectedMood)
            guard !tracks.isEmpty else {
                showToast("No tracks found for \(mix.title)")
                return
            }
            player.play(tracks: tracks, startAt: 0, contextTitle: mix.title)
            return
        }
        if let detail = try? await apiClient.fetchMix(account: account, mixId: mix.id, mood: selectedMood),
           !detail.tracks.isEmpty {
            player.play(tracks: detail.tracks, startAt: 0, contextTitle: mix.title)
            player.prefetchUpcoming(limit: 3)
        } else {
            showToast("Could not load \(mix.title)")
        }
    }

    public func playSpeedDialMix(_ item: SpeedDialItem) async {
        var resolvedTracks = item.tracks
        if resolvedTracks.isEmpty, let account {
            if item.kind == "album" {
                resolvedTracks = (try? await subsonicClient.fetchAlbumTracks(account: account, albumId: item.targetId)) ?? []
            } else if item.kind == "playlist" {
                resolvedTracks = (try? await subsonicClient.fetchPlaylistTracks(account: account, playlistId: item.targetId)) ?? []
            }
        }
        guard let seed = resolvedTracks.first else {
            showToast("Could not load \(item.title)")
            return
        }
        let targetMode: RadioMode = selectedMood == "Discover" ? .discover : preferredRadioMode
        if item.kind == "playlist" {
            let playlistTitle = item.title
            player.play(tracks: resolvedTracks, startAt: 0, contextTitle: playlistTitle)
            if resolvedTracks.count <= 5, capabilities.discoveryEnabled, account?.bearerToken != nil, let account {
                if let batch = try? await apiClient.startRadio(account: account, seedTrack: seed, mode: targetMode) {
                    cacheRadioBatch(batch)
                    if player.queue.currentTrack?.id == seed.id {
                        player.queue.attachRadio(
                            sessionId: batch.sessionId,
                            mode: batch.mode,
                            upcomingTracks: batch.tracks,
                            contextTitle: playlistTitle
                        )
                        player.prefetchUpcoming(limit: 3)
                        persistPlaybackSession()
                    }
                }
            }
            isNowPlayingPresented = true
            return
        }

        await playTrackAndStartRadio(seed, mode: targetMode, contextTitle: "\(item.title) Mix")
        isNowPlayingPresented = true
    }

    public func loadLibrary(force: Bool = false) async {
        guard let account else { return }
        downloadedRecords = await cacheManager.allDownloaded()
        if account.isDemo { return }
        if !force,
           !playlists.isEmpty,
           let last = lastLibraryRefreshAt,
           Date().timeIntervalSince(last) < 180 {
            return
        }
        isLoadingLibrary = true
        libraryError = nil
        defer { isLoadingLibrary = false }

        enum LibraryFetchResult: Sendable {
            case playlists([PlaylistSummary])
            case albums([AlbumCard])
            case artists([ArtistCard])
            case starred([Track])
            case failure(Error)
        }

        var firstError: Error?
        var succeededCount = 0

        let client = self.subsonicClient
        await withTaskGroup(of: LibraryFetchResult.self) { group in
            group.addTask {
                do {
                    return .playlists(try await client.fetchPlaylists(account: account))
                } catch {
                    return .failure(error)
                }
            }
            group.addTask {
                do {
                    return .albums(try await client.fetchAlbums(account: account, type: "alphabeticalByName", size: 60))
                } catch {
                    return .failure(error)
                }
            }
            group.addTask {
                do {
                    return .artists(try await client.fetchArtists(account: account))
                } catch {
                    return .failure(error)
                }
            }
            group.addTask {
                do {
                    return .starred(try await client.fetchStarredTracks(account: account))
                } catch {
                    return .failure(error)
                }
            }

            for await result in group {
                switch result {
                case .playlists(let list):
                    self.playlists = list
                    succeededCount += 1
                case .albums(let list):
                    self.albums = list
                    succeededCount += 1
                case .artists(let list):
                    self.artists = list
                    succeededCount += 1
                case .starred(let list):
                    self.starredTracks = list
                    succeededCount += 1
                case .failure(let error):
                    firstError = firstError ?? error
                }
            }
        }

        if succeededCount > 0 {
            lastLibraryRefreshAt = Date()
            persistContentCache()
        } else if let firstError {
            libraryError = firstError.localizedDescription
        }
    }

    public func playTrackAndStartRadio(_ track: Track, mode: RadioMode? = nil, contextTitle: String? = nil) async {
        let activeMode = mode ?? preferredRadioMode
        let mixTitle = contextTitle ?? "\(track.title) Mix"
        guard let account else { return }
        if account.isDemo {
            let pool = [track] + DemoCatalog.discoveryTracks + DemoCatalog.libraryTracks.filter { $0.id != track.id }
            player.play(tracks: pool, startAt: 0, radioSessionId: "demo-radio", radioMode: activeMode, contextTitle: mixTitle)
            return
        }
        if !isDiscoveryCompanionActive {
            player.play(tracks: [track], startAt: 0, radioSessionId: nil, radioMode: activeMode, contextTitle: mixTitle)
            let upcoming = await standaloneRadioTracks(seedTrack: track, mode: activeMode)
            if !upcoming.isEmpty {
                let sessionId = "subsonic-track-\(track.id)"
                if player.queue.currentTrack?.id == track.id {
                    player.queue.attachRadio(
                        sessionId: sessionId,
                        mode: activeMode,
                        upcomingTracks: upcoming,
                        contextTitle: mixTitle
                    )
                    persistPlaybackSession()
                }
            }
            return
        }
        player.play(tracks: [track], startAt: 0, radioSessionId: nil, radioMode: activeMode, contextTitle: mixTitle)
        if let batch = try? await apiClient.startRadio(account: account, seedTrack: track, mode: activeMode) {
            cacheRadioBatch(batch)
            if player.queue.currentTrack?.id == track.id {
                player.queue.attachRadio(
                    sessionId: batch.sessionId,
                    mode: batch.mode,
                    upcomingTracks: batch.tracks,
                    contextTitle: mixTitle
                )
                player.prefetchUpcoming(limit: 3)
                persistPlaybackSession()
            } else {
                player.play(
                    tracks: [track] + batch.tracks,
                    startAt: 0,
                    radioSessionId: batch.sessionId,
                    radioMode: batch.mode,
                    contextTitle: mixTitle
                )
            }
        }
    }

    public func startMoodRadio(mood: String, mode: RadioMode? = nil) async {
        let activeMode = mode ?? preferredRadioMode
        let radioTitle = mood == "All" ? "Personal Radio" : "\(mood) Mix"
        guard let account else { return }
        if account.isDemo {
            player.play(
                tracks: DemoCatalog.discoveryTracks + DemoCatalog.libraryTracks,
                startAt: 0,
                radioSessionId: "demo-mood",
                radioMode: activeMode,
                contextTitle: radioTitle
            )
            return
        }
        if !isDiscoveryCompanionActive {
            let tracks = (try? await subsonicClient.fetchStandaloneMixTracks(
                account: account,
                mixId: "mood-\(mood)",
                mood: mood,
                mode: activeMode,
                starredFallback: starredTracks
            )) ?? []
            guard !tracks.isEmpty else {
                showToast("No tracks found in your Navidrome library yet")
                return
            }
            player.play(
                tracks: tracks,
                startAt: 0,
                radioSessionId: "subsonic-mood-\(mood)",
                radioMode: activeMode,
                contextTitle: radioTitle
            )
            return
        }
        let targetMood = mood == "Discover" ? nil : mood
        if let batch = try? await apiClient.startRadio(account: account, seedTrack: nil, seedArtist: nil, mood: targetMood, mode: activeMode),
           !batch.tracks.isEmpty {
            cacheRadioBatch(batch)
            player.play(tracks: batch.tracks, startAt: 0, radioSessionId: batch.sessionId, radioMode: batch.mode, contextTitle: radioTitle)
            return
        }
        if let first = homeFeed?.quickPicks.first {
            await playTrackAndStartRadio(first, mode: activeMode, contextTitle: radioTitle)
        }
    }

    public func startArtistRadio(_ artistName: String, mode: RadioMode? = nil) async {
        let activeMode = mode ?? preferredRadioMode
        let radioTitle = "\(artistName) Mix"
        guard let account else { return }
        if account.isDemo {
            player.play(
                tracks: DemoCatalog.discoveryTracks + DemoCatalog.libraryTracks,
                startAt: 0,
                radioSessionId: "demo-artist",
                radioMode: activeMode,
                contextTitle: radioTitle
            )
            return
        }
        if !isDiscoveryCompanionActive {
            let artistTracks = await loadArtistTracks(artistName: artistName)
            var pool = artistTracks
            if let seed = artistTracks.first,
               let similar = try? await subsonicClient.fetchSimilarSongs(account: account, id: seed.navidromeId ?? seed.id, count: 15) {
                let seen = Set(pool.map(\.id))
                pool.append(contentsOf: similar.filter { !seen.contains($0.id) })
            }
            guard !pool.isEmpty else {
                showToast("No tracks found for \(artistName)")
                return
            }
            player.play(
                tracks: pool,
                startAt: 0,
                radioSessionId: "subsonic-artist-\(artistName)",
                radioMode: activeMode,
                contextTitle: radioTitle
            )
            return
        }
        if let batch = try? await apiClient.startRadio(account: account, seedTrack: nil, seedArtist: artistName, mode: activeMode) {
            cacheRadioBatch(batch)
            player.play(tracks: batch.tracks, startAt: 0, radioSessionId: batch.sessionId, radioMode: batch.mode, contextTitle: radioTitle)
        }
    }

    public func cachedRadioTracks(for mode: RadioMode) -> [Track]? {
        guard let sessionId = player.queue.radioSessionId else { return nil }
        return radioModeCache[sessionId]?[mode]
    }

    private func cacheRadioBatch(_ batch: RadioBatch) {
        var entry = radioModeCache[batch.sessionId] ?? [:]
        entry[batch.mode] = batch.tracks
        if let allModes = batch.modeTracks {
            for mode in RadioMode.allCases {
                if let list = allModes[mode.rawValue] {
                    entry[mode] = list
                }
            }
        }
        radioModeCache[batch.sessionId] = entry
        radioSessionOrder.removeAll { $0 == batch.sessionId }
        radioSessionOrder.append(batch.sessionId)
        while radioSessionOrder.count > 6 {
            let evicted = radioSessionOrder.removeFirst()
            radioModeCache.removeValue(forKey: evicted)
        }
    }

    public func switchRadioMode(_ mode: RadioMode) async {
        preferredRadioMode = mode
        guard let account else { return }
        if account.isDemo {
            let pool: [Track]
            switch mode {
            case .discover:
                pool = DemoCatalog.discoveryTracks
            case .balanced:
                pool = zip(DemoCatalog.libraryTracks, DemoCatalog.discoveryTracks).flatMap { [$0, $1] }
            case .familiar:
                pool = DemoCatalog.libraryTracks + Array(DemoCatalog.discoveryTracks.prefix(1))
            }
            player.queue.replaceUpcoming(with: pool, mode: mode)
            return
        }
        if !isDiscoveryCompanionActive {
            player.queue.radioMode = mode
            isSwitchingRadioMode = true
            defer { isSwitchingRadioMode = false }
            let seed = player.queue.currentTrack
            let pool = await standaloneRadioTracks(seedTrack: seed, mode: mode)
            if player.queue.radioMode == mode, !pool.isEmpty {
                player.queue.replaceUpcoming(with: pool, mode: mode)
                persistPlaybackSession()
            }
            return
        }
        guard let sessionId = player.queue.radioSessionId else {
            if let cur = player.queue.currentTrack {
                await playTrackAndStartRadio(cur, mode: mode, contextTitle: player.queue.contextTitle)
            }
            return
        }

        if let cached = radioModeCache[sessionId]?[mode], !cached.isEmpty {
            player.queue.replaceUpcoming(with: cached, mode: mode)
            player.prefetchUpcoming(limit: 3)
            persistPlaybackSession()
            Task {
                if let batch = try? await apiClient.nextRadio(
                    account: account,
                    sessionId: sessionId,
                    mode: mode,
                    replace: true
                ) {
                    cacheRadioBatch(batch)
                }
            }
            return
        }

        player.queue.radioMode = mode
        isSwitchingRadioMode = true
        defer { isSwitchingRadioMode = false }

        guard let batch = try? await apiClient.nextRadio(
            account: account,
            sessionId: sessionId,
            mode: mode,
            replace: true
        ) else {
            if let cur = player.queue.currentTrack {
                await playTrackAndStartRadio(cur, mode: mode, contextTitle: player.queue.contextTitle)
            }
            return
        }
        cacheRadioBatch(batch)
        if player.queue.radioMode == mode {
            player.queue.replaceUpcoming(with: batch.tracks, mode: mode)
            player.prefetchUpcoming(limit: 3)
            persistPlaybackSession()
        }
    }

    public func appendMoreRadio() async {
        guard let account else { return }
        if account.isDemo { return }
        if !isDiscoveryCompanionActive {
            let extra = await standaloneRadioTracks(seedTrack: player.queue.currentTrack, mode: player.queue.radioMode)
            if !extra.isEmpty {
                player.queue.appendRadioTracks(extra)
                persistPlaybackSession()
            }
            return
        }
        if let sessionId = player.queue.radioSessionId,
           let batch = try? await apiClient.nextRadio(account: account, sessionId: sessionId, mode: player.queue.radioMode) {
            cacheRadioBatch(batch)
            player.queue.appendRadioTracks(batch.tracks)
            player.prefetchUpcoming(limit: 3)
            persistPlaybackSession()
            return
        }
        if let seed = player.queue.currentTrack,
           let batch = try? await apiClient.startRadio(account: account, seedTrack: seed, mode: player.queue.radioMode) {
            cacheRadioBatch(batch)
            player.queue.attachRadio(sessionId: batch.sessionId, mode: batch.mode, upcomingTracks: batch.tracks)
            player.prefetchUpcoming(limit: 3)
            persistPlaybackSession()
        }
    }

    public func saveToLibrary(_ track: Track, star: Bool = false) async {
        guard let account, !savingTrackIds.contains(track.id) else { return }
        if !canSaveToLibrary {
            showToast("Saving discovery tracks requires a Cadence Companion server with save enabled")
            return
        }
        savingTrackIds.insert(track.id)
        defer { savingTrackIds.remove(track.id) }

        if account.isDemo {
            player.queue.markTrackSaved(extId: track.id, navidromeId: "demo-saved-\(track.id)")
            showToast("Saved \(track.title) to Navidrome")
            return
        }

        do {
            let res = try await apiClient.saveTrack(account: account, trackId: track.id, star: star)
            if let navId = res.navidromeId {
                player.queue.markTrackSaved(extId: track.id, navidromeId: navId)
                persistPlaybackSession()
            }
            showToast("Saved \(track.title) to Navidrome")
            await apiClient.recordPlaybackEvent(account: account, track: track, eventType: .save, listenedSec: 0, durationSec: track.durationSec, mood: selectedMood)
            if let feed = homeFeed {
                let remaining = feed.worthSaving.filter { $0.id != track.id }
                let updated = HomeFeed(
                    mood: feed.mood,
                    moods: feed.moods,
                    speedDial: feed.speedDial,
                    quickPicks: feed.quickPicks,
                    madeForYou: feed.madeForYou,
                    listenAgain: feed.listenAgain,
                    recommendedArtists: feed.recommendedArtists,
                    newInLibrary: feed.newInLibrary,
                    worthSaving: remaining,
                    listeningPulse: feed.listeningPulse,
                    generatedAt: feed.generatedAt,
                    timeBucket: feed.timeBucket
                )
                homeFeed = updated
                homeFeedsByMood[feed.mood] = updated
            }
            await loadLibrary()
            scheduleSilentHomeRefresh()
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func toggleStar(_ track: Track) async {
        guard let account else { return }
        let newStar = !track.isStarred
        player.queue.setStarred(trackId: track.id, starred: newStar)
        updateLocalStarredCache(for: track, starred: newStar)
        persistPlaybackSession()

        if account.isDemo {
            if newStar && !track.inLibrary && autoSaveOnLike {
                player.queue.markTrackSaved(extId: track.id, navidromeId: "demo-saved-\(track.id)")
                showToast("Liked & saved to library")
            }
            return
        }

        if isDiscoveryCompanionActive {
            do {
                let res = try await apiClient.starTrack(
                    account: account,
                    trackId: track.id,
                    starred: newStar,
                    autoSave: autoSaveOnLike
                )
                if let navId = res.savedNavidromeId {
                    player.queue.markTrackSaved(extId: track.id, navidromeId: navId)
                    persistPlaybackSession()
                    showToast("Saved & liked in Navidrome")
                }
            } catch {
                player.queue.setStarred(trackId: track.id, starred: track.isStarred)
                updateLocalStarredCache(for: track, starred: track.isStarred)
                showToast(error.localizedDescription)
            }
        } else {
            let songId = track.navidromeId ?? track.id
            do {
                try await subsonicClient.starTrack(account: account, songId: songId, starred: newStar)
            } catch {
                player.queue.setStarred(trackId: track.id, starred: track.isStarred)
                updateLocalStarredCache(for: track, starred: track.isStarred)
                showToast(error.localizedDescription)
            }
        }
        persistContentCache()
    }

    private func updateLocalStarredCache(for track: Track, starred: Bool) {
        if starred {
            if let idx = starredTracks.firstIndex(where: { $0.id == track.id }) {
                starredTracks[idx].isStarred = true
            } else {
                var updated = track
                updated.isStarred = true
                starredTracks.insert(updated, at: 0)
            }
        } else {
            starredTracks.removeAll { $0.id == track.id }
        }
    }

    public func downloadOffline(_ tracks: [Track]) async {
        guard let account else { return }
        for track in tracks where !account.isDemo {
            guard let url = apiClient.streamURL(account: account, track: track, subsonic: subsonicClient) else {
                continue
            }
            _ = try? await cacheManager.download(track: track, from: url)
        }
        downloadedRecords = await cacheManager.allDownloaded()
        showToast("Downloaded \(tracks.count) track\(tracks.count == 1 ? "" : "s") for offline playback")
    }

    public func isDownloaded(_ trackId: String) -> Bool {
        downloadedRecords.contains { $0.id == trackId }
    }

    public func removeOfflineDownload(_ track: Track) async {
        await cacheManager.remove(trackId: track.id)
        downloadedRecords = await cacheManager.allDownloaded()
        showToast("Removed offline download")
    }

    private func mixCacheKey(mixId: String, mood: String?, mode: RadioMode?, style: MixStyle) -> String {
        "\(mixId)|\(mood ?? "All")|\(mode?.rawValue ?? "default")|\(style.rawValue)"
    }

    public func cachedMixDetail(
        mixId: String,
        mood: String?,
        mode: RadioMode? = nil,
        style: MixStyle = .natural
    ) -> MixDetail? {
        let key = mixCacheKey(mixId: mixId, mood: mood, mode: mode, style: style)
        guard let cached = mixDetailMetaCache[key] else { return nil }
        let filtered = cached.tracks.filter { !deletedTrackIds.contains($0.id) }
        return MixDetail(
            mix: cached.mix,
            tracks: filtered,
            mode: cached.mode,
            style: cached.style,
            libraryRatio: cached.libraryRatio,
            insightsNote: cached.insightsNote,
            generatedAt: cached.generatedAt
        )
    }

    public func cachedMixTracks(mixId: String, mood: String?) -> [Track]? {
        let defaultKey = mixCacheKey(mixId: mixId, mood: mood, mode: nil, style: .natural)
        return (mixDetailCache[defaultKey] ?? mixDetailCache["\(mixId)|\(mood ?? "All")"])?
            .filter { !deletedTrackIds.contains($0.id) }
    }

    private func sequenceLocally(_ rawTracks: [Track], style: MixStyle) -> [Track] {
        var remaining = rawTracks
        switch style {
        case .deepCuts:
            remaining.sort { ($0.playCount ?? 0) < ($1.playCount ?? 0) }
        case .upbeat:
            remaining.sort { ($0.bpm ?? 110) > ($1.bpm ?? 110) }
        case .chill:
            remaining.sort { ($0.bpm ?? 95) < ($1.bpm ?? 95) }
        case .natural:
            remaining.shuffle()
        }
        var spaced: [Track] = []
        while !remaining.isEmpty {
            let lastArtist = spaced.last?.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if let idx = remaining.firstIndex(where: {
                $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != lastArtist
            }) {
                spaced.append(remaining.remove(at: idx))
            } else {
                spaced.append(remaining.removeFirst())
            }
        }
        return spaced
    }

    public func loadMixDetail(
        mixId: String,
        mood: String?,
        mode: RadioMode? = nil,
        style: MixStyle = .natural,
        forceRefresh: Bool = false
    ) async -> MixDetail? {
        let key = mixCacheKey(mixId: mixId, mood: mood, mode: mode, style: style)
        guard let account else { return cachedMixDetail(mixId: mixId, mood: mood, mode: mode, style: style) }
        let fallbackCard = homeFeed?.madeForYou.first(where: { $0.id == mixId }) ?? MixCard(
            id: mixId,
            title: mixId.capitalized,
            subtitle: "Curated mix",
            accentHex: "#FF3B5C",
            trackCount: 0
        )

        if account.isDemo {
            let effectiveMode = mode ?? ((mixId == "discover-mix" || mixId == "new-releases") ? .discover : (mixId == "replay-mix" || mixId == "forgotten-favorites" ? .familiar : .balanced))
            let pool: [Track]
            switch effectiveMode {
            case .discover:
                pool = DemoCatalog.discoveryTracks
            case .familiar:
                pool = DemoCatalog.libraryTracks
            case .balanced:
                pool = DemoCatalog.libraryTracks + DemoCatalog.discoveryTracks
            }
            let sequenced = sequenceLocally(pool, style: style).filter { !deletedTrackIds.contains($0.id) }
            let libCount = sequenced.filter(\.inLibrary).count
            let ratio = sequenced.isEmpty ? 0.0 : Double(libCount) / Double(sequenced.count)
            let libPct = Int((ratio * 100).rounded())
            let detail = MixDetail(
                mix: fallbackCard,
                tracks: sequenced,
                mode: effectiveMode,
                style: style,
                libraryRatio: ratio,
                insightsNote: "\(style.displayTitle) · \(libPct)% Library / \(100 - libPct)% Discovery",
                generatedAt: Int(Date().timeIntervalSince1970)
            )
            mixDetailCache[key] = sequenced
            mixDetailMetaCache[key] = detail
            return detail
        }

        if !isDiscoveryCompanionActive {
            if let fetched = try? await subsonicClient.fetchStandaloneMixTracks(
                account: account,
                mixId: mixId,
                mood: mood,
                mode: mode ?? preferredRadioMode,
                starredFallback: starredTracks
            ) {
                let sequenced = sequenceLocally(fetched, style: style).filter { !deletedTrackIds.contains($0.id) }
                let detail = MixDetail(
                    mix: fallbackCard,
                    tracks: sequenced,
                    mode: .familiar,
                    style: style,
                    libraryRatio: 1.0,
                    insightsNote: "\(style.displayTitle) · 100% Direct Navidrome",
                    generatedAt: Int(Date().timeIntervalSince1970)
                )
                mixDetailCache[key] = sequenced
                mixDetailMetaCache[key] = detail
                return detail
            }
            return cachedMixDetail(mixId: mixId, mood: mood, mode: mode, style: style)
        }

        if let detail = try? await apiClient.fetchMix(
            account: account,
            mixId: mixId,
            mood: mood ?? "All",
            mode: mode,
            style: style,
            refresh: forceRefresh
        ) {
            let filtered = detail.tracks.filter { !deletedTrackIds.contains($0.id) }
            let cleaned = MixDetail(
                mix: detail.mix,
                tracks: filtered,
                mode: detail.mode,
                style: detail.style,
                libraryRatio: detail.libraryRatio,
                insightsNote: detail.insightsNote,
                generatedAt: detail.generatedAt
            )
            mixDetailCache[key] = filtered
            mixDetailMetaCache[key] = cleaned
            return cleaned
        }
        return cachedMixDetail(mixId: mixId, mood: mood, mode: mode, style: style)
    }

    public func loadMixTracks(mixId: String, mood: String?, forceRefresh: Bool = false) async -> [Track] {
        let detail = await loadMixDetail(
            mixId: mixId,
            mood: mood,
            mode: nil,
            style: .natural,
            forceRefresh: forceRefresh
        )
        return detail?.tracks ?? cachedMixTracks(mixId: mixId, mood: mood) ?? []
    }

    public func cachedAlbumTracks(albumId: String) -> [Track]? {
        albumTracksCache[albumId]?.filter { !deletedTrackIds.contains($0.id) }
    }

    public func loadAlbumTracks(albumId: String) async -> [Track] {
        guard let account else { return albumTracksCache[albumId] ?? [] }
        if account.isDemo {
            let demo = DemoCatalog.libraryTracks
            albumTracksCache[albumId] = demo
            return demo.filter { !deletedTrackIds.contains($0.id) }
        }
        if let fetched = try? await subsonicClient.fetchAlbumTracks(account: account, albumId: albumId) {
            albumTracksCache[albumId] = fetched
            return fetched.filter { !deletedTrackIds.contains($0.id) }
        }
        return (albumTracksCache[albumId] ?? []).filter { !deletedTrackIds.contains($0.id) }
    }

    public func cachedPlaylistTracks(playlistId: String) -> [Track]? {
        playlistTracksCache[playlistId]?.filter { !deletedTrackIds.contains($0.id) }
    }

    public func loadPlaylistTracks(playlistId: String) async -> [Track] {
        guard let account else { return playlistTracksCache[playlistId] ?? [] }
        if account.isDemo {
            let demo = DemoCatalog.libraryTracks
            playlistTracksCache[playlistId] = demo
            return demo.filter { !deletedTrackIds.contains($0.id) }
        }
        if let fetched = try? await subsonicClient.fetchPlaylistTracks(account: account, playlistId: playlistId) {
            playlistTracksCache[playlistId] = fetched
            return fetched.filter { !deletedTrackIds.contains($0.id) }
        }
        return (playlistTracksCache[playlistId] ?? []).filter { !deletedTrackIds.contains($0.id) }
    }

    public func requestDeleteFromNavidrome(_ track: Track) {
        trackPendingDeletion = track
    }

    public func confirmDeleteFromNavidrome(_ track: Track) async {
        trackPendingDeletion = nil
        guard let account else { return }

        if !account.isDemo {
            guard canDeleteFromLibrary else {
                showToast("Deleting tracks requires a Cadence Companion server with delete enabled")
                return
            }
            do {
                let res = try await apiClient.deleteTrack(account: account, trackId: track.id)
                deletedTrackIds.insert(res.trackId)
            } catch {
                showToast(error.localizedDescription)
                return
            }
        }

        deletedTrackIds.insert(track.id)
        let wasCurrent = player.queue.currentTrack?.id == track.id
        player.queue.removeTrack(id: track.id)
        if wasCurrent {
            if player.queue.tracks.isEmpty {
                player.pause()
            } else if player.isPlaying {
                player.jump(to: player.queue.currentIndex)
            }
        }
        starredTracks.removeAll { $0.id == track.id }
        mixDetailCache = mixDetailCache.mapValues { $0.filter { $0.id != track.id } }
        albumTracksCache = albumTracksCache.mapValues { $0.filter { $0.id != track.id } }
        playlistTracksCache = playlistTracksCache.mapValues { $0.filter { $0.id != track.id } }
        await cacheManager.remove(trackId: track.id)
        downloadedRecords = await cacheManager.allDownloaded()
        persistPlaybackSession()
        showToast("Deleted \(track.title) from Navidrome")

        if !account.isDemo {
            Task {
                await refreshSessionAndHome(force: true)
            }
        }
    }

    public func removeTrackFromPlaylist(playlistId: String, songIndex: Int, track: Track) async -> Bool {
        guard let account else { return false }
        if account.isDemo {
            playlistTracksCache[playlistId]?.removeAll { $0.id == track.id }
            showToast("Removed from playlist")
            return true
        }
        do {
            try await subsonicClient.removeFromPlaylist(account: account, playlistId: playlistId, songIndex: songIndex)
            if var cached = playlistTracksCache[playlistId], cached.indices.contains(songIndex), cached[songIndex].id == track.id {
                cached.remove(at: songIndex)
                playlistTracksCache[playlistId] = cached
            } else {
                playlistTracksCache[playlistId]?.removeAll { $0.id == track.id }
            }
            if let pIdx = playlists.firstIndex(where: { $0.id == playlistId }) {
                let current = playlists[pIdx]
                playlists[pIdx] = PlaylistSummary(
                    id: current.id,
                    name: current.name,
                    songCount: max(0, current.songCount - 1),
                    durationSec: max(0, current.durationSec - track.durationSec),
                    artworkURL: current.artworkURL
                )
            }
            showToast("Removed \(track.title) from playlist")
            return true
        } catch {
            showToast("Smart playlists cannot be edited directly. Use Delete from Navidrome.")
            return false
        }
    }

    public func loadArtistTracks(artistName: String, artistId: String? = nil) async -> [Track] {
        guard let account else { return [] }
        if account.isDemo {
            let matching = (DemoCatalog.libraryTracks + DemoCatalog.discoveryTracks).filter {
                $0.artist.localizedCaseInsensitiveContains(artistName)
            }
            return matching.isEmpty ? DemoCatalog.libraryTracks : matching
        }
        let resolvedId = artistId ?? artists.first(where: { $0.name.caseInsensitiveCompare(artistName) == .orderedSame })?.id
        return (try? await subsonicClient.fetchArtistTracks(account: account, artistId: resolvedId, artistName: artistName)) ?? []
    }

    public func loadAlbumOrArtistTracks(for track: Track) async -> (title: String, tracks: [Track]) {
        guard let account else { return (track.artist, []) }
        if account.isDemo {
            let albumTracks = DemoCatalog.libraryTracks.filter {
                !track.album.isEmpty && $0.album.caseInsensitiveCompare(track.album) == .orderedSame
            }
            if !albumTracks.isEmpty {
                return (track.album, albumTracks)
            }
            let artistTracks = (DemoCatalog.libraryTracks + DemoCatalog.discoveryTracks).filter {
                $0.artist.localizedCaseInsensitiveContains(track.artist)
            }
            return (track.artist, artistTracks.isEmpty ? DemoCatalog.libraryTracks : artistTracks)
        }

        if let albumId = track.albumId {
            let tracks = await loadAlbumTracks(albumId: albumId)
            if !tracks.isEmpty {
                return (track.album.isEmpty ? "Album" : track.album, tracks)
            }
        }

        if !track.album.isEmpty {
            if let matchedAlbum = albums.first(where: {
                $0.title.caseInsensitiveCompare(track.album) == .orderedSame
                    && ($0.artist.caseInsensitiveCompare(track.artist) == .orderedSame || track.artist.isEmpty)
            }) ?? albums.first(where: { $0.title.caseInsensitiveCompare(track.album) == .orderedSame }) {
                let tracks = await loadAlbumTracks(albumId: matchedAlbum.id)
                if !tracks.isEmpty {
                    return (matchedAlbum.title, tracks)
                }
            }

            if let search = try? await subsonicClient.search(account: account, query: track.album, songCount: 10, albumCount: 5, artistCount: 2),
               let matchedAlbum = search.libraryAlbums.first(where: {
                   $0.title.caseInsensitiveCompare(track.album) == .orderedSame
               }) ?? search.libraryAlbums.first {
                let tracks = await loadAlbumTracks(albumId: matchedAlbum.id)
                if !tracks.isEmpty {
                    return (matchedAlbum.title, tracks)
                }
            }
        }

        let artistTracks = await loadArtistTracks(artistName: track.artist, artistId: track.artistId)
        return (track.artist.isEmpty ? "Artist" : track.artist, artistTracks)
    }

    public func searchCatalog(query: String) async -> SearchResults? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let account else { return nil }
        if account.isDemo {
            let lib = DemoCatalog.libraryTracks.filter {
                $0.title.localizedCaseInsensitiveContains(trimmed) || $0.artist.localizedCaseInsensitiveContains(trimmed)
            }
            let disc = DemoCatalog.discoveryTracks.filter {
                $0.title.localizedCaseInsensitiveContains(trimmed) || $0.artist.localizedCaseInsensitiveContains(trimmed)
            }
            let albs = DemoCatalog.albums.filter {
                $0.title.localizedCaseInsensitiveContains(trimmed) || $0.artist.localizedCaseInsensitiveContains(trimmed)
            }
            let arts = DemoCatalog.artists.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
            return SearchResults(
                query: trimmed,
                libraryTracks: lib.isEmpty ? DemoCatalog.libraryTracks : lib,
                discoveryTracks: disc.isEmpty ? DemoCatalog.discoveryTracks : disc,
                libraryAlbums: albs.isEmpty ? DemoCatalog.albums : albs,
                artists: arts.isEmpty ? DemoCatalog.artists : arts
            )
        }
        if isDiscoveryCompanionActive {
            return try? await apiClient.search(account: account, query: trimmed)
        }
        return try? await subsonicClient.search(account: account, query: trimmed)
    }

    public func fetchLyrics(for track: Track) async -> LyricsResult? {
        guard let account else { return nil }
        if account.isDemo {
            return DemoCatalog.sampleLyrics
        }
        if isDiscoveryCompanionActive {
            if let res = try? await apiClient.fetchLyrics(account: account, track: track) {
                return res
            }
        }
        return try? await subsonicClient.fetchLyrics(account: account, track: track)
    }

    public func loadRelatedTracks(for track: Track) async -> [Track] {
        guard let account else { return [] }
        if account.isDemo {
            return DemoCatalog.discoveryTracks.filter { $0.id != track.id }
        }
        if isDiscoveryCompanionActive {
            if let batch = try? await apiClient.startRadio(account: account, seedTrack: track, mode: .discover) {
                cacheRadioBatch(batch)
                return Array(batch.tracks.prefix(10))
            }
            return []
        }
        let similar = (try? await subsonicClient.fetchSimilarSongs(account: account, id: track.navidromeId ?? track.id, count: 12)) ?? []
        if !similar.isEmpty {
            return Array(similar.prefix(10))
        }
        let artistTracks = await loadArtistTracks(artistName: track.artist, artistId: track.artistId)
        let filtered = artistTracks.filter { $0.id != track.id }
        if !filtered.isEmpty {
            return Array(filtered.prefix(10))
        }
        let random = (try? await subsonicClient.fetchRandomSongs(account: account, size: 10)) ?? []
        return random.filter { $0.id != track.id }
    }

    private func standaloneRadioTracks(seedTrack: Track?, mode: RadioMode) async -> [Track] {
        guard let account else { return [] }
        var pool: [Track] = []
        if let seedTrack, mode != .discover {
            let similar = (try? await subsonicClient.fetchSimilarSongs(
                account: account,
                id: seedTrack.navidromeId ?? seedTrack.id,
                count: 15
            )) ?? []
            pool.append(contentsOf: similar)
        }
        let mixTracks = (try? await subsonicClient.fetchStandaloneMixTracks(
            account: account,
            mixId: "supermix",
            mood: selectedMood,
            mode: mode,
            starredFallback: starredTracks
        )) ?? []
        pool.append(contentsOf: mixTracks)
        var seen: Set<String> = []
        if let seedId = seedTrack?.id {
            seen.insert(seedId)
        }
        return pool.filter { seen.insert($0.id).inserted }
    }

    public func artworkURL(for raw: String?) -> URL? {
        guard let account else { return nil }
        return apiClient.resolveURL(account: account, rawPathOrURL: raw)
    }

    public func showToast(_ message: String) {
        activeToast = message
        Task {
            try? await Task.sleep(for: .seconds(2.8))
            if activeToast == message {
                activeToast = nil
            }
        }
    }
}
