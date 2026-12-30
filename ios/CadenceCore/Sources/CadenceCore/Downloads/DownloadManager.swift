import Foundation
import Observation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Offline music of one account: what is stored, what is on its way, and the space it takes.
/// Files live in Application Support, outside the backup, where iOS does not delete them.
@MainActor
@Observable
public final class DownloadManager: OfflineLibrary {
    public static let maxConcurrent = 2
    public static let maxAttempts = 3
    private static let retryDelays: [TimeInterval] = [5, 30, 120]

    private struct PendingRecord: Codable, Sendable {
        var track: Track
        var origin: DownloadOrigin
        var failure: String?
        var cancelled: Bool
    }

    private struct Manifest: Codable, Sendable {
        var tracks: [DownloadedTrack]
        var groups: [DownloadGroup]
        var pending: [PendingRecord]
    }

    /// What became of a file that arrived.
    private enum Stored: Sendable {
        case kept(filename: String, bytes: Int64)
        case rejected(String, transient: Bool)
    }

    private struct LegacyRecord: Decodable {
        let track: Track
        let filename: String
        let bytes: Int64
        let savedAt: Date
    }

    public private(set) var tracks: [String: DownloadedTrack] = [:]
    public private(set) var groups: [DownloadGroup] = []
    /// Downloads in the order they will run, including failed and cancelled ones.
    public private(set) var items: [DownloadItem] = [] {
        didSet { positions = nil }
    }
    private var isOnMobileData: Bool

    public var wifiOnly: Bool = false {
        didSet {
            guard wifiOnly != oldValue else { return }
            // Running requests carry the old rule, so start them again.
            requeueRunning()
            pump()
        }
    }

    /// Nil for no limit. Only automatic downloads are removed to stay within it.
    public var storageLimitBytes: Int64? {
        didSet {
            guard storageLimitBytes != oldValue else { return }
            enforceStorageLimit()
        }
    }

    /// Every track of the group has succeeded, failed or been cancelled.
    @ObservationIgnored public var onGroupFinished: (@MainActor (DownloadGroup, DownloadProgress) -> Void)?
    @ObservationIgnored public var makeSource: (@MainActor (Track) -> DownloadSource?)?
    /// Logs in again after a 401. Returns false when that is not possible.
    @ObservationIgnored public var refreshSignIn: (@MainActor () async -> Bool)?

    @ObservationIgnored private let transport: DownloadTransport
    @ObservationIgnored private let artworkLoader: HTTPTransport
    @ObservationIgnored private let network: NetworkStatusCenter
    @ObservationIgnored private let scheduler: PlaybackScheduler
    @ObservationIgnored private let disk = DiskWriter(label: "dev.jhinx.cadence.downloads")
    @ObservationIgnored private var directory: URL?
    /// Where each song is in `items`, so that a row of a long list finds its own at once.
    @ObservationIgnored private var positions: [String: Int]?
    @ObservationIgnored private var owner = ""
    @ObservationIgnored private var backoff: [String: ScheduledWork] = [:]
    @ObservationIgnored private var refreshedIds: Set<String> = []
    @ObservationIgnored private var tasks: [Int: Task<Void, Never>] = [:]
    /// The part of `tasks` that puts a finished song in its place.
    @ObservationIgnored private var stores: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var taskSerial = 0
    /// Songs that are here but not stored yet. They are not fetched a second time.
    @ObservationIgnored private var arrived: Set<String> = []

    public init(
        transport: DownloadTransport,
        artworkLoader: HTTPTransport,
        network: NetworkStatusCenter,
        scheduler: PlaybackScheduler? = nil
    ) {
        self.transport = transport
        self.artworkLoader = artworkLoader
        self.network = network
        self.scheduler = scheduler ?? RunLoopScheduler()
        self.isOnMobileData = network.status.isExpensive
        network.addObserver { [weak self] status in
            self?.networkChanged(status)
        }
    }

    // MARK: - Opening

