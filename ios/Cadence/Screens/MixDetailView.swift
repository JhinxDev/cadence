import SwiftUI
import CadenceCore

struct MixDetailView: View {
    @Environment(AppState.self) private var appState
    let mix: MixCard
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var isRefreshing = false

    var body: some View {
        let accent = Color(hex: mix.accentHex)
        ZStack {
            AmbientObsidianBackdrop(tint: accent)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(spacing: 12) {
                        MixCollageArtwork(mix: mix, size: 220, showsEditorialStyle: true)
                            .shadow(color: accent.opacity(0.35), radius: 24, y: 12)

                        if !mix.badge.isEmpty {
                            Text(mix.badge)
                                .font(.system(size: 10, weight: .bold))
                                .tracking(1.0)
                                .foregroundStyle(accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(accent.opacity(0.16), in: Capsule())
                        }

                        Text(mix.title)
                            .font(.system(size: 26, weight: .bold))
                            .tracking(-0.4)
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .multilineTextAlignment(.center)

                        Text(mix.reason ?? mix.subtitle)
                            .font(.system(size: 14))
                            .foregroundStyle(CadencePalette.inkSecondary)
                            .multilineTextAlignment(.center)

                        if !displayedTracks.isEmpty {
                            Text(summaryMeta)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(CadencePalette.inkMuted)
                        }

                        if !mix.featuredArtists.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(mix.featuredArtists.prefix(3), id: \.self) { name in
                                    Text(name)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(CadencePalette.inkPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(CadencePalette.surfaceElevated, in: Capsule())
                                        .overlay(Capsule().stroke(CadencePalette.surfaceStroke, lineWidth: 1))
                                }
                            }
                        }

                        HStack(spacing: 12) {
                            Button {
                                guard !displayedTracks.isEmpty else { return }
                                appState.player.play(tracks: displayedTracks, startAt: 0, contextTitle: mix.title)
                            } label: {
                                Label("Play Mix", systemImage: "play.fill")
                                    .font(.system(size: 15, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                                    .background(accent, in: Capsule())
                                    .foregroundStyle(.white)
                                    .shadow(color: accent.opacity(0.32), radius: 12, y: 6)
                            }
                            .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                            .disabled(displayedTracks.isEmpty)

                            Button {
                                guard !displayedTracks.isEmpty else { return }
                                appState.player.play(tracks: displayedTracks.shuffled(), startAt: 0, contextTitle: mix.title)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                    .cadenceGlassCapsule()
                            }
                            .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                            .disabled(displayedTracks.isEmpty)
                        }
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    if isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.top, 30)
                    } else if displayedTracks.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "music.note.list")
                                .font(.system(size: 32))
                                .foregroundStyle(CadencePalette.inkMuted)
                            Text("No tracks in this mix yet")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(CadencePalette.inkPrimary)
                            Text("Add music or star tracks in Navidrome, then tap Retry.")
                                .font(.system(size: 13))
                                .foregroundStyle(CadencePalette.inkSecondary)
                                .multilineTextAlignment(.center)
                            Button("Retry") {
                                isLoading = true
                                Task { await loadMix(forceRefresh: true) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 24)
                        .padding(.top, 24)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(Array(displayedTracks.enumerated()), id: \.element.id) { index, track in
                                TrackRowView(
                                    track: track,
                                    onTap: {
                                        appState.player.play(tracks: displayedTracks, startAt: index, contextTitle: mix.title)
                                    },
                                    onStartRadio: {
                                        Task { await appState.playTrackAndStartRadio(track) }
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 130)
            }
            .scrollIndicators(.hidden)
            .cadenceScrollEdgeEffects()
        }
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        isRefreshing = true
                        await loadMix(forceRefresh: true)
                        isRefreshing = false
                    }
                } label: {
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .accessibilityLabel("Refresh mix")
            }
        }
        .task(id: "\(mix.id)|\(appState.selectedMood)") {
            if let cached = appState.cachedMixTracks(mixId: mix.id, mood: appState.selectedMood), !cached.isEmpty {
                tracks = cached
                isLoading = false
            }
            await loadMix(forceRefresh: false)
        }
    }

    private var displayedTracks: [Track] {
        tracks.filter { !appState.deletedTrackIds.contains($0.id) }
    }

    private var summaryMeta: String {
        let totalMinutes = max(1, displayedTracks.reduce(0) { $0 + max(0, $1.durationSec) } / 60)
        return "\(displayedTracks.count) tracks · \(totalMinutes) min"
    }

    private func loadMix(forceRefresh: Bool) async {
        defer { isLoading = false }
        let fetched = await appState.loadMixTracks(mixId: mix.id, mood: appState.selectedMood, forceRefresh: forceRefresh)
        if !fetched.isEmpty || tracks.isEmpty {
            tracks = fetched
        }
    }
}
