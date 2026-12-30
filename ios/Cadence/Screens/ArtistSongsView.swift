import CadenceCore
import SwiftUI

/// Every song by one artist.
struct ArtistSongsView: View {
    let name: String
    @Environment(AppModel.self) private var app

    var body: some View {
        let listing = app.artistSongs.listings[name]
        let songs = app.artistSongs.songs(name)
        let isLoading = listing?.isLoading ?? false
        List {
            ArtistPlayButtons(name: name, songs: songs)
                .plainRow()
            if songs.isEmpty {
                LoadState(
                    isLoading: isLoading, problem: listing?.problem,
                    emptyTitle: "No songs", emptyText: "Songs appear here once there are some.",
                    symbol: "music.mic"
                ) { app.artistSongs.load(name) }
                .plainRow()
            } else {
                Text(Format.summary(songs))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkSecondary)
                    .plainRow()
                if isLoading {
                    MoreSongsNote().plainRow()
                } else if let problem = listing?.problem {
                    ProblemLine(text: problem) { app.artistSongs.load(name) }
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                SongRows(
                    tracks: songs, context: ArtistSongsModel.context(name),
                    onPlay: { app.artistSongs.play(name, songs: songs, startAt: $0) }
                )
            }
        }
        .buttonStyle(.borderless)
        .pageList()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task { app.artistSongs.load(name) }
    }
}

/// Play and Shuffle for all of an artist's songs, and their radio.
struct ArtistPlayButtons: View {
    let name: String
    let songs: [Track]
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Theme.Space.s))
            : AnyLayout(HStackLayout(spacing: Theme.Space.s))
        layout {
            Button {
                app.artistSongs.play(name, songs: songs)
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .buttonStyle(.primaryAction)
            .disabled(songs.isEmpty)
            .accessibilityIdentifier("list.play")
            Button {
                app.artistSongs.play(name, songs: songs, shuffled: true)
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            .buttonStyle(.secondaryAction)
            .disabled(songs.isEmpty)
            .accessibilityIdentifier("list.shuffle")
            Button {
                startRadio()
            } label: {
                Label("Radio", systemImage: "dot.radiowaves.left.and.right")
            }
            .buttonStyle(.secondaryAction)
            .accessibilityIdentifier("artist.radio")
        }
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
}

struct MoreSongsNote: View {
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            ProgressView()
            Text("Loading more songs")
                .font(.subheadline)
                .foregroundStyle(Theme.inkSecondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("artist.loadingMore")
    }
}
