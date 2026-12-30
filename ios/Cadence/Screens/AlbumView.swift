import CadenceCore
import SwiftUI

struct AlbumView: View {
    let id: String
    let title: String

    @Environment(AppModel.self) private var app
    @State private var fetched: AlbumDetail?
    @State private var isLoading = true
    @State private var problem: String?

    private var key: String { "album:\(id)" }

    var body: some View {
        let album = fetched ?? app.services.pages.entry(key, as: AlbumDetail.self)?.value
        List {
            if let album {
                if let problem {
                    ProblemLine(text: problem) { await load() }
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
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
            // A page seen a moment ago is shown as it is; an older one is shown and read again.
            if let kept = app.services.pages.entry(key, as: AlbumDetail.self) {
                fetched = kept.value
                if kept.isFresh { return }
            }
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
            if app.actions.canLike(albumId: album.id) {
                AlbumLikeButton(album: album)
            }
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
        guard let account = app.services.account, let music = app.services.musicService else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let detail = try await music.albumDetail(id: id)
            guard app.services.isStill(account) else { return }
            fetched = detail
            if let detail {
                app.services.pages.store(detail, for: key)
            } else {
                app.services.pages.remove(key)
            }
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.readableMessage
        }
    }
}