    /// Loads the account's downloads. Pass `legacyDirectory` to move files that an earlier
    /// version kept in Caches; that happens once.
    public func open(directory: URL, owner: String, legacyDirectory: URL? = nil) {
        close()
        self.directory = directory
        self.owner = owner
        prepare(directory)
        load(directory)
        if let legacyDirectory { migrate(from: legacyDirectory) }
        enforceStorageLimit()
        transport.setEventHandler { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        transport.setStoreWaiter { [weak self] in await self?.finishStoring() }
        reconcile()
    }

    /// Stops transfers and forgets the account. Files stay on disk.
    public func close() {
        guard directory != nil else { return }
        requeueRunning()
        save()
        for work in backoff.values { work.cancel() }
        backoff = [:]
        arrived = []
        refreshedIds = []
        directory = nil
        owner = ""
        tracks = [:]
        groups = []
        items = []
    }

    /// Waits for artwork and other background work. For tests.
    func settle() async {
        while let task = tasks.values.first {
            await task.value
        }
        disk.flush()
    }

    /// Covers and sign-ins are left out: iOS gives an app it woke up only a few seconds.
    private func finishStoring() async {
        while let task = stores.values.first {
            await task.value
        }
        disk.flush()
    }

    private func run(isStore: Bool = false, _ operation: @escaping @MainActor @Sendable () async -> Void) {
        taskSerial += 1
        let id = taskSerial
        let task = Task { @MainActor [weak self] in
            await operation()
            self?.tasks[id] = nil
            self?.stores[id] = nil
        }
        tasks[id] = task
        if isStore { stores[id] = task }
    }

    private func prepare(_ directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if canImport(Darwin)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        #endif
    }

    private func load(_ directory: URL) {
        let url = directory.appendingPathComponent("manifest.json")
        guard let data = disk.read(url), let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
            return
        }
        var found: [String: DownloadedTrack] = [:]
        for var record in manifest.tracks
        where FileManager.default.fileExists(atPath: directory.appendingPathComponent(record.filename).path) {
            // Looked at once here, so that rows never have to ask the file system.
            if let artwork = record.artworkFilename,
               !FileManager.default.fileExists(atPath: directory.appendingPathComponent(artwork).path) {
                record.artworkFilename = nil
            }
            found[record.id] = record
        }
        tracks = found
        groups = manifest.groups
        items = manifest.pending.map { record in
            let status: DownloadStatus = record.cancelled
                ? .cancelled
                : record.failure.map { .failed($0) } ?? .queued
            return DownloadItem(track: record.track, origin: record.origin, status: status)
        }
    }

    private func save() {
        guard let directory else { return }
        let tracks = self.tracks, groups = self.groups, items = self.items
        disk.write(to: directory.appendingPathComponent("manifest.json", isDirectory: false)) {
            let manifest = Manifest(
                tracks: tracks.values.sorted { $0.id < $1.id },
                groups: groups,
                pending: items.map { item in
                    var failure: String?
                    if case .failed(let message) = item.status { failure = message }
                    return PendingRecord(
                        track: item.track, origin: item.origin,
                        failure: failure, cancelled: item.status == .cancelled
                    )
                }
            )
            return try? JSONEncoder().encode(manifest)
        }
    }

