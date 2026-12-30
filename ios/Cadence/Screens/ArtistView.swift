import CadenceCore
import SwiftUI

struct ArtistView: View {
    let name: String
    let artistId: String?

    /// What the page shows besides the songs, kept so that coming back to it is instant.
    private struct Content {
        var profile: ArtistProfile?
        /// What a server without artist pages knows.
        var albums: [AlbumCard] = []
        var picture: String?
    }

    @Environment(AppModel.self) private var app
    @State private var fetched: Content?
    @State private var isLoading = true
    @State private var problem: String?

    private var key: String { "artist:\(name)" }

    var body: some View {
        let content = fetched ?? app.services.pages.entry(key, as: Content.self)?.value
        let profile = content?.profile
        let albums = content?.albums ?? []
        let picture = profile?.pictureURL ?? content?.picture
        let yours = app.actions.shown(profile?.libraryTracks ?? [])
        let listing = app.artistSongs.listings[name]
        // Until the whole list is there, what the page knows stands in for it.
        let songs = app.artistSongs.songs(name, known: (profile?.topTracks ?? []) + (profile?.libraryTracks ?? []))
        let isReading = listing?.isLoading ?? false

        List {
            CollectionHeader(title: name, url: picture, round: true) {
                if let profile {
                    Text(facts(profile))
                }
            }
            .plainRow()

            ArtistPlayButtons(name: name, songs: songs)
                .plainRow()

            if isHidden(profile) {
                Text("Cadence doesn't suggest this artist. You can change that in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.inkSecondary)
                    .plainRow()
            }

            if content != nil, let problem = problem ?? listing?.problem {
                ProblemLine(text: problem) { await reload() }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if profile == nil && albums.isEmpty && songs.isEmpty {
                LoadState(
                    isLoading: isLoading || isReading, problem: problem ?? listing?.problem,
                    emptyTitle: "Nothing by this artist", emptyText: "Songs appear here once there are some.",
                    symbol: "music.mic"
                ) { await reload() }
                .plainRow()
            }

            if !songs.isEmpty {
                header("Songs")
                SongRows(
                    tracks: Array(songs.prefix(5)), context: ArtistSongsModel.context(name),
                    onPlay: { app.artistSongs.play(name, songs: songs, startAt: $0) }
                )
                NavigationLink(value: Route.artistSongs(name: name)) {
                    HStack {
                        Text("All songs")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.accentInk)
                        Spacer()
                        Text("\(songs.count)")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(Theme.inkSecondary)
                    }
                    .frame(minHeight: 44)
                }
                .plainRow()
                .accessibilityIdentifier("artist.allSongs")
                if isReading {
                    MoreSongsNote().plainRow()
                }
            }
            if !yours.isEmpty {
                header("Your songs", more: yours.count > 5 ? .songs(title: name, tracks: yours) : nil)
                SongRows(tracks: Array(yours.prefix(5)))
            }
            if let profile {
                releases("Albums", profile.releases.filter { $0.kind == .album })
                releases("EPs", profile.releases.filter { $0.kind == .ep })
                releases("Singles", profile.releases.filter { $0.kind == .single })
                if !profile.relatedArtists.isEmpty {
                    header("Similar artists")
                    Shelf(items: profile.relatedArtists) { ArtistTile(artist: $0) }
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            } else if !albums.isEmpty {
                header("Albums")
                Shelf(items: albums) { AlbumTile(album: $0, width: 140) }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .buttonStyle(.borderless)
        .pageList(wash: picture)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if app.services.has(.feedback) && !isHidden(profile) {
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Don't play again", systemImage: "nosign") {
                        Task { await app.actions.hide(artist: name) }
                    }
                }
                .accessibilityIdentifier("artist.more")
            }
        }
        .task {
            app.artistSongs.load(name)
            if let kept = app.services.pages.entry(key, as: Content.self) {
                fetched = kept.value
                if kept.isFresh { return }
            }
            await load()
        }
    }

    private func isHidden(_ profile: ArtistProfile?) -> Bool {
        app.actions.hiddenArtists.contains(name) || profile?.blocked == true
    }

    private func header(_ title: String, more: Route? = nil) -> some View {
        SectionTitle(title: title, more: more)
            .padding(.top, Theme.Space.l)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private func releases(_ title: String, _ items: [Release]) -> some View {
        if !items.isEmpty {
            header(title)
            ForEach(items) { ReleaseRow(release: $0).plainRow() }
        }
    }

    private func facts(_ profile: ArtistProfile) -> String {
        var parts = Array(profile.genres.prefix(2))
        if profile.plays > 0 {
            parts.append("\(profile.plays) \(profile.plays == 1 ? "play" : "plays")")
        }
        return parts.joined(separator: " · ")
    }

    private func reload() async {
        app.artistSongs.load(name)
        await load()
    }

    private func load() async {
        guard let account = app.services.account, let music = app.services.musicService else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let content: Content
            if let profile = try await music.artistProfile(name: name) {
                content = Content(profile: profile)
            } else {
                content = try await fromLibrary(account)
            }
            guard app.services.isStill(account) else { return }
            fetched = content
            app.services.pages.store(content, for: key)
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.readableMessage
        }
    }

    private func fromLibrary(_ account: UserAccount) async throws -> Content {
        let subsonic = app.services.subsonic
        let found = try await subsonic.search(account: account, query: name, songCount: 0, albumCount: 0)
        let match = found.artists.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        var content = Content(picture: match?.artworkURL)
        guard let id = match?.id ?? artistId else { return content }
        content.albums = try await subsonic.fetchArtistAlbums(account: account, artistId: id).items
        return content
    }
}
