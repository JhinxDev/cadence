import CadenceCore
import SwiftUI

private enum PlaylistOrder: String, CaseIterable {
    case recent, name, songs

    var title: String {
        switch self {
        case .recent: "Recently changed"
        case .name: "A to Z"
        case .songs: "Most songs"
        }
    }
}

struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @State private var filter = ""
    @State private var playlistOrder = PlaylistOrder.recent
    @State private var downloadOrder = DownloadOrder.recent
    @State private var isNaming = false
    @State private var newName = ""

    var body: some View {
        let section = app.library.section
        content
            .safeAreaInset(edge: .top, spacing: 0) { SectionChips() }
            .pageBackground()
            .navigationTitle("Library")
            .searchable(text: $filter, prompt: "Filter \(section.title.lowercased())")
            .autocorrectionDisabled()
            .toolbar {
                if section == .playlists {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New playlist", systemImage: "plus") { isNaming = true }
                            .accessibilityIdentifier("library.newPlaylist")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { sortMenu }
            }
            .alert("New playlist", isPresented: $isNaming) {
                TextField("Name", text: $newName)
                Button("Create") {
                    let name = newName
                    newName = ""
                    Task { _ = await app.actions.createPlaylist(name: name, tracks: []) }
                }
                Button("Cancel", role: .cancel) { newName = "" }
            }
            .onChange(of: section) { filter = "" }
            .task {
                if !app.library.hasLoadedOverview { await app.library.loadOverview() }
            }
    }

    @ViewBuilder
    private var content: some View {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        switch app.library.section {
        case .playlists: PlaylistList(filter: query, order: playlistOrder) { isNaming = true }
        case .albums: AlbumGrid(filter: query)
        case .artists: ArtistList(filter: query)
        case .songs: SongList(filter: query)
        case .downloads: DownloadsList(filter: query, order: downloadOrder)
        }
    }

    private var sortMenu: some View {
        @Bindable var library = app.library
        return Menu("Sort", systemImage: "arrow.up.arrow.down") {
            switch library.section {
            case .playlists:
                Picker("Sort", selection: $playlistOrder) {
                    ForEach(PlaylistOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            case .albums:
                Picker("Sort", selection: $library.albumOrder) {
                    ForEach(AlbumOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            case .artists:
                Picker("Sort", selection: $library.artistOrder) {
                    ForEach(ArtistOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            case .songs:
                Picker("Sort", selection: $library.songOrder) {
                    ForEach(SongOrder.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            case .downloads:
                Picker("Sort", selection: $downloadOrder) {
                    ForEach(DownloadOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
        }
        .accessibilityIdentifier("library.sort")
    }
}

private struct SectionChips: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollViewReader { proxy in
            chips
                // The chips that don't fit come into view as their neighbor is chosen.
                .onChange(of: app.library.section) { _, section in
                    withAnimation { proxy.scrollTo(section, anchor: .center) }
                }
                .onAppear { proxy.scrollTo(app.library.section, anchor: .center) }
        }
        // Only behind the chips: reaching further up it would hide the large title.
        .background(Theme.canvas, ignoresSafeAreaEdges: [])
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.s) {
                ForEach(LibrarySection.allCases) { section in
                    let isSelected = app.library.section == section
                    Button {
                        app.library.section = section
                    } label: {
                        Text(section.title)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, Theme.Space.l)
                            .frame(minHeight: 36)
                            .background(isSelected ? Theme.accent : Theme.surfaceRaised, in: Capsule())
                            .foregroundStyle(isSelected ? Color.white : Theme.ink)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.pressable)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("library.\(section.rawValue)")
                    .id(section)
                }
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.vertical, Theme.Space.xs)
        }
    }
}

// MARK: - Playlists

private struct PlaylistList: View {
    let filter: String
    let order: PlaylistOrder
    let create: () -> Void
    @Environment(AppModel.self) private var app

    private var playlists: [PlaylistSummary] {
        var all = app.library.playlists
        if !filter.isEmpty {
            all = all.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        }
        switch order {
        case .recent: return all
        case .name: return all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .songs: return all.sorted { $0.songCount > $1.songCount }
        }
    }

    /// "12 songs, 2 albums", without what there is none of.
    private var likedSummary: String {
        let songs = app.library.liked.count
        let albums = app.library.likedAlbums.count
        return [
            songs > 0 ? Format.songs(songs) : nil,
            albums > 0 ? "\(albums) \(albums == 1 ? "album" : "albums")" : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        List {
            if filter.isEmpty {
                NavigationLink(value: Route.liked) {
                    LinkRow(title: "Liked", subtitle: likedSummary, url: nil, symbol: "heart.fill")
                }
                .plainRow()
                .accessibilityIdentifier("library.liked")
            }
            ForEach(playlists) { playlist in
                NavigationLink(value: Route.playlist(playlist)) {
                    LinkRow(title: playlist.name, subtitle: Format.songs(playlist.songCount), url: playlist.artworkURL)
                }
                .plainRow()
                .accessibilityIdentifier("playlist.row.\(playlist.name)")
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("Delete", systemImage: "trash") { confirmDelete(playlist) }
                        .tint(Theme.danger)
                }
            }
            if playlists.isEmpty && filter.isEmpty {
                LoadState(
                    isLoading: !app.library.hasLoadedOverview, problem: app.library.problem,
                    emptyTitle: "No playlists yet",
                    emptyText: "Make one here or from any song's menu.",
                    symbol: "music.note.list"
                ) { await app.library.loadPlaylists() }
                .plainRow()
                if app.library.hasLoadedOverview && app.library.problem == nil {
                    Button("New playlist", systemImage: "plus", action: create)
                        .buttonStyle(.secondaryAction)
                        .plainRow()
                }
            }
        }
        .pageList()
        .refreshable { await app.library.loadOverview() }
    }

    private func confirmDelete(_ playlist: PlaylistSummary) {
        app.router.confirmation = Confirmation(
            title: "Delete \(playlist.name)?",
            message: "The playlist is removed from your server. The songs stay.",
            button: "Delete"
        ) {
            guard let account = app.services.account else { return }
            Task {
                do {
                    try await app.services.musicService?.deletePlaylist(id: playlist.id)
                    guard app.services.isStill(account) else { return }
                    app.services.pages.remove("playlist:\(playlist.id)")
                    app.router.close(playlistId: playlist.id)
                    await app.library.loadPlaylists()
                } catch {
                    guard app.services.isStill(account) else { return }
                    app.messages.failure("Couldn't delete the playlist", error)
                }
            }
        }
    }
}

// MARK: - Albums

private struct AlbumGrid: View {
    let filter: String
    @Environment(AppModel.self) private var app
    @State private var matches: [AlbumCard]?
    /// Why the filter has nothing to show, and how often it was tried again.
    @State private var searchProblem: String?
    @State private var attempt = 0

    var body: some View {
        let pager = app.library.albums
        let albums = filter.isEmpty ? pager.items : (matches ?? [])
        ScrollView {
            if let problem = pager.problem, !albums.isEmpty {
                ProblemLine(text: problem) { await pager.reload() }
            }
            LazyVGrid(columns: tileColumns, spacing: Theme.Space.l) {
                ForEach(albums) { album in
                    AlbumTile(album: album)
                        .onAppear { if filter.isEmpty { pager.loadMore(after: album) } }
                }
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.vertical, Theme.Space.s)
            if albums.isEmpty {
                LoadState(
                    isLoading: filter.isEmpty
                        ? pager.problem == nil && !pager.hasLoaded : matches == nil && searchProblem == nil,
                    problem: filter.isEmpty ? pager.problem : searchProblem,
                    emptyTitle: filter.isEmpty ? "No albums yet" : "No albums match",
                    emptyText: filter.isEmpty ? "Albums in your library appear here." : "Try another name.",
                    symbol: "square.stack"
                ) {
                    if filter.isEmpty { await pager.reload() } else { attempt += 1 }
                }
                .padding(.horizontal, Theme.Space.l)
            } else if pager.isLoading {
                ProgressView().padding()
            }
        }
        .refreshable { await pager.reload() }
        .task { if !pager.hasLoaded { await pager.reload() } }
        .task(id: "\(attempt) \(filter)") {
            matches = nil
            searchProblem = nil
            guard !filter.isEmpty, let account = app.services.account else { return }
            pager.cancelMore()
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            do {
                let found = try await app.services.subsonic.search(
                    account: account, query: filter, songCount: 0, albumCount: 200, artistCount: 0
                )
                guard !Task.isCancelled else { return }
                matches = found.libraryAlbums
            } catch {
                guard !Task.isCancelled else { return }
                searchProblem = error.readableMessage
            }
        }
    }
}

// MARK: - Artists

private struct ArtistList: View {
    let filter: String
    @Environment(AppModel.self) private var app

    var body: some View {
        let pager = app.library.artists
        let artists = filter.isEmpty
            ? pager.items
            : pager.items.filter { $0.name.localizedCaseInsensitiveContains(filter) }
        let showsIndex = app.library.artistOrder == .name && filter.isEmpty && artists.count > 30
        ScrollViewReader { proxy in
            List {
                ForEach(artists) { artist in
                    NavigationLink(value: Route.artist(name: artist.name, id: artist.id)) {
                        LinkRow(title: artist.name, subtitle: artist.reason, url: artist.artworkURL, round: true)
                    }
                    // Room for the letters along the edge.
                    .plainRow(trailing: showsIndex ? Theme.Space.xxl : Theme.Space.l)
                    .id(artist.id)
                    .accessibilityIdentifier("artist.row.\(artist.name)")
                }
                if artists.isEmpty {
                    LoadState(
                        isLoading: !pager.hasLoaded && pager.problem == nil, problem: pager.problem,
                        emptyTitle: filter.isEmpty ? "No artists yet" : "No artists match",
                        emptyText: filter.isEmpty ? "Artists in your library appear here." : "Try another name.",
                        symbol: "music.mic"
                    ) { await pager.reload() }
                    .plainRow()
                }
            }
            .pageList()
            .overlay(alignment: .trailing) {
                if showsIndex {
                    IndexStrip(letters: letters(artists)) { letter in
                        if let first = artists.first(where: { initial($0.name) == letter }) {
                            proxy.scrollTo(first.id, anchor: .top)
                        }
                    }
                }
            }
        }
        .refreshable { await pager.reload() }
        .task { if !pager.hasLoaded { await pager.reload() } }
    }

    private func initial(_ name: String) -> String {
        guard let first = name.folding(options: .diacriticInsensitive, locale: .current).first,
              first.isLetter else { return "#" }
        return String(first).uppercased()
    }

    private func letters(_ artists: [ArtistCard]) -> [String] {
        var seen: [String] = []
        for artist in artists where seen.last != initial(artist.name) {
            seen.append(initial(artist.name))
        }
        return seen
    }
}

/// Letters along the edge; drag to jump. VoiceOver users have the filter field.
private struct IndexStrip: View {
    let letters: [String]
    let jump: (String) -> Void
    @State private var current: String?

    var body: some View {
        GeometryReader { proxy in
            let step = min(18, proxy.size.height / CGFloat(max(letters.count, 1)))
            VStack(spacing: 0) {
                ForEach(letters, id: \.self) { letter in
                    Text(letter)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accentInk)
                        .frame(width: 24, height: step)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let index = Int(value.location.y / step)
                guard letters.indices.contains(index), letters[index] != current else { return }
                current = letters[index]
                jump(letters[index])
            }.onEnded { _ in current = nil })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 24)
        .dynamicTypeSize(.large)
        .accessibilityHidden(true)
    }
}

// MARK: - Songs

private struct SongList: View {
    let filter: String
    @Environment(AppModel.self) private var app
    @State private var matches: [Track]?
    @State private var searchProblem: String?
    @State private var attempt = 0

    var body: some View {
        let pager = app.library.songs
        let songs = filter.isEmpty ? pager.items : (matches ?? [])
        List {
            if let problem = pager.problem, !songs.isEmpty {
                ProblemLine(text: problem) { await pager.reload() }
                    .plainRow()
            }
            if songs.isEmpty {
                LoadState(
                    isLoading: filter.isEmpty
                        ? pager.problem == nil && !pager.hasLoaded : matches == nil && searchProblem == nil,
                    problem: filter.isEmpty ? pager.problem : searchProblem,
                    emptyTitle: filter.isEmpty ? "No songs yet" : "No songs match",
                    emptyText: filter.isEmpty ? "Songs in your library appear here." : "Try another title.",
                    symbol: "music.note"
                ) {
                    if filter.isEmpty { await pager.reload() } else { attempt += 1 }
                }
                .plainRow()
            } else {
                PlayButtons(tracks: songs, context: .tracks)
                    .plainRow()
                SongRows(tracks: songs, onShow: { track in
                    if filter.isEmpty { pager.loadMore(after: track) }
                })
                if pager.isLoading {
                    ProgressView().frame(maxWidth: .infinity).plainRow()
                }
            }
        }
        .buttonStyle(.borderless)
        .pageList()
        .refreshable { await pager.reload() }
        .task { if !pager.hasLoaded { await pager.reload() } }
        .task(id: "\(attempt) \(filter)") {
            matches = nil
            searchProblem = nil
            guard !filter.isEmpty, let account = app.services.account else { return }
            pager.cancelMore()
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            do {
                let found = try await app.services.subsonic.search(
                    account: account, query: filter, songCount: 200, albumCount: 0, artistCount: 0
                )
                guard !Task.isCancelled else { return }
                matches = found.libraryTracks
            } catch {
                guard !Task.isCancelled else { return }
                searchProblem = error.readableMessage
            }
        }
    }
}
