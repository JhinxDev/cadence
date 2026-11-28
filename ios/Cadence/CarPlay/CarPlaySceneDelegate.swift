import CarPlay
import Foundation
import UIKit
import CadenceCore

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPNowPlayingTemplateObserver {
    private var interfaceController: CPInterfaceController?
    private var refreshTask: Task<Void, Never>?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        Task { @MainActor in
            let nowPlaying = CPNowPlayingTemplate.shared
            nowPlaying.add(self)
            nowPlaying.isUpNextButtonEnabled = true
            nowPlaying.isAlbumArtistButtonEnabled = true
            configureNowPlayingButtons()

            if AppState.shared.homeFeed == nil && AppState.shared.account != nil {
                await AppState.shared.refreshSessionAndHome()
            }

            let root = buildRootTabBar()
            try? await interfaceController.setRootTemplate(root, animated: true)

            // Periodically refresh templates if library or feed finishes loading right after connect
            refreshTask?.cancel()
            refreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, self.interfaceController != nil else { return }
                let updated = self.buildRootTabBar()
                try? await self.interfaceController?.setRootTemplate(updated, animated: false)
            }
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController
    ) {
        refreshTask?.cancel()
        refreshTask = nil
        CPNowPlayingTemplate.shared.remove(self)
        self.interfaceController = nil
    }

    @MainActor
    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        let upNext = AppState.shared.player.queue.upNextTracks
        let items: [CPListItem] = upNext.enumerated().map { offset, track in
            let detail = track.reason ?? track.artist
            let item = CPListItem(text: track.title, detailText: detail)
            item.handler = { _, completion in
                Task { @MainActor in
                    let targetIndex = AppState.shared.player.queue.currentIndex + 1 + offset
                    AppState.shared.player.jump(to: targetIndex)
                    completion()
                }
            }
            return item
        }
        let template = CPListTemplate(
            title: "Up Next",
            sections: [CPListSection(items: items)]
        )
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
    }

    @MainActor
    private func configureNowPlayingButtons() {
        let likeImage = UIImage(systemName: "heart.fill") ?? UIImage()
        let likeButton = CPNowPlayingImageButton(image: likeImage) { _ in
            Task { @MainActor in
                if let current = AppState.shared.player.queue.currentTrack {
                    await AppState.shared.toggleStar(current)
                }
            }
        }
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([likeButton])
    }

    @MainActor
    private func openNowPlaying() {
        guard let interfaceController else { return }
        configureNowPlayingButtons()
        if !(interfaceController.topTemplate is CPNowPlayingTemplate) {
            interfaceController.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
        }
    }

    @MainActor
    private func buildRootTabBar() -> CPTabBarTemplate {
        let mixesTab = buildMixesTab()
        let radioTab = buildRadioTab()
        let libraryTab = buildLibraryTab()
        return CPTabBarTemplate(templates: [mixesTab, radioTab, libraryTab])
    }

    @MainActor
    private func buildMixesTab() -> CPListTemplate {
        let mixes = AppState.shared.homeFeed?.madeForYou ?? [
            MixCard(id: "supermix", title: "My Supermix", subtitle: "Your heavy rotation blended with fresh finds", accentHex: "#FF3B5C", trackCount: 25),
            MixCard(id: "discover-mix", title: "Discover Mix", subtitle: "New artists & tracks tailored to your taste", accentHex: "#7C5CFF", trackCount: 25),
            MixCard(id: "replay-mix", title: "Replay Mix", subtitle: "The songs and albums you keep coming back to", accentHex: "#F59E0B", trackCount: 25),
            MixCard(id: "new-releases", title: "New Release Mix", subtitle: "Recent drops from artists in your orbit", accentHex: "#EC4899", trackCount: 20),
            MixCard(id: "forgotten-favorites", title: "Forgotten Favorites", subtitle: "Starred tracks ready for a comeback", accentHex: "#14B8A6", trackCount: 25),
        ]

        let items: [CPListItem] = mixes.map { mix in
            let item = CPListItem(text: mix.title, detailText: mix.subtitle)
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    await AppState.shared.playMixImmediately(mix)
                    self?.openNowPlaying()
                    completion()
                }
            }
            return item
        }

        let template = CPListTemplate(title: "Mixes", sections: [CPListSection(items: items)])
        template.tabImage = UIImage(systemName: "sparkles")
        return template
    }

    @MainActor
    private func buildRadioTab() -> CPListTemplate {
        let presets: [(title: String, detail: String, mood: String, mode: RadioMode)] = [
            ("Personal Radio", "Favorites mixed with fresh discoveries", "All", .balanced),
            ("Chill Radio", "Smooth, late-night & chill rotation", "Chill", .balanced),
            ("Energize Radio", "Upbeat & high-energy rotation", "Energize", .balanced),
            ("Discover Radio", "Mostly new music outside your library", "Discover", .discover),
        ]

        let items: [CPListItem] = presets.map { preset in
            let item = CPListItem(text: preset.title, detailText: preset.detail)
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    await AppState.shared.startMoodRadio(mood: preset.mood, mode: preset.mode)
                    self?.openNowPlaying()
                    completion()
                }
            }
            return item
        }

        let template = CPListTemplate(title: "Radio", sections: [CPListSection(items: items)])
        template.tabImage = UIImage(systemName: "dot.radiowaves.left.and.right")
        return template
    }

    @MainActor
    private func buildLibraryTab() -> CPListTemplate {
        var sections: [CPListSection] = []

        if !AppState.shared.starredTracks.isEmpty {
            let likedItem = CPListItem(
                text: "Liked Songs",
                detailText: "\(AppState.shared.starredTracks.count) tracks"
            )
            likedItem.handler = { [weak self] _, completion in
                Task { @MainActor in
                    AppState.shared.player.play(tracks: AppState.shared.starredTracks, startAt: 0)
                    self?.openNowPlaying()
                    completion()
                }
            }
            sections.append(CPListSection(items: [likedItem], header: "Favorites", sectionIndexTitle: nil))
        }

        if !AppState.shared.playlists.isEmpty {
            let playlistItems: [CPListItem] = AppState.shared.playlists.prefix(12).map { playlist in
                let item = CPListItem(text: playlist.name, detailText: "\(playlist.songCount) tracks")
                item.handler = { [weak self] _, completion in
                    Task { @MainActor in
                        if let account = AppState.shared.account {
                            let tracks = account.isDemo
                                ? DemoCatalog.libraryTracks
                                : ((try? await AppState.shared.subsonicClient.fetchPlaylistTracks(account: account, playlistId: playlist.id)) ?? [])
                            if !tracks.isEmpty {
                                AppState.shared.player.play(tracks: tracks, startAt: 0)
                                self?.openNowPlaying()
                            }
                        }
                        completion()
                    }
                }
                return item
            }
            sections.append(CPListSection(items: playlistItems, header: "Playlists", sectionIndexTitle: nil))
        }

        if !AppState.shared.albums.isEmpty {
            let albumItems: [CPListItem] = AppState.shared.albums.prefix(12).map { album in
                let item = CPListItem(text: album.title, detailText: album.artist)
                item.handler = { [weak self] _, completion in
                    Task { @MainActor in
                        if let account = AppState.shared.account {
                            let tracks = account.isDemo
                                ? DemoCatalog.libraryTracks
                                : ((try? await AppState.shared.subsonicClient.fetchAlbumTracks(account: account, albumId: album.id)) ?? [])
                            if !tracks.isEmpty {
                                AppState.shared.player.play(tracks: tracks, startAt: 0)
                                self?.openNowPlaying()
                            }
                        }
                        completion()
                    }
                }
                return item
            }
            sections.append(CPListSection(items: albumItems, header: "Albums", sectionIndexTitle: nil))
        }

        if sections.isEmpty {
            let emptyItem = CPListItem(
                text: AppState.shared.account == nil ? "Sign in on iPhone first" : "Loading library...",
                detailText: "Connect your Navidrome server in the Cadence iOS app"
            )
            sections.append(CPListSection(items: [emptyItem]))
        }

        let template = CPListTemplate(title: "Library", sections: sections)
        template.tabImage = UIImage(systemName: "music.note.list")
        return template
    }
}
