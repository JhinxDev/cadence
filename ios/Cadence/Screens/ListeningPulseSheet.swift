import SwiftUI
import CadenceCore

struct ListeningPulseSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let pulse: ListeningPulse

    var body: some View {
        let tint = CadencePalette.moodTint(for: pulse.timeLabel)
        NavigationStack {
            ZStack {
                AmbientObsidianBackdrop(tint: tint)

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        headerSection(tint: tint)
                        metricsGrid(tint: tint)

                        if !pulse.topArtists.isEmpty {
                            topArtistsSection
                        }

                        if !pulse.vibeBreakdown.isEmpty {
                            vibeBreakdownSection(tint: tint)
                        }

                        if !pulse.topGenres.isEmpty {
                            topGenresSection
                        }

                        if !pulse.topTracks.isEmpty {
                            topTracksSection
                        }
                    }
                    .padding(.vertical, 16)
                    .padding(.bottom, 32)
                }
                .scrollIndicators(.hidden)
                .cadenceScrollEdgeEffects()
            }
            .navigationTitle("Listening Pulse")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                }
            }
        }
    }

    private func headerSection(tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(pulse.timeLabel.uppercased())
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(tint)
            Text(pulse.headline)
                .font(.system(size: 24, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(CadencePalette.inkPrimary)
            Text(pulse.subheadline)
                .font(.system(size: 14))
                .foregroundStyle(CadencePalette.inkSecondary)
        }
        .padding(.horizontal, 16)
    }

    private func metricsGrid(tint: Color) -> some View {
        HStack(spacing: 10) {
            metricTile(value: "\(pulse.totalPlays7d)", label: "Plays (7d)", accent: tint)
            metricTile(value: "\(pulse.minutesListened7d)m", label: "Listened", accent: CadencePalette.accentDiscovery)
            metricTile(
                value: "\(Int((pulse.completionRate * 100).rounded()))%",
                label: "Finished",
                accent: CadencePalette.accentSuccess
            )
        }
        .padding(.horizontal, 16)
    }

    private func metricTile(value: String, label: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(size: 22, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(CadencePalette.inkPrimary)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CadencePalette.inkSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(accent.opacity(0.28), lineWidth: 1)
        )
    }

    private var topArtistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Top artists")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(CadencePalette.inkPrimary)
                .padding(.horizontal, 16)

            ScrollView(.horizontal) {
                HStack(spacing: 14) {
                    ForEach(pulse.topArtists) { artist in
                        Button {
                            dismiss()
                            Task { await appState.startArtistRadio(artist.name, mode: .familiar) }
                        } label: {
                            VStack(spacing: 6) {
                                ArtworkView(
                                    url: appState.artworkURL(for: artist.artworkURL),
                                    title: artist.name,
                                    subtitle: artist.reason,
                                    cornerRadius: 38
                                )
                                .frame(width: 76, height: 76)
                                .clipShape(Circle())
                                Text(artist.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                    .lineLimit(1)
                                Text(artist.reason)
                                    .font(.system(size: 11))
                                    .foregroundStyle(CadencePalette.inkSecondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 86)
                        }
                        .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func vibeBreakdownSection(tint: Color) -> some View {
        let total = max(1, pulse.vibeBreakdown.values.reduce(0, +))
        let ordered = pulse.vibeBreakdown.sorted { $0.value > $1.value }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Listening rhythm")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(CadencePalette.inkPrimary)

            VStack(spacing: 10) {
                ForEach(ordered, id: \.key) { bucket, count in
                    HStack(spacing: 10) {
                        Text(bucket)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .frame(width: 84, alignment: .leading)
                        GeometryReader { geo in
                            let ratio = CGFloat(count) / CGFloat(total)
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule()
                                    .fill(tint)
                                    .frame(width: max(12, geo.size.width * ratio))
                            }
                        }
                        .frame(height: 8)
                        Text("\(count)")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(CadencePalette.inkSecondary)
                            .frame(width: 28, alignment: .trailing)
                    }
                }
            }
            .padding(14)
            .background(CadencePalette.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(CadencePalette.surfaceStroke, lineWidth: 1))
        }
        .padding(.horizontal, 16)
    }

    private var topGenresSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Top genres")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(CadencePalette.inkPrimary)

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(pulse.topGenres, id: \.self) { genre in
                        Text(genre)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(CadencePalette.inkPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(CadencePalette.surfaceElevated, in: Capsule())
                            .overlay(Capsule().stroke(CadencePalette.surfaceStroke, lineWidth: 1))
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 16)
    }

    private var topTracksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Most replayed")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(CadencePalette.inkPrimary)
                .padding(.horizontal, 16)

            LazyVStack(spacing: 10) {
                ForEach(Array(pulse.topTracks.enumerated()), id: \.element.id) { idx, track in
                    TrackRowView(
                        track: track,
                        onTap: {
                            dismiss()
                            appState.player.play(tracks: pulse.topTracks, startAt: idx, contextTitle: "Most Replayed")
                        },
                        onStartRadio: {
                            dismiss()
                            Task { await appState.playTrackAndStartRadio(track) }
                        }
                    )
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

struct OfflineQuickSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let tracks = appState.downloadedRecords.map(\.track)
        let totalMB = Double(appState.downloadedRecords.reduce(0) { $0 + $1.bytes }) / (1024 * 1024)
        NavigationStack {
            ZStack {
                AmbientObsidianBackdrop(tint: CadencePalette.accentSuccess)

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if tracks.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 38))
                                    .foregroundStyle(CadencePalette.inkMuted)
                                Text("No offline downloads yet")
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundStyle(CadencePalette.inkPrimary)
                                Text("Tap the menu on any song or album to cache it for offline listening.")
                                    .font(.system(size: 13))
                                    .foregroundStyle(CadencePalette.inkSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 24)
                            .padding(.top, 48)
                        } else {
                            HStack(spacing: 12) {
                                Button {
                                    dismiss()
                                    appState.player.play(tracks: tracks, startAt: 0, contextTitle: "Offline Downloads")
                                } label: {
                                    Label("Play Offline", systemImage: "play.fill")
                                        .font(.system(size: 15, weight: .bold))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 44)
                                        .background(CadencePalette.accentSuccess, in: Capsule())
                                        .foregroundStyle(.black)
                                }
                                .buttonStyle(CadencePressStyle(pressedScale: 0.96))

                                Button {
                                    dismiss()
                                    appState.player.play(tracks: tracks.shuffled(), startAt: 0, contextTitle: "Offline Downloads")
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                        .font(.system(size: 15, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 44)
                                        .foregroundStyle(CadencePalette.inkPrimary)
                                        .cadenceGlassCapsule()
                                }
                                .buttonStyle(CadencePressStyle(pressedScale: 0.96))
                            }
                            .padding(.horizontal, 16)

                            Text("\(tracks.count) tracks cached · \(String(format: "%.1f MB", totalMB))")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(CadencePalette.inkSecondary)
                                .padding(.horizontal, 16)

                            LazyVStack(spacing: 10) {
                                ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                                    TrackRowView(
                                        track: track,
                                        onTap: {
                                            dismiss()
                                            appState.player.play(tracks: tracks, startAt: idx, contextTitle: "Offline Downloads")
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.vertical, 16)
                }
                .scrollIndicators(.hidden)
                .cadenceScrollEdgeEffects()
            }
            .navigationTitle("Offline Ready")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                }
            }
        }
    }
}
