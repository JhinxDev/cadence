import CadenceCore
import CarPlay
import Observation
import UIKit

/// The car screen. It reads the same models as the phone and updates its lists in place.
@MainActor
final class CarPlayController: NSObject, @preconcurrency CPNowPlayingTemplateObserver {
    private enum Layout { case signedOut, companion, direct }

    /// Rows of one section.
    private struct Block {
        var header: String?
        let items: [CPListItem]
    }

    private static let radioMoods = ["Chill", "Energize", "Focus", "Late Night", "Workout"]
    /// CarPlay takes five screens on top of each other and no more.
    private static let maxDepth = 5

    private let interface: CPInterfaceController
    private let app = AppModel.shared
    private var isActive = false
    private var layout: Layout?
    private var homeTab: CPListTemplate?
    private var discoverTab: CPListTemplate?
    private var libraryTab: CPListTemplate?
    private var buttonState = ""
    /// Song rows on any list, so that the playing mark can move without drawing a list again.
    private let songItems = NSHashTable<CPListItem>.weakObjects()
    private var playingId: String?

    init(interface: CPInterfaceController) {
        self.interface = interface
        super.init()
    }

    func start() {
        // Also the whole launch when the phone app was never opened.
        app.start()
        isActive = true
        CPNowPlayingTemplate.shared.add(self)
        CPNowPlayingTemplate.shared.upNextTitle = "Up Next"
        followPlayingSong()
        followLayout()
        followNowPlaying()
        Task {
            await app.refresh()
            await app.discover.load()
        }
    }

    func stop() {
        isActive = false
        CPNowPlayingTemplate.shared.remove(self)
    }

    /// Draws a list, and again when anything it read has changed, for as long as the list lives.
    private func follow(
        _ template: CPListTemplate, _ draw: @escaping @MainActor (CarPlayController, CPListTemplate) -> Void
    ) {
        guard isActive else { return }
        withObservationTracking {
            draw(self, template)
        } onChange: { [weak self, weak template] in
            Task { @MainActor [weak self, weak template] in
                guard let self, let template else { return }
                self.follow(template, draw)
            }
        }
    }

