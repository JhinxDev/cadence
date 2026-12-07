import CarPlay
import Foundation
import Observation
import UIKit
import CadenceCore

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, @preconcurrency CPNowPlayingTemplateObserver {
    private var interfaceController: CPInterfaceController?
    private var isObserving = false

    private var rootTabBar: CPTabBarTemplate?
    private var mixesTemplate: CPListTemplate?
    private var radioTemplate: CPListTemplate?
    private var libraryTemplate: CPListTemplate?
    private var playlistsTemplate: CPListTemplate?
    private var albumsTemplate: CPListTemplate?

    private var lastUsesDiscoveryTabs: Bool?
    private var lastMixesSignature: String?
    private var lastRadioSignature: String?
    private var lastLibrarySignature: String?
    private var lastPlaylistsSignature: String?
    private var lastAlbumsSignature: String?
    private var lastNowPlayingSignature: String?

    private var artworkTasks: [UUID: Task<Void, Never>] = [:]
    private let thumbCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 120
        return cache
    }()

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        Task { @MainActor [weak self] in
            guard let self else { return }
            let nowPlaying = CPNowPlayingTemplate.shared
            nowPlaying.add(self)
            nowPlaying.isUpNextButtonEnabled = true
            nowPlaying.isAlbumArtistButtonEnabled = true
            self.configureNowPlayingButtons()

            let root = self.buildOrUpdateRootTabBar()
            try? await interfaceController.setRootTemplate(root, animated: true)

            self.isObserving = true
            self.scheduleStateObservation()

            if AppState.shared.account != nil && (AppState.shared.homeFeed == nil || AppState.shared.playlists.isEmpty) {
                await AppState.shared.refreshSessionAndHome()
                self.syncTemplatesInPlace()
                self.configureNowPlayingButtons()
            }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        isObserving = false
        cancelArtworkTasks()
        CPNowPlayingTemplate.shared.remove(self)
        self.interfaceController = nil
        self.rootTabBar = nil
        self.mixesTemplate = nil
        self.radioTemplate = nil
        self.libraryTemplate = nil
        self.playlistsTemplate = nil
        self.albumsTemplate = nil
        self.lastUsesDiscoveryTabs = nil
        self.lastMixesSignature = nil
        self.lastRadioSignature = nil
        self.lastLibrarySignature = nil
        self.lastPlaylistsSignature = nil
        self.lastAlbumsSignature = nil
        self.lastNowPlayingSignature = nil
    }

    @MainActor
    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        let upNext = AppState.shared.player.queue.upNextTracks
        let items: [CPListItem]
        if upNext.isEmpty {
            let empty = CPListItem(text: "No upcoming tracks", detailText: "Start a mix, playlist, or radio station")
            empty.isEnabled = false
            items = [empty]
        } else {
            items = upNext.enumerated().map { offset, track in
                let detail = track.reason ?? track.artist
                let item = makeListItem(title: track.title, detail: detail, artworkRaw: track.artworkURL)
                item.handler = { [weak self] _, completion in
                    Task { @MainActor [weak self] in
                        let targetIndex = AppState.shared.player.queue.currentIndex + 1 + offset
                        AppState.shared.player.jump(to: targetIndex)
                        self?.openNowPlaying()
                        completion()
                    }
                }
                return item
            }
        }

        let template = CPListTemplate(
            title: "Up Next",
            sections: [CPListSection(items: items)]
        )
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
    }

    @MainActor
    func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        guard let currentTrack = AppState.shared.player.queue.currentTrack else { return }
        Task { @MainActor [weak self] in
            guard let self, let interfaceController = self.interfaceController else { return }
            let resolved = await self.resolveAlbumOrArtistContext(for: currentTrack)
            let items: [CPListItem]
            if resolved.tracks.isEmpty {
                let empty = CPListItem(
                    text: currentTrack.album.isEmpty ? currentTrack.artist : currentTrack.album,
                    detailText: "No additional tracks available"
                )
                empty.isEnabled = false
                items = [empty]
            } else {
                items = resolved.tracks.enumerated().map { index, track in
                    let detail = track.album.isEmpty ? track.artist : "\(track.artist) · \(track.album)"
                    let item = self.makeListItem(title: track.title, detail: detail, artworkRaw: track.artworkURL)
                    item.isPlaying = (track.id == currentTrack.id)
                    item.handler = { [weak self] _, completion in
                        Task { @MainActor [weak self] in
                            AppState.shared.player.play(
                                tracks: resolved.tracks,
                                startAt: index,
                                contextTitle: resolved.title
                            )
                            self?.openNowPlaying()
                            completion()
                        }
                    }
                    return item
                }
            }

            let template = CPListTemplate(
                title: resolved.title,
                sections: [CPListSection(items: items)]
            )
            interfaceController.pushTemplate(template, animated: true, completion: nil)
        }
    }

    @MainActor
    private func resolveAlbumOrArtistContext(for track: Track) async -> (title: String, tracks: [Track]) {
        let primary = await AppState.shared.loadAlbumOrArtistTracks(for: track)
        if !primary.tracks.isEmpty {
            return primary
        }

        if let account = AppState.shared.account,
           AppState.shared.isDiscoveryCompanionActive,
           !account.isDemo {
            let query = track.album.isEmpty ? track.artist : "\(track.artist) \(track.album)"
            if let results = try? await AppState.shared.apiClient.search(account: account, query: query) {
                let combined = results.libraryTracks + results.discoveryTracks
                let artistTracks = combined.filter {
                    $0.artist.localizedCaseInsensitiveCompare(track.artist) == .orderedSame
                }
                if !artistTracks.isEmpty {
                    return (track.artist, artistTracks)
                }
                if !combined.isEmpty {
                    return (track.artist.isEmpty ? "Related Tracks" : track.artist, combined)
                }
            }
        }

        let localPool = AppState.shared.starredTracks + AppState.shared.player.queue.tracks
        var seen: Set<String> = []
        let localMatches = localPool.filter { candidate in
            guard seen.insert(candidate.id).inserted else { return false }
            if !track.album.isEmpty,
               candidate.album.localizedCaseInsensitiveCompare(track.album) == .orderedSame {
                return true
            }
            return !track.artist.isEmpty &&
                candidate.artist.localizedCaseInsensitiveCompare(track.artist) == .orderedSame
        }
        let fallbackTitle = !track.album.isEmpty ? track.album : (track.artist.isEmpty ? "Tracks" : track.artist)
        return (fallbackTitle, localMatches)
    }

    @MainActor
    private func scheduleStateObservation() {
        guard isObserving, interfaceController != nil else { return }
        withObservationTracking {
            _ = AppState.shared.account
            _ = AppState.shared.capabilities.discoveryEnabled
            _ = AppState.shared.capabilities.saveToLibraryEnabled
            _ = AppState.shared.homeFeed
            _ = AppState.shared.playlists
            _ = AppState.shared.albums
            _ = AppState.shared.starredTracks
            _ = AppState.shared.isLoadingHome
            _ = AppState.shared.isLoadingLibrary
            _ = AppState.shared.savingTrackIds
            _ = AppState.shared.player.queue
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isObserving, self.interfaceController != nil else { return }
                self.syncTemplatesInPlace()
                self.configureNowPlayingButtons()
                self.scheduleStateObservation()
            }
        }
    }

    @MainActor
    private func configureNowPlayingButtons() {
        guard let track = AppState.shared.player.queue.currentTrack else {
            if lastNowPlayingSignature != nil {
                CPNowPlayingTemplate.shared.updateNowPlayingButtons([])
                lastNowPlayingSignature = nil
            }
            CPNowPlayingTemplate.shared.isAlbumArtistButtonEnabled = false
            return
        }

        CPNowPlayingTemplate.shared.isAlbumArtistButtonEnabled = !(track.album.isEmpty && track.artist.isEmpty)
        let isSaving = AppState.shared.savingTrackIds.contains(track.id)
        let canSaveDiscovery = track.source == .discovery && AppState.shared.canSaveToLibrary
        let signature = "\(track.id)|\(track.isStarred)|\(track.inLibrary)|\(isSaving)|\(canSaveDiscovery)"
        guard signature != lastNowPlayingSignature else { return }
        lastNowPlayingSignature = signature

        var buttons: [CPNowPlayingButton] = []

        let likeSymbol = track.isStarred ? "heart.fill" : "heart"
        let likeImage = UIImage(systemName: likeSymbol) ?? UIImage()
        let likeButton = CPNowPlayingImageButton(image: likeImage) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let current = AppState.shared.player.queue.currentTrack else { return }
                await AppState.shared.toggleStar(current)
                self?.configureNowPlayingButtons()
            }
        }
        likeButton.accessibilityLabel = track.isStarred ? "Unlike song" : "Like song"
        buttons.append(likeButton)

        if canSaveDiscovery {
            let saveSymbol = track.inLibrary ? "checkmark.circle" : "plus.circle"
            let saveImage = UIImage(systemName: saveSymbol) ?? UIImage()
            let saveButton = CPNowPlayingImageButton(image: saveImage) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let current = AppState.shared.player.queue.currentTrack, !current.inLibrary else { return }
                    await AppState.shared.saveToLibrary(current, star: false)
                    self?.configureNowPlayingButtons()
                }
            }
            saveButton.isEnabled = !track.inLibrary && !isSaving
            saveButton.accessibilityLabel = track.inLibrary ? "Saved to Navidrome" : "Save to Navidrome"
            buttons.append(saveButton)
        }

        CPNowPlayingTemplate.shared.updateNowPlayingButtons(buttons)
    }

    @MainActor
    private func openNowPlaying() {
        guard let interfaceController else { return }
        configureNowPlayingButtons()
        if interfaceController.topTemplate === CPNowPlayingTemplate.shared {
            return
        }
        if interfaceController.templates.contains(where: { $0 === CPNowPlayingTemplate.shared }) {
            interfaceController.pop(to: CPNowPlayingTemplate.shared, animated: true, completion: nil)
        } else {
            interfaceController.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
        }
    }

    @MainActor
    private var usesDiscoveryTabs: Bool {
        guard AppState.shared.account != nil else {
            return AppState.shared.capabilities.discoveryEnabled
        }
        return AppState.shared.isDiscoveryCompanionActive
    }

    @MainActor
    private func buildOrUpdateRootTabBar() -> CPTabBarTemplate {
        let tabs = templatesForCurrentMode()
        lastUsesDiscoveryTabs = usesDiscoveryTabs
        if let rootTabBar {
            rootTabBar.updateTemplates(tabs)
            return rootTabBar
        }
        let tabBar = CPTabBarTemplate(templates: tabs)
        self.rootTabBar = tabBar
        return tabBar
    }

    @MainActor
    private func syncTemplatesInPlace() {
        let discovery = usesDiscoveryTabs
        if discovery {
            updateMixesTemplateIfNeeded()
            updateRadioTemplateIfNeeded()
            updateLibraryTemplateIfNeeded(discoveryMode: true)
        } else {
            updateLibraryTemplateIfNeeded(discoveryMode: false)
            updatePlaylistsTemplateIfNeeded()
            updateAlbumsTemplateIfNeeded()
        }

        if let rootTabBar, lastUsesDiscoveryTabs != discovery {
            lastUsesDiscoveryTabs = discovery
            rootTabBar.updateTemplates(templatesForCurrentMode())
        }
    }

    @MainActor
    private func templatesForCurrentMode() -> [CPTemplate] {
        if usesDiscoveryTabs {
            return [
                ensureMixesTemplate(),
                ensureRadioTemplate(),
                ensureLibraryTemplate(discoveryMode: true),
            ]
        }
        return [
            ensureLibraryTemplate(discoveryMode: false),
            ensurePlaylistsTemplate(),
            ensureAlbumsTemplate(),
        ]
    }

    @MainActor
    private func ensureMixesTemplate() -> CPListTemplate {
        if let mixesTemplate {
            updateMixesTemplateIfNeeded()
            return mixesTemplate
        }
        let template = CPListTemplate(title: "Mixes", sections: [])
        template.tabImage = UIImage(systemName: "sparkles")
        self.mixesTemplate = template
        updateMixesTemplateIfNeeded()
        return template
    }

    @MainActor
    private func ensureRadioTemplate() -> CPListTemplate {
        if let radioTemplate {
            updateRadioTemplateIfNeeded()
            return radioTemplate
        }
        let template = CPListTemplate(title: "Radio", sections: [])
        template.tabImage = UIImage(systemName: "dot.radiowaves.left.and.right")
        self.radioTemplate = template
        updateRadioTemplateIfNeeded()
        return template
    }

    @MainActor
    private func ensureLibraryTemplate(discoveryMode: Bool) -> CPListTemplate {
        if let libraryTemplate {
            updateLibraryTemplateIfNeeded(discoveryMode: discoveryMode)
            return libraryTemplate
        }
        let template = CPListTemplate(title: "Library", sections: [])
        template.tabImage = UIImage(systemName: "music.note.list")
        self.libraryTemplate = template
        updateLibraryTemplateIfNeeded(discoveryMode: discoveryMode)
        return template
    }

    @MainActor
    private func ensurePlaylistsTemplate() -> CPListTemplate {
        if let playlistsTemplate {
            updatePlaylistsTemplateIfNeeded()
            return playlistsTemplate
        }
        let template = CPListTemplate(title: "Playlists", sections: [])
        template.tabImage = UIImage(systemName: "list.bullet")
        self.playlistsTemplate = template
        updatePlaylistsTemplateIfNeeded()
        return template
    }

    @MainActor
    private func ensureAlbumsTemplate() -> CPListTemplate {
        if let albumsTemplate {
            updateAlbumsTemplateIfNeeded()
            return albumsTemplate
        }
        let template = CPListTemplate(title: "Albums", sections: [])
        template.tabImage = UIImage(systemName: "square.stack")
        self.albumsTemplate = template
        updateAlbumsTemplateIfNeeded()
        return template
    }

    @MainActor
    private func updateMixesTemplateIfNeeded() {
        guard let template = mixesTemplate else { return }
        let mixes = AppState.shared.homeFeed?.madeForYou ?? (AppState.shared.account?.isDemo == true ? DemoCatalog.homeFeed.madeForYou : [])
        let signature = "\(AppState.shared.account?.serverURL ?? "none")|\(AppState.shared.isLoadingHome)|" +
            mixes.map { "\($0.id):\($0.title):\($0.trackCount):\($0.artworkURLs.first ?? "")" }.joined(separator: ",")
        guard signature != lastMixesSignature else { return }
        lastMixesSignature = signature

        let items: [CPListItem]
        if mixes.isEmpty {
            let statusText = AppState.shared.account == nil
                ? "Sign in on iPhone first"
                : (AppState.shared.isLoadingHome ? "Loading personalized mixes..." : "No mixes available yet")
            let statusItem = CPListItem(text: statusText, detailText: "Connect in the Cadence iOS app")
            statusItem.isEnabled = false
            items = [statusItem]
        } else {
            items = mixes.map { mix in
                let item = makeListItem(
                    title: mix.title,
                    detail: mix.subtitle,
                    artworkRaw: mix.artworkURLs.first
                )
                item.handler = { [weak self] _, completion in
                    Task { @MainActor [weak self] in
                        await AppState.shared.playMixImmediately(mix)
                        self?.openNowPlaying()
                        completion()
                    }
                }
                return item
            }
        }
        template.updateSections([CPListSection(items: items)])
    }

    @MainActor
    private func updateRadioTemplateIfNeeded() {
        guard let template = radioTemplate else { return }
        let signedIn = AppState.shared.account != nil
        let signature = "\(signedIn)|\(AppState.shared.capabilities.discoveryEnabled)"
        guard signature != lastRadioSignature else { return }
        lastRadioSignature = signature

        let presets: [(title: String, detail: String, mood: String, mode: RadioMode)] = [
            ("Personal Radio", "Favorites mixed with fresh discoveries", "All", .balanced),
            ("Chill Radio", "Smooth, late-night & chill rotation", "Chill", .balanced),
            ("Energize Radio", "Upbeat & high-energy rotation", "Energize", .balanced),
            ("Discover Radio", "New music outside your library", "Discover", .discover),
        ]

        let items: [CPListItem] = presets.map { preset in
            let item = CPListItem(text: preset.title, detailText: preset.detail)
            item.handler = { [weak self] _, completion in
                Task { @MainActor [weak self] in
                    await AppState.shared.startMoodRadio(mood: preset.mood, mode: preset.mode)
                    self?.openNowPlaying()
                    completion()
                }
            }
            return item
        }
        template.updateSections([CPListSection(items: items)])
    }

    @MainActor
    private func updateLibraryTemplateIfNeeded(discoveryMode: Bool) {
        guard let template = libraryTemplate else { return }
        let maxItems = max(12, min(24, CPListTemplate.maximumItemCount))
        let starred = AppState.shared.starredTracks
        let playlists = Array(AppState.shared.playlists.prefix(maxItems))
        let albums = Array(AppState.shared.albums.prefix(maxItems))
        let recentAlbums = Array((AppState.shared.homeFeed?.listenAgain ?? []).prefix(maxItems))
        let signature = "\(discoveryMode)|\(AppState.shared.account?.serverURL ?? "none")|\(AppState.shared.isLoadingLibrary)|" +
            "\(starred.count):\(starred.first?.artworkURL ?? "")|" +
            playlists.map(\.id).joined(separator: ",") + "|" +
            albums.map(\.id).joined(separator: ",") + "|" +
            recentAlbums.map(\.id).joined(separator: ",")
        guard signature != lastLibrarySignature else { return }
        lastLibrarySignature = signature

        var sections: [CPListSection] = []

        if !starred.isEmpty {
            let likedItem = makeListItem(
                title: "Liked Songs",
                detail: "\(starred.count) tracks",
                artworkRaw: starred.first?.artworkURL
            )
            likedItem.handler = { [weak self] _, completion in
                Task { @MainActor [weak self] in
                    AppState.shared.player.play(tracks: AppState.shared.starredTracks, startAt: 0, contextTitle: "Liked Songs")
                    self?.openNowPlaying()
                    completion()
                }
            }
            sections.append(CPListSection(items: [likedItem], header: "Favorites", sectionIndexTitle: nil))
        }

        if !discoveryMode && !recentAlbums.isEmpty {
            let recentItems = recentAlbums.prefix(12).map { album in
                makeAlbumListItem(album)
            }
            sections.append(CPListSection(items: recentItems, header: "Listen Again", sectionIndexTitle: nil))
        }

        if discoveryMode {
            if !playlists.isEmpty {
                let playlistItems = playlists.prefix(12).map { playlist in
                    makePlaylistListItem(playlist)
                }
                sections.append(CPListSection(items: playlistItems, header: "Playlists", sectionIndexTitle: nil))
            }

            if !albums.isEmpty {
                let albumItems = albums.prefix(12).map { album in
                    makeAlbumListItem(album)
                }
                sections.append(CPListSection(items: albumItems, header: "Albums", sectionIndexTitle: nil))
            }
        }

        if sections.isEmpty {
            let title = AppState.shared.account == nil
                ? "Sign in on iPhone first"
                : (AppState.shared.isLoadingLibrary ? "Loading library..." : "No library items yet")
            let emptyItem = CPListItem(
                text: title,
                detailText: "Connect your Navidrome server in the Cadence iOS app"
            )
            emptyItem.isEnabled = false
            sections.append(CPListSection(items: [emptyItem]))
        }

        template.updateSections(sections)
    }

    @MainActor
    private func updatePlaylistsTemplateIfNeeded() {
        guard let template = playlistsTemplate else { return }
        let maxItems = max(12, min(40, CPListTemplate.maximumItemCount))
        let playlists = Array(AppState.shared.playlists.prefix(maxItems))
        let signature = "\(AppState.shared.account?.serverURL ?? "none")|\(AppState.shared.isLoadingLibrary)|" +
            playlists.map { "\($0.id):\($0.songCount):\($0.artworkURL ?? "")" }.joined(separator: ",")
        guard signature != lastPlaylistsSignature else { return }
        lastPlaylistsSignature = signature

        let items: [CPListItem]
        if playlists.isEmpty {
            let title = AppState.shared.account == nil
                ? "Sign in on iPhone first"
                : (AppState.shared.isLoadingLibrary ? "Loading playlists..." : "No playlists found")
            let emptyItem = CPListItem(text: title, detailText: "Create playlists in Navidrome to see them here")
            emptyItem.isEnabled = false
            items = [emptyItem]
        } else {
            items = playlists.map { makePlaylistListItem($0) }
        }
        template.updateSections([CPListSection(items: items)])
    }

    @MainActor
    private func updateAlbumsTemplateIfNeeded() {
        guard let template = albumsTemplate else { return }
        let maxItems = max(12, min(40, CPListTemplate.maximumItemCount))
        let albums = Array(AppState.shared.albums.prefix(maxItems))
        let signature = "\(AppState.shared.account?.serverURL ?? "none")|\(AppState.shared.isLoadingLibrary)|" +
            albums.map { "\($0.id):\($0.artworkURL ?? "")" }.joined(separator: ",")
        guard signature != lastAlbumsSignature else { return }
        lastAlbumsSignature = signature

        let items: [CPListItem]
        if albums.isEmpty {
            let title = AppState.shared.account == nil
                ? "Sign in on iPhone first"
                : (AppState.shared.isLoadingLibrary ? "Loading albums..." : "No albums found")
            let emptyItem = CPListItem(text: title, detailText: "Connect your Navidrome server in the Cadence iOS app")
            emptyItem.isEnabled = false
            items = [emptyItem]
        } else {
            items = albums.map { makeAlbumListItem($0) }
        }
        template.updateSections([CPListSection(items: items)])
    }

    @MainActor
    private func makePlaylistListItem(_ playlist: PlaylistSummary) -> CPListItem {
        let item = makeListItem(
            title: playlist.name,
            detail: "\(playlist.songCount) tracks",
            artworkRaw: playlist.artworkURL
        )
        item.handler = { [weak self] _, completion in
            Task { @MainActor [weak self] in
                let tracks = await AppState.shared.loadPlaylistTracks(playlistId: playlist.id)
                if !tracks.isEmpty {
                    AppState.shared.player.play(tracks: tracks, startAt: 0, contextTitle: playlist.name)
                    self?.openNowPlaying()
                }
                completion()
            }
        }
        return item
    }

    @MainActor
    private func makeAlbumListItem(_ album: AlbumCard) -> CPListItem {
        let item = makeListItem(
            title: album.title,
            detail: album.artist,
            artworkRaw: album.artworkURL
        )
        item.handler = { [weak self] _, completion in
            Task { @MainActor [weak self] in
                let tracks = await AppState.shared.loadAlbumTracks(albumId: album.id)
                if !tracks.isEmpty {
                    AppState.shared.player.play(tracks: tracks, startAt: 0, contextTitle: album.title)
                    self?.openNowPlaying()
                }
                completion()
            }
        }
        return item
    }

    @MainActor
    private func makeListItem(title: String, detail: String?, artworkRaw: String?) -> CPListItem {
        guard let url = AppState.shared.artworkURL(for: artworkRaw) else {
            return CPListItem(text: title, detailText: detail)
        }
        if let cachedThumb = thumbCache.object(forKey: url as NSURL) {
            return CPListItem(text: title, detailText: detail, image: cachedThumb)
        }

        let item = CPListItem(text: title, detailText: detail)
        let maxSize = CPListItem.maximumImageSize
        let targetSize = (maxSize.width > 0 && maxSize.height > 0) ? maxSize : CGSize(width: 90, height: 90)

        let taskId = UUID()
        let task = Task { @MainActor [weak self, weak item] in
            defer { self?.artworkTasks.removeValue(forKey: taskId) }
            guard let self, let item, !Task.isCancelled else { return }
            let sourceImage: UIImage?
            if let cached = CadenceImageCache.shared.cachedImage(for: url) {
                sourceImage = cached
            } else {
                sourceImage = await CadenceImageCache.shared.image(for: url)
            }
            guard !Task.isCancelled, let sourceImage else { return }
            let thumbnail = await sourceImage.byPreparingThumbnail(ofSize: targetSize) ?? sourceImage
            guard !Task.isCancelled else { return }
            self.thumbCache.setObject(thumbnail, forKey: url as NSURL)
            item.setImage(thumbnail)
        }
        artworkTasks[taskId] = task
        return item
    }

    @MainActor
    private func cancelArtworkTasks() {
        for task in artworkTasks.values {
            task.cancel()
        }
        artworkTasks.removeAll()
    }
}
