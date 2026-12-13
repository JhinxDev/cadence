import SwiftUI
import CadenceCore

struct HomeView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSettingsPresented = false
    @State private var isOfflinePresented = false
    @State private var isPulsePresented = false
    @State private var speedDialPage: Int = 0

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

                        if appState.canSaveToLibrary && !feed.worthSaving.isEmpty {
                            worthSavingSection(feed.worthSaving)
                        }

                        if let pulse = feed.listeningPulse {
                            listeningPulseCard(pulse, tint: tint)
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
        .sheet(isPresented: $isOfflinePresented) {
            OfflineQuickSheet()
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isPulsePresented) {
            if let pulse = appState.homeFeed?.listeningPulse {
                ListeningPulseSheet(pulse: pulse)
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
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
                isOfflinePresented = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: appState.downloadedRecords.isEmpty ? "arrow.down.circle" : "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(appState.downloadedRecords.isEmpty ? CadencePalette.inkSecondary : CadencePalette.accentSuccess)
                    Text(appState.downloadedRecords.isEmpty ? "Offline" : "\(appState.downloadedRecords.count)")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(CadencePalette.inkPrimary)
                }
                .padding(.horizontal, 11)
                .frame(height: 36)
                .cadenceGlassCapsule()
            }
            .buttonStyle(CadencePressStyle(pressedScale: 0.94))
            .accessibilityLabel("Offline downloads")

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
        if hour >= 22 || hour < 5 { return "Late night" }
        if hour < 12 { return "Good morning" }
        if hour < 18 { return "Good afternoon" }
        return "Good evening"
    }

    private func speedDialSection(_ items: [SpeedDialItem]) -> some View {
        let capped = Array(items.prefix(18))
        let pages = stride(from: 0, to: capped.count, by: 9).map {
            Array(capped[$0..<min($0 + 9, capped.count)])
        }
        let kicker = appState.selectedMood == "All"
            ? "JUMP BACK IN"
            : (appState.selectedMood == "Discover" ? "FRESH FINDS" : "\(appState.selectedMood.uppercased()) VIBE")
        let title = appState.selectedMood == "All"
            ? "Speed dial"
            : (appState.selectedMood == "Discover" ? "Discovery Dial" : "\(appState.selectedMood) Speed Dial")

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom) {
                sectionHeader(kicker: kicker, title: title)
                Spacer()
                HStack(spacing: 8) {
                    if pages.count > 1 {
                        HStack(spacing: 4) {
                            ForEach(0..<pages.count, id: \.self) { idx in
                                Capsule()
                                    .fill(idx == speedDialPage ? CadencePalette.inkPrimary : Color.white.opacity(0.24))
                                    .frame(width: idx == speedDialPage ? 14 : 6, height: 6)
                            }
                        }
                        .animation(reduceMotion ? nil : .spring(duration: 0.25), value: speedDialPage)
                    }

                    Button {
                        Task { await appState.loadHome(mood: appState.selectedMood, force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(CadencePalette.inkSecondary)
                            .frame(width: 30, height: 30)
                            .cadenceGlassCircle()
                    }
                    .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                    .accessibilityLabel("Refresh Speed dial")
                }
                .padding(.trailing, 16)
            }

            if pages.count <= 1 {
                speedDialGrid(pages.first ?? [])
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(pages.enumerated()), id: \.offset) { idx, page in
                            speedDialGrid(page)
                                .containerRelativeFrame(.horizontal) { width, _ in
                                    max(280, width - 32)
                                }
                                .id(idx)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: Binding<Int?>(
                    get: { speedDialPage },
                    set: { if let val = $0 { speedDialPage = val } }
                ))
            }
        }
    }

    private func speedDialGrid(_ items: [SpeedDialItem]) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
            spacing: 10
        ) {
            ForEach(items) { item in
                Button {
                    Task { await openSpeedDial(item) }
                } label: {
                    ArtworkView(
                        url: appState.artworkURL(for: item.artworkURL),
                        title: item.title,
                        subtitle: item.subtitle,
                        cornerRadius: 12
                    )
                    .overlay(alignment: .topLeading) {
                        if let badge = item.badge, !badge.isEmpty {
                            Text(badge)
                                .font(.system(size: 8, weight: .bold))
                                .tracking(0.5)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color.black.opacity(0.56), in: Capsule())
                                .padding(6)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: item.kind == "playlist" ? "music.note.list" : "dot.radiowaves.left.and.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 21, height: 21)
                            .background(Color.black.opacity(0.42), in: Circle())
                            .padding(6)
                    }
                    .overlay(alignment: .bottomLeading) {
                        LinearGradient(
                            colors: [.clear, Color.black.opacity(0.86)],
                            startPoint: .center,
                            endPoint: .bottom
                        )
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(item.reason ?? item.subtitle)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.75))
                                    .lineLimit(1)
                            }
                            .padding(8)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                .accessibilityLabel("\(item.title), \(item.subtitle)")
            }
        }
    }

    private func quickPicksSection(_ tracks: [Track]) -> some View {
        let pages = stride(from: 0, to: tracks.count, by: 4).map {
            Array(tracks[$0..<min($0 + 4, tracks.count)])
        }
        let kicker = appState.selectedMood == "All"
            ? "ADAPTIVE PICKS"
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
                        .frame(width: 322)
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
                            VStack(alignment: .leading, spacing: 7) {
                                MixCollageArtwork(mix: mix, size: 168, showsEditorialStyle: true)
                                    .shadow(color: Color(hex: mix.accentHex).opacity(0.24), radius: 12, y: 6)
                                Text(mix.title)
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                    .lineLimit(1)
                                    .frame(width: 168, alignment: .leading)
                                Text(mix.reason ?? mix.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(CadencePalette.inkSecondary)
                                    .lineLimit(2)
                                    .frame(width: 168, alignment: .leading)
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

    private func worthSavingSection(_ tracks: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(kicker: "WORTH SAVING", title: "Ready for your library")
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(tracks) { track in
                        VStack(alignment: .leading, spacing: 10) {
                            Button {
                                Task { await appState.playTrackAndStartRadio(track) }
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(
                                        url: appState.artworkURL(for: track.artworkURL),
                                        title: track.title,
                                        subtitle: track.artist,
                                        cornerRadius: 10
                                    )
                                    .frame(width: 58, height: 58)

                                    VStack(alignment: .leading, spacing: 3) {
                                        if let label = track.affinityLabel {
                                            Text(label.uppercased())
                                                .font(.system(size: 9, weight: .bold))
                                                .tracking(0.6)
                                                .foregroundStyle(CadencePalette.accentDiscovery)
                                        }
                                        Text(track.title)
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(CadencePalette.inkPrimary)
                                            .lineLimit(1)
                                        Text(track.reason ?? track.artist)
                                            .font(.system(size: 12))
                                            .foregroundStyle(CadencePalette.inkSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                            .buttonStyle(CadencePressStyle(pressedScale: 0.98))

                            Button {
                                Task { await appState.saveToLibrary(track, star: false) }
                            } label: {
                                HStack(spacing: 6) {
                                    if appState.savingTrackIds.contains(track.id) {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: track.inLibrary ? "checkmark.circle.fill" : "plus.circle.fill")
                                            .font(.system(size: 13, weight: .bold))
                                    }
                                    Text(track.inLibrary ? "Saved" : "Save to Library")
                                        .font(.system(size: 12, weight: .bold))
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(
                                    track.inLibrary ? CadencePalette.accentSuccess.opacity(0.22) : CadencePalette.accentPrimary.opacity(0.9),
                                    in: Capsule()
                                )
                                .foregroundStyle(track.inLibrary ? CadencePalette.accentSuccess : .white)
                            }
                            .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                            .disabled(track.inLibrary || appState.savingTrackIds.contains(track.id))
                        }
                        .padding(12)
                        .frame(width: 248)
                        .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(CadencePalette.surfaceStroke, lineWidth: 1)
                        )
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func listeningPulseCard(_ pulse: ListeningPulse, tint: Color) -> some View {
        Button {
            isPulsePresented = true
        } label: {
            HStack(spacing: 14) {
                HStack(spacing: -12) {
                    ForEach(Array(pulse.topArtists.prefix(3).enumerated()), id: \.element.id) { idx, artist in
                        ArtworkView(
                            url: appState.artworkURL(for: artist.artworkURL),
                            title: artist.name,
                            subtitle: artist.reason,
                            cornerRadius: 20
                        )
                        .frame(width: 38, height: 38)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(CadencePalette.surfaceElevated, lineWidth: 2))
                        .zIndex(Double(3 - idx))
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("LISTENING PULSE")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(1.0)
                        .foregroundStyle(tint)
                    Text(pulse.headline)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(CadencePalette.inkPrimary)
                        .lineLimit(1)
                    Text(pulse.subheadline)
                        .font(.system(size: 12))
                        .foregroundStyle(CadencePalette.inkSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CadencePalette.inkMuted)
            }
            .padding(14)
            .background(
                LinearGradient(
                    colors: [tint.opacity(0.16), CadencePalette.surfaceElevated],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(tint.opacity(0.28), lineWidth: 1)
            )
            .padding(.horizontal, 16)
        }
        .buttonStyle(CadencePressStyle(pressedScale: 0.98))
        .accessibilityLabel("Listening Pulse: \(pulse.headline)")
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
