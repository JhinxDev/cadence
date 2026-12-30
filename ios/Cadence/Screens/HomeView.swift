import CadenceCore
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let home = app.home
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Space.xl) {
                if !app.isOnline {
                    ProblemLine(text: home.feed == nil
                        ? "You're offline." : "You're offline. Showing what was saved.")
                } else if let problem = home.problem, home.feed != nil {
                    ProblemLine(text: problem) { await home.load(replace: true) }
                }
                if (home.feed?.moods.count ?? 0) > 1 {
                    MoodFilter(moods: home.feed?.moods ?? [])
                }
                ContinueRow()
                if let feed = home.feed {
                    HomeShelves(feed: feed)
                } else {
                    LoadState(
                        isLoading: home.isLoading, problem: home.problem,
                        emptyTitle: "Nothing here yet", emptyText: "Play some music and it shows up here.",
                        symbol: "house"
                    ) { await home.load(replace: true) }
                    .padding(.horizontal, Theme.Space.l)
                }
            }
            .padding(.vertical, Theme.Space.s)
        }
        .refreshable {
            await home.load(replace: true)
            await app.library.loadOverview()
            await app.services.stateSync.refreshOffer()
        }
        .background {
            ZStack {
                Theme.canvas.ignoresSafeArea()
                CoverWash(url: home.feed?.speedDial.first?.artworkURL)
            }
        }
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { app.router.open(.settings) }
                    .accessibilityIdentifier("home.settings")
            }
        }
        .onAppear {
            home.isVisible = true
            home.applyPending()
        }
        .onDisappear { home.isVisible = false }
        .task { await home.load() }
    }
}

private struct MoodFilter: View {
    let moods: [String]
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.s) {
                ForEach(moods, id: \.self) { mood in
                    let isSelected = app.home.mood == mood
                    Button {
                        app.home.select(mood)
                    } label: {
                        Text(mood)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, Theme.Space.l)
                            .frame(minHeight: 36)
                            .background(isSelected ? Theme.accent : Theme.surfaceRaised, in: Capsule())
                            .foregroundStyle(isSelected ? Color.white : Theme.ink)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.pressable)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("mood.\(mood)")
                }
                if app.home.isLoading && app.home.feed?.mood != app.home.mood {
                    ProgressView().accessibilityLabel("Loading")
                }
            }
            .padding(.horizontal, Theme.Space.l)
        }
    }
}

/// What another device was playing.
private struct ContinueRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let sync = app.services.stateSync
        if let offer = sync.offer, offer.queue.indices.contains(offer.index) {
            let track = offer.queue[offer.index]
            let lines = typeSize.isAccessibilitySize ? 3 : 1
            HStack(spacing: Theme.Space.s) {
                Button {
                    sync.acceptOffer()
                } label: {
                    HStack(spacing: Theme.Space.m) {
                        // With large text the words need the width more than the cover does.
                        if !typeSize.isAccessibilitySize {
                            Artwork(track.artworkURL, side: 48, trackId: track.id)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Continue from \(offer.deviceName)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.accentInk)
                            Text(track.title).font(.body).lineLimit(lines)
                            Text("\(track.artist) · \(Format.time(offer.positionSec))")
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(Theme.inkSecondary)
                                .lineLimit(lines)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "play.circle.fill")
                            .font(.title)
                            .foregroundStyle(Theme.accentInk)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("home.continue")
                Button {
                    sync.dismissOffer()
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(Theme.inkMuted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("home.continue.dismiss")
            }
            .padding(Theme.Space.s)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.large))
            .padding(.horizontal, Theme.Space.l)
        }
    }
}

private struct HomeShelves: View {
    let feed: HomeFeed
    @Environment(AppModel.self) private var app