    private func migrate(from legacy: URL) {
        let manager = FileManager.default
        guard let directory, manager.fileExists(atPath: legacy.path) else { return }
        // Without the old list the files can't be told apart, so the folder is left as it is.
        guard let data = try? Data(contentsOf: legacy.appendingPathComponent("manifest.json")),
              let records = try? JSONDecoder().decode([String: LegacyRecord].self, from: data) else {
            return
        }
        var allMoved = true
        let present = (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []
        for (id, record) in records where tracks[id] == nil {
            let old = legacy.appendingPathComponent(record.filename)
            guard manager.fileExists(atPath: old.path) else {
                // Moved by a run that ended before it could write the new list.
                let stem = "\(MD5.hex(id))."
                if let filename = present.first(where: { $0.hasPrefix(stem) && !$0.hasSuffix(".art") }) {
                    tracks[id] = DownloadedTrack(
                        track: record.track, filename: filename,
                        bytes: Self.inspect(directory.appendingPathComponent(filename)).size,
                        savedAt: record.savedAt, origin: .requested
                    )
                    items.removeAll { $0.id == id }
                }
                continue
            }
            let (header, size) = Self.inspect(old)
            // Earlier versions could store a server error as audio. Those songs are fetched again.
            guard AudioFileCheck.problem(
                statusCode: 200, contentType: nil, header: header, fileSize: size,
                expectedBytes: nil, durationSec: record.track.durationSec, isPreview: record.track.isPreview
            ) == nil else {
                if !items.contains(where: { $0.id == id }) {
                    items.append(DownloadItem(track: record.track, origin: .requested, status: .queued))
                }
                continue
            }
            let ext = AudioFileCheck.fileExtension(
                header: header, contentType: nil, suggestedFilename: record.filename
            )
            let filename = "\(MD5.hex(id)).\(ext)"
            let target = directory.appendingPathComponent(filename)
            try? manager.removeItem(at: target)
            do {
                try manager.moveItem(at: old, to: target)
            } catch {
                allMoved = false
                continue
            }
            tracks[id] = DownloadedTrack(
                track: record.track, filename: filename, bytes: size,
                savedAt: record.savedAt, origin: .requested
            )
            items.removeAll { $0.id == id }
        }
        save()
        disk.flush()
        // Keep the old folder when a good file could not be moved, to try again next time.
        if allMoved { try? manager.removeItem(at: legacy) }
    }

    private func reconcile() {
        let transport = self.transport
        let owner = self.owner
        run { [weak self] in
            let active = await transport.activeIds()
            guard let self, self.owner == owner else { return }
            for id in active {
                let parts = Self.split(id)
                guard parts.owner == owner,
                      let index = self.items.firstIndex(where: { $0.id == parts.trackId }),
                      self.items[index].status.isWaitingOrRunning else {
                    transport.cancel(id: id)
                    continue
                }
                self.items[index].status = .downloading
            }
            self.pump()
        }
    }

    // MARK: - Asking for downloads

    /// Downloads songs the listener asked for. With a group id, progress is also kept per group.
    public func download(
        _ requested: [Track],
        groupId: String? = nil,
        title: String? = nil,
        kind: DownloadGroupKind = .tracks
    ) {
        if let groupId {
            var ids: Set<String> = []
            let group = DownloadGroup(
                id: groupId,
                title: title ?? "Downloads",
                kind: kind,
                trackIds: requested.map(\.id).filter { ids.insert($0).inserted }
            )
            if let index = groups.firstIndex(where: { $0.id == groupId }) {
                groups[index] = group
            } else {
                groups.append(group)
            }
        }
        enqueue(requested, origin: .requested)
        if let groupId { notifyIfFinished(groups.filter { $0.id == groupId }) }
    }

    /// Keeps songs without being asked. Skipped when the limit is taken up by requested songs.
    public func downloadAutomatically(_ candidates: [Track]) {
        if let limit = storageLimitBytes, bytes(of: .requested) >= limit { return }
        enqueue(candidates, origin: .automatic)
    }

    private func enqueue(_ requested: [Track], origin: DownloadOrigin) {
        guard directory != nil else { return }
        for track in requested {
            if tracks[track.id] != nil {
                if origin == .requested { tracks[track.id]?.origin = .requested }
            } else if let index = items.firstIndex(where: { $0.id == track.id }) {
                if origin == .requested {
                    items[index].origin = .requested
                    if !items[index].status.isWaitingOrRunning { reset(index) }
                }
            } else {
                items.append(DownloadItem(track: track, origin: origin, status: .queued))
            }
        }
        save()
        pump()
    }

    public func cancel(trackId: String) {
        cancel(Set([trackId]))
    }

    public func cancelGroup(id: String) {
        guard let group = groups.first(where: { $0.id == id }) else { return }
        cancel(Set(group.trackIds))
    }

    public func cancelAll() {
        cancel(Set(items.map(\.id)))
    }

    private func cancel(_ ids: Set<String>) {
        var affected: [String] = []
        for index in items.indices where ids.contains(items[index].id) && items[index].status.isWaitingOrRunning {
            stopTransfer(items[index])
            items[index].status = .cancelled
            items[index].progress = 0
            affected.append(items[index].id)
        }
        save()
        notifyIfFinished(groups(containing: affected))
        pump()
    }

    public func retry(trackId: String) {
        guard let index = items.firstIndex(where: { $0.id == trackId }),
              !items[index].status.isWaitingOrRunning else { return }
        reset(index)
        save()
        pump()
    }

    /// Tries failed downloads again. Ones the listener cancelled stay cancelled.
    public func retryFailed(groupId: String? = nil) {
        let wanted = groupId.flatMap { id in groups.first { $0.id == id }.map { Set($0.trackIds) } }
        for index in items.indices {
            guard case .failed = items[index].status else { continue }
            if wanted?.contains(items[index].id) ?? true { reset(index) }
        }
        save()
        pump()
    }

    private func reset(_ index: Int) {
        items[index].status = .queued
        items[index].attempts = 0
        items[index].progress = 0
        refreshedIds.remove(items[index].id)
    }

    // MARK: - Removing

    public func remove(trackId: String) {
        remove(Set([trackId]))
    }

    /// Removes the group and its songs, and `trackIds` as well: what a screen shows for it, which
    /// may never have been downloaded as a group. Songs another group holds stay.
    public func removeGroup(id: String, trackIds: [String] = []) {
        let own = groups.first { $0.id == id }?.trackIds ?? []
        groups.removeAll { $0.id == id }
        let shared = Set(groups.flatMap(\.trackIds))
        remove(Set(own + trackIds).subtracting(shared))
    }

    public func removeAll() {
        groups = []
        remove(Set(tracks.keys).union(items.map(\.id)))
    }

    private func remove(_ ids: Set<String>) {
        for item in items where ids.contains(item.id) { stopTransfer(item) }
        items.removeAll { ids.contains($0.id) }
        for id in ids { deleteFiles(of: id) }
        for index in groups.indices {
            groups[index].trackIds.removeAll { ids.contains($0) }
        }
        groups.removeAll { $0.trackIds.isEmpty }
        save()
        pump()
    }

    private func deleteFiles(of trackId: String) {
        guard let directory, let record = tracks.removeValue(forKey: trackId) else { return }
        for filename in [record.filename, record.artworkFilename].compactMap({ $0 }) {
            discard(directory.appendingPathComponent(filename, isDirectory: false))
        }
    }

    /// Files are removed and stored in turn, off the main actor.
    private func discard(_ file: URL) {
        disk.run { try? FileManager.default.removeItem(at: file) }
    }

    // MARK: - Reading

    public func isDownloaded(_ trackId: String) -> Bool {
        tracks[trackId] != nil
    }

    public func status(for trackId: String) -> DownloadStatus? {
        if tracks[trackId] != nil { return .completed }
        guard let item = item(for: trackId) else { return nil }
        if isBlockedByWiFiRule && item.status.isWaitingOrRunning { return .waitingForWiFi }
        return item.status
    }

    public func progress(groupId: String) -> DownloadProgress? {
        guard let group = groups.first(where: { $0.id == groupId }) else { return nil }
        return progress(of: group.trackIds)
    }

    public var overallProgress: DownloadProgress {
        progress(of: Array(tracks.keys) + items.map(\.id))
    }

    public var totalBytes: Int64 {
        tracks.values.reduce(0) { $0 + $1.bytes }
    }

    public func bytes(of origin: DownloadOrigin) -> Int64 {
        tracks.values.reduce(0) { $0 + ($1.origin == origin ? $1.bytes : 0) }
    }

    private func item(for trackId: String) -> DownloadItem? {
        // Reading `items` first also tells a view to redraw when they change.
        let items = self.items
        if positions == nil {
            positions = Dictionary(
                items.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first }
            )
        }
        return positions?[trackId].map { items[$0] }
    }

