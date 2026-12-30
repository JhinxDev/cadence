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

/// Liked albums as a shelf, then the liked songs, both with the latest like first.
struct LikedView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let library = app.library
        let albums = library.likedAlbums
        let songs = library.liked
        List {
            if !library.hasLoadedLikes && albums.isEmpty && songs.isEmpty {
                LoadState(
                    isLoading: library.problem == nil, problem: library.problem,
                    emptyTitle: "Nothing liked yet", emptyText: "Songs and albums you like appear here.",
                    symbol: "heart"
                ) { await library.loadLiked() }
                .plainRow()
            } else {
                header("Albums", more: albums.count > 2 ? .likedAlbums : nil)
                if albums.isEmpty {
                    note("No liked albums yet. Tap the heart on an album.")
                } else {
                    Shelf(items: albums) { AlbumTile(album: $0, width: 140) }
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                header("Songs", note: songs.isEmpty ? nil : Format.summary(songs))
                if songs.isEmpty {
                    note("No liked songs yet. Songs you like with the heart appear here.")
                } else {
                    PlayButtons(tracks: songs, context: Self.context) {
                        DownloadButton(tracks: songs, groupId: "liked", title: "Liked songs", kind: .playlist)
                    }
                    .plainRow()
                    SongRows(tracks: songs, context: Self.context)
                }
            }
        }
        .buttonStyle(.borderless)
        .pageList()
        .navigationTitle("Liked")
        .refreshable { await app.library.loadLiked() }
        .task { await app.library.loadLiked() }
    }

    static let context = PlaybackContext.playlist("Liked songs", id: "liked")

    private func header(_ title: String, note: String? = nil, more: Route? = nil) -> some View {
        SectionTitle(title: title, note: note, more: more)
            .padding(.top, Theme.Space.l)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Theme.inkSecondary)
            .plainRow()
    }
}

struct LikedAlbumsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let albums = app.library.likedAlbums
        ScrollView {
            if albums.isEmpty {
                ContentUnavailableView(
                    "No liked albums yet", systemImage: "heart",
                    description: Text("Tap the heart on an album.")
                )
            }
            LazyVGrid(columns: tileColumns, spacing: Theme.Space.l) {
                ForEach(albums) { AlbumTile(album: $0) }
            }
            .padding(Theme.Space.l)
        }
        .pageBackground()
        .navigationTitle("Liked albums")
        .refreshable { await app.library.loadLiked() }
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
                SongRows(tracks: tracks, onShow: { songs.loadMore(after: $0) })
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
