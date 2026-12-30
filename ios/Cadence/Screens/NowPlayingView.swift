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
                topBar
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
                topBar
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
                topBar
                SwipeableCover(track: track)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                controls(track)
            }
        }
    }

    private var topBar: some View {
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
            // Keeps the title centered.
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.top, Theme.Space.s)
    }

    private func controls(_ track: Track) -> some View {
        VStack(spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    title(track)
                    if !track.artist.isEmpty {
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
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                likeButton(track)
                SongMenuButton(track: track)
                    .accessibilityIdentifier("player.more")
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
            .floatingSurface(RoundedRectangle(cornerRadius: Theme.Radius.large))
        }
    }

    /// Opens the album only where there is one to open, as "Go to album" does in the song menu.
    @ViewBuilder
    private func title(_ track: Track) -> some View {
        let text = Text(track.title)
            .font(.title2.bold())
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        if let albumId = track.albumId, !albumId.isEmpty,
           !albumId.hasPrefix("ext:") || app.services.has(.releases) {
            Button {
                app.router.open(.album(id: albumId, title: track.album))
            } label: {
                text
            }
            .accessibilityHint("Opens the album")
            .accessibilityIdentifier("player.title")
        } else {
            text.accessibilityIdentifier("player.title")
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
    /// Goes back to the middle by itself, also when the system takes the swipe away.
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: 0.2)))
    private var offset: CGFloat = 0

    var body: some View {
        Artwork(track.artworkURL, filling: 360, corner: Theme.Radius.large, trackId: track.id)
            .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
            .offset(x: reduceMotion ? 0 : offset)
            .gesture(
                DragGesture(minimumDistance: 20)
                    .updating($offset) { value, offset, _ in
                        if abs(value.translation.width) > abs(value.translation.height) {
                            offset = value.translation.width
                        }
                    }
                    .onEnded { value in
                        let move = value.translation
                        guard abs(move.width) > abs(move.height) else { return }
                        if move.width < -60 {
                            app.services.player.next()
                        } else if move.width > 60 {
                            app.services.player.previous()
                        }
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

    var body: some View {
        let player = app.services.player
        let duration = max(player.duration, 1)
        let position = min(max(dragged ?? player.currentTime, 0), duration)
        VStack(spacing: -Theme.Space.s) {
            ScrubLine(share: position / duration, isDragging: dragged != nil) { share in
                dragged = share * duration
            } onEnd: {
                if let target = dragged { player.seek(to: target) }
                dragged = nil
            }
            // VoiceOver gets an ordinary slider.
            .accessibilityRepresentation {
                Slider(value: Binding(get: { position }, set: { player.seek(to: $0) }), in: 0...duration)
                    .accessibilityLabel("Position")
                    .accessibilityValue("\(Format.time(position)) of \(Format.time(duration))")
                    .accessibilityIdentifier("player.scrubber")
            }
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

/// A thin line with a knob that grows while it is dragged. A tap jumps there.
private struct ScrubLine: View {
    let share: Double
    let isDragging: Bool
    let onDrag: (Double) -> Void
    let onEnd: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let filled = width * share
            let knob: CGFloat = isDragging ? 24 : 12
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.ink.opacity(0.2))
                Capsule().fill(Theme.accent).frame(width: filled)
            }
            .frame(height: 4)
            .overlay(alignment: .leading) {
                Circle()
                    .fill(Theme.ink)
                    .frame(width: knob, height: knob)
                    .offset(x: filled - knob / 2)
                    .animation(.easeOut(duration: 0.15), value: isDragging)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { onDrag(min(max($0.location.x / width, 0), 1)) }
                    .onEnded { _ in onEnd() }
            )
        }
        .frame(height: 44)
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
