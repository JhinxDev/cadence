import CadenceCore
import SwiftUI

/// One entry of the song menu.
struct SongAction {
    let title: String
    let symbol: String
    var role: ButtonRole?
    let run: @MainActor () -> Void

    init(_ title: String, _ symbol: String, role: ButtonRole? = nil, run: @escaping @MainActor () -> Void) {
        self.title = title
        self.symbol = symbol
        self.role = role
        self.run = run
    }

    /// The menu of every song, in the order of DESIGN.md. `extra` is what only this list offers.
    @MainActor
    static func menu(for original: Track, app: AppModel, extra: [SongAction] = []) -> [SongAction] {
        let track = app.actions.current(original)
        let services = app.services
        var menu: [SongAction] = [
            SongAction("Play next", "text.line.first.and.arrowtriangle.forward") { app.actions.playNext([track]) },
            SongAction("Add to queue", "text.line.last.and.arrowtriangle.forward") { app.actions.addToQueue([track]) },
            SongAction("Start radio", "dot.radiowaves.left.and.right") {
                Task { await app.actions.startRadio(from: track, mode: app.radioMode) }
            },
            SongAction("Add to playlist", "text.badge.plus") { app.router.sheet = .addToPlaylist([track]) },
        ]
        menu += extra
        if let albumId = track.albumId, !albumId.isEmpty,
           !albumId.hasPrefix("ext:") || services.has(.releases) {
            menu.append(SongAction("Go to album", "square.stack") {
                app.router.open(.album(id: albumId, title: track.album))
            })
        }
        if !track.artist.isEmpty {
            menu.append(SongAction("Go to artist", "music.mic") {
                app.router.open(.artist(name: track.artist, id: track.artistId))
            })
        }
        if !app.actions.isInLibrary(track) {
            if services.canSave {
                menu.append(SongAction("Save", "plus.circle") { Task { await app.actions.save([track]) } })
            }
        } else if services.downloads.isDownloaded(track.id) {
            menu.append(SongAction("Remove download", "minus.circle") { app.actions.removeDownload(track) })
        } else {
            menu.append(SongAction("Download", "arrow.down.circle") { app.actions.download([track]) })
        }
        if services.has(.feedback) {
            menu.append(SongAction("Don't play again", "nosign") { Task { await app.actions.hide(track) } })
        }
        if services.canDelete && app.actions.isInLibrary(track) {
            menu.append(SongAction("Delete from library", "trash", role: .destructive) {
                app.actions.confirmDelete(track)
            })
        }
        return menu
    }
}

/// The menu of one song, worked out when it opens rather than with every drawing of its row.
/// The app is handed in: menus are shown outside the row's own surroundings.
struct SongMenuContent: View {
    let app: AppModel
    let track: Track
    var extra: [SongAction] = []

    var body: some View {
        SongActionButtons(actions: SongAction.menu(for: track, app: app, extra: extra))
    }
}

struct SongActionButtons: View {
    let actions: [SongAction]

    var body: some View {
        ForEach(actions, id: \.title) { action in
            Button(role: action.role) {
                action.run()
            } label: {
                Label(action.title, systemImage: action.symbol)
            }
        }
    }
}

/// The "more" button of a song.
struct SongMenuButton: View {
    let track: Track
    var extra: [SongAction] = []
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu {
            SongMenuContent(app: app, track: track, extra: extra)
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.inkSecondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More")
    }
}

struct NewTag: View {
    var body: some View {
        Text("New")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Theme.surfaceRaised, in: Capsule())
    }
}

/// The equalizer over the cover of the song that is playing.
struct PlayingMark: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "waveform")
            .font(.body.weight(.bold))
            .foregroundStyle(Theme.accentInk)
            .symbolEffect(.variableColor.iterative, isActive: app.services.player.isPlaying && !reduceMotion)
    }
}

/// The one song row. Tapping plays the list from here; swipes add to the queue.
struct SongRow: View {
    let track: Track
    /// Track number shown instead of the cover.
    var number: Int?
    /// Replaces the artist line.
    var detail: String?
    var detailLines = 1
    var extra: [SongAction] = []
    /// Shows a one-tap Save button.
    var offersSave = false
    let play: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isCurrent = app.currentTrackId == track.id
        let isNew = !app.actions.isInLibrary(track)
        let isDownloaded = app.services.downloads.isDownloaded(track.id)
        let lines = typeSize.isAccessibilitySize ? 3 : 1
        let line = detail ?? track.artist

