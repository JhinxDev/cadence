import AVKit
import CadenceCore
import SwiftUI

struct NowPlayingView: View {
    private enum Panel: Identifiable {
        case lyrics, queue
        var id: Self { self }
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var panel: Panel?

    var body: some View {
        let track = app.services.player.currentTrack
        ZStack {
            Theme.canvas.ignoresSafeArea()
            CoverWash(url: track?.artworkURL)
            if let track {
                layout(app.actions.current(track))
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.bottom, Theme.Space.s)
            }
        }
        .foregroundStyle(Theme.ink)
        .presentationDragIndicator(.visible)
        .sheet(item: $panel) { panel in
            Group {
                switch panel {
                case .lyrics: LyricsView()
                case .queue: QueueView()
                }
            }
            .environment(app)
        }
        .onChange(of: track == nil) { _, gone in
            if gone { dismiss() }
        }
        .appLayer()
    }

    @ViewBuilder
    private func layout(_ track: Track) -> some View {
        if verticalSize == .compact {
            VStack(spacing: Theme.Space.s) {
                topBar(track)
                HStack(spacing: Theme.Space.xl) {
                    SwipeableCover(track: track)
                    ScrollView {
                        controls(track)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        } else if typeSize.isAccessibilitySize {
            VStack(spacing: Theme.Space.s) {
                topBar(track)
                ScrollView {
                    VStack(spacing: Theme.Space.l) {
                        SwipeableCover(track: track)
                            .frame(maxWidth: 240)
                        controls(track)
                    }
                }
            }
        } else {
            VStack(spacing: Theme.Space.l) {
                topBar(track)
                SwipeableCover(track: track)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                controls(track)
            }
        }
    }

    private func topBar(_ track: Track) -> some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Close player")
            .accessibilityIdentifier("player.close")
            Text(app.services.player.queue.contextTitle ?? "")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.inkSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            SongMenuButton(track: track)
                .accessibilityIdentifier("player.more")
        }
        .padding(.top, Theme.Space.s)
    }

    private func controls(_ track: Track) -> some View {
        VStack(spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Button {
                        if let albumId = track.albumId, !albumId.isEmpty {
                            app.router.open(.album(id: albumId, title: track.album))
                        }
                    } label: {
                        Text(track.title)
                            .font(.title2.bold())
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .accessibilityHint("Opens the album")
                    .accessibilityIdentifier("player.title")
                    Button {
                        app.router.open(.artist(name: track.artist, id: track.artistId))
                    } label: {
                        Text(track.artist)
                            .font(.body)
                            .foregroundStyle(Theme.accentInk)
                            .lineLimit(1)
                            .frame(minHeight: 32)
                    }
                    .accessibilityHint("Opens the artist")
                    .accessibilityIdentifier("player.artist")
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                likeButton(track)
            }
            PlayerStatus()
            Scrubber()
            TransportButtons()
            HStack(spacing: 0) {
                Button {
                    panel = .lyrics
                } label: {
                    barIcon("quote.bubble")
                }
                .accessibilityLabel("Lyrics")
                .accessibilityIdentifier("player.lyrics")
                RoutePicker()
                    .frame(width: 44, height: 44)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("AirPlay")
                SleepTimerMenu()
                    .frame(maxWidth: .infinity)
                Button {
                    panel = .queue
                } label: {
                    barIcon("list.bullet")
                }
                .accessibilityLabel("Queue")
                .accessibilityIdentifier("player.queue")
            }
            .buttonStyle(.pressable)
            .padding(.vertical, Theme.Space.xs)
            .floatingSurface(Capsule())
        }
    }

    private func likeButton(_ track: Track) -> some View {
        let isLiked = app.actions.isLiked(track)
        return Button {
            Task { await app.actions.toggleLike(track) }
        } label: {
            Image(systemName: isLiked ? "heart.fill" : "heart")
                .font(.title2)
                .foregroundStyle(isLiked ? Theme.accentInk : Theme.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(isLiked ? "Remove like" : "Like")
        .accessibilityAddTraits(isLiked ? .isSelected : [])
        .accessibilityIdentifier("player.like")
    }

    private func barIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title3)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// The cover. Swipe it left for the next song, right for the one before.
private struct SwipeableCover: View {
    let track: Track
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0

    var body: some View {
        Artwork(track.artworkURL, filling: 360, corner: Theme.Radius.large, trackId: track.id)
            .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
            .offset(x: reduceMotion ? 0 : offset)
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { value in
                        if abs(value.translation.width) > abs(value.translation.height) {
                            offset = value.translation.width
                        }
                    }
                    .onEnded { value in
                        if offset < -60 {
                            app.services.player.next()
                        } else if offset > 60 {
                            app.services.player.previous()
                        }
                        withAnimation(.easeOut(duration: 0.2)) { offset = 0 }
                    }
            )
    }
}

/// One line when the song is not simply playing.
private struct PlayerStatus: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let player = app.services.player
        if let text = message(player) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.danger)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func message(_ player: AudioPlaybackController) -> String? {
        if player.isWaitingForNetwork { return "Waiting for a connection" }
        if case .failed(let reason) = player.state { return reason }
        return nil
    }
}