    var body: some View {
        let picks = app.actions.shown(feed.quickPicks)
        let saving = app.actions.shown(feed.worthSaving)
        let fresh = feed.madeForYou.filter(\.isDiscovery)
        let made = feed.madeForYou.filter { !$0.isDiscovery }
        // New music comes right after whichever shelf is first.
        let hasShortcuts = !feed.speedDial.isEmpty

        if hasShortcuts {
            section("Shortcuts") { Shortcuts(items: feed.speedDial) }
            NewMusicShelf(mixes: fresh)
        }
        if !picks.isEmpty {
            section("Quick picks") { QuickPicks(tracks: picks) }
        }
        if !hasShortcuts {
            NewMusicShelf(mixes: fresh)
        }
        if !made.isEmpty {
            section("Made for you") {
                Shelf(items: made) { MixTile(mix: $0, width: 156) }
            }
        }
        if !saving.isEmpty && app.services.canSave {
            section("Worth saving") {
                VStack(spacing: Theme.Space.s) {
                    ForEach(Array(saving.enumerated()), id: \.element.id) { index, track in
                        SongRow(track: track, detail: detail(track), detailLines: 2, offersSave: true) {
                            app.actions.play(saving, startAt: index)
                        }
                    }
                }
                .padding(.leading, Theme.Space.l)
                .padding(.trailing, Theme.Space.s)
            }
        }
        if !feed.listenAgain.isEmpty {
            section("Listen again") {
                Shelf(items: feed.listenAgain) { AlbumTile(album: $0, width: 140) }
            }
        }
        if !feed.newInLibrary.isEmpty {
            section("Recently added") {
                Shelf(items: feed.newInLibrary) { AlbumTile(album: $0, width: 140) }
            }
        }
        if app.services.isCompanion {
            NavigationLink(value: Route.stats) {
                HStack {
                    Label("Your stats", systemImage: "chart.bar")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.inkMuted)
                }
                .frame(minHeight: 44)
                .padding(.horizontal, Theme.Space.l)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.stats")
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            SectionTitle(title: title)
            content()
        }
    }

    private func detail(_ track: Track) -> String {
        [track.artist, track.reason].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Three columns, at most two pages.
private struct Shortcuts: View {
    let items: [SpeedDialItem]
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = typeSize.isAccessibilitySize ? 2 : 3
        let perPage = columns * 3
        let pages = stride(from: 0, to: min(items.count, perPage * 2), by: perPage).map { start in
            Array(items[start..<min(start + perPage, items.count)])
        }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                    Grid(alignment: .topLeading, horizontalSpacing: Theme.Space.s, verticalSpacing: Theme.Space.m) {
                        ForEach(Array(stride(from: 0, to: page.count, by: columns)), id: \.self) { start in
                            GridRow {
                                ForEach(start..<start + columns, id: \.self) { index in
                                    if page.indices.contains(index) {
                                        tile(page[index])
                                    } else {
                                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, Theme.Space.l)
                    .containerRelativeFrame(.horizontal, alignment: .topLeading)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
    }

    private func tile(_ item: SpeedDialItem) -> some View {
        Button {
            open(item)
        } label: {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Artwork(item.artworkURL, filling: 112, trackId: item.kind == "track" ? item.targetId : nil)
                Text(item.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .contextMenu {
            if item.kind == "track", let track = item.tracks.first {
                SongMenuContent(app: app, track: track)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.subtitle)")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("shortcut.\(item.targetId)")
    }

    private func open(_ item: SpeedDialItem) {
        switch item.kind {
        case "album":
            app.router.open(.album(id: item.targetId, title: item.title))
        case "playlist":
            app.router.open(.playlist(PlaylistSummary(
                id: item.targetId, name: item.title, songCount: item.tracks.count, artworkURL: item.artworkURL
            )))
        case "mix":
            app.router.open(.mix(id: item.targetId, title: item.title))
        default:
            // The song shortcuts form one list; play it from here.
            let songs = app.actions.shown(items.filter { $0.kind == "track" }.compactMap { $0.tracks.first })
            guard let track = item.tracks.first else { return }
            if let index = songs.firstIndex(where: { $0.id == track.id }) {
                app.actions.play(songs, startAt: index)
            } else {
                app.actions.play([track])
            }
        }
    }
}

/// Columns of four songs, paged sideways.
private struct QuickPicks: View {
    let tracks: [Track]
    @Environment(AppModel.self) private var app

    var body: some View {
        let songs = tracks.listed
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Theme.Space.m) {
                ForEach(Array(stride(from: 0, to: songs.count, by: 4)), id: \.self) { start in
                    VStack(spacing: Theme.Space.s) {
                        ForEach(songs[start..<min(start + 4, songs.count)]) { item in
                            SongRow(track: item.track) {
                                app.actions.play(tracks, startAt: item.index)
                            }
                        }
                    }
                    // The next column shows at the edge.
                    .containerRelativeFrame(.horizontal) { width, _ in max(0, width - 56) }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, Theme.Space.l, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }
}
