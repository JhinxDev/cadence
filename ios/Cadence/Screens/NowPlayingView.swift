import AVKit
import SwiftUI
import CadenceCore

enum NowPlayingDrawerTab: String, CaseIterable {
    case upNext = "Up Next"
    case lyrics = "Lyrics"
    case related = "Related"
}

struct NowPlayingView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawerTab: NowPlayingDrawerTab = .upNext
    @State private var lyrics: LyricsResult?
    @State private var relatedTracks: [Track] = []
    @Namespace private var radioModeNamespace

    var body: some View {
        let track = appState.player.queue.currentTrack
        let heroTint = track?.inLibrary == false ? CadencePalette.accentDiscovery : CadencePalette.accentPrimary
        ZStack {
            AmbientObsidianBackdrop(tint: heroTint)

            VStack(spacing: 12) {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .frame(width: 40, height: 40)
                            .cadenceGlassCircle()
                    }
                    .buttonStyle(CadencePressStyle(pressedScale: 0.92))
                    .accessibilityLabel("Minimize player")

                    Spacer()

                    Text((appState.player.queue.contextTitle ?? (appState.player.queue.isRadioActive ? "Cadence Mix" : "Now Playing")).uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(CadencePalette.inkSecondary)
                        .lineLimit(1)

                    Spacer()

                    if let track {
                        Menu {
                            Button("Start Mix from This Song", systemImage: "dot.radiowaves.left.and.right") {
                                Task {
                                    await appState.playTrackAndStartRadio(track)
                                    appState.showToast("Started mix from \(track.title)")
                                }
                            }

                            if !track.inLibrary && appState.canSaveToLibrary {
                                Button("Save to Navidrome", systemImage: "plus.circle") {
                                    Task { await appState.saveToLibrary(track, star: false) }
                                }
                            }

                            Button(
                                track.isStarred ? "Remove Like" : "Like Song",
                                systemImage: track.isStarred ? "heart.slash" : "heart"
                            ) {
                                Task { await appState.toggleStar(track) }
                            }

                            if appState.isDownloaded(track.id) {
                                Button("Remove Offline Download", systemImage: "icloud.slash", role: .destructive) {
                                    Task { await appState.removeOfflineDownload(track) }
                                }
                            } else {
                                Button("Download Offline", systemImage: "arrow.down.circle") {
                                    Task { await appState.downloadOffline([track]) }
                                }
                            }

                            if track.inLibrary && appState.canDeleteFromLibrary {
                                Button("Delete from Navidrome", systemImage: "trash", role: .destructive) {
                                    appState.requestDeleteFromNavidrome(track)
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(CadencePalette.inkPrimary)
                                .frame(width: 40, height: 40)
                                .cadenceGlassCircle()
                        }
                        .accessibilityLabel("Song actions")
                    } else {
                        Color.clear.frame(width: 40, height: 40)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)

                if let track {
                    ScrollView {
                        VStack(spacing: 18) {
                            ArtworkView(
                                url: appState.artworkURL(for: track.artworkURL),
                                title: track.title,
                                subtitle: track.artist,
                                cornerRadius: 22,
                                accent: heroTint
                            )
                            .frame(width: 264, height: 264)
                            .overlay(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
                            )
                            .shadow(color: heroTint.opacity(appState.player.isPlaying ? 0.34 : 0.14), radius: 32, y: 16)
                            .scaleEffect(appState.player.isPlaying ? 1.0 : 0.93)
                            .animation(
                                reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.42, bounce: 0.12),
                                value: appState.player.isPlaying
                            )
                            .padding(.top, 4)

                            // Title + Artist + Like bar
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(track.title)
                                            .font(.system(size: 22, weight: .bold))
                                            .tracking(-0.3)
                                            .foregroundStyle(CadencePalette.inkPrimary)
                                            .lineLimit(1)
                                        if !track.inLibrary {
                                            Text("DISCOVERY")
                                                .font(.system(size: 10, weight: .bold))
                                                .fixedSize(horizontal: true, vertical: false)
                                                .layoutPriority(1)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(CadencePalette.accentDiscovery.opacity(0.28), in: Capsule())
                                                .foregroundStyle(CadencePalette.accentDiscovery)
                                        }
                                    }
                                    Text(track.artist)
                                        .font(.system(size: 15))
                                        .foregroundStyle(CadencePalette.inkSecondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Button {
                                    Task { await appState.toggleStar(track) }
                                } label: {
                                    Image(systemName: track.isStarred ? "heart.fill" : "heart")
                                        .font(.system(size: 22))
                                        .foregroundStyle(track.isStarred ? CadencePalette.accentPrimary : CadencePalette.inkSecondary)
                                        .frame(width: 44, height: 44)
                                }
                                .buttonStyle(CadencePressStyle(pressedScale: 0.88))
                                .accessibilityLabel(track.isStarred ? "Unlike song" : "Like song")
                                .sensoryFeedback(.impact(weight: .medium), trigger: track.isStarred)
                            }
                            .padding(.horizontal, 22)

                            // Instant Save-to-Library pill for discovery tracks
                            if !track.inLibrary && appState.canSaveToLibrary {
                                Button {
                                    Task { await appState.saveToLibrary(track, star: true) }
                                } label: {
                                    HStack(spacing: 8) {
                                        if appState.savingTrackIds.contains(track.id) {
                                            ProgressView().tint(.white)
                                        } else {
                                            Image(systemName: "plus.circle.fill")
                                        }
                                        Text("Save permanently to Navidrome")
                                            .font(.system(size: 14, weight: .bold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                    .cadenceGlassCapsule(tint: CadencePalette.accentDiscovery.opacity(0.45))
                                }
                                .buttonStyle(CadencePressStyle(pressedScale: 0.97))
                                .sensoryFeedback(.success, trigger: track.inLibrary)
                                .padding(.horizontal, 22)
                            }

                            // Scrubber isolated into child struct so 0.5s ticks don't re-render artwork/drawer
                            NowPlayingScrubberView()
                                .padding(.horizontal, 22)

                            // Transport Controls
                            HStack(spacing: 24) {
                                Button {
                                    appState.player.queue.toggleShuffle()
                                    appState.persistPlaybackSession()
                                } label: {
                                    Image(systemName: "shuffle")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(appState.player.queue.isShuffled ? CadencePalette.accentPrimary : CadencePalette.inkSecondary)
                                        .frame(width: 44, height: 44)
                                }
                                .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                                .accessibilityLabel("Toggle shuffle")
                                .sensoryFeedback(.selection, trigger: appState.player.queue.isShuffled)

                                Button {
                                    appState.player.previous()
                                } label: {
                                    Image(systemName: "backward.fill")
                                        .font(.system(size: 26))
                                        .foregroundStyle(CadencePalette.inkPrimary)
                                        .frame(width: 48, height: 48)
                                }
                                .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                                .accessibilityLabel("Previous track")

                                Button {
                                    appState.player.togglePlayPause()
                                } label: {
                                    if appState.player.isBuffering {
                                        ZStack {
                                            Circle()
                                                .fill(CadencePalette.inkPrimary)
                                                .frame(width: 66, height: 66)
                                            ProgressView()
                                                .tint(CadencePalette.canvasBase)
                                        }
                                    } else {
                                        Image(systemName: appState.player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                            .font(.system(size: 66))
                                            .foregroundStyle(CadencePalette.inkPrimary)
                                    }
                                }
                                .buttonStyle(CadencePressStyle(pressedScale: 0.92))
                                .accessibilityLabel(appState.player.isPlaying ? "Pause" : "Play")
                                .sensoryFeedback(.impact(weight: .light), trigger: appState.player.isPlaying)

                                Button {
                                    appState.player.next()
                                } label: {
                                    Image(systemName: "forward.fill")
                                        .font(.system(size: 26))
                                        .foregroundStyle(CadencePalette.inkPrimary)
                                        .frame(width: 48, height: 48)
                                }
                                .buttonStyle(CadencePressStyle(pressedScale: 0.9))
                                .accessibilityLabel("Next track")

                                AirPlayRouteButton()
                                    .frame(width: 44, height: 44)
                            }

                            // 3-Tab Bottom Drawer: Up Next | Lyrics | Related
                            VStack(spacing: 14) {
                                Picker("Drawer", selection: $drawerTab) {
                                    ForEach(NowPlayingDrawerTab.allCases, id: \.self) { tab in
                                        Text(tab.rawValue).tag(tab)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .padding(.horizontal, 20)

                                drawerContent(current: track)
                            }
                            .padding(.top, 6)
                            .padding(.bottom, 32)
                        }
                    }
                    .scrollIndicators(.hidden)
                    .cadenceScrollEdgeEffects()
                    .task(id: track.id) {
                        await loadTrackExtras(track)
                    }
                    .task(id: drawerTab) {
                        if drawerTab == .related && relatedTracks.isEmpty {
                            await loadRelatedTracks(track)
                        }
                    }
                } else {
                    Text("Nothing playing")
                        .foregroundStyle(CadencePalette.inkSecondary)
                }
            }
        }
        .alert(
            "Delete from Navidrome?",
            isPresented: Binding(
                get: { appState.trackPendingDeletion != nil && appState.isNowPlayingPresented },
                set: { if !$0 { appState.trackPendingDeletion = nil } }
            ),
            presenting: appState.trackPendingDeletion
        ) { pendingTrack in
            Button("Delete File", role: .destructive) {
                Task { await appState.confirmDeleteFromNavidrome(pendingTrack) }
            }
            Button("Cancel", role: .cancel) {
                appState.trackPendingDeletion = nil
            }
        } message: { pendingTrack in
            Text("This permanently deletes \"\(pendingTrack.title)\" by \(pendingTrack.artist) from your Navidrome music library.")
        }
    }

    @ViewBuilder
    private func drawerContent(current: Track) -> some View {
        switch drawerTab {
        case .upNext:
            VStack(alignment: .leading, spacing: 12) {
                if appState.player.queue.isRadioActive {
                    radioModeBar
                        .padding(.horizontal, 20)
                }

                let upcoming = appState.player.queue.upNextTracks
                if upcoming.isEmpty {
                    Text("Queue ends after this track. Tap ... above to start a mix.")
                        .font(.system(size: 13))
                        .foregroundStyle(CadencePalette.inkSecondary)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(Array(upcoming.enumerated()), id: \.element.id) { offset, nextTrack in
                            TrackRowView(
                                track: nextTrack,
                                onTap: {
                                    appState.player.jump(to: appState.player.queue.currentIndex + 1 + offset)
                                },
                                onStartRadio: {
                                    Task { await appState.playTrackAndStartRadio(nextTrack) }
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }

        case .lyrics:
            NowPlayingSyncedLyricsView(lyrics: lyrics, trackTitle: current.title)
                .padding(.horizontal, 22)

        case .related:
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    let targetMode: RadioMode = appState.isDiscoveryCompanionActive ? .discover : .balanced
                    Task { await appState.playTrackAndStartRadio(current, mode: targetMode) }
                } label: {
                    Label(
                        appState.isDiscoveryCompanionActive
                            ? "Start Discover Mix from \(current.title)"
                            : "Start Similar Mix from \(current.title)",
                        systemImage: "dot.radiowaves.left.and.right"
                    )
                        .font(.system(size: 14, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .foregroundStyle(CadencePalette.inkPrimary)
                        .cadenceGlassCapsule()
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.97))
                .padding(.horizontal, 20)

                if relatedTracks.isEmpty {
                    Text("No related tracks loaded yet. Tap above to start a mix from this song.")
                        .font(.system(size: 13))
                        .foregroundStyle(CadencePalette.inkSecondary)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 6)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(relatedTracks) { rel in
                            TrackRowView(track: rel) {
                                Task { await appState.playTrackAndStartRadio(rel) }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    @ViewBuilder
    private var radioModeBar: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 8) {
                radioModeButtons
            }
            .sensoryFeedback(.selection, trigger: appState.player.queue.radioMode)
        } else {
            radioModeButtons
                .sensoryFeedback(.selection, trigger: appState.player.queue.radioMode)
        }
    }

    private var radioModeButtons: some View {
        HStack(spacing: 8) {
            ForEach(RadioMode.allCases, id: \.self) { mode in
                let active = appState.player.queue.radioMode == mode
                Button {
                    Task { await appState.switchRadioMode(mode) }
                } label: {
                    Text(mode.displayTitle)
                        .font(.system(size: 12, weight: .bold))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .foregroundStyle(.white)
                        .cadenceRadioChipSurface(
                            active: active,
                            modeId: mode.rawValue,
                            namespace: radioModeNamespace
                        )
                }
                .buttonStyle(CadencePressStyle(pressedScale: 0.94))
            }

            if appState.isSwitchingRadioMode {
                ProgressView()
                    .controlSize(.small)
                    .tint(CadencePalette.accentDiscovery)
                    .padding(.leading, 4)
            }
        }
    }

    private func loadTrackExtras(_ track: Track) async {
        let trackId = track.id
        lyrics = nil
        relatedTracks = []
        let fetchedLyrics = await appState.fetchLyrics(for: track)
        guard appState.player.queue.currentTrack?.id == trackId else { return }
        lyrics = fetchedLyrics
        if drawerTab == .related {
            await loadRelatedTracks(track)
        }
    }

    private func loadRelatedTracks(_ track: Track) async {
        let trackId = track.id
        let fetched = await appState.loadRelatedTracks(for: track)
        guard appState.player.queue.currentTrack?.id == trackId else { return }
        relatedTracks = fetched
    }
}

private extension View {
    @ViewBuilder
    func cadenceRadioChipSurface(
        active: Bool,
        modeId: String,
        namespace: Namespace.ID
    ) -> some View {
        if #available(iOS 26, *) {
            self
                .glassEffect(
                    active
                        ? .regular.tint(CadencePalette.accentDiscovery.opacity(0.75)).interactive()
                        : .regular.interactive(),
                    in: .capsule
                )
                .glassEffectID(active ? "selected-radio-mode" : "radio-\(modeId)", in: namespace)
        } else {
            self.background(
                active ? CadencePalette.accentDiscovery : CadencePalette.surfaceElevated,
                in: Capsule()
            )
        }
    }
}

private struct NowPlayingScrubberView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDraggingScrubber = false
    @State private var scrubPosition: Double = 0

    var body: some View {
        let total = max(appState.player.duration, 1)
        let value = isDraggingScrubber ? scrubPosition : appState.player.currentTime
        let remaining = max(0, total - value)

        VStack(spacing: 8) {
            GeometryReader { geo in
                let ratio = min(max(value / total, 0), 1)
                let trackHeight: CGFloat = isDraggingScrubber ? 7 : 4
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.18))
                        .frame(height: trackHeight)
                    Capsule()
                        .fill(CadencePalette.inkPrimary)
                        .frame(width: max(trackHeight, geo.size.width * ratio), height: trackHeight)
                    Circle()
                        .fill(CadencePalette.inkPrimary)
                        .frame(width: isDraggingScrubber ? 15 : 10, height: isDraggingScrubber ? 15 : 10)
                        .offset(x: max(0, min(geo.size.width - 12, geo.size.width * ratio - 6)))
                }
                .frame(height: 26)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(formatSeconds(value)) of \(formatSeconds(total))")
            .accessibilityAdjustableAction { direction in
                let step = max(10, total * 0.05)
                switch direction {
                case .increment:
                    appState.player.seek(to: min(total, value + step))
                case .decrement:
                    appState.player.seek(to: max(0, value - step))
                @unknown default:
                    break
                }
            }
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.0), value: isDraggingScrubber)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            isDraggingScrubber = true
                            let pct = min(max(drag.location.x / max(geo.size.width, 1), 0), 1)
                            scrubPosition = pct * total
                        }
                        .onEnded { drag in
                            let pct = min(max(drag.location.x / max(geo.size.width, 1), 0), 1)
                            isDraggingScrubber = false
                            appState.player.seek(to: pct * total)
                        }
                )
            }
            .frame(height: 26)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(formatSeconds(value)) of \(formatSeconds(total))")
            .accessibilityAdjustableAction { direction in
                let step = max(10, total * 0.05)
                switch direction {
                case .increment:
                    appState.player.seek(to: min(total, value + step))
                case .decrement:
                    appState.player.seek(to: max(0, value - step))
                @unknown default:
                    break
                }
            }

            HStack {
                Text(formatSeconds(value))
                Spacer()
                Text("-\(formatSeconds(remaining))")
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(CadencePalette.inkMuted)
        }
    }

    private func formatSeconds(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct NowPlayingSyncedLyricsView: View {
    @Environment(AppState.self) private var appState
    let lyrics: LyricsResult?
    let trackTitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let lyrics, !lyrics.lines.isEmpty {
                let currentMs = Int(appState.player.currentTime * 1000)
                ForEach(Array(lyrics.lines.enumerated()), id: \.element.id) { idx, line in
                    let isHighlighted = isLineActive(line, index: idx, in: lyrics.lines, currentMs: currentMs)
                    Text(line.text)
                        .font(.system(size: isHighlighted ? 19 : 16, weight: isHighlighted ? .bold : .medium))
                        .foregroundStyle(isHighlighted ? CadencePalette.inkPrimary : CadencePalette.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("No lyrics found for \(trackTitle).")
                    .font(.system(size: 14))
                    .foregroundStyle(CadencePalette.inkSecondary)
            }
        }
    }

    private func isLineActive(_ line: LyricsLine, index: Int, in lines: [LyricsLine], currentMs: Int) -> Bool {
        guard let timeMs = line.timeMs, currentMs >= timeMs else { return false }
        if index + 1 < lines.count, let nextMs = lines[index + 1].timeMs {
            return currentMs < nextMs
        }
        return true
    }
}

struct AirPlayRouteButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor.white
        picker.activeTintColor = UIColor(CadencePalette.accentPrimary)
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
