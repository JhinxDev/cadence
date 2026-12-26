import CadenceCore
import SwiftUI

struct AlbumView: View {
    let id: String
    let title: String

    @Environment(AppModel.self) private var app
    @State private var album: AlbumDetail?
    @State private var isLoading = true
    @State private var problem: String?

    var body: some View {
        List {
            if let album {
                content(album)
            } else {
                LoadState(
                    isLoading: isLoading, problem: problem,
                    emptyTitle: "Album not available", emptyText: "This server doesn't have this album.",
                    symbol: "square.stack"
                ) { await load() }
                .plainRow()
            }
        }
        .buttonStyle(.borderless)
        .pageList(wash: album?.artworkURL)
        .navigationTitle(album?.title ?? title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard album == nil else { return }
            await load()
        }
    }

    @ViewBuilder
    private func content(_ album: AlbumDetail) -> some View {
        let context = PlaybackContext.album(album.title, id: album.id)
        let unsaved = album.tracks.filter { !app.actions.isInLibrary($0) }

        CollectionHeader(title: album.title, url: album.artworkURL) {
            Button(album.artist) {
                app.router.open(.artist(name: album.artist, id: nil))
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.accentInk)
            .frame(minHeight: 32)
            .accessibilityIdentifier("album.artist")
            Text(facts(album))
        }
        .plainRow()

        PlayButtons(tracks: album.tracks, context: context) {
            DownloadButton(tracks: album.tracks, groupId: "album:\(album.id)", title: album.title, kind: .album)
        }
        .plainRow()

        if app.services.canSave && !unsaved.isEmpty {
            let isSaving = unsaved.contains { app.actions.savingIds.contains($0.id) }
            Button {
                Task { await app.actions.save(unsaved) }
            } label: {
                Label(isSaving ? "Saving" : "Save album", systemImage: "plus.circle")
            }
            .buttonStyle(.secondaryAction)
            .disabled(isSaving)
            .accessibilityIdentifier("album.save")
            .plainRow()
        }

        SongRows(tracks: album.tracks, context: context, numbered: true, albumArtist: album.artist)

        Text(Format.summary(album.tracks))
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(Theme.inkMuted)
            .padding(.top, Theme.Space.s)
            .plainRow()
    }

    private func facts(_ album: AlbumDetail) -> String {
        let kind = switch album.kind {
        case .album: "Album"
        case .ep: "EP"
        case .single: "Single"
        }
        return [kind, album.year.map(String.init), album.genre].compactMap { $0 }.joined(separator: " · ")
    }

    private func load() async {
        guard let music = app.services.musicService else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            album = try await music.albumDetail(id: id)
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.readableMessage
        }
    }
}
