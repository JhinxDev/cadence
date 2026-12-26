import CadenceCore
import SwiftUI

struct QueueView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var editMode = EditMode.inactive

    var body: some View {
        let _ = Probe.log("BODY QueueView")
        let _ = { if #available(iOS 17.1, *) { Self._logChanges() } }()
        let player = app.services.player
        let radio = app.services.radio
        let upNext = player.queue.upNext
        NavigationStack {
            List {
                if let entry = player.queue.currentEntry {
                    Section("Now playing") {
                        QueueRow(entry: entry, isCurrent: true)
                    }
                }
                if player.queue.isRadioActive && app.services.isCompanion {
                    Picker("Radio", selection: Binding(
                        get: { radio.mode },
                        set: { mode in Task { await radio.switchMode(mode) } }
                    )) {
                        ForEach(RadioMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .plainRow()
                    .accessibilityIdentifier("queue.radioMode")
                }
                Section("Up next") {
                    ForEach(upNext) { entry in
                        QueueRow(entry: entry, isCurrent: false)
                    }
                    .onMove { source, target in
                        Probe.log("MOVE \(Array(source)) to \(target)")
                        player.moveUpcoming(from: source, to: target)
                    }
                    .onDelete { player.removeUpcoming(atOffsets: $0) }
                    if radio.isLoading || radio.isExtending {
                        HStack(spacing: Theme.Space.s) {
                            ProgressView()
                            Text("Adding more songs")
                                .font(.subheadline)
                                .foregroundStyle(Theme.inkSecondary)
                        }
                        .plainRow()
                    } else if upNext.isEmpty {
                        Text("Nothing is queued after this song.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.inkSecondary)
                            .plainRow()
                            .accessibilityIdentifier("queue.empty")
                        if let track = player.currentTrack {
                            Button("Start radio from this song", systemImage: "dot.radiowaves.left.and.right") {
                                Task { await app.actions.startRadio(from: track, mode: app.radioMode) }
                            }
                            .buttonStyle(.secondaryAction)
                            .plainRow()
                        }
                    }
                }
            }
            .pageList()
            .environment(\.editMode, $editMode)
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button(editMode == .active ? "Done" : "Edit") {
                        editMode = editMode == .active ? .inactive : .active
                    }
                    .accessibilityIdentifier("queue.edit")
                    if player.canUndoQueueChange {
                        Button("Undo") { player.undoLastQueueChange() }
                            .accessibilityIdentifier("queue.undo")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Clear") {
                        player.clearUpcoming()
                        app.messages.show("Queue cleared") { app.actions.undoQueueChange() }
                    }
                    .disabled(upNext.isEmpty)
                    .accessibilityIdentifier("queue.clear")
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("queue.close")
                }
            }
        }
        .appLayer()
        .presentationDragIndicator(.visible)
    }
}

private struct QueueRow: View {
    let entry: QueueEntry
    let isCurrent: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let _ = Probe.log("BODY row \(entry.track.title)")
        let _ = { if #available(iOS 17.1, *) { Self._logChanges() } }()
        let track = entry.track
        HStack(spacing: Theme.Space.s) {
            Button {
                app.services.player.jump(toEntryId: entry.id)
            } label: {
                HStack(spacing: Theme.Space.m) {
                    Artwork(track.artworkURL, side: 48, trackId: track.id)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .foregroundStyle(isCurrent ? Theme.accentInk : Theme.ink)
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                        Text(track.artist)
                            .font(.subheadline)
                            .foregroundStyle(Theme.inkSecondary)
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    }
                    Spacer(minLength: 0)
                    if isCurrent { PlayingMark() }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(track.title), \(track.artist)")
            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { app.services.player.jump(toEntryId: entry.id) }
            .accessibilityIdentifier(isCurrent ? "queue.current" : "queue.row.\(track.id)")
            if !isCurrent {
                SongMenuButton(track: track)
                    .buttonStyle(.borderless)
            }
        }
        .plainRow(trailing: isCurrent ? Theme.Space.l : Theme.Space.s)
    }
}
