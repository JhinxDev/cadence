import CadenceCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if app.services.account == nil {
                SignInView()
            } else {
                MainTabs()
            }
        }
        .foregroundStyle(Theme.ink)
    }
}

struct MainTabs: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let router = app.router
        let hasTrack = app.currentTrackId != nil

        TabView(selection: Binding(get: { router.tab }, set: { router.select($0) })) {
            TabStack(tab: .home) { HomeView() }
                .tabItem { Label("Home", systemImage: "house.fill") }
                .tag(AppTab.home)
            if app.services.isCompanion {
                TabStack(tab: .discover) { DiscoverView() }
                    .tabItem { Label("Discover", systemImage: "sparkles") }
                    .tag(AppTab.discover)
            }
            TabStack(tab: .library) { LibraryView() }
                .tabItem { Label("Library", systemImage: "square.stack.fill") }
                .tag(AppTab.library)
            TabStack(tab: .search) { SearchView() }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
                .tag(AppTab.search)
        }
        .modifier(MiniPlayerAccessory(hasTrack: hasTrack))
        .sheet(isPresented: Binding(
            get: { router.isNowPlayingShown },
            set: { router.isNowPlayingShown = $0 }
        )) {
            NowPlayingView()
                .environment(app)
        }
        // Each page shows the messages itself, above the tab bar and the mini player.
        .appLayer(showsMessages: false)
    }
}

/// One tab's navigation.
private struct TabStack<Root: View>: View {
    let tab: AppTab
    @ViewBuilder var root: Root
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack(path: app.router.path(tab)) {
            root
                .modifier(PageBottom())
                .navigationDestination(for: Route.self) { RouteView(route: $0).modifier(PageBottom()) }
        }
    }
}

struct RouteView: View {
    let route: Route

    var body: some View {
        switch route {
        case .album(let id, let title): AlbumView(id: id, title: title)
        case .artist(let name, let id): ArtistView(name: name, artistId: id)
        case .playlist(let playlist): PlaylistView(playlist: playlist)
        case .mix(let id, let title): MixView(id: id, title: title)
        case .genre(let name): GenreView(genre: name)
        case .songs(let title, let tracks): SongListView(title: title, tracks: tracks)
        case .liked: LikedView()
        case .likedAlbums: LikedAlbumsView()
        case .artistSongs(let name): ArtistSongsView(name: name)
        case .releases: ReleasesView()
        case .searchResults(let category): SearchResultsView(category: category)
        case .stats: StatsView()
        case .settings: SettingsView()
        case .hidden: HiddenItemsView()
        }
    }
}

/// The mini player in the tab bar's accessory, where iOS has one.
private struct MiniPlayerAccessory: ViewModifier {
    let hasTrack: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: hasTrack) { MiniPlayer() }
        } else {
            content
        }
    }
}

/// What sits at the bottom of every page, inside its safe area: the message, and on earlier
/// versions the mini player under it.
private struct PageBottom: ViewModifier {
    @Environment(AppModel.self) private var app

    private var needsPlayer: Bool {
        if #available(iOS 26.1, *) { return false }
        return app.currentTrackId != nil
    }

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                MessageBar()
                if needsPlayer {
                    MiniPlayer()
                        .floatingSurface(RoundedRectangle(cornerRadius: Theme.Radius.large))
                        .padding(.horizontal, Theme.Space.s)
                        .padding(.bottom, Theme.Space.xs)
                }
            }
        }
    }
}

struct MiniPlayer: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let player = app.services.player
        if let track = player.currentTrack {
            HStack(spacing: Theme.Space.xs) {
                Button {
                    app.router.isNowPlayingShown = true
                } label: {
                    HStack(spacing: Theme.Space.s) {
                        Artwork(track.artworkURL, side: 36, trackId: track.id)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(track.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(track.artist)
                                .font(.caption)
                                .foregroundStyle(Theme.inkSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Now playing, \(track.title), \(track.artist)")
                .accessibilityIdentifier("miniplayer.open")
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                .accessibilityIdentifier("miniplayer.toggle")
                Button {
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Next")
                .accessibilityIdentifier("miniplayer.next")
            }
            .foregroundStyle(Theme.ink)
            .padding(.leading, Theme.Space.m)
            .padding(.trailing, Theme.Space.xs)
            .frame(minHeight: 52)
            // The system bar keeps one height, so its text stops growing here.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .overlay(alignment: .bottom) {
                PlaybackLine().padding(.horizontal, Theme.Space.m)
            }
        }
    }
}

/// The thin progress line. Only this redraws with the playback clock.
private struct PlaybackLine: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let player = app.services.player
        let share = player.duration > 0 ? min(1, max(0, player.currentTime / player.duration)) : 0
        GeometryReader { proxy in
            Capsule()
                .fill(Theme.accentInk)
                .frame(width: proxy.size.width * share)
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}
