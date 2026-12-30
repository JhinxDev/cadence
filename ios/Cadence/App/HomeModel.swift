import CadenceCore
import Foundation

/// Home for each mood. A quiet refresh never changes what someone is looking at; the new content
/// appears the next time Home is opened.
@MainActor
@Observable
final class HomeModel {
    private(set) var mood = "All"
    /// What Home shows. It changes only when new content for the chosen mood is there.
    private(set) var feed: HomeFeed?
    private(set) var feeds: [String: HomeFeed] = [:]
    private(set) var isLoading = false
    private(set) var problem: String?

    @ObservationIgnored var isVisible = false
    @ObservationIgnored var onLoad: (@MainActor () -> Void)?
    @ObservationIgnored private var pending: [String: HomeFeed] = [:]
    /// The read under way for each mood, so that the launch and the page share one.
    @ObservationIgnored private var reading: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var loadedAt: [String: Date] = [:]
    /// Whether each mood was last asked from a Cadence server. The launch can find out late.
    @ObservationIgnored private var askedCompanion: [String: Bool] = [:]
    /// The cached feed is from an earlier day, so it may be replaced while on screen.
    @ObservationIgnored private var isOutdated = false
    @ObservationIgnored private let services: CadenceServices
    private static let freshness: TimeInterval = 600

    init(services: CadenceServices) {
        self.services = services
    }

    func seed(_ cache: ContentCacheSnapshot) {
        feeds = cache.homeFeedsByMood
        mood = services.selectedMood
        feed = feeds[mood] ?? feeds["All"]
        isOutdated = !Calendar.current.isDateInToday(cache.savedAt)
    }

    func reset() {
        reading.values.forEach { $0.cancel() }
        reading = [:]
        mood = "All"
        feed = nil
        feeds = [:]
        pending = [:]
        loadedAt = [:]
        askedCompanion = [:]
        problem = nil
        isLoading = false
    }

    func select(_ mood: String) {
        self.mood = mood
        services.selectedMood = mood
        if let cached = feeds[mood] { feed = cached }
        Task { await load() }
    }

    /// `replace` is a pull to refresh: fetch now and show the answer at once.
    func load(replace: Bool = false) async {
        guard let account = services.account else { return }
        let mood = self.mood
        let isCompanion = services.isCompanion
        let isOtherKind = askedCompanion[mood].map { $0 != isCompanion } ?? false
        if isOtherKind {
            reading[mood]?.cancel()
        } else if !replace {
            if let running = reading[mood] { return await running.value }
            if let loaded = loadedAt[mood], Date().timeIntervalSince(loaded) < Self.freshness { return }
        }
        // At once, so that the page never shows "Nothing here yet" before the read has started.
        isLoading = true
        askedCompanion[mood] = isCompanion
        let task = Task {
            await read(account, mood: mood, isCompanion: isCompanion, refresh: replace, showNow: replace || isOtherKind)
        }
        reading[mood] = task
        await task.value
        if reading[mood] == task { reading[mood] = nil }
        isLoading = reading[self.mood] != nil
    }

    private func read(
        _ account: UserAccount, mood: String, isCompanion: Bool, refresh: Bool, showNow: Bool
    ) async {
        do {
            let fresh = try await (isCompanion
                ? services.api.fetchHome(account: account, mood: mood, refresh: refresh)
                : services.subsonic.fetchStandaloneHome(account: account, mood: mood))
            guard !Task.isCancelled, account.accountKey == services.account?.accountKey else { return }
            problem = nil
            loadedAt[mood] = Date()
            if showNow || isOutdated || !isVisible || feeds[mood] == nil {
                feeds[mood] = fresh
                pending[mood] = nil
                if mood == self.mood { feed = fresh }
                isOutdated = false
            } else {
                pending[mood] = fresh
            }
            onLoad?()
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, account.accountKey == services.account?.accountKey else { return }
            problem = error.readableMessage
        }
    }

    /// Called when nobody is looking.
    func applyPending() {
        guard !pending.isEmpty else { return }
        for (mood, fresh) in pending { feeds[mood] = fresh }
        pending = [:]
        if let fresh = feeds[mood] { feed = fresh }
    }
}
