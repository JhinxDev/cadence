import CadenceCore
import SwiftUI

enum DownloadOrder: String, CaseIterable {
    case recent, name, artist

    var title: String {
        switch self {
        case .recent: "Recently downloaded"
        case .name: "A to Z"
        case .artist: "Artist"
        }
    }
}

/// Wi-Fi only, the space limit and the space used. Used here and in Settings.
struct DownloadSettingsRows: View {
    @Environment(AppModel.self) private var app

    private static let gigabyte: Int64 = 1_000_000_000

    var body: some View {
        let services = app.services
        let limit = services.downloadStorageLimit

        LabeledContent("Space used") {
            Text(Format.bytes(services.downloads.totalBytes)).monospacedDigit()
        }
        .accessibilityIdentifier("downloads.used")
        Picker("Limit", selection: Binding(
            get: { limit ?? 0 },
            set: { services.downloadStorageLimit = $0 == 0 ? nil : $0 }
        )) {
            Text("No limit").tag(Int64(0))
            ForEach([1, 2, 5, 10, 20, 50], id: \.self) { size in
                Text("\(size) GB").tag(Int64(size) * Self.gigabyte)
            }
        }
        Toggle("Download on Wi-Fi only", isOn: Binding(
            get: { services.downloadsWifiOnly },
            set: { services.downloadsWifiOnly = $0 }
        ))
        .tint(Theme.accent)
        .accessibilityIdentifier("downloads.wifiOnly")
    }
}

struct DownloadsList: View {
    let filter: String
    let order: DownloadOrder
    @Environment(AppModel.self) private var app

    var body: some View {
        // Nothing here reads the running downloads, so their progress leaves the rest alone.
        let downloads = app.services.downloads
        List {
            Section {
                DownloadSettingsRows()
            }
            .listRowBackground(Theme.surface)

            Transfers()
            if !downloads.groups.isEmpty && filter.isEmpty {
                Section("Albums and playlists") {
                    ForEach(downloads.groups) { GroupRow(group: $0) }
                }
            }
            DownloadedSongs(filter: filter, order: order)
            NoDownloads()
        }
        .buttonStyle(.borderless)
        .pageList()
    }
}

/// What is on its way, and what did not arrive.
private struct Transfers: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let downloads = app.services.downloads
        let failed = downloads.items.filter { item in
            if case .failed = item.status { true } else { false }
        }
        let active = downloads.items.filter { item in
            switch downloads.status(for: item.id) {
            case .queued, .waitingForWiFi, .downloading: true
            default: false
            }
        }
        let running = active.filter { downloads.status(for: $0.id) == .downloading }
        let waiting = active.filter { downloads.status(for: $0.id) != .downloading }

        if !running.isEmpty {
            Section("Downloading") {
                ForEach(running) { ActiveRow(item: $0) }
            }
        }
        if !waiting.isEmpty {
            Section("Waiting") {
                ForEach(waiting) { ActiveRow(item: $0) }
            }
        }
        if !active.isEmpty {
            Button("Cancel all") { downloads.cancelAll() }
                .foregroundStyle(Theme.accentInk)
                .plainRow()
        }
        if !failed.isEmpty {
            Section("Failed") {
                ForEach(failed) { FailedRow(item: $0) }
                Button("Retry all") { downloads.retryFailed() }
                    .foregroundStyle(Theme.accentInk)
                    .plainRow()
            }
        }
    }
}

private struct DownloadedSongs: View {
    let filter: String
    let order: DownloadOrder
    @Environment(AppModel.self) private var app

    private var finished: [Track] {
        var records = Array(app.services.downloads.tracks.values)
        if !filter.isEmpty {
            records = records.filter {
                $0.track.title.localizedCaseInsensitiveContains(filter)
                    || $0.track.artist.localizedCaseInsensitiveContains(filter)
            }
        }
        records.sort { first, second in
            switch order {
            case .recent: first.savedAt > second.savedAt
            case .name: first.track.title.localizedStandardCompare(second.track.title) == .orderedAscending
            case .artist: first.track.artist.localizedStandardCompare(second.track.artist) == .orderedAscending
            }
        }
        return records.map(\.track)
    }

    var body: some View {
        let songs = finished
        if !songs.isEmpty {
            Section("Songs") {
                PlayButtons(tracks: songs, context: .playlist("Downloads", id: "downloads"))
                    .plainRow()
                SongRows(tracks: songs, context: .playlist("Downloads", id: "downloads"))
            }
            Button("Remove all downloads", role: .destructive) { confirmRemoveAll() }
                .foregroundStyle(Theme.danger)
                .plainRow()
                .accessibilityIdentifier("downloads.removeAll")
        }
    }

    private func confirmRemoveAll() {
        app.router.confirmation = Confirmation(
            title: "Remove all downloads?",
            message: "Your library is not changed.",
            button: "Remove all"
        ) {
            app.services.downloads.removeAll()
        }
    }
}

private struct NoDownloads: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let downloads = app.services.downloads
        if downloads.tracks.isEmpty && downloads.items.isEmpty {
            LoadState(
                isLoading: false, problem: nil,
                emptyTitle: "No downloads",
                emptyText: "Use Download in a song's menu or on an album to listen without a connection.",
                symbol: "arrow.down.circle"
            )
            .plainRow()
        }
    }
}

private struct ActiveRow: View {
    let item: DownloadItem
    @Environment(AppModel.self) private var app

    var body: some View {
        let waitsForWiFi = app.services.downloads.status(for: item.id) == .waitingForWiFi
        HStack(spacing: Theme.Space.m) {
            Artwork(item.track.artworkURL, side: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.track.title).lineLimit(1)
                if item.status == .downloading && !waitsForWiFi {
                    ProgressView(value: item.progress)
                        .tint(Theme.accent)
                } else {
                    Text(waitsForWiFi ? "Waiting for Wi-Fi" : "Waiting")
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                app.services.downloads.cancel(trackId: item.id)
            } label: {
                Image(systemName: "xmark.circle")
                    .font(.title3)
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Cancel \(item.track.title)")
        }
        .plainRow()
    }
}

private struct FailedRow: View {
    let item: DownloadItem
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Artwork(item.track.artworkURL, side: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.track.title).lineLimit(1)
                if case .failed(let reason) = item.status {
                    Text(reason)
                        .font(.subheadline)
                        .foregroundStyle(Theme.danger)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Retry") { app.services.downloads.retry(trackId: item.id) }
                .foregroundStyle(Theme.accentInk)
                .frame(minWidth: 44, minHeight: 44)
        }
        .plainRow()
        .swipeActions {
            Button("Remove", systemImage: "trash") { app.services.downloads.remove(trackId: item.id) }
                .tint(Theme.danger)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("downloads.failed.\(item.id)")
    }
}

private struct GroupRow: View {
    let group: DownloadGroup
    @Environment(AppModel.self) private var app

    var body: some View {
        let progress = app.services.downloads.progress(groupId: group.id)
        HStack(spacing: Theme.Space.m) {
            Image(systemName: group.kind == .album ? "square.stack" : "music.note.list")
                .font(.title3)
                .foregroundStyle(Theme.accentInk)
                .frame(width: 48, height: 48)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).lineLimit(1)
                if let progress {
                    Text("\(progress.completed) of \(Format.songs(progress.total))")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Theme.inkSecondary)
                }
            }
        }
        .plainRow()
        .swipeActions {
            Button("Remove", systemImage: "trash") { app.services.downloads.removeGroup(id: group.id) }
                .tint(Theme.danger)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("downloads.group.\(group.id)")
    }
}