/// Only this follows the playback clock.
private struct Scrubber: View {
    @Environment(AppModel.self) private var app
    @State private var dragged: TimeInterval?
    @State private var isDragging = false

    var body: some View {
        let player = app.services.player
        let duration = max(player.duration, 1)
        let position = min(max(dragged ?? player.currentTime, 0), duration)
        VStack(spacing: 0) {
            Slider(
                value: Binding(
                    get: { position },
                    set: { value in
                        // VoiceOver changes the value without a drag.
                        if isDragging { dragged = value } else { player.seek(to: value) }
                    }
                ),
                in: 0...duration
            ) { editing in
                isDragging = editing
                if !editing, let target = dragged {
                    player.seek(to: target)
                    dragged = nil
                }
            }
            .tint(Theme.accent)
            .accessibilityLabel("Position")
            .accessibilityValue("\(Format.time(position)) of \(Format.time(duration))")
            .accessibilityIdentifier("player.scrubber")
            HStack {
                Text(Format.time(position))
                Spacer()
                Text("-\(Format.time(duration - position))")
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(Theme.inkMuted)
            .accessibilityHidden(true)
        }
    }
}

private struct TransportButtons: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let player = app.services.player
        let shuffled = player.queue.isShuffled
        let repeatMode = player.queue.repeatMode
        HStack {
            button(
                "shuffle", label: shuffled ? "Shuffle on" : "Shuffle off",
                id: "player.shuffle", isOn: shuffled
            ) { player.toggleShuffle() }
            Spacer()
            button("backward.fill", label: "Previous", id: "player.previous", size: .title) { player.previous() }
            Spacer()
            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    Circle().fill(Theme.accent)
                    if player.isBuffering {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 72, height: 72)
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("player.playPause")
            Spacer()
            button("forward.fill", label: "Next", id: "player.next", size: .title) { player.next() }
            Spacer()
            button(
                repeatMode == .one ? "repeat.1" : "repeat",
                label: repeatMode == .off ? "Repeat off" : repeatMode == .all ? "Repeat all" : "Repeat one",
                id: "player.repeat", isOn: repeatMode != .off
            ) { player.cycleRepeatMode() }
        }
    }

    private func button(
        _ symbol: String, label: String, id: String, size: Font = .title3, isOn: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(size)
                .foregroundStyle(isOn ? Theme.accentInk : Theme.ink)
                .frame(minWidth: 48, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

private struct SleepTimerMenu: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let player = app.services.player
        let timer = player.sleepTimer
        Menu {
            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                Button("\(minutes) minutes") { player.setSleepTimer(.minutes(minutes)) }
            }
            Button("End of song") { player.setSleepTimer(.endOfTrack) }
            if timer != nil {
                Button("Off", role: .destructive) { player.setSleepTimer(nil) }
            }
        } label: {
            VStack(spacing: 0) {
                Image(systemName: timer == nil ? "moon.zzz" : "moon.zzz.fill")
                    .font(.title3)
                if let timer {
                    remaining(until: timer.endsAt)
                        .font(.caption)
                        .monospacedDigit()
                }
            }
            .foregroundStyle(timer == nil ? Theme.ink : Theme.accentInk)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(timer == nil ? "Sleep timer" : "Sleep timer on")
        .accessibilityIdentifier("player.sleep")
    }

    /// Counts down by itself; no end time means the song's end.
    private func remaining(until end: Date?) -> Text {
        let now = Date()
        guard let end, end > now else { return Text("Song end") }
        return Text(timerInterval: now...end, countsDown: true)
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor(Theme.ink)
        view.activeTintColor = UIColor(Theme.accentInk)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
