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
    @ObservationIgnored private var loadedAt: [String: Date] = [:]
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
        mood = "All"
        feed = nil
        feeds = [:]
        pending = [:]
        loadedAt = [:]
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
        if !replace, let loaded = loadedAt[mood], Date().timeIntervalSince(loaded) < Self.freshness { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fresh = try await (services.isCompanion
                ? services.api.fetchHome(account: account, mood: mood, refresh: replace)
                : services.subsonic.fetchStandaloneHome(account: account, mood: mood))
            guard account.accountKey == services.account?.accountKey else { return }
            problem = nil
            loadedAt[mood] = Date()
            if replace || isOutdated || !isVisible || feeds[mood] == nil {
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
            guard account.accountKey == services.account?.accountKey else { return }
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