    private func followLayout() {
        guard isActive else { return }
        let wanted: Layout = withObservationTracking {
            app.services.account == nil ? .signedOut : app.services.isCompanion ? .companion : .direct
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followLayout() }
        }
        guard wanted != layout else { return }
        layout = wanted
        setRoot(wanted)
    }

    private func followNowPlaying() {
        guard isActive else { return }
        withObservationTracking {
            drawNowPlaying()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followNowPlaying() }
        }
    }

    private func followPlayingSong() {
        guard isActive else { return }
        playingId = withObservationTracking {
            app.currentTrackId
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followPlayingSong() }
        }
        for item in songItems.allObjects {
            item.isPlaying = item.userInfo as? String == playingId
        }
    }

    private func setRoot(_ layout: Layout) {
        homeTab = nil
        discoverTab = nil
        libraryTab = nil
        buttonState = ""

        let root: CPTemplate
        switch layout {
        case .signedOut:
            let list = CPListTemplate(title: "Cadence", sections: [])
            list.emptyViewTitleVariants = ["Sign in on your iPhone"]
            list.emptyViewSubtitleVariants = ["Open Cadence on your iPhone and sign in to your server."]
            root = list
        case .companion, .direct:
            let home = tab("Home", "house.fill")
            let library = tab("Library", "square.stack.fill")
            homeTab = home
            libraryTab = library
            if layout == .companion {
                let discover = tab("Discover", "sparkles")
                discoverTab = discover
                root = CPTabBarTemplate(templates: [home, discover, library])
                follow(discover) { $0.drawDiscover($1) }
            } else {
                // A plain music server is a library first.
                root = CPTabBarTemplate(templates: [library, home])
            }
            follow(home) { $0.drawHome($1) }
            follow(library) { $0.drawLibrary($1) }
        }
        // Every navigation call gets a completion: without one, CarPlay throws when a step fails.
        interface.setRootTemplate(root, animated: false) { _, _ in }
    }

    private func tab(_ title: String, _ symbol: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.tabTitle = title
        template.tabImage = UIImage(systemName: symbol)
        return template
    }

    /// Keeps within what the car allows, and changes the list in place.
    private func fill(_ template: CPListTemplate, _ blocks: [Block]) {
        var room = CPListTemplate.maximumItemCount
        var sections: [CPListSection] = []
        for block in blocks.prefix(CPListTemplate.maximumSectionCount) where room > 0 && !block.items.isEmpty {
            let items = Array(block.items.prefix(room))
            room -= items.count
            sections.append(CPListSection(items: items, header: block.header, sectionIndexTitle: nil))
        }
        template.updateSections(sections)
    }

    // MARK: - Tabs

    private func drawHome(_ template: CPListTemplate) {
        let feed = app.home.feed
        var blocks: [Block] = []

        let sync = app.services.stateSync
        if let offer = sync.offer, offer.queue.indices.contains(offer.index) {
            let track = offer.queue[offer.index]
            let item = row("Continue from \(offer.deviceName)", "\(track.title), \(track.artist)") { [weak self] in
                sync.acceptOffer()
                self?.showNowPlaying()
            }
            setCover(item, track.artworkURL, trackId: track.id)
            blocks.append(Block(items: [item]))
        }

        if let feed {
            blocks.append(Block(header: "Shortcuts", items: feed.speedDial.prefix(6).map { shortcut($0) }))
            blocks.append(Block(
                header: "New music for you",
                items: feed.madeForYou.filter(\.isDiscovery).prefix(4).map { mixRow($0) }
            ))
            let picks = app.actions.shown(feed.quickPicks)
            blocks.append(Block(header: "Quick picks", items: songRows(picks)))
        }
        if !app.isOnline, !blocks.isEmpty {
            blocks[0].header = "You're offline"
        }
        template.emptyViewTitleVariants = [emptyTitle(
            isLoading: app.home.isLoading, problem: app.home.problem, none: "Nothing here yet"
        )]
        fill(template, blocks)
    }

    private func drawDiscover(_ template: CPListTemplate) {
        let mixes = app.discover.feed?.madeForYou ?? app.home.feed?.madeForYou ?? []
        let radioRows = Self.radioMoods.map { mood in
            let item = row("\(mood) radio", nil) { [weak self] in self?.startRadio(mood) }
            item.setImage(UIImage(systemName: "dot.radiowaves.left.and.right"))
            return item
        }
        fill(template, [
            Block(header: "New music for you", items: mixes.filter(\.isDiscovery).map { mixRow($0) }),
            Block(header: "Mixes", items: mixes.filter { !$0.isDiscovery }.map { mixRow($0) }),
            Block(header: "Radio", items: radioRows),
        ])
    }

    private func drawLibrary(_ template: CPListTemplate) {
        let entries: [(String, String, () -> Void)] = [
            ("Liked", "heart.fill", { [weak self] in self?.openLiked() }),
            ("Playlists", "music.note.list", { [weak self] in self?.openPlaylists() }),
            ("Albums", "square.stack", { [weak self] in self?.openAlbums() }),
            ("Artists", "music.mic", { [weak self] in self?.openArtists() }),
            ("Downloads", "arrow.down.circle", { [weak self] in self?.openDownloads() }),
        ]
        let items = entries.map { title, symbol, action in
            let item = row(title, nil, opens: true, action: action)
            item.setImage(UIImage(systemName: symbol))
            return item
        }
        fill(template, [Block(header: app.isOnline ? nil : "You're offline", items: items)])
    }

    private func emptyTitle(isLoading: Bool, problem: String?, none: String) -> String {
        if isLoading { return "Loading" }
        if !app.isOnline { return "You're offline" }
        return problem ?? none
    }

    // MARK: - Rows

    private func row(
        _ title: String, _ detail: String?, opens: Bool = false, action: @escaping () -> Void
    ) -> CPListItem {
        let item = CPListItem(text: title, detailText: detail)
        if opens { item.accessoryType = .disclosureIndicator }
        item.handler = { _, done in
            action()
            done()
        }
        return item
    }

    private func setCover(_ item: CPListItem, _ raw: String?, trackId: String? = nil) {
        item.setImage(UIImage(systemName: "music.note"))
        let scale = interface.carTraitCollection.displayScale
        let pixels = Int(CPListItem.maximumImageSize.width * max(scale, 1))
        let local = trackId.flatMap { app.services.downloads.localArtworkURL(for: $0) }
            .map { ArtworkLoader.Source(file: $0, pixels: pixels) }
        guard let source = local ?? app.artwork.source(raw, services: app.services, pixels: pixels) else { return }
        if let image = app.artwork.cached(source) {
            item.setImage(image)
            return
        }
        Task {
            if let image = await app.artwork.image(source) {
                item.setImage(image)
            }
        }
    }

    /// `play` replaces what a tap does; it gets the place of the song in the list.
    private func songRows(
        _ tracks: [Track], context: PlaybackContext = .tracks, play: ((Int) -> Void)? = nil
    ) -> [CPListItem] {
        tracks.prefix(CPListTemplate.maximumItemCount).enumerated().map { index, track in
            let item = row(track.title, track.artist) { [weak self] in
                if let play {
                    play(index)
                } else {
                    self?.app.actions.play(tracks, startAt: index, context: context)
                }
                self?.showNowPlaying()
            }
            item.userInfo = track.id
            item.isPlaying = track.id == playingId
            songItems.add(item)
            setCover(item, track.artworkURL, trackId: track.id)
            return item
        }
    }

    private func actionRow(
        _ title: String, _ symbol: String, detail: String? = nil, action: @escaping () -> Void
    ) -> CPListItem {
        let item = row(title, detail, action: action)
        item.setImage(UIImage(systemName: symbol))
        return item
    }

    /// Play and Shuffle for a list of songs.
    private func playRows(_ tracks: [Track], context: PlaybackContext) -> [CPListItem] {
        [
            actionRow("Play", "play.fill") { [weak self] in
                self?.app.actions.play(tracks, startAt: 0, context: context)
                self?.showNowPlaying()
            },
            actionRow("Shuffle", "shuffle") { [weak self] in
                self?.app.actions.play(tracks, context: context, shuffled: true)
                self?.showNowPlaying()
            },
        ]
    }

    /// A list of songs with Play and Shuffle on top.
    private func songBlocks(_ tracks: [Track], context: PlaybackContext) -> [Block] {
        guard !tracks.isEmpty else { return [] }
        return [
            Block(items: playRows(tracks, context: context)),
            Block(header: "Songs", items: songRows(tracks, context: context)),
        ]
    }

    private func mixRow(_ mix: MixCard) -> CPListItem {
        let item = row(mix.title, mix.subtitle, opens: true) { [weak self] in
            self?.openMix(mix.id, title: mix.title)
        }
        setCover(item, mix.artworkURLs.first)
        return item
    }

    private func albumRow(_ album: AlbumCard) -> CPListItem {
        let item = row(album.title, album.artist, opens: true) { [weak self] in
            self?.openAlbum(album.id, title: album.title)
        }
        setCover(item, album.artworkURL)
        return item
    }

    private func shortcut(_ entry: SpeedDialItem) -> CPListItem {
        let opens = entry.kind != "track"
        let item = row(entry.title, entry.subtitle, opens: opens) { [weak self] in
            guard let self else { return }
            switch entry.kind {
            case "album":
                self.openAlbum(entry.targetId, title: entry.title)
            case "playlist":
                self.openPlaylist(entry.targetId, title: entry.title)
            case "mix":
                self.openMix(entry.targetId, title: entry.title)
            default:
                self.app.actions.play(entry.tracks, startAt: 0)
                self.showNowPlaying()
            }
        }
        setCover(item, entry.artworkURL, trackId: opens ? nil : entry.targetId)
        return item
    }

    // MARK: - Pushed lists

    private func push(_ title: String, empty: String, load: @escaping () async throws -> [Block]) {
        let template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = ["Loading"]
        show(template)
        Task {
            do {
                let blocks = try await load()
                template.emptyViewTitleVariants = [empty]
                fill(template, blocks)
            } catch {
                template.emptyViewTitleVariants = [app.isOnline ? "Couldn't load" : "You're offline"]
                template.emptyViewSubtitleVariants = [error.readableMessage]
                template.updateSections([])
            }
        }
    }

    /// A list that follows what it shows.
    private func pushLive(_ title: String, _ draw: @escaping @MainActor (CarPlayController, CPListTemplate) -> Void) {
        let template = CPListTemplate(title: title, sections: [])
        show(template)
        follow(template, draw)
    }

    private func openLiked() {
        pushLive("Liked") { $0.drawLiked($1) }
        Task { await app.library.loadLiked() }
    }

    private func drawLiked(_ template: CPListTemplate) {
        let library = app.library
        let albums = library.likedAlbums
        let songs = app.actions.shown(library.liked)
        let context = PlaybackContext.playlist("Liked songs", id: "liked")
        template.emptyViewTitleVariants = [emptyTitle(
            isLoading: !library.hasLoadedLikes && library.problem == nil,
            problem: library.hasLoadedLikes ? nil : library.problem, none: "Nothing liked yet"
        )]
        // Only a few albums up here, so that the songs stay within what the car shows.
        var albumRows = albums.prefix(albums.count > 4 ? 3 : 4).map { albumRow($0) }
        if albums.count > 4 {
            albumRows.append(row("All liked albums", nil, opens: true) { [weak self] in
                self?.pushLive("Liked albums") { controller, list in
                    list.emptyViewTitleVariants = ["No liked albums yet"]
                    let rows = controller.app.library.likedAlbums.map { controller.albumRow($0) }
                    controller.fill(list, [Block(items: rows)])
                }
            })
        }
        fill(template, [
            Block(items: songs.isEmpty ? [] : playRows(songs, context: context)),
            Block(header: "Albums", items: albumRows),
            Block(header: "Songs", items: songRows(songs, context: context)),
        ])
    }

    private func openDownloads() {
        push("Downloads", empty: "No downloads") { [weak self] in
            guard let self else { return [] }
            let tracks = self.app.services.downloads.tracks.values.map(\.track)
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return self.songBlocks(tracks, context: .playlist("Downloads", id: "downloads"))
        }
    }

    private func openPlaylists() {
        pushLive("Playlists") { controller, list in
            list.emptyViewTitleVariants = [controller.app.library.hasLoadedOverview ? "No playlists yet" : "Loading"]
            // Newest change first, as they come from the server.
            let items = controller.app.library.playlists.map { playlist in
                let item = controller.row(playlist.name, Format.songs(playlist.songCount), opens: true) {
                    [weak controller] in controller?.openPlaylist(playlist.id, title: playlist.name)
                }
                controller.setCover(item, playlist.artworkURL)
                return item
            }
            controller.fill(list, [Block(items: items)])
        }
        Task { await app.library.loadPlaylists() }
    }

    private func openPlaylist(_ id: String, title: String) {
        push(title, empty: "This playlist is empty") { [weak self] in
            guard let self, let music = self.app.services.musicService else { return [] }
            let tracks = try await music.playlistTracks(id: id)
            return self.songBlocks(tracks, context: .playlist(title, id: id))
        }
    }

    private func openAlbums() {
        push("Albums", empty: "No albums yet") { [weak self] in
            guard let self, let account = self.app.services.account else { return [] }
            let page = try await self.app.services.subsonic.fetchAlbums(
                account: account, sort: .name, offset: 0, size: min(CPListTemplate.maximumItemCount, 500)
            )
            return [Block(items: page.items.map { self.albumRow($0) })]
        }
    }

    private func openAlbum(_ id: String, title: String) {
        push(title, empty: "Album not available") { [weak self] in
            guard let self, let music = self.app.services.musicService,
                  let album = try await music.albumDetail(id: id) else { return [] }
            return self.songBlocks(album.tracks, context: .album(album.title, id: album.id))
        }
    }

    private func openArtists() {
        push("Artists", empty: "No artists yet") { [weak self] in
            guard let self, let account = self.app.services.account else { return [] }
            let page = try await self.app.services.subsonic.fetchArtists(
                account: account, sort: .name, offset: 0, size: CPListTemplate.maximumItemCount
            )
            let items = page.items.map { artist in
                let item = self.row(artist.name, nil, opens: true) { [weak self] in
                    self?.openArtist(artist.name)
                }
                self.setCover(item, artist.artworkURL)
                return item
            }
            return [Block(items: items)]
        }
    }

    private func openArtist(_ name: String) {
        app.artistSongs.load(name)
        pushLive(name) { $0.drawArtist(name, $1) }
    }

    /// Every song of one artist, growing while the rest is read.
    private func drawArtist(_ name: String, _ template: CPListTemplate) {
        let listing = app.artistSongs.listings[name]
        let songs = app.artistSongs.songs(name)
        template.emptyViewTitleVariants = [emptyTitle(
            isLoading: listing?.isLoading ?? false, problem: listing?.problem, none: "No songs"
        )]
        var top: [CPListItem] = []
        if !songs.isEmpty {
            top.append(actionRow("Play all", "play.fill", detail: Format.songs(songs.count)) { [weak self] in
                self?.app.artistSongs.play(name, songs: songs)
                self?.showNowPlaying()
            })
            top.append(actionRow("Shuffle", "shuffle") { [weak self] in
                self?.app.artistSongs.play(name, songs: songs, shuffled: true)
                self?.showNowPlaying()
            })
        }
        top.append(actionRow("Radio", "dot.radiowaves.left.and.right") { [weak self] in
            self?.startRadio(artist: name)
        })
        let rows = songRows(songs) { [weak self] index in
            self?.app.artistSongs.play(name, songs: songs, startAt: index)
        }
        fill(template, [Block(items: top), Block(header: "Songs", items: rows)])
    }

    private func openMix(_ id: String, title: String) {
        push(title, empty: "This mix is empty") { [weak self] in
            guard let self, let account = self.app.services.account else { return [] }
            let tracks: [Track]
            if self.app.services.isCompanion {
                tracks = try await self.app.services.api.fetchMix(
                    account: account, mixId: id, mode: self.app.radioMode
                ).tracks
            } else {
                tracks = try await self.app.services.subsonic.fetchStandaloneMixTracks(
                    account: account, mixId: id, mode: self.app.radioMode, starredFallback: self.app.library.liked
                )
            }
            return self.songBlocks(self.app.actions.shown(tracks), context: .mix(title, id: id))
        }
    }

    private func startRadio(_ mood: String) {
        Task {
            radioStarted(
                await app.services.radio.startMoodRadio(mood, mode: app.radioMode, title: "\(mood) radio")
            )
        }
    }

    private func startRadio(artist: String) {
        Task {
            radioStarted(
                await app.services.radio.startArtistRadio(artist, mode: app.radioMode, title: "\(artist) radio")
            )
        }
    }

    private func radioStarted(_ started: Bool) {
        // The car may have been left while the radio was fetched.
        guard isActive else { return }
        if started {
            showNowPlaying()
        } else if let problem = app.services.radio.lastError {
            alert(problem)
        }
    }

    private func alert(_ text: String) {
        guard interface.presentedTemplate == nil else { return }
        let ok = CPAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.interface.dismissTemplate(animated: true) { _, _ in }
        }
        interface.presentTemplate(CPAlertTemplate(titleVariants: [text], actions: [ok]), animated: true) { _, _ in }
    }

    /// Pushes, replacing the top screen when the car is already as deep as it goes.
    private func show(_ template: CPTemplate) {
        guard interface.templates.count >= Self.maxDepth else {
            interface.pushTemplate(template, animated: true) { _, _ in }
            return
        }
        // Pushing before the pop has finished would still be one screen too many.
        interface.popTemplate(animated: false) { [weak self] _, _ in
            Task { @MainActor in self?.interface.pushTemplate(template, animated: true) { _, _ in } }
        }
    }

    private func showNowPlaying() {
        let nowPlaying = CPNowPlayingTemplate.shared
        guard interface.topTemplate !== nowPlaying else { return }
        if interface.templates.contains(where: { $0 === nowPlaying }) {
            interface.pop(to: nowPlaying, animated: true) { _, _ in }
        } else {
            show(nowPlaying)
        }
    }

    // MARK: - Now Playing

    private func drawNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        let player = app.services.player
        let track = player.currentTrack.map { app.actions.current($0) }
        template.isUpNextButtonEnabled = !player.queue.upNext.isEmpty
        template.isAlbumArtistButtonEnabled = track?.albumId?.isEmpty == false

        let canSave = app.services.canSave
        let isSaved = track.map { app.actions.isInLibrary($0) } ?? false
        let state = "\(track?.id ?? "") \(track?.isStarred ?? false) \(canSave) \(isSaved)"
        guard state != buttonState else { return }
        buttonState = state

        guard let track else {
            template.updateNowPlayingButtons([])
            return
        }
        var buttons: [CPNowPlayingButton] = []
        buttons.append(imageButton(track.isStarred ? "heart.fill" : "heart") { [weak self] in
            Task { await self?.app.actions.toggleLike(track) }
        })
        if canSave {
            buttons.append(imageButton(isSaved ? "checkmark.circle.fill" : "plus.circle") { [weak self] in
                guard !isSaved else { return }
                Task { await self?.app.actions.save([track]) }
            })
        }
        buttons.append(CPNowPlayingShuffleButton { _ in player.toggleShuffle() })
        buttons.append(CPNowPlayingRepeatButton { _ in player.cycleRepeatMode() })
        template.updateNowPlayingButtons(buttons)
    }

    private func imageButton(_ symbol: String, action: @escaping () -> Void) -> CPNowPlayingImageButton {
        CPNowPlayingImageButton(image: UIImage(systemName: symbol) ?? UIImage()) { _ in action() }
    }

    private func upNextBlocks() -> [Block] {
        let player = app.services.player
        let items = player.queue.upNext.prefix(CPListTemplate.maximumItemCount).map { entry in
            // By entry, so the tapped one plays even when a song is in the queue twice.
            let item = row(entry.track.title, entry.track.artist) { [weak self] in
                player.jump(toEntryId: entry.id)
                self?.interface.popTemplate(animated: true) { _, _ in }
            }
            setCover(item, entry.track.artworkURL, trackId: entry.track.id)
            return item
        }
        return [Block(items: items)]
    }

    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        pushLive("Up Next") { controller, list in
            list.emptyViewTitleVariants = ["Nothing is queued"]
            controller.fill(list, controller.upNextBlocks())
        }
    }

    func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        guard let track = app.services.player.currentTrack, let albumId = track.albumId else { return }
        openAlbum(albumId, title: track.album)
    }
}
