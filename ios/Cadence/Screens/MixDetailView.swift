import SwiftUI
import CadenceCore

struct MixDetailView: View {
    @Environment(AppState.self) private var appState
    let mix: MixCard
    @State private var tracks: [Track] = []
    @State private var mixDetail: MixDetail?
    @State private var selectedMode: RadioMode?
    @State private var selectedStyle: MixStyle = .natural
    @State private var isLoading = true
    @State private var isRefreshing = false

    var body: some View {
        let accent = Color(hex: mix.accentHex)
        ZStack {
            AmbientObsidianBackdrop(tint: accent)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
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
                                appState.player.play(
                                    tracks: displayedTracks,
                                    startAt: 0,
                                    radioMode: effectiveMode,
                                    contextTitle: mix.title
                                )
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
                                appState.player.play(
                                    tracks: displayedTracks.shuffled(),
                                    startAt: 0,
                                    radioMode: effectiveMode,
                                    contextTitle: mix.title
                                )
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

                        mixTunerCard(accent: accent)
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
                                        appState.player.play(
                                            tracks: displayedTracks,
                                            startAt: index,
                                            radioMode: effectiveMode,
                                            contextTitle: mix.title
                                        )
                                    },
                                    onStartRadio: {
                                        Task { await appState.playTrackAndStartRadio(track, mode: effectiveMode) }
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
                .accessibilityLabel("Remix tracks")
            }
        }
        .task(id: "\(mix.id)|\(appState.selectedMood)|\(selectedMode?.rawValue ?? "default")|\(selectedStyle.rawValue)") {
            if let cached = appState.cachedMixDetail(
                mixId: mix.id,
                mood: appState.selectedMood,
                mode: selectedMode,
                style: selectedStyle
            ), !cached.tracks.isEmpty {
                mixDetail = cached
                tracks = cached.tracks
                isLoading = false
            }
            await loadMix(forceRefresh: false)
        }
    }

    private func mixTunerCard(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            mixTunerHeader(accent: accent)

            if appState.isDiscoveryCompanionActive {
                mixTunerBlendRow(accent: accent)
            }

            mixTunerStyleRow

            if let note = mixDetail?.insightsNote, !note.isEmpty {
                mixTunerRatioBar(note: note, ratio: mixDetail?.libraryRatio, accent: accent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(CadencePalette.surfaceStroke, lineWidth: 1)
        )
        .padding(.top, 4)
    }

    private func mixTunerHeader(accent: Color) -> some View {
        HStack {
            Text("MIX TUNER")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.9)
                .foregroundStyle(CadencePalette.inkMuted)
            Spacer()
            Button {
                Task {
                    isRefreshing = true
                    await loadMix(forceRefresh: true)
                    isRefreshing = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11, weight: .semibold))
                    Text(isRefreshing ? "Remixing..." : "Remix")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(accent.opacity(0.14), in: Capsule())
            }
            .disabled(isRefreshing)
        }
    }

    private func mixTunerBlendRow(accent: Color) -> some View {
        let activeBlend = selectedMode ?? mixDetail?.mode ?? defaultMode
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(RadioMode.allCases, id: \.self) { mode in
                    let isSelected = activeBlend == mode
                    let pillBg: Color = isSelected ? accent : CadencePalette.surfaceGlass
                    let pillFg: Color = isSelected ? .white : CadencePalette.inkSecondary
                    Button {
                        selectedMode = mode
                    } label: {
                        Text(mode.displayTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(pillBg, in: Capsule())
                            .foregroundStyle(pillFg)
                    }
                }
            }
        }
    }

    private var mixTunerStyleRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MixStyle.allCases, id: \.self) { style in
                    let isSelected = selectedStyle == style
                    let pillBg: Color = isSelected ? CadencePalette.inkPrimary : CadencePalette.surfaceGlass
                    let pillFg: Color = isSelected ? CadencePalette.canvasBase : CadencePalette.inkSecondary
                    Button {
                        selectedStyle = style
                    } label: {
                        Text(style.displayTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(pillBg, in: Capsule())
                            .foregroundStyle(pillFg)
                    }
                }
            }
        }
    }

    private func mixTunerRatioBar(note: String, ratio: Double?, accent: Color) -> some View {
        let clamped = CGFloat(min(1.0, max(0.0, ratio ?? 0.5)))
        return VStack(alignment: .leading, spacing: 6) {
            if ratio != nil {
                GeometryReader { geo in
                    let fillWidth = max(4.0, geo.size.width * clamped)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(CadencePalette.accentDiscovery.opacity(0.38))
                        Capsule()
                            .fill(accent)
                            .frame(width: fillWidth)
                    }
                }
                .frame(height: 5)
            }
            Text(note)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(CadencePalette.inkSecondary)
        }
    }

    private var defaultMode: RadioMode {
        if mix.id == "discover-mix" || mix.id == "new-releases" { return .discover }
        if mix.id == "replay-mix" || mix.id == "forgotten-favorites" { return .familiar }
        return .balanced
    }

    private var effectiveMode: RadioMode {
        selectedMode ?? mixDetail?.mode ?? appState.preferredRadioMode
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
        if let fetched = await appState.loadMixDetail(
            mixId: mix.id,
            mood: appState.selectedMood,
            mode: selectedMode,
            style: selectedStyle,
            forceRefresh: forceRefresh
        ) {
            mixDetail = fetched
            if !fetched.tracks.isEmpty || tracks.isEmpty {
                tracks = fetched.tracks
            }
        }
    }
}
