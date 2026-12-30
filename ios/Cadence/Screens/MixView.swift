import CadenceCore
import SwiftUI

/// A list Cadence made: the same until it is made anew.
struct MixView: View {
    let id: String
    let title: String

    private struct Content {
        var mix: MixCard?
        var tracks: [Track]
        var mode: RadioMode
    }

    @Environment(AppModel.self) private var app
    @State private var fetched: Content?
    /// Chosen on this page; otherwise the usual one.
    @State private var mode: RadioMode?
    @State private var isLoading = true
    /// The listener asked for another list; a quiet refresh shows no spinner.
    @State private var isChanging = false
    @State private var problem: String?

    private var key: String { "mix:\(id)" }

    var body: some View {
        let content = fetched ?? app.services.pages.entry(key, as: Content.self)?.value
        let mix = content?.mix
        let tracks = content?.tracks ?? []
        let name = mix?.title ?? title
        let isDiscovery = mix?.isDiscovery ?? false

        List {
            CollectionHeader(title: name, url: mix?.artworkURLs.first) {
                if let why = mix?.reason ?? mix?.subtitle, !why.isEmpty {
                    Text(why)
                }
                if isDiscovery {
                    Text(id == "weekly-finds" ? "New every Monday" : "New every day")
                        .accessibilityIdentifier("mix.schedule")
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
                    // New music only has no familiar version.
                    if !isDiscovery {
                        Picker("How familiar", selection: Binding(
                            get: { mode ?? content?.mode ?? app.radioMode },
                            set: { new in Task { await load(mode: new) } }
                        )) {
                            ForEach(RadioMode.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("mix.mode")
                    }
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
                if isChanging {
                    ProgressView().frame(maxWidth: .infinity).plainRow()
                }
                SongRows(
                    tracks: tracks, context: .mix(name, id: id),
                    offersSave: isDiscovery && app.services.canSave
                )
            }
        }
        .buttonStyle(.borderless)
        .pageList(wash: mix?.artworkURLs.first)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let kept = app.services.pages.entry(key, as: Content.self) {
                fetched = kept.value
                if kept.isFresh && kept.value.mode == (mode ?? app.radioMode) {
                    isLoading = false
                    return
                }
            }
            await load()
        }
    }

    private func load(mode newMode: RadioMode? = nil, refresh: Bool = false) async {
        guard let account = app.services.account else { return }
        isLoading = true
        isChanging = newMode != nil || refresh
        defer {
            isLoading = false
            isChanging = false
        }
        let wanted = newMode ?? mode ?? app.radioMode
        do {
            let content: Content
            if app.services.isCompanion {
                let detail = try await app.services.api.fetchMix(
                    account: account, mixId: id, mode: wanted, refresh: refresh
                )
                content = Content(mix: detail.mix, tracks: detail.tracks, mode: wanted)
            } else {
                let tracks = try await app.services.subsonic.fetchStandaloneMixTracks(
                    account: account, mixId: id, mode: wanted, starredFallback: app.library.liked
                )
                let card = app.home.feed?.madeForYou.first { $0.id == id }
                content = Content(mix: card, tracks: tracks, mode: wanted)
            }
            // The key is the same for every account.
            guard app.services.isStill(account) else { return }
            fetched = content
            app.services.pages.store(content, for: key)
            if let newMode { mode = newMode }
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            guard app.services.isStill(account) else { return }
            if fetched == nil {
                problem = error.readableMessage
            } else {
                app.messages.failure("Couldn't update the mix", error)
            }
        }
    }
}
