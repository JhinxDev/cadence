import CadenceCore
import SwiftUI

struct DiscoverView: View {
    /// The moods the server's radio knows.
    private static let radioMoods = ["Chill", "Energize", "Focus", "Late Night", "Workout", "Rap & Street"]

    @Environment(AppModel.self) private var app

    var body: some View {
        let discover = app.discover
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Space.xl) {
                if !app.isOnline {
                    // Discover is kept only while the app runs.
                    ProblemLine(text: discover.feed == nil
                        ? "You're offline." : "You're offline. Showing what loaded earlier.")
                } else if let problem = discover.problem, discover.feed != nil {
                    ProblemLine(text: problem) { await discover.load(replace: true) }
                }
                if let feed = discover.feed {
                    shelves(feed)
                } else {
                    LoadState(
                        isLoading: discover.isLoading, problem: discover.problem,
                        emptyTitle: "Nothing to discover yet",
                        emptyText: "New music appears once you have played a few songs.",
                        symbol: "sparkles"
                    ) { await discover.load(replace: true) }
                    .padding(.horizontal, Theme.Space.l)
                }
            }
            .padding(.vertical, Theme.Space.s)
        }
        .refreshable { await discover.load(replace: true) }
        .pageBackground()
        .navigationTitle("Discover")
        .task {
            await discover.load()
            await app.search.loadIdle()
        }
    }

    @ViewBuilder
    private func shelves(_ feed: HomeFeed) -> some View {
        let lead = feed.madeForYou.first { $0.id == "discover-mix" }
        let others = feed.madeForYou.filter { $0.id != lead?.id && !$0.isDiscovery }
        NewMusicShelf(mixes: feed.madeForYou.filter(\.isDiscovery))
        if let lead {
            LeadMix(mix: lead)
        }
        if !app.discover.releases.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                SectionTitle(title: "New releases", more: app.discover.releases.count > 4 ? .releases : nil)
                VStack(spacing: Theme.Space.s) {
                    ForEach(app.discover.releases.prefix(4)) { ReleaseRow(release: $0) }
                }
                .padding(.horizontal, Theme.Space.l)
            }
        }
        if !feed.recommendedArtists.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                SectionTitle(title: "Artists you might like")
                Shelf(items: feed.recommendedArtists) { ArtistTile(artist: $0) }
            }
        }
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            SectionTitle(title: "Radio by mood")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: Theme.Space.s)], spacing: Theme.Space.s) {
                ForEach(Self.radioMoods, id: \.self) { mood in
                    Button {
                        startRadio(mood)
                    } label: {
                        Label(mood, systemImage: "dot.radiowaves.left.and.right")
                    }
                    .buttonStyle(.secondaryAction)
                    .accessibilityLabel("\(mood) radio")
                    .accessibilityIdentifier("radio.\(mood)")
                }
            }
            .padding(.horizontal, Theme.Space.l)
        }
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                SectionTitle(title: "More mixes")
                Shelf(items: others) { MixTile(mix: $0, width: 156) }
            }
        }
        genres
    }

    @ViewBuilder
    private var genres: some View {
        let genres = app.search.home?.vibeTiles.filter { $0.kind == "genre" } ?? []
        if !genres.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                SectionTitle(title: "Genres in your library")
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 150), spacing: Theme.Space.s)], spacing: Theme.Space.s
                ) {
                    ForEach(genres) { tile in
                        NavigationLink(value: Route.genre(tile.query)) {
                            Text(tile.title)
                        }
                        .buttonStyle(.secondaryAction)
                    }
                }
                .padding(.horizontal, Theme.Space.l)
            }
        }
    }

    private func startRadio(_ mood: String) {
        Task {
            app.messages.show("Starting \(mood) radio")
            let started = await app.services.radio.startMoodRadio(mood, mode: app.radioMode, title: "\(mood) radio")
            if !started, let problem = app.services.radio.lastError {
                app.messages.show(problem, isError: true)
            }
        }
    }
}

/// Discover Mix, with its cover large.
private struct LeadMix: View {
    let mix: MixCard
    @Environment(AppModel.self) private var app
    @State private var isStarting = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            NavigationLink(value: Route.mix(id: mix.id, title: mix.title)) {
                HStack(alignment: .bottom, spacing: Theme.Space.l) {
                    Artwork(mix.artworkURLs.first, side: 132, corner: Theme.Radius.large)
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(mix.title).font(.title2.bold())
                        Text(mix.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("discover.lead")
            Button {
                play()
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .buttonStyle(.primaryAction)
            .disabled(isStarting)
            .accessibilityLabel("Play \(mix.title)")
            .accessibilityIdentifier("discover.lead.play")
        }
        .padding(.horizontal, Theme.Space.l)
    }

    private func play() {
        guard let account = app.services.account else { return }
        isStarting = true
        Task {
            do {
                let detail = try await app.services.api.fetchMix(
                    account: account, mixId: mix.id, mode: app.radioMode
                )
                if app.services.isStill(account) {
                    app.actions.play(detail.tracks, startAt: 0, context: .mix(mix.title, id: mix.id))
                }
            } catch {
                if app.services.isStill(account) {
                    app.messages.failure("Couldn't start \(mix.title)", error)
                }
            }
            isStarting = false
        }
    }
}

struct ReleaseRow: View {
    let release: Release

    var body: some View {
        NavigationLink(value: Route.album(id: release.id, title: release.title)) {
            HStack(spacing: Theme.Space.m) {
                LinkRow(title: release.title, subtitle: details, url: release.artworkURL, subtitleLines: 2)
                Spacer(minLength: 0)
                if !release.inLibrary { NewTag() }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("release.\(release.id)")
    }

    private var details: String {
        let kind = switch release.kind {
        case .album: "Album"
        case .ep: "EP"
        case .single: "Single"
        }
        // The year only says something for an older release.
        let date = Format.day(release.releaseDate).map { day in
            Calendar.current.isDate(day, equalTo: Date(), toGranularity: .year)
                ? day.formatted(.dateTime.day().month())
                : day.formatted(.dateTime.day().month().year())
        }
        return [release.artist, kind, date].compactMap { $0 }.joined(separator: " · ")
    }
}
