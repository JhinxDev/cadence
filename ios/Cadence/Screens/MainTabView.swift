import SwiftUI
import CadenceCore

enum AppTab: Hashable {
    case home
    case radio
    case library
    case search
}

struct MainTabView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab: AppTab = .home

    var body: some View {
        @Bindable var bindableState = appState
        ZStack(alignment: .top) {
            tabRoot

            if let toast = appState.activeToast {
                Text(toast)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .cadenceGlassCapsule(tint: CadencePalette.surfaceElevated.opacity(0.6), interactive: false)
                    .padding(.top, 8)
                    .padding(.horizontal, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(2)
            }
        }
        .animation(
            reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.34, bounce: 0.0),
            value: appState.activeToast
        )
        .animation(
            reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.34, bounce: 0.0),
            value: appState.player.queue.currentTrack?.id
        )
        .sheet(isPresented: $bindableState.isNowPlayingPresented) {
            NowPlayingView()
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .alert(
            "Delete from Navidrome?",
            isPresented: Binding(
                get: { appState.trackPendingDeletion != nil && !appState.isNowPlayingPresented },
                set: { if !$0 { appState.trackPendingDeletion = nil } }
            ),
            presenting: appState.trackPendingDeletion
        ) { track in
            Button("Delete File", role: .destructive) {
                Task { await appState.confirmDeleteFromNavidrome(track) }
            }
            Button("Cancel", role: .cancel) {
                appState.trackPendingDeletion = nil
            }
        } message: { track in
            Text("This permanently deletes \"\(track.title)\" by \(track.artist) from your Navidrome music library.")
        }
    }

    @ViewBuilder
    private var tabRoot: some View {
        if #available(iOS 26.1, *) {
            TabView(selection: $selectedTab) {
                Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                    NavigationStack {
                        HomeView()
                    }
                }

                Tab("Mixes", systemImage: "dot.radiowaves.left.and.right", value: AppTab.radio) {
                    NavigationStack {
                        ExploreRadioView()
                    }
                }

                Tab("Library", systemImage: "music.note.list", value: AppTab.library) {
                    NavigationStack {
                        LibraryView()
                    }
                }

                Tab("Search", systemImage: "magnifyingglass", value: AppTab.search) {
                    NavigationStack {
                        SearchView()
                    }
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory(isEnabled: appState.player.queue.currentTrack != nil) {
                if let current = appState.player.queue.currentTrack {
                    LiquidGlassMiniPlayerAccessory(track: current) {
                        appState.isNowPlayingPresented = true
                    }
                }
            }
        } else {
            ZStack(alignment: .bottom) {
                TabView(selection: $selectedTab) {
                    NavigationStack {
                        HomeView()
                    }
                    .tag(AppTab.home)
                    .tabItem {
                        Label("Home", systemImage: "house.fill")
                    }

                    NavigationStack {
                        ExploreRadioView()
                    }
                    .tag(AppTab.radio)
                    .tabItem {
                        Label("Mixes", systemImage: "dot.radiowaves.left.and.right")
                    }

                    NavigationStack {
                        LibraryView()
                    }
                    .tag(AppTab.library)
                    .tabItem {
                        Label("Library", systemImage: "music.note.list")
                    }

                    NavigationStack {
                        SearchView()
                    }
                    .tag(AppTab.search)
                    .tabItem {
                        Label("Search", systemImage: "magnifyingglass")
                    }
                }

                if let current = appState.player.queue.currentTrack {
                    MiniPlayerBar(track: current) {
                        appState.isNowPlayingPresented = true
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 72)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }
}

@available(iOS 26, *)
private struct LiquidGlassMiniPlayerAccessory: View {
    @Environment(AppState.self) private var appState
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let track: Track
    let onExpand: () -> Void

    var body: some View {
        let isInline = placement == .inline
        HStack(spacing: isInline ? 6 : 8) {
            Button(action: onExpand) {
                HStack(spacing: isInline ? 8 : 10) {
                    ArtworkView(
                        url: appState.artworkURL(for: track.artworkURL),
                        title: track.title,
                        subtitle: track.artist,
                        cornerRadius: isInline ? 6 : 8
                    )
                    .frame(width: isInline ? 26 : 36, height: isInline ? 26 : 36)

                    if isInline {
                        Text(track.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .lineLimit(1)
                    } else {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(track.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                    .lineLimit(1)
                                if !track.inLibrary {
                                    Text("NEW")
                                        .font(.system(size: 8, weight: .bold))
                                        .fixedSize(horizontal: true, vertical: false)
                                        .layoutPriority(1)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(CadencePalette.accentDiscovery.opacity(0.28), in: Capsule())
                                        .foregroundStyle(CadencePalette.accentDiscovery)
                                }
                            }
                            Text(track.artist)
                                .font(.system(size: 12))
                                .foregroundStyle(CadencePalette.inkSecondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CadencePressStyle(pressedScale: 0.985))
            .accessibilityLabel("\(track.title) by \(track.artist)")
            .accessibilityHint("Opens Now Playing")

            if !isInline && !track.inLibrary && appState.canSaveToLibrary {
                Button {
                    Task { await appState.saveToLibrary(track, star: false) }
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 18))
                        .foregroundStyle(CadencePalette.inkPrimary)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                .accessibilityLabel("Save to library")
            }

            Button {
                appState.player.togglePlayPause()
            } label: {
                if appState.player.isBuffering {
                    ProgressView()
                        .tint(.white)
                        .frame(width: isInline ? 30 : 34, height: isInline ? 30 : 34)
                } else {
                    Image(systemName: appState.player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: isInline ? 15 : 17, weight: .bold))
                        .foregroundStyle(CadencePalette.inkPrimary)
                        .frame(width: isInline ? 30 : 34, height: isInline ? 30 : 34)
                }
            }
            .buttonStyle(CadencePressStyle(pressedScale: 0.9))
            .accessibilityLabel(appState.player.isPlaying ? "Pause" : "Play")
            .sensoryFeedback(.impact(weight: .light), trigger: appState.player.isPlaying)

            if !isInline {
                Button {
                    appState.player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(CadencePalette.inkSecondary)
                        .frame(width: 30, height: 34)
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                .accessibilityLabel("Next track")
            }
        }
        .padding(.horizontal, isInline ? 10 : 14)
        .padding(.vertical, isInline ? 4 : 6)
    }
}

private struct MiniPlayerProgressLine: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let total = max(appState.player.duration, 1)
        let ratio = min(max(appState.player.currentTime / total, 0), 1)
        GeometryReader { geo in
            Rectangle()
                .fill(CadencePalette.accentPrimary.opacity(0.85))
                .frame(width: geo.size.width * ratio, height: 2)
        }
        .frame(height: 2)
    }
}

struct MiniPlayerBar: View {
    @Environment(AppState.self) private var appState
    let track: Track
    let onExpand: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onExpand) {
                    HStack(spacing: 12) {
                        ArtworkView(
                            url: appState.artworkURL(for: track.artworkURL),
                            title: track.title,
                            subtitle: track.artist,
                            cornerRadius: 8
                        )
                        .frame(width: 42, height: 42)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(track.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                    .lineLimit(1)
                                if !track.inLibrary {
                                    Text("NEW")
                                        .font(.system(size: 9, weight: .bold))
                                        .fixedSize(horizontal: true, vertical: false)
                                        .layoutPriority(1)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(CadencePalette.accentDiscovery.opacity(0.28), in: Capsule())
                                        .foregroundStyle(CadencePalette.accentDiscovery)
                                }
                            }
                            Text(track.artist)
                                .font(.system(size: 12))
                                .foregroundStyle(CadencePalette.inkSecondary)
                                .lineLimit(1)
                        }

                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.985))
                .accessibilityLabel("\(track.title) by \(track.artist)")
                .accessibilityHint("Opens Now Playing")

                if !track.inLibrary && appState.canSaveToLibrary {
                    Button {
                        Task { await appState.saveToLibrary(track, star: false) }
                    } label: {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 20))
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                    .accessibilityLabel("Save to library")
                }

                Button {
                    appState.player.togglePlayPause()
                } label: {
                    if appState.player.isBuffering {
                        ProgressView()
                            .tint(.white)
                            .frame(width: 36, height: 36)
                    } else {
                        Image(systemName: appState.player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .frame(width: 36, height: 36)
                    }
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                .accessibilityLabel(appState.player.isPlaying ? "Pause" : "Play")
                .sensoryFeedback(.impact(weight: .light), trigger: appState.player.isPlaying)

                Button {
                    appState.player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(CadencePalette.inkSecondary)
                        .frame(width: 32, height: 36)
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                .accessibilityLabel("Next track")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            MiniPlayerProgressLine()
                .padding(.horizontal, 14)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .cadenceGlassRect(cornerRadius: 18, interactive: true)
    }
}