    private func progress(of ids: [String]) -> DownloadProgress {
        var completed = 0, failed = 0, cancelled = 0
        var partial = 0.0
        for id in ids {
            if tracks[id] != nil {
                completed += 1
                continue
            }
            let pending = item(for: id)
            switch pending?.status {
            case .failed: failed += 1
            case .cancelled: cancelled += 1
            default: partial += pending?.progress ?? 0
            }
        }
        let fraction = ids.isEmpty ? 1 : (Double(completed) + partial) / Double(ids.count)
        return DownloadProgress(
            total: ids.count, completed: completed, failed: failed, cancelled: cancelled, fraction: fraction
        )
    }

    // MARK: - OfflineLibrary

    public func localFileURL(for trackId: String) -> URL? {
        guard let directory, let record = tracks[trackId] else { return nil }
        let url = directory.appendingPathComponent(record.filename, isDirectory: false)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Asked by every row, so it answers from memory.
    public func localArtworkURL(for trackId: String) -> URL? {
        guard let directory, let artwork = tracks[trackId]?.artworkFilename else { return nil }
        return directory.appendingPathComponent(artwork, isDirectory: false)
    }

    public func markPlayed(trackId: String) {
        guard tracks[trackId] != nil else { return }
        tracks[trackId]?.lastPlayedAt = scheduler.now
        save()
    }

    /// A requested song is fetched again; an automatic one is simply dropped.
    public func discardUnreadableFile(trackId: String) {
        guard let record = tracks[trackId] else { return }
        deleteFiles(of: trackId)
        if record.origin == .requested {
            enqueue([record.track], origin: .requested)
        } else {
            save()
        }
    }

    // MARK: - Running

    private var isBlockedByWiFiRule: Bool { wifiOnly && isOnMobileData }

    private func networkChanged(_ status: NetworkStatus) {
        isOnMobileData = status.isExpensive
        if status.isOnline { pump() }
    }

    private func transferId(_ trackId: String) -> String {
        "\(owner)|\(trackId)"
    }

    private static func split(_ id: String) -> (owner: String, trackId: String) {
        guard let bar = id.firstIndex(of: "|") else { return ("", id) }
        return (String(id[..<bar]), String(id[id.index(after: bar)...]))
    }

    private func stopTransfer(_ item: DownloadItem) {
        backoff.removeValue(forKey: item.id)?.cancel()
        if item.status == .downloading { transport.cancel(id: transferId(item.id)) }
    }

    private func requeueRunning() {
        for index in items.indices where items[index].status == .downloading {
            transport.cancel(id: transferId(items[index].id))
            items[index].status = .queued
            items[index].progress = 0
        }
    }

    private func pump() {
        guard directory != nil, network.status.isOnline, !isBlockedByWiFiRule else { return }
        var running = items.filter { $0.status == .downloading }.count
        var failedNow: [String] = []
        for index in items.indices where items[index].status == .queued {
            guard running < Self.maxConcurrent else { break }
            guard backoff[items[index].id] == nil, !arrived.contains(items[index].id) else { continue }
            guard let source = makeSource?(items[index].track) else {
                items[index].status = .failed("This song can't be downloaded.")
                failedNow.append(items[index].id)
                continue
            }
            var request = URLRequest(url: source.audioURL)
            request.allowsCellularAccess = !wifiOnly
            #if canImport(Darwin)
            request.allowsExpensiveNetworkAccess = !wifiOnly
            request.allowsConstrainedNetworkAccess = !wifiOnly
            #endif
            items[index].status = .downloading
            items[index].attempts += 1
            items[index].progress = 0
            running += 1
            transport.start(id: transferId(items[index].id), request: request)
        }
        if !failedNow.isEmpty {
            save()
            notifyIfFinished(groups(containing: failedNow))
        }
    }

    private func handle(_ event: DownloadEvent) {
        switch event {
        case .progress(let id, let received, let expected):
            guard let index = runningIndex(id), let expected, expected > 0 else { return }
            let fraction = min(1, Double(received) / Double(expected))
            // Fewer updates keep lists smooth.
            if fraction - items[index].progress >= 0.01 || fraction == 1 { items[index].progress = fraction }
        case .finished(let id, let file, let status, let contentType, let expected):
            finished(id: id, file: file, status: status, contentType: contentType, expected: expected)
        case .failed(let id, let message, let transient):
            guard let index = runningIndex(id), items[index].status == .downloading else { return }
            fail(index, message: message, transient: transient)
        }
    }

    /// The item an event belongs to, if it is still wanted by this account.
    private func runningIndex(_ id: String) -> Int? {
        let parts = Self.split(id)
        guard parts.owner == owner, directory != nil else { return nil }
        return items.firstIndex { $0.id == parts.trackId && $0.status.isWaitingOrRunning }
    }

    private func fail(_ index: Int, message: String, transient: Bool) {
        let id = items[index].id
        items[index].progress = 0
        if transient && !network.status.isOnline {
            // Losing the network is not the song's fault.
            items[index].status = .queued
            items[index].attempts -= 1
        } else if transient && items[index].attempts < Self.maxAttempts {
            items[index].status = .queued
            let delay = Self.retryDelays[min(max(items[index].attempts - 1, 0), Self.retryDelays.count - 1)]
            backoff[id] = scheduler.after(delay) { [weak self] in
                self?.backoff[id] = nil
                self?.pump()
            }
        } else {
            items[index].status = .failed(message)
            save()
            notifyIfFinished(groups(containing: [id]))
        }
        pump()
    }

    private func finished(id: String, file: URL, status: Int, contentType: String?, expected: Int64?) {
        guard let directory, let index = runningIndex(id) else {
            discard(file)
            return
        }
        let item = items[index]
        if status == 401 {
            discard(file)
            signInAgain(for: item.id)
            return
        }
        let source = makeSource?(item.track)
        let urlExtension = source?.audioURL.pathExtension
        let owner = self.owner
        let disk = self.disk
        arrived.insert(item.id)
        run(isStore: true) { [weak self] in
            defer { self?.arrived.remove(item.id) }
            let stored = await disk.perform {
                Self.store(
                    file, in: directory, track: item.track, status: status, contentType: contentType,
                    expected: expected, urlExtension: urlExtension
                )
            }
            guard let self else { return }
            // Cancelled, removed or signed out while the file was looked at.
            guard self.owner == owner, let index = self.runningIndex(id) else {
                if case .kept(let filename, _) = stored, self.tracks[item.id]?.filename != filename {
                    self.discard(directory.appendingPathComponent(filename, isDirectory: false))
                }
                return
            }
            switch stored {
            case .rejected(let message, let transient):
                self.fail(index, message: message, transient: transient)
            case .kept(let filename, let bytes):
                self.keep(at: index, id: id, filename: filename, bytes: bytes, artwork: source?.artworkURL)
            }
        }
    }

    /// Checks what arrived and moves it into the account's folder.
    nonisolated private static func store(
        _ file: URL,
        in directory: URL,
        track: Track,
        status: Int,
        contentType: String?,
        expected: Int64?,
        urlExtension: String?
    ) -> Stored {
        let (header, size) = inspect(file)
        if let problem = AudioFileCheck.problem(
            statusCode: status, contentType: contentType, header: header, fileSize: size,
            expectedBytes: expected, durationSec: track.durationSec, isPreview: track.isPreview
        ) {
            try? FileManager.default.removeItem(at: file)
            let permanent = (400..<500).contains(status) && status != 408 && status != 429
            return .rejected(problem, transient: !permanent)
        }
        let ext = AudioFileCheck.fileExtension(header: header, contentType: contentType, urlExtension: urlExtension)
        let filename = "\(MD5.hex(track.id)).\(ext)"
        let target = directory.appendingPathComponent(filename, isDirectory: false)
        try? FileManager.default.removeItem(at: target)
        do {
            try FileManager.default.moveItem(at: file, to: target)
        } catch {
            try? FileManager.default.removeItem(at: file)
            return .rejected("The song could not be saved. Check the free space.", transient: false)
        }
        return .kept(filename: filename, bytes: size)
    }

    private func keep(at index: Int, id: String, filename: String, bytes: Int64, artwork: URL?) {
        let item = items[index]
        // A second transfer for the same song may still run after a relaunch.
        transport.cancel(id: id)
        tracks[item.id] = DownloadedTrack(
            track: item.track, filename: filename, bytes: bytes, savedAt: scheduler.now, origin: item.origin
        )
        items.remove(at: index)
        backoff.removeValue(forKey: item.id)?.cancel()
        enforceStorageLimit()
        save()
        if let artwork { fetchArtwork(artwork, for: item.id) }
        notifyIfFinished(groups(containing: [item.id]))
        pump()
    }

    private func signInAgain(for trackId: String) {
        let message = "Sign in again to download."
        guard !refreshedIds.contains(trackId), let refreshSignIn else {
            if let index = items.firstIndex(where: { $0.id == trackId }) {
                fail(index, message: message, transient: false)
            }
            return
        }
        refreshedIds.insert(trackId)
        let owner = self.owner
        run { [weak self] in
            let refreshed = await refreshSignIn()
            guard let self, self.owner == owner,
                  let index = self.items.firstIndex(where: { $0.id == trackId }),
                  self.items[index].status.isWaitingOrRunning else { return }
            if refreshed {
                self.items[index].status = .queued
                self.pump()
            } else {
                self.fail(index, message: message, transient: false)
            }
        }
    }

    private func fetchArtwork(_ url: URL, for trackId: String) {
        guard let directory else { return }
        let loader = artworkLoader
        let owner = self.owner
        let disk = self.disk
        let filename = "\(MD5.hex(trackId)).art"
        run { [weak self] in
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            guard let (data, response) = try? await loader.send(request), response.statusCode == 200,
                  response.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("image/") ?? true,
                  !data.isEmpty,
                  let self, self.owner == owner, self.tracks[trackId] != nil else { return }
            let file = directory.appendingPathComponent(filename, isDirectory: false)
            guard await disk.perform({ DiskWriter.save(data, to: file) }) else { return }
            guard self.owner == owner, self.tracks[trackId] != nil else {
                self.discard(file)
                return
            }
            self.tracks[trackId]?.artworkFilename = filename
            self.save()
        }
    }

    private func enforceStorageLimit() {
        guard let limit = storageLimitBytes else { return }
        var total = totalBytes
        let removable = tracks.values
            .filter { $0.origin == .automatic }
            .sorted { ($0.lastPlayedAt ?? $0.savedAt) < ($1.lastPlayedAt ?? $1.savedAt) }
        var removed = false
        for record in removable {
            guard total > limit else { break }
            deleteFiles(of: record.id)
            total -= record.bytes
            removed = true
        }
        if removed { save() }
    }

    private func groups(containing ids: [String]) -> [DownloadGroup] {
        guard !ids.isEmpty else { return [] }
        let wanted = Set(ids)
        return groups.filter { !wanted.isDisjoint(with: $0.trackIds) }
    }

    private func notifyIfFinished(_ candidates: [DownloadGroup]) {
        for group in candidates {
            let progress = progress(of: group.trackIds)
            if progress.isFinished && progress.total > 0 { onGroupFinished?(group, progress) }
        }
    }

    nonisolated private static func inspect(_ file: URL) -> (header: Data, size: Int64) {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard let handle = try? FileHandle(forReadingFrom: file) else { return (Data(), size) }
        defer { try? handle.close() }
        return ((try? handle.read(upToCount: 64)) ?? Data(), size)
    }
}
