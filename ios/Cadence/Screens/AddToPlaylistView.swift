import CadenceCore
import SwiftUI

/// Choose a playlist for one or more songs, or make a new one with them.
struct AddToPlaylistView: View {
    let tracks: [Track]
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var isNaming = false

    var body: some View {
        NavigationStack {
            List {
                Button {
                    isNaming = true
                } label: {
                    LinkRow(title: "New playlist", subtitle: "", url: nil, symbol: "plus")
                }
                .plainRow()
                .accessibilityIdentifier("playlist.new")

                ForEach(app.library.playlists) { playlist in
                    Button {
                        dismiss()
                        Task { await app.actions.add(tracks, to: playlist) }
                    } label: {
                        LinkRow(
                            title: playlist.name,
                            subtitle: Format.songs(playlist.songCount),
                            url: playlist.artworkURL
                        )
                    }
                    .plainRow()
                    .accessibilityIdentifier("playlist.pick.\(playlist.name)")
                }
            }
            .pageList()
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .alert("New playlist", isPresented: $isNaming) {
                TextField("Name", text: $newName)
                Button("Create") {
                    let name = newName
                    Task {
                        if await app.actions.createPlaylist(name: name, tracks: tracks) { dismiss() }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .task { await app.library.loadPlaylists() }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.canvas)
    }
}
