import CadenceCore
import SwiftUI

/// A section title, with "See all" when there is more.
struct SectionTitle: View {
    let title: String
    var note: String?
    var more: Route?
    @Environment(AppModel.self) private var app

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
            // A button, not a link: in a list a link would add its own arrow and take the whole row.
            if let more {
                Button {
                    app.router.open(more)
                } label: {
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
                PlaceholderRows()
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

/// The heart of an album, next to Play and Shuffle.
struct AlbumLikeButton: View {
    let album: AlbumDetail
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let liked = app.actions.isLiked(album: album)
        Button {
            Task { await app.actions.setLiked(!liked, album: card) }
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.title3)
                .foregroundStyle(liked ? Theme.accentInk : Theme.ink)
                .frame(minWidth: 44, maxWidth: typeSize.isAccessibilitySize ? .infinity : 44, minHeight: 44)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(liked ? "Remove like" : "Like album")
        .accessibilityIdentifier("album.like")
    }

    private var card: AlbumCard {
        AlbumCard(
            id: album.id, title: album.title, artist: album.artist, year: album.year,
            songCount: album.tracks.count, artworkURL: album.artworkURL, inLibrary: album.inLibrary
        )
    }
}

/// Download state of a whole album, playlist or mix, as an icon next to Play and Shuffle.
struct DownloadButton: View {
    let tracks: [Track]
    let groupId: String
    let title: String
    let kind: DownloadGroupKind
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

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
                        downloads.removeGroup(id: groupId, trackIds: wanted.map(\.id))
                        if wanted.contains(where: { downloads.isDownloaded($0.id) }) {
                            app.messages.show("Songs that are part of another download stay")
                        }
                    }
                } else if running {
                    downloads.cancelGroup(id: groupId)
                } else {
                    app.actions.download(wanted, groupId: groupId, title: title, kind: kind)
                }
            } label: {
                icon(done: done, total: wanted.count, running: running)
                    .frame(
                        minWidth: 44, maxWidth: typeSize.isAccessibilitySize ? .infinity : 44, minHeight: 44
                    )
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(
                done == wanted.count ? "Downloaded" : running ? "Cancel download" : "Download"
            )
            .accessibilityValue(running ? "\(done) of \(wanted.count)" : "")
            .accessibilityIdentifier("list.download")
        }
    }

    /// An arrow to fetch it, a ring with a stop square while it runs, a tick when it is there.
    @ViewBuilder
    private func icon(done: Int, total: Int, running: Bool) -> some View {
        if done == total {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(Theme.success)
        } else if running {
            ZStack {
                Circle().stroke(Theme.ink.opacity(0.2), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: CGFloat(done) / CGFloat(total))
                    .stroke(Theme.accentInk, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "stop.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.ink)
            }
            .frame(width: 22, height: 22)
        } else {
            Image(systemName: "arrow.down.circle")
                .font(.title3)
                .foregroundStyle(Theme.ink)
        }
    }
}

/// Still rows in the shape of the ones on the way.
private struct PlaceholderRows: View {
    var body: some View {
        VStack(spacing: Theme.Space.s) {
            ForEach(0..<6, id: \.self) { row in
                HStack(spacing: Theme.Space.m) {
                    RoundedRectangle(cornerRadius: Theme.Radius.row)
                        .fill(Theme.surfaceRaised)
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        bar(width: row.isMultiple(of: 2) ? 180 : 130, height: 12)
                        bar(width: 90, height: 10)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        Capsule().fill(Theme.surfaceRaised).frame(width: width, height: height)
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
        .contextMenu { AlbumMenuContent(app: app, album: album) }
        .accessibilityIdentifier("album.tile.\(album.id)")
    }
}

/// The long-press menu of an album, worked out when it opens.
private struct AlbumMenuContent: View {
    let app: AppModel
    let album: AlbumCard

    var body: some View {
        if app.actions.canLike(albumId: album.id) {
            let liked = app.actions.isLiked(album: album)
            Button(liked ? "Remove like" : "Like album", systemImage: liked ? "heart.slash" : "heart") {
                Task { await app.actions.toggleLike(album: album) }
            }
        }
        Button("Go to artist", systemImage: "music.mic") {
            app.router.open(.artist(name: album.artist, id: nil))
        }
    }
}

struct ArtistTile: View {
    let artist: ArtistCard
    var width: CGFloat = 120

    var body: some View {
        NavigationLink(value: Route.artist(name: artist.name, id: artist.inLibrary ? artist.id : nil)) {
            TileLabel(
                title: artist.name, subtitle: artist.reason, url: artist.artworkURL, width: width, round: true,
                subtitleLines: 2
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
            TileLabel(
                title: mix.title, subtitle: mix.subtitle, url: mix.artworkURLs.first, width: width, subtitleLines: 2
            )
        }
        .buttonStyle(.pressable)
        .accessibilityIdentifier("mix.tile.\(mix.id)")
    }
}

/// Cover above a title and a short line. A nil width fills the column.
struct TileLabel: View {
    let title: String
    let subtitle: String
    let url: String?
    var width: CGFloat?
    var round = false
    var subtitleLines = 1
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
                // Room is kept so that every tile of a row is as tall as the next.
                .lineLimit(typeSize.isAccessibilitySize ? 3 : subtitleLines, reservesSpace: subtitleLines > 1)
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

extension MixCard {
    /// A playlist of new music only.
    var isDiscovery: Bool { kind == "discovery" }
}

/// The playlists of new music. Nothing when there are none.
struct NewMusicShelf: View {
    let mixes: [MixCard]

    var body: some View {
        if !mixes.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                SectionTitle(title: "New music for you")
                Shelf(items: mixes) { MixTile(mix: $0, width: 156) }
            }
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
    var subtitleLines = 1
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
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : subtitleLines)
                }
            }
        }
        .frame(minHeight: 48)
    }
}
