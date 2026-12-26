import CadenceCore
import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var search = app.search
        List {
            if search.query.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchIdle()
            } else if let results = search.results {
                SearchSections(results: results)
            } else {
                LoadState(
                    isLoading: search.isSearching, problem: search.problem,
                    emptyTitle: "Search", emptyText: "Type a song, artist or album.",
                    symbol: "magnifyingglass"
                ) { await app.search.search() }
                .plainRow()
            }
        }
        .buttonStyle(.borderless)
        .pageList()
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Search")
        .searchable(
            text: $search.query, placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Songs, artists, albums"
        )
        .autocorrectionDisabled()
        .onSubmit(of: .search) { app.search.remember() }
        .task(id: search.query) { await app.search.search() }
        .task { await app.search.loadIdle() }
    }
}

private struct SearchHeader: View {
    let title: String
    var more: Route?

    var body: some View {
        SectionTitle(title: title, more: more)
            .padding(.top, Theme.Space.m)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// Before anything is typed.
private struct SearchIdle: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let search = app.search
        let suggestions = app.services.isCompanion ? search.home?.suggestedQueries ?? [] : []
        let tiles = app.services.isCompanion ? search.home?.vibeTiles ?? [] : []

        if !search.recents.isEmpty {
            HStack {
                Text("Recent searches")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Clear all") { search.removeRecent(nil) }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accentInk)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("search.clear")
            }
            .plainRow()
            ForEach(search.recents, id: \.self) { text in
                HStack(spacing: Theme.Space.m) {
                    Button {
                        search.query = text
                    } label: {
                        HStack(spacing: Theme.Space.m) {
                            Image(systemName: "clock")
                                .foregroundStyle(Theme.inkMuted)
                                .accessibilityHidden(true)
                            Text(text)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("search.recent.\(text)")
                    Button {
                        search.removeRecent(text)
                    } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(Theme.inkMuted)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Delete \(text)")
                }
                .plainRow()
            }
        }
        if !suggestions.isEmpty {
            SearchHeader(title: "Suggestions")
            ForEach(suggestions) { item in
                Button {
                    search.query = item.query
                } label: {
                    LinkRow(title: item.title, subtitle: item.subtitle, url: item.artworkURL, symbol: symbol(item))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .plainRow()
            }
        }
        if !tiles.isEmpty {
            SearchHeader(title: "Moods and genres")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: Theme.Space.s)], spacing: Theme.Space.s) {
                ForEach(tiles) { tile in
                    Button(tile.title) { open(tile) }
                        .buttonStyle(.secondaryAction)
                        .accessibilityIdentifier("search.tile.\(tile.title)")
                }
            }
            .plainRow()
        }
        if search.recents.isEmpty && suggestions.isEmpty && tiles.isEmpty {
            ContentUnavailableView(
                "Search your music", systemImage: "magnifyingglass",
                description: Text("Songs, artists and albums appear as you type.")
            )
            .plainRow()
        }
    }

    private func symbol(_ item: SmartSearchItem) -> String? {
        item.artworkURL == nil ? "magnifyingglass" : nil
    }

    private func open(_ tile: SmartSearchItem) {
        guard tile.kind != "genre" else {
            app.router.open(.genre(tile.query))
            return
        }
        Task {
            app.messages.show("Starting \(tile.title) radio")
            let started = await app.services.radio.startMoodRadio(
                tile.title, mode: app.radioMode, title: "\(tile.title) radio"
            )
            if !started, let problem = app.services.radio.lastError {
                app.messages.show(problem, isError: true)
            }
        }
    }
}

private struct SearchSections: View {
    let results: SearchResults
    @Environment(AppModel.self) private var app

    var body: some View {
        let songs = app.actions.shown(results.libraryTracks + results.discoveryTracks)
        let top = results.artists.first { $0.name.localizedCaseInsensitiveContains(results.query) }

        if songs.isEmpty && results.artists.isEmpty && results.libraryAlbums.isEmpty {
            ContentUnavailableView.search(text: results.query)
                .plainRow()
        } else {
            SearchHeader(title: "Top result")
            if let top {
                ArtistResult(artist: top, subtitle: "Artist")
            } else if let song = songs.first {
                SongRow(track: song) { play(songs, at: 0) }
                    .plainRow(trailing: Theme.Space.s)
            } else if let album = results.libraryAlbums.first {
                AlbumResult(album: album)
            } else if let artist = results.artists.first {
                ArtistResult(artist: artist, subtitle: "Artist")
            }
        }
        if !results.artists.isEmpty {
            SearchHeader(title: "Artists", more: results.artists.count > 3 ? .searchResults(.artists) : nil)
            ForEach(results.artists.prefix(3)) { ArtistResult(artist: $0, subtitle: $0.reason) }
        }
        if !results.libraryAlbums.isEmpty {
            SearchHeader(title: "Albums", more: results.libraryAlbums.count > 3 ? .searchResults(.albums) : nil)
            ForEach(results.libraryAlbums.prefix(3)) { AlbumResult(album: $0) }
        }
        if !songs.isEmpty {
            SearchHeader(title: "Songs", more: songs.count > 6 ? .searchResults(.songs) : nil)
            ForEach(Array(songs.prefix(6).enumerated()), id: \.offset) { index, song in
                SongRow(track: song) { play(songs, at: index) }
                    .plainRow(trailing: Theme.Space.s)
            }
        }
    }

    private func play(_ songs: [Track], at index: Int) {
        app.search.remember()
        app.actions.play(songs, startAt: index)
    }
}

private struct ArtistResult: View {
    let artist: ArtistCard
    let subtitle: String
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            app.search.remember()
            app.router.open(.artist(name: artist.name, id: artist.inLibrary ? artist.id : nil))
        } label: {
            LinkRow(title: artist.name, subtitle: subtitle, url: artist.artworkURL, round: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .plainRow()
        .accessibilityIdentifier("search.artist.\(artist.name)")
    }
}

private struct AlbumResult: View {
    let album: AlbumCard
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            app.search.remember()
            app.router.open(.album(id: album.id, title: album.title))
        } label: {
            LinkRow(title: album.title, subtitle: album.artist, url: album.artworkURL)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .plainRow()
        .accessibilityIdentifier("search.album.\(album.id)")
    }
}

/// "Show all" of one kind.
struct SearchResultsView: View {
    let category: SearchCategory
    @Environment(AppModel.self) private var app

    var body: some View {
        let results = app.search.results
        List {
            switch category {
            case .artists:
                ForEach(results?.artists ?? []) { ArtistResult(artist: $0, subtitle: $0.reason) }
            case .albums:
                ForEach(results?.libraryAlbums ?? []) { AlbumResult(album: $0) }
            case .songs:
                SongRows(tracks: (results?.libraryTracks ?? []) + (results?.discoveryTracks ?? []))
            }
        }
        .buttonStyle(.borderless)
        .pageList()
        .navigationTitle(category.title)
    }
}
