import CadenceCore
import SwiftUI

/// A list Cadence made: the same all day until "New version".
struct MixView: View {
    let id: String
    let title: String

    @Environment(AppModel.self) private var app
    @State private var mix: MixCard?
    @State private var tracks: [Track] = []
    @State private var mode: RadioMode?
    @State private var isLoading = true
    @State private var problem: String?

    private var name: String { mix?.title ?? title }

    var body: some View {
        List {
            CollectionHeader(title: name, url: mix?.artworkURLs.first) {
                if let why = mix?.reason ?? mix?.subtitle, !why.isEmpty {
                    Text(why)
                }
                if !tracks.isEmpty {
                    Text(Format.summary(app.actions.shown(tracks))).monospacedDigit()
                }
            }
            .plainRow()

            PlayButtons(tracks: tracks, context: .mix(name, id: id)) {
                DownloadButton(tracks: tracks, groupId: "mix:\(id)", title: name, kind: .playlist)
            }
            .plainRow()

            if app.services.isCompanion {
                VStack(spacing: Theme.Space.s) {
                    Picker("How familiar", selection: Binding(
                        get: { mode ?? app.radioMode },
                        set: { new in Task { await load(mode: new) } }
                    )) {
                        ForEach(RadioMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("mix.mode")
                    Button {
                        Task { await load(refresh: true) }
                    } label: {
                        Label("New version", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.secondaryAction)
                    .disabled(isLoading)
                    .accessibilityIdentifier("mix.newVersion")
                }
                .plainRow()
            }

            if tracks.isEmpty {
                LoadState(
                    isLoading: isLoading, problem: problem,
                    emptyTitle: "This mix is empty", emptyText: "Play more music and it fills up.",
                    symbol: "music.note.list"
                ) { await load() }
                .plainRow()
            } else {
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity).plainRow()
                }
                SongRows(tracks: tracks, context: .mix(name, id: id))
            }
        }
        .buttonStyle(.borderless)
        .pageList(wash: mix?.artworkURLs.first)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard tracks.isEmpty else { return }
            await load()
        }
    }

    private func load(mode newMode: RadioMode? = nil, refresh: Bool = false) async {
        guard let account = app.services.account else { return }
        isLoading = true
        defer { isLoading = false }
        let wanted = newMode ?? mode ?? app.radioMode
        do {
            if app.services.isCompanion {
                let detail = try await app.services.api.fetchMix(
                    account: account, mixId: id, mode: wanted, refresh: refresh
                )
                mix = detail.mix
                tracks = detail.tracks
                mode = wanted
            } else {
                mix = app.home.feed?.madeForYou.first { $0.id == id }
                tracks = try await app.services.subsonic.fetchStandaloneMixTracks(
                    account: account, mixId: id, mode: wanted, starredFallback: app.library.liked
                )
            }
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            if tracks.isEmpty {
                problem = error.readableMessage
            } else {
                app.messages.failure("Couldn't update the mix", error)
            }
        }
    }
}
