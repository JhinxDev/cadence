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
    private var radioModeCache: [String: [RadioMode: [Track]]] = [:]
    private var radioSessionOrder: [String] = []
    private var mixDetailCache: [String: [Track]] = [:]
    private var albumTracksCache: [String: [Track]] = [:]
    private var playlistTracksCache: [String: [Track]] = [:]

    public var isSwitchingRadioMode: Bool = false
    public var savingTrackIds: Set<String> = []
    public var deletedTrackIds: Set<String> = []
    public var trackPendingDeletion: Track?
    public var activeToast: String?
    public var isNowPlayingPresented: Bool = false
    public var autoSaveOnLike: Bool = true
    public var preferredRadioMode: RadioMode = .balanced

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
        player.onPersistSession = { [weak self] in
            self?.persistPlaybackSession()
        }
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
            version: "0.1.7",
            discoveryEnabled: true,
            fullDiscoveryStreaming: true,
            saveToLibraryEnabled: true,
            lyricsEnabled: true,
            subsonicProxyEnabled: true
        )
        player.setAccount(DemoCatalog.demoAccount)
        homeFeed = DemoCatalog.homeFeed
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
        homeFeedsByMood = [:]
        lastHomeRefreshAt = [:]
        lastLibraryRefreshAt = nil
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
        } else if homeFeed == nil {
            capabilities = .standaloneSubsonic
        }
        await loadAllData(force: force)
    }

    public func loadAllData(force: Bool = false) async {
        async let homeTask: Void = loadHome(mood: selectedMood, force: force)
        async let libraryTask: Void = loadLibrary(force: force)
        _ = await (homeTask, libraryTask)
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
               Date().timeIntervalSince(refreshedAt) < 120 {
                return
            }
        }

        isLoadingHome = true
        homeError = nil
        defer { isLoadingHome = false }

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
                fetched = try await subsonicClient.fetchStandaloneHome(account: account)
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
        if account.isDemo || !capabilities.discoveryEnabled || account.bearerToken == nil {
            let demoPool: [Track]
            if mix.id == "discover-mix" || mix.id == "new-releases" {
                demoPool = DemoCatalog.discoveryTracks
            } else if mix.id == "replay-mix" || mix.id == "forgotten-favorites" {
                demoPool = DemoCatalog.libraryTracks
            } else {
                demoPool = DemoCatalog.libraryTracks + DemoCatalog.discoveryTracks
            }
            player.play(tracks: demoPool, startAt: 0)
            return
        }
        if let detail = try? await apiClient.fetchMix(account: account, mixId: mix.id, mood: selectedMood),
           !detail.tracks.isEmpty {
            player.play(tracks: detail.tracks, startAt: 0, contextTitle: mix.title)
            player.prefetchUpcoming(limit: 3)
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

        var firstError: Error?
        var succeededCount = 0

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                do {
                    self.playlists = try await self.subsonicClient.fetchPlaylists(account: account)
                    succeededCount += 1
                } catch {
                    firstError = firstError ?? error
                }
            }
            group.addTask { @MainActor in
                do {
                    self.albums = try await self.subsonicClient.fetchAlbums(account: account, type: "alphabeticalByName", size: 60)
                    succeededCount += 1
                } catch {
                    firstError = firstError ?? error
                }
            }
            group.addTask { @MainActor in
                do {
                    self.artists = try await self.subsonicClient.fetchArtists(account: account)
                    succeededCount += 1
                } catch {
                    firstError = firstError ?? error
                }
            }
            group.addTask { @MainActor in
                do {
                    self.starredTracks = try await self.subsonicClient.fetchStarredTracks(account: account)
                    succeededCount += 1
                } catch {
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
        if account.isDemo || !capabilities.discoveryEnabled || account.bearerToken == nil {
            let pool = [track] + DemoCatalog.discoveryTracks + DemoCatalog.libraryTracks.filter { $0.id != track.id }
            player.play(tracks: pool, startAt: 0, radioSessionId: "local-radio", radioMode: activeMode, contextTitle: mixTitle)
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
        if account.isDemo || !capabilities.discoveryEnabled || account.bearerToken == nil {
            player.play(
                tracks: DemoCatalog.discoveryTracks + DemoCatalog.libraryTracks,
                startAt: 0,
                radioSessionId: "demo-mood",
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
        if account.isDemo || !capabilities.discoveryEnabled || account.bearerToken == nil {
            player.play(
                tracks: DemoCatalog.discoveryTracks + DemoCatalog.libraryTracks,
                startAt: 0,
                radioSessionId: "demo-artist",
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
            await loadLibrary()
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func toggleStar(_ track: Track) async {
        guard let account else { return }
        let newStar = !track.isStarred
        player.queue.setStarred(trackId: track.id, starred: newStar)
        persistPlaybackSession()

        if account.isDemo {
            if newStar && !track.inLibrary && autoSaveOnLike {
                player.queue.markTrackSaved(extId: track.id, navidromeId: "demo-saved-\(track.id)")
                showToast("Liked & saved to library")
            }
            return
        }

        if capabilities.discoveryEnabled, account.bearerToken != nil {
            if let res = try? await apiClient.starTrack(
                account: account,
                trackId: track.id,
                starred: newStar,
                autoSave: autoSaveOnLike
            ), let navId = res.savedNavidromeId {
                player.queue.markTrackSaved(extId: track.id, navidromeId: navId)
                persistPlaybackSession()
                showToast("Saved & liked in Navidrome")
            }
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

    public func cachedMixTracks(mixId: String, mood: String?) -> [Track]? {
        let key = "\(mixId)|\(mood ?? "All")"
        return mixDetailCache[key]?.filter { !deletedTrackIds.contains($0.id) }
    }

    public func loadMixTracks(mixId: String, mood: String?) async -> [Track] {
        let key = "\(mixId)|\(mood ?? "All")"
        guard let account else { return mixDetailCache[key] ?? [] }
        if account.isDemo || !capabilities.discoveryEnabled {
            let demo: [Track]
            if mixId == "discover-mix" || mixId == "new-releases" {
                demo = DemoCatalog.discoveryTracks
            } else if mixId == "replay-mix" || mixId == "forgotten-favorites" {
                demo = DemoCatalog.libraryTracks
            } else {
                demo = DemoCatalog.libraryTracks + DemoCatalog.discoveryTracks
            }
            mixDetailCache[key] = demo
            return demo.filter { !deletedTrackIds.contains($0.id) }
        }
        if let fetched = try? await apiClient.fetchMix(account: account, mixId: mixId, mood: mood).tracks {
            mixDetailCache[key] = fetched
            return fetched.filter { !deletedTrackIds.contains($0.id) }
        }
        return (mixDetailCache[key] ?? []).filter { !deletedTrackIds.contains($0.id) }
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
            do {
                let res = try await apiClient.deleteTrack(account: account, trackId: track.id)
                deletedTrackIds.insert(res.deletedId)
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
                    artworkURL: current.artworkURL,
                    comment: current.comment
                )
            }
            showToast("Removed \(track.title) from playlist")
            return true
        } catch {
            showToast("Smart playlists cannot be edited directly. Use Delete from Navidrome.")
            return false
        }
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
