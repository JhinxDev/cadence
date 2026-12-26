import CadenceCore
import SwiftUI

/// A plain list of songs with Play and Shuffle.
struct SongListView: View {
    let title: String
    let tracks: [Track]

    var body: some View {
        List {
            PlayButtons(tracks: tracks, context: .tracks)
                .plainRow()
            SongRows(tracks: tracks)
        }
        .buttonStyle(.borderless)
        .pageList()
        .navigationTitle(title)
    }
}

struct LikedSongsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let tracks = app.library.liked
        List {
            if tracks.isEmpty {
                LoadState(
                    isLoading: !app.library.hasLoadedOverview, problem: app.library.problem,
                    emptyTitle: "No liked songs yet", emptyText: "Songs you like with the heart appear here.",
                    symbol: "heart"
                ) { await app.library.loadLiked() }
                .plainRow()
            } else {
                Text(Format.summary(tracks))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkSecondary)
                    .plainRow()
                PlayButtons(tracks: tracks, context: .playlist("Liked songs", id: "liked")) {
                    DownloadButton(tracks: tracks, groupId: "liked", title: "Liked songs", kind: .playlist)
                }
                .plainRow()
                SongRows(tracks: tracks, context: .playlist("Liked songs", id: "liked"))
            }
        }
        .buttonStyle(.borderless)
        .pageList()
        .navigationTitle("Liked songs")
        .refreshable { await app.library.loadLiked() }
        .task { await app.library.loadLiked() }
    }
}

/// The library songs of one genre.
struct GenreView: View {
    let genre: String

    @Environment(AppModel.self) private var app
    @State private var songs = Pager<Track>()

    var body: some View {
        let tracks = songs.items
        List {
            if tracks.isEmpty {
                LoadState(
                    isLoading: !songs.hasLoaded && songs.problem == nil, problem: songs.problem,
                    emptyTitle: "No \(genre) songs", emptyText: "Your library has none in this genre.",
                    symbol: "guitars"
                ) { await songs.reload() }
                .plainRow()
            } else {
                PlayButtons(tracks: tracks, context: .tracks)
                    .plainRow()
                SongRows(tracks: tracks) { await songs.loadMore(after: $0) }
            }
        }
        .buttonStyle(.borderless)
        .pageList()
        .navigationTitle(genre)
        .task {
            guard !songs.hasLoaded else { return }
            songs.fetch = { offset in
                guard let account = app.services.account else { return nil }
                return try await app.services.subsonic.fetchSongs(
                    account: account, sort: .genre(genre), offset: offset, size: 100
                )
            }
            await songs.reload()
        }
    }
}

struct ReleasesView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            if app.discover.releases.isEmpty {
                LoadState(
                    isLoading: app.discover.isLoading, problem: app.discover.problem,
                    emptyTitle: "No new releases", emptyText: "New music from artists you play appears here.",
                    symbol: "sparkles"
                ) { await app.discover.load(replace: true) }
                .plainRow()
            }
            ForEach(app.discover.releases) { ReleaseRow(release: $0).plainRow() }
        }
        .pageList()
        .navigationTitle("New releases")
        .refreshable { await app.discover.load(replace: true) }
        .task { await app.discover.load() }
    }
}
