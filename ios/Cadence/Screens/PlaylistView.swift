import CadenceCore
import SwiftUI

struct PlaylistView: View {
    let playlist: PlaylistSummary

    /// The list as last seen, and the state of the playlist it was read at.
    private struct Content {
        var tracks: [Track]
        var stamp: String
    }

    @Environment(AppModel.self) private var app
    @State private var fetched: [Track]?
    @State private var isLoading = true
    @State private var problem: String?
    @State private var editMode = EditMode.inactive
    @State private var isRenaming = false
    @State private var isAdding = false
    @State private var newName = ""

    private var summary: PlaylistSummary {
        app.library.playlists.first { $0.id == playlist.id } ?? playlist
    }

    private var name: String { summary.name }

    /// Changes when songs were added, removed or moved.
    private var stamp: String {
        "\(summary.songCount) \(summary.changedAt?.timeIntervalSince1970 ?? 0)"
    }

    private var key: String { "playlist:\(playlist.id)" }

    /// The whole list as the server has it. Positions sent to the server refer to this.
    private var tracks: [Track] {
        fetched ?? app.services.pages.entry(key, as: Content.self)?.value.tracks ?? []
    }

    var body: some View {
        let context = PlaybackContext.playlist(name, id: playlist.id)
        // Row numbers only mean something together with the list this drawing shows.
        let shown = tracks
        let visible = shown.listed.filter { !app.actions.removedIds.contains($0.track.id) }
        let songs = visible.map(\.track)

        List {
            CollectionHeader(title: name, url: playlist.artworkURL ?? tracks.first?.artworkURL) {
                if !tracks.isEmpty {
                    Text(Format.summary(songs)).monospacedDigit()
                }
            }
            .plainRow()

            if !tracks.isEmpty {
                PlayButtons(tracks: songs, context: context) {
                    DownloadButton(tracks: songs, groupId: "playlist:\(playlist.id)", title: name, kind: .playlist)
                }
                .plainRow()
            }

            Button {
                isAdding = true
            } label: {
                Label("Add songs", systemImage: "plus")
            }
            .buttonStyle(.secondaryAction)
            .plainRow()
            .accessibilityIdentifier("playlist.add")

            if tracks.isEmpty {
                LoadState(
                    isLoading: isLoading, problem: problem,
                    emptyTitle: "This playlist is empty", emptyText: "Add songs to fill it.",
                    symbol: "music.note.list"
                ) { await load() }
                .plainRow()
            } else if editMode == .active {
                ForEach(shown.listed) { item in
                    let track = item.track
                    LinkRow(title: track.title, subtitle: track.artist, url: track.artworkURL)
                        .listRowBackground(Color.clear)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("playlist.edit.\(track.id)")
                }
                .onMove { move(from: $0, to: $1, of: shown) }
                .onDelete { remove(at: Array($0), from: shown) }
            } else {
                ForEach(Array(visible.enumerated()), id: \.element.id) { shownIndex, item in
                    SongRow(
                        track: item.track,
                        extra: [SongAction("Remove from playlist", "minus.circle") {
                            remove(at: [item.index], from: shown)
                        }]
                    ) {
                        app.actions.play(songs, startAt: shownIndex, context: context)
                    }
                    .plainRow(trailing: Theme.Space.s)
                }
            }
        }
        .buttonStyle(.borderless)
        .pageList(wash: playlist.artworkURL ?? tracks.first?.artworkURL)
        .environment(\.editMode, $editMode)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if editMode == .active {
                Button("Done") { editMode = .inactive }
                    .accessibilityIdentifier("playlist.done")
            } else {
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Edit order", systemImage: "arrow.up.arrow.down") { editMode = .active }
                        .disabled(tracks.isEmpty)
                    Button("Rename", systemImage: "pencil") {
                        newName = name
                        isRenaming = true
                    }
                    Button("Delete playlist", systemImage: "trash", role: .destructive) { confirmDelete() }
                }
                .accessibilityIdentifier("playlist.more")
            }
        }
        .alert("Rename playlist", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Rename") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $isAdding, onDismiss: { Task { await load() } }) {
            AddSongsView(playlist: playlist)
                .environment(app)
        }
        .refreshable { await load() }
        // A song added from a menu changes the playlist and brings the new list.
        .task(id: stamp) {
            if let kept = app.services.pages.entry(key, as: Content.self) {
                fetched = kept.value.tracks
                if kept.isFresh && kept.value.stamp == stamp { return }
            }
            await load()
        }
    }

    private func load() async {
        guard let account = app.services.account, let music = app.services.musicService else { return }
        defer { isLoading = false }
        do {
            let fresh = try await music.playlistTracks(id: playlist.id)
            guard app.services.isStill(account) else { return }
            fetched = fresh
            app.services.pages.store(Content(tracks: fresh, stamp: stamp), for: key)
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            guard app.services.isStill(account) else { return }
            problem = error.readableMessage
            if !tracks.isEmpty { app.messages.failure("Couldn't update the playlist", error) }
        }
    }

    /// Changes the list here first. Writes run one after another, and when one fails the list is
    /// loaded from the server again.
    private func change(
        to updated: [Track],
        failure: String,
        send: @escaping @MainActor @Sendable (MusicService) async throws -> Void
    ) {
        guard let account = app.services.account else { return }
        let before = tracks
        fetched = updated
        // Read again on the next visit, whatever becomes of this change.
        app.services.pages.store(Content(tracks: updated, stamp: ""), for: key)
        let id = playlist.id
        Task {
            do {
                try await app.services.editPlaylist(id, send)
                await app.library.loadPlaylists()
            } catch is CancellationError {
                // Signed out in the meantime.
            } catch {
                guard app.services.isStill(account) else { return }
                app.messages.failure(failure, error)
                let reread = try? await app.services.musicService?.playlistTracks(id: id)
                guard app.services.isStill(account) else { return }
                fetched = reread ?? before
                app.services.pages.remove(key)
            }
        }
    }

    /// `shown` is the list the row numbers were read from. The screen may have loaded a newer one
    /// since the menu opened or the drag began; the server check then refuses the change.
    private func move(from source: IndexSet, to destination: Int, of shown: [Track]) {
        var reordered = shown
        reordered.move(fromOffsets: source, toOffset: destination)
        let updated = reordered
        let id = playlist.id
        change(to: updated, failure: "Couldn't reorder the playlist") {
            try await $0.reorderPlaylist(id: id, tracks: updated, basedOn: shown)
        }
    }

    private func remove(at positions: [Int], from shown: [Track]) {
        let updated = shown.enumerated().filter { !positions.contains($0.offset) }.map(\.element)
        let id = playlist.id
        change(to: updated, failure: "Couldn't remove the song") {
            try await $0.removeFromPlaylist(id: id, songIndexes: positions, basedOn: shown)
        }
        app.messages.show("Removed from \(name)") {
            change(to: shown, failure: "Couldn't bring the song back") {
                try await $0.reorderPlaylist(id: id, tracks: shown, basedOn: updated)
            }
        }
    }

    private func rename() {
        let id = playlist.id
        let wanted = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty, wanted != name else { return }
        change(to: tracks, failure: "Couldn't rename the playlist") {
            try await $0.renamePlaylist(id: id, name: wanted)
        }
    }

    private func confirmDelete() {
        app.router.confirmation = Confirmation(
            title: "Delete \(name)?",
            message: "The playlist is removed from your server. The songs stay.",
            button: "Delete"
        ) {
            guard let account = app.services.account else { return }
            Task {
                do {
                    try await app.services.musicService?.deletePlaylist(id: playlist.id)
                    guard app.services.isStill(account) else { return }
                    app.services.pages.remove(key)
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

/// Search the library and add songs one tap at a time.
private struct AddSongsView: View {
    let playlist: PlaylistSummary
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var found: [Track] = []
    @State private var added: Set<String> = []
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            List(found) { track in
                Button {
                    added.insert(track.id)
                    Task { await app.actions.add([track], to: playlist) }
                } label: {
                    HStack(spacing: Theme.Space.m) {
                        LinkRow(title: track.title, subtitle: track.artist, url: track.artworkURL)
                        Spacer(minLength: 0)
                        Image(systemName: added.contains(track.id) ? "checkmark.circle.fill" : "plus.circle")
                            .font(.title3)
                            .foregroundStyle(added.contains(track.id) ? Theme.success : Theme.accentInk)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(added.contains(track.id))
                .accessibilityIdentifier("addsongs.\(track.id)")
                .plainRow()
            }
            .pageList()
            .overlay {
                if let problem {
                    LoadState(
                        isLoading: false, problem: problem,
                        emptyTitle: "No songs", emptyText: "Songs appear here once there are some.",
                        symbol: "music.note"
                    ) { attempt += 1 }
                }
            }
            .navigationTitle("Add songs")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find songs")
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: "\(attempt) \(query)") {
                problem = nil
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let account = app.services.account else { return }
                let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
                let subsonic = app.services.subsonic
                do {
                    let songs: [Track]
                    if text.isEmpty {
                        songs = try await subsonic.fetchSongs(account: account, sort: .recentlyAdded, size: 40).items
                    } else {
                        songs = try await subsonic.search(account: account, query: text, songCount: 60).libraryTracks
                    }
                    guard !Task.isCancelled else { return }
                    found = songs
                } catch {
                    guard !Task.isCancelled else { return }
                    found = []
                    problem = error.readableMessage
                }
            }
        }
        .messageHost()
        .presentationBackground(Theme.canvas)
    }
}
