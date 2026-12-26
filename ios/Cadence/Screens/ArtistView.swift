import CadenceCore
import SwiftUI

struct ArtistView: View {
    let name: String
    let artistId: String?

    @Environment(AppModel.self) private var app
    @State private var profile: ArtistProfile?
    /// What a server without artist pages knows.
    @State private var albums: [AlbumCard] = []
    @State private var songs: [Track] = []
    @State private var picture: String?
    @State private var isLoading = true
    @State private var problem: String?

    private var isEmpty: Bool { profile == nil && albums.isEmpty && songs.isEmpty }

    var body: some View {
        let yours = app.actions.shown(profile?.libraryTracks ?? songs)
        let popular = app.actions.shown(profile?.topTracks ?? [])

        List {
            CollectionHeader(title: name, url: profile?.pictureURL ?? picture, round: true) {
                if let profile {
                    Text(facts(profile))
                }
            }
            .plainRow()

            HStack(spacing: Theme.Space.s) {
                Button {
                    app.actions.play(yours.isEmpty ? popular : yours, startAt: 0)
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .buttonStyle(.primaryAction)
                .disabled(yours.isEmpty && popular.isEmpty)
                .accessibilityIdentifier("list.play")
                Button {
                    startRadio()
                } label: {
                    Label("Radio", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(.secondaryAction)
                .accessibilityIdentifier("artist.radio")
            }
            .plainRow()

            if isHidden {
                Text("Cadence doesn't suggest this artist. You can change that in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.inkSecondary)
                    .plainRow()
            }

            if isEmpty {
                LoadState(
                    isLoading: isLoading, problem: problem,
                    emptyTitle: "Nothing by this artist", emptyText: "Songs appear here once there are some.",
                    symbol: "music.mic"
                ) { await load() }
                .plainRow()
            }

            if !yours.isEmpty {
                header("Your songs", more: yours.count > 5 ? .songs(title: name, tracks: yours) : nil)
                SongRows(tracks: Array(yours.prefix(5)))
            }
            if !popular.isEmpty {
                header("Popular songs")
                SongRows(tracks: Array(popular.prefix(10)))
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
        .pageList(wash: profile?.pictureURL ?? picture)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if app.services.has(.feedback) && !isHidden {
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Don't play again", systemImage: "nosign") {
                        Task { await app.actions.hide(artist: name) }
                    }
                }
                .accessibilityIdentifier("artist.more")
            }
        }
        .task {
            guard isEmpty else { return }
            await load()
        }
    }

    private var isHidden: Bool {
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

    private func startRadio() {
        Task {
            app.messages.show("Starting \(name) radio")
            let started = await app.services.radio.startArtistRadio(
                name, mode: app.radioMode, title: "\(name) radio"
            )
            if !started, let problem = app.services.radio.lastError {
                app.messages.show(problem, isError: true)
            }
        }
    }

    private func load() async {
        guard let account = app.services.account, let music = app.services.musicService else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            if let found = try await music.artistProfile(name: name) {
                profile = found
            } else {
                try await loadFromLibrary(account)
            }
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.readableMessage
        }
    }

    private func loadFromLibrary(_ account: UserAccount) async throws {
        let subsonic = app.services.subsonic
        let found = try await subsonic.search(account: account, query: name, songCount: 0, albumCount: 0)
        let match = found.artists.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        picture = match?.artworkURL
        guard let id = match?.id ?? artistId else { return }
        albums = try await subsonic.fetchArtistAlbums(account: account, artistId: id).items
        songs = try await subsonic.fetchArtistSongs(account: account, artistId: id).items
    }
}
