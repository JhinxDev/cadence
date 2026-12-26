import CadenceCore
import SwiftUI

struct LyricsView: View {
    private enum Content {
        case loading
        case empty
        case found(LyricsResult)
        case failed(String)
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var content = Content.loading

    var body: some View {
        let track = app.services.player.currentTrack
        NavigationStack {
            Group {
                switch content {
                case .loading:
                    ProgressView("Loading")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .empty:
                    ContentUnavailableView("No lyrics for this song", systemImage: "quote.bubble")
                        .accessibilityIdentifier("lyrics.none")
                case .failed(let problem):
                    ContentUnavailableView {
                        Label("Couldn't load lyrics", systemImage: "exclamationmark.circle")
                    } description: {
                        Text(problem)
                    } actions: {
                        Button("Retry") { Task { await load(track) } }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                    }
                case .found(let lyrics):
                    LyricsLines(lyrics: lyrics)
                }
            }
            .pageBackground()
            .navigationTitle(track?.title ?? "Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("lyrics.done")
                }
            }
        }
        .appLayer()
        .presentationDragIndicator(.visible)
        .task(id: track?.id) { await load(track) }
    }

    private func load(_ track: Track?) async {
        guard let track, let account = app.services.account else {
            content = .empty
            return
        }
        content = .loading
        do {
            let found: LyricsResult
            if app.services.isCompanion {
                found = try await app.services.api.fetchLyrics(account: account, track: track)
            } else {
                found = try await app.services.subsonic.fetchLyrics(account: account, track: track)
                    ?? LyricsResult(title: track.title, artist: track.artist)
            }
            guard !Task.isCancelled else { return }
            let hasText = !found.lines.isEmpty || !(found.plainText ?? "").isEmpty
            content = hasText ? .found(found) : .empty
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            content = .failed(error.readableMessage)
        }
    }
}

private struct LyricsLines: View {
    let lyrics: LyricsResult
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The line being sung, in synced lyrics.
    private var currentId: String? {
        guard lyrics.synced else { return nil }
        let now = Int(app.services.player.currentTime * 1000)
        return lyrics.lines.last { ($0.timeMs ?? .max) <= now }?.id
    }

    var body: some View {
        let current = currentId
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    if lyrics.lines.isEmpty {
                        Text(lyrics.plainText ?? "")
                            .font(.title3)
                    }
                    ForEach(lyrics.lines) { line in
                        let isCurrent = line.id == current
                        Button {
                            if let time = line.timeMs {
                                app.services.player.seek(to: Double(time) / 1000)
                            }
                        } label: {
                            Text(line.text.isEmpty ? " " : line.text)
                                .font(.title2.weight(isCurrent ? .bold : .semibold))
                                .foregroundStyle(
                                    isCurrent ? Theme.accentInk : lyrics.synced ? Theme.inkMuted : Theme.ink
                                )
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                .multilineTextAlignment(.leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(line.timeMs == nil)
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        .accessibilityIdentifier("lyrics.line.\(line.id)")
                        .id(line.id)
                    }
                }
                .padding(Theme.Space.xl)
            }
            .onChange(of: current) { _, id in
                guard let id else { return }
                if reduceMotion {
                    proxy.scrollTo(id, anchor: .center)
                } else {
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
            .onAppear {
                if let current { proxy.scrollTo(current, anchor: .center) }
            }
        }
    }
}
