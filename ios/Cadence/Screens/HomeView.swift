import SwiftUI
import CadenceCore

struct HomeView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSettingsPresented = false

    var body: some View {
        let tint = CadencePalette.moodTint(for: appState.selectedMood)
        ZStack {
            AmbientObsidianBackdrop(tint: tint)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: appState.selectedMood)

            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    headerBar

                    if let feed = appState.homeFeed {
                        CadenceMoodChipBar()

                        if !feed.speedDial.isEmpty {
                            speedDialSection(feed.speedDial)
                        }

                        if !feed.quickPicks.isEmpty {
                            quickPicksSection(feed.quickPicks)
                        }

                        if !feed.madeForYou.isEmpty {
                            madeForYouSection(feed.madeForYou)
                        }

                        if !feed.recommendedArtists.isEmpty {
                            recommendedArtistsSection(feed.recommendedArtists)
                        }

                        if appState.selectedMood != "Discover" {
                            if !feed.listenAgain.isEmpty {
                                albumShelfSection(title: "Listen again", kicker: "RECENTLY PLAYED", albums: feed.listenAgain)
                            }

                            if !feed.newInLibrary.isEmpty {
                                albumShelfSection(title: "New in Navidrome", kicker: "FRESHLY ADDED", albums: feed.newInLibrary)
                            }
                        }

                        if isFeedEmpty(feed) {
                            emptyLibraryHomeView
                        }
                    } else if appState.isLoadingHome {
                        CadenceHomeSkeletonView()
                    } else if let err = appState.homeError {
                        VStack(spacing: 12) {
                            Text(err)
                                .font(.system(size: 14))
                                .foregroundStyle(CadencePalette.inkSecondary)
                                .multilineTextAlignment(.center)
                            Button("Retry") {
                                Task { await appState.loadHome(mood: appState.selectedMood, force: true) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 24)
                        .padding(.top, 60)
                    }
                }
                .padding(.bottom, 130)
            }
            .scrollIndicators(.hidden)
            .cadenceScrollEdgeEffects()
            .refreshable {
                await appState.loadHome(mood: appState.selectedMood, force: true)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $isSettingsPresented) {
            SettingsView()
                .presentationDragIndicator(.visible)
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(greetingText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CadencePalette.inkSecondary)
                Text("Cadence")
                    .font(.system(size: 32, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(CadencePalette.inkPrimary)
            }

            Spacer()

            Button {
                isSettingsPresented = true
            } label: {
                Image(systemName: "person.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(CadencePalette.inkPrimary)
                    .frame(width: 40, height: 40)
                    .cadenceGlassCircle()
            }
            .buttonStyle(CadencePressStyle(pressedScale: 0.92))
            .accessibilityLabel("Account and settings")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var greetingText: String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 12 { return "Good morning" }
        if hour < 18 { return "Good afternoon" }
        return "Good evening"
    }

    private func speedDialSection(_ items: [SpeedDialItem]) -> some View {
        let kicker = appState.selectedMood == "All"
            ? "JUMP BACK IN"
            : (appState.selectedMood == "Discover" ? "FRESH FINDS" : "\(appState.selectedMood.uppercased()) VIBE")
        let title = appState.selectedMood == "All"
            ? "Speed dial"
            : (appState.selectedMood == "Discover" ? "Discovery Dial" : "\(appState.selectedMood) Speed Dial")
        return VStack(alignment: .leading, spacing: 12) {
            sectionHeader(kicker: kicker, title: title)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                spacing: 10
            ) {
                ForEach(items.prefix(9)) { item in
                    Button {
                        Task { await openSpeedDial(item) }
                    } label: {
                        ArtworkView(
                            url: appState.artworkURL(for: item.artworkURL),
                            title: item.title,
                            subtitle: item.subtitle,
                            cornerRadius: 12
                        )
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 22, height: 22)
                                .background(Color.black.opacity(0.42), in: Circle())
                                .padding(6)
                        }
                        .overlay(alignment: .bottomLeading) {
                            LinearGradient(
                                colors: [.clear, Color.black.opacity(0.84)],
                                startPoint: .center,
                                endPoint: .bottom
                            )
                            .overlay(alignment: .bottomLeading) {
                                Text(item.title)
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                    .padding(8)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                    .accessibilityLabel("\(item.title), \(item.subtitle)")
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func quickPicksSection(_ tracks: [Track]) -> some View {
        let pages = stride(from: 0, to: tracks.count, by: 4).map {
            Array(tracks[$0..<min($0 + 4, tracks.count)])
        }
        let kicker = appState.selectedMood == "All"
            ? "START RADIO FROM A SONG"
            : (appState.selectedMood == "Discover" ? "OUTSIDE YOUR LIBRARY" : "IN THIS VIBE")
        let title = appState.selectedMood == "All"
            ? "Quick picks"
            : (appState.selectedMood == "Discover" ? "Discover Quick Picks" : "\(appState.selectedMood) Quick Picks")
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionHeader(kicker: kicker, title: title)
                Spacer()
                Button("Play all") {
                    let contextTitle = appState.selectedMood == "All" ? "Quick Picks" : "\(appState.selectedMood) Quick Picks"
                    appState.player.play(tracks: tracks, startAt: 0, contextTitle: contextTitle)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CadencePalette.accentPrimary)
                .buttonStyle(CadencePressStyle(pressedScale: 0.94))
                .padding(.trailing, 16)
            }

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                        VStack(spacing: 10) {
                            ForEach(page) { track in
                                TrackRowView(
                                    track: track,
                                    onTap: {
                                        Task { await appState.playTrackAndStartRadio(track) }
                                    },
                                    onStartRadio: {
                                        Task { await appState.playTrackAndStartRadio(track) }
                                    }
                                )
                            }
                        }
                        .frame(width: 318)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private func madeForYouSection(_ mixes: [MixCard]) -> some View {
        let kicker: String = {
            if !appState.isDiscoveryCompanionActive {
                return appState.selectedMood == "All" ? "LIBRARY MIXES" : "\(appState.selectedMood.uppercased()) ROTATION"
            }
            return appState.selectedMood == "All"
                ? "PERSONALIZED MIXES"
                : (appState.selectedMood == "Discover" ? "BUILT FOR DISCOVERY" : "TAILORED FOR \(appState.selectedMood.uppercased())")
        }()
        let title = appState.selectedMood == "All"
            ? "Mixed for you"
            : (appState.selectedMood == "Discover" ? "Discovery Mixes" : "\(appState.selectedMood) Mixes")
        return VStack(alignment: .leading, spacing: 12) {
            sectionHeader(kicker: kicker, title: title)
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(mixes) { mix in
                        NavigationLink {
                            MixDetailView(mix: mix)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                MixCollageArtwork(mix: mix, size: 164)
                                    .shadow(color: .black.opacity(0.32), radius: 12, y: 6)
                                Text(mix.title)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                    .lineLimit(1)
                                    .frame(width: 164, alignment: .leading)
                                Text(mix.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(CadencePalette.inkSecondary)
                                    .lineLimit(2)
                                    .frame(width: 164, alignment: .leading)
                            }
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.97))
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func recommendedArtistsSection(_ artists: [ArtistCard]) -> some View {
        let libraryOnly = artists.allSatisfy(\.inLibrary)
        return VStack(alignment: .leading, spacing: 12) {
            sectionHeader(
                kicker: libraryOnly ? "FROM YOUR LIBRARY" : "OUTSIDE YOUR LIBRARY",
                title: libraryOnly ? "Artists in rotation" : "Discover new artists"
            )
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(artists) { artist in
                        Button {
                            Task { await appState.startArtistRadio(artist.name, mode: libraryOnly ? .familiar : .discover) }
                        } label: {
                            VStack(spacing: 8) {
                                ArtworkView(
                                    url: appState.artworkURL(for: artist.artworkURL),
                                    title: artist.name,
                                    subtitle: artist.reason,
                                    cornerRadius: 62,
                                    accent: CadencePalette.accentDiscovery
                                )
                                .frame(width: 112, height: 112)
                                .clipShape(Circle())
                                .shadow(color: .black.opacity(0.3), radius: 10, y: 5)

                                Text(artist.name)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                    .lineLimit(1)

                                Text(artist.reason)
                                    .font(.system(size: 11))
                                    .foregroundStyle(CadencePalette.inkSecondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 120)
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func albumShelfSection(title: String, kicker: String, albums: [AlbumCard]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(kicker: kicker, title: title)
            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(albums) { album in
                        NavigationLink {
                            AlbumDetailView(album: album)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(
                                    url: appState.artworkURL(for: album.artworkURL),
                                    title: album.title,
                                    subtitle: album.artist,
                                    cornerRadius: 12
                                )
                                .frame(width: 148, height: 148)
                                .shadow(color: .black.opacity(0.28), radius: 10, y: 5)

                                Text(album.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                    .lineLimit(1)

                                Text(album.artist)
                                    .font(.system(size: 12))
                                    .foregroundStyle(CadencePalette.inkSecondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 148)
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.97))
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func sectionHeader(kicker: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(kicker)
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(CadencePalette.inkSecondary)
            Text(title)
                .font(.system(size: 21, weight: .bold))
                .tracking(-0.3)
                .foregroundStyle(CadencePalette.inkPrimary)
        }
        .padding(.horizontal, 16)
    }

    private var emptyLibraryHomeView: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.house")
                .font(.system(size: 36))
                .foregroundStyle(CadencePalette.inkMuted)
            Text("Your Navidrome library is ready")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(CadencePalette.inkPrimary)
            Text("Add albums or star favorite tracks in Navidrome, then pull down to refresh.")
                .font(.system(size: 13))
                .foregroundStyle(CadencePalette.inkSecondary)
                .multilineTextAlignment(.center)
            Button("Refresh") {
                Task { await appState.loadHome(mood: appState.selectedMood, force: true) }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.top, 36)
    }

    private func isFeedEmpty(_ feed: HomeFeed) -> Bool {
        feed.speedDial.isEmpty
            && feed.quickPicks.isEmpty
            && feed.madeForYou.isEmpty
            && feed.recommendedArtists.isEmpty
            && feed.listenAgain.isEmpty
            && feed.newInLibrary.isEmpty
    }

    private func openSpeedDial(_ item: SpeedDialItem) async {
        await appState.playSpeedDialMix(item)
    }
}