        HStack(spacing: Theme.Space.s) {
            Button(action: play) {
                HStack(spacing: Theme.Space.m) {
                    leading(isCurrent: isCurrent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.body)
                            .foregroundStyle(isCurrent ? Theme.accentInk : Theme.ink)
                            .lineLimit(lines)
                        if isNew || isDownloaded || !line.isEmpty {
                            HStack(spacing: Theme.Space.s) {
                                if isNew { NewTag() }
                                if isDownloaded {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(Theme.success)
                                }
                                if !line.isEmpty {
                                    Text(line)
                                        .font(.subheadline)
                                        .foregroundStyle(Theme.inkSecondary)
                                        .lineLimit(max(lines, detailLines))
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if offersSave { saveButton }
            SongMenuButton(track: track, extra: extra)
                .buttonStyle(.borderless)
        }
        .frame(minHeight: 48)
        .contextMenu { SongMenuContent(app: app, track: track, extra: extra) }
        .swipeActions(edge: .leading) {
            Button {
                app.actions.playNext([track])
            } label: {
                Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .tint(Theme.accent)
        }
        .swipeActions(edge: .trailing) {
            Button {
                app.actions.addToQueue([track])
            } label: {
                Label("Add to queue", systemImage: "text.line.last.and.arrowtriangle.forward")
            }
            .tint(Theme.accent)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel(isNew: isNew, isDownloaded: isDownloaded))
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, play)
        .accessibilityActions { SongMenuContent(app: app, track: track, extra: extra) }
        .accessibilityIdentifier("song.row.\(track.id)")
    }

    @ViewBuilder
    private var saveButton: some View {
        if app.actions.savingIds.contains(track.id) {
            ProgressView().frame(width: 44, height: 44)
        } else if app.actions.isInLibrary(track) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(Theme.success)
                .frame(width: 44, height: 44)
        } else {
            Button {
                Task { await app.actions.save([track]) }
            } label: {
                Image(systemName: "plus.circle")
                    .font(.title3)
                    .foregroundStyle(Theme.accentInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private func leading(isCurrent: Bool) -> some View {
        if let number {
            Group {
                if isCurrent {
                    PlayingMark()
                } else {
                    Text("\(number)")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(Theme.inkMuted)
                }
            }
            .frame(minWidth: 28)
        } else {
            Artwork(track.artworkURL, side: 48, trackId: track.id)
                .overlay {
                    if isCurrent {
                        PlayingMark()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: Theme.Radius.row))
                    }
                }
        }
    }

    private func spokenLabel(isNew: Bool, isDownloaded: Bool) -> String {
        var parts = [track.title, detail ?? track.artist]
        if isNew { parts.append("New") }
        if isDownloaded { parts.append("Downloaded") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A track and its place in a list. The id is the song's own, so that a change redraws only what
/// changed, and counts the repeats, so that a playlist can hold a song twice.
struct ListedTrack: Identifiable {
    let id: String
    let index: Int
    let track: Track
}

extension Sequence where Element == Track {
    var listed: [ListedTrack] {
        var repeats: [String: Int] = [:]
        return enumerated().map { index, track in
            let before = repeats[track.id, default: 0]
            repeats[track.id] = before + 1
            return ListedTrack(id: before == 0 ? track.id : "\(track.id)#\(before)", index: index, track: track)
        }
    }
}

/// Song rows of a list; a tap plays the list from that song.
struct SongRows: View {
    let tracks: [Track]
    var context: PlaybackContext = .tracks
    var numbered = false
    /// On an album page the album's artist is not repeated under each song.
    var albumArtist: String?
    /// A one-tap Save button on every row.
    var offersSave = false
    var onShow: (@MainActor (Track) async -> Void)?
    /// Replaces what a tap does. It gets the place of the song among the shown ones.
    var onPlay: (@MainActor (Int) -> Void)?
    @Environment(AppModel.self) private var app

    var body: some View {
        let shown = app.actions.shown(tracks)
        ForEach(shown.listed) { item in
            let track = item.track
            let isAlbumArtist = albumArtist.map { $0.caseInsensitiveCompare(track.artist) == .orderedSame } ?? false
            SongRow(
                track: track,
                number: numbered ? (track.trackNumber ?? item.index + 1) : nil,
                detail: isAlbumArtist ? "" : nil,
                offersSave: offersSave
            ) {
                if let onPlay {
                    onPlay(item.index)
                } else {
                    app.actions.play(shown, startAt: item.index, context: context)
                }
            }
            .task { await onShow?(track) }
            .plainRow(trailing: Theme.Space.s)
        }
    }
}

extension View {
    /// A list row on the page itself. Only a row that ends in a menu button sits closer to the edge.
    func plainRow(trailing: CGFloat = Theme.Space.l) -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(
                top: Theme.Space.xs, leading: Theme.Space.l, bottom: Theme.Space.xs, trailing: trailing
            ))
    }

    /// The look of every full-screen list, with the wash of a cover behind it when given.
    func pageList(wash: String? = nil) -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .background {
                ZStack {
                    Theme.canvas.ignoresSafeArea()
                    if let wash { CoverWash(url: wash) }
                }
            }
    }
}
