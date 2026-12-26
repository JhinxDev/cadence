import CadenceCore
import SwiftUI

/// A section title, with "See all" when there is more.
struct SectionTitle: View {
    let title: String
    var note: String?
    var more: Route?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title2.bold())
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                if let note {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let more {
                NavigationLink(value: more) {
                    Text("See all")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.accentInk)
                        .frame(minWidth: 44, minHeight: 32)
                }
                .accessibilityLabel("See all, \(title)")
            }
        }
        .padding(.horizontal, Theme.Space.l)
    }
}

/// One line above old content when something went wrong.
struct ProblemLine: View {
    let text: String
    var retry: (() async -> Void)?

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(Theme.danger)
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let retry {
                Button("Retry") { Task { await retry() } }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accentInk)
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        .padding(.horizontal, Theme.Space.l)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("problem.line")
    }
}

/// What a screen shows while its first content is on the way, or when there is none.
struct LoadState: View {
    let isLoading: Bool
    let problem: String?
    let emptyTitle: String
    let emptyText: String
    let symbol: String
    var retry: (() async -> Void)?

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .controlSize(.large)
                    .accessibilityLabel("Loading")
            } else if let problem {
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "exclamationmark.circle")
                } description: {
                    Text(problem)
                } actions: {
                    if let retry {
                        Button("Retry") { Task { await retry() } }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                    }
                }
            } else {
                ContentUnavailableView(emptyTitle, systemImage: symbol, description: Text(emptyText))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}

/// The top of an album, mix, playlist or artist: large cover, title and a few lines.
struct CollectionHeader<Lines: View>: View {
    let title: String
    let url: String?
    var round = false
    @ViewBuilder var lines: Lines

    var body: some View {
        VStack(spacing: Theme.Space.s) {
            Artwork(url, side: 220, corner: Theme.Radius.large, round: round)
                .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
                .padding(.bottom, Theme.Space.s)
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            lines
                .font(.subheadline)
                .foregroundStyle(Theme.inkSecondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Space.s)
    }
}

/// Play and Shuffle for a list, with room for one more button.
struct PlayButtons<Extra: View>: View {
    let tracks: [Track]
    let context: PlaybackContext
    @ViewBuilder var extra: Extra
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Theme.Space.s))
            : AnyLayout(HStackLayout(spacing: Theme.Space.s))
        let shown = app.actions.shown(tracks)
        layout {
            Button {
                app.actions.play(shown, startAt: 0, context: context)
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .buttonStyle(.primaryAction)
            .accessibilityIdentifier("list.play")
            Button {
                app.actions.play(shown, context: context, shuffled: true)
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            .buttonStyle(.secondaryAction)
            .accessibilityIdentifier("list.shuffle")
            extra
        }
        .disabled(shown.isEmpty)
    }
}

extension PlayButtons where Extra == EmptyView {
    init(tracks: [Track], context: PlaybackContext) {
        self.init(tracks: tracks, context: context) { EmptyView() }
    }
}

/// Download state of a whole album, playlist or mix.
struct DownloadButton: View {
    let tracks: [Track]
    let groupId: String
    let title: String
    let kind: DownloadGroupKind
    @Environment(AppModel.self) private var app

    var body: some View {
        let downloads = app.services.downloads
        let wanted = tracks.filter { app.actions.isInLibrary($0) }
        let done = wanted.filter { downloads.isDownloaded($0.id) }.count
        let running = downloads.progress(groupId: groupId).map { $0.remaining > 0 } ?? false

        if !wanted.isEmpty {
            Button {
                if done == wanted.count {
                    app.router.confirmation = Confirmation(
                        title: "Remove download?",
                        message: "\(title) stays in your library.",
                        button: "Remove"
                    ) {
                        wanted.forEach { downloads.remove(trackId: $0.id) }
                        downloads.removeGroup(id: groupId)
                    }
                } else if running {
                    downloads.cancelGroup(id: groupId)
                } else {
                    app.actions.download(wanted, groupId: groupId, title: title, kind: kind)
                }
            } label: {
                if done == wanted.count {
                    Label("Downloaded", systemImage: "checkmark.circle.fill")
                } else if running {
                    Label("\(done) of \(wanted.count)", systemImage: "xmark.circle")
                        .monospacedDigit()
                } else {
                    Label("Download", systemImage: "arrow.down.circle")
                }
            }
            .buttonStyle(.secondaryAction)
            .accessibilityLabel(
                done == wanted.count ? "Downloaded" : running ? "Cancel download" : "Download"
            )
            .accessibilityIdentifier("list.download")
        }
    }
}

// MARK: - Cards

/// An album in a shelf or grid. Opens the album page.
struct AlbumTile: View {
    let album: AlbumCard
    var width: CGFloat?
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationLink(value: Route.album(id: album.id, title: album.title)) {
            TileLabel(
                title: album.title,
                subtitle: [album.artist, album.year.map(String.init)].compactMap { $0 }.joined(separator: " · "),
                url: album.artworkURL,
                width: width
            )
        }
        .buttonStyle(.pressable)
        .contextMenu {
            Button("Go to artist", systemImage: "music.mic") {
                app.router.open(.artist(name: album.artist, id: nil))
            }
        }
        .accessibilityIdentifier("album.tile.\(album.id)")
    }
}

struct ArtistTile: View {
    let artist: ArtistCard
    var width: CGFloat = 120

    var body: some View {
        NavigationLink(value: Route.artist(name: artist.name, id: artist.inLibrary ? artist.id : nil)) {
            TileLabel(
                title: artist.name, subtitle: artist.reason, url: artist.artworkURL, width: width, round: true
            )
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("artist.tile.\(artist.name)")
    }
}

struct MixTile: View {
    let mix: MixCard
    var width: CGFloat?

    var body: some View {
        NavigationLink(value: Route.mix(id: mix.id, title: mix.title)) {
            TileLabel(title: mix.title, subtitle: mix.subtitle, url: mix.artworkURLs.first, width: width)
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("mix.tile.\(mix.id)")
    }
}

/// Cover above a title and one line. A nil width fills the column.
struct TileLabel: View {
    let title: String
    let subtitle: String
    let url: String?
    var width: CGFloat?
    var round = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: round ? .center : .leading, spacing: Theme.Space.xs) {
            if let width {
                Artwork(url, side: width, corner: Theme.Radius.card, round: round)
            } else {
                Artwork(url, filling: 180, round: round)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(Theme.inkSecondary)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
        }
        .multilineTextAlignment(round ? .center : .leading)
        .frame(width: width, alignment: round ? .center : .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A horizontal row of tiles.
struct Shelf<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    @ViewBuilder let tile: (Item) -> Tile

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Theme.Space.m) {
                ForEach(items) { tile($0) }
            }
            .padding(.horizontal, Theme.Space.l)
        }
    }
}

/// The grid used for albums and mixes: two columns on a phone, more when wide.
let tileColumns = [GridItem(.adaptive(minimum: 150), spacing: Theme.Space.m, alignment: .top)]

/// A row that opens a page: cover or picture, title and one line.
struct LinkRow: View {
    let title: String
    let subtitle: String
    let url: String?
    var round = false
    var symbol: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(Theme.accentInk)
                    .frame(width: 48, height: 48)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row))
                    .accessibilityHidden(true)
            } else {
                Artwork(url, side: 48, round: round)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                }
            }
        }
        .frame(minHeight: 48)
    }
}
