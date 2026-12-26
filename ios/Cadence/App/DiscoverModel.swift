import CadenceCore
import Foundation

@MainActor
@Observable
final class DiscoverModel {
    private(set) var feed: HomeFeed?
    private(set) var releases: [Release] = []
    private(set) var isLoading = false
    private(set) var problem: String?

    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private let services: CadenceServices
    private static let freshness: TimeInterval = 1800

    init(services: CadenceServices) {
        self.services = services
    }

    func reset() {
        feed = nil
        releases = []
        problem = nil
        loadedAt = nil
        isLoading = false
    }

    func load(replace: Bool = false) async {
        guard let account = services.account, services.isCompanion else { return }
        if !replace, let loadedAt, Date().timeIntervalSince(loadedAt) < Self.freshness { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fresh = try await services.api.fetchHome(account: account, mood: "Discover", refresh: replace)
            let newer = try? await services.musicService?.releases()
            guard account.accountKey == services.account?.accountKey else { return }
            feed = fresh
            releases = newer ?? fresh.newReleases
            problem = nil
            loadedAt = Date()
        } catch is CancellationError {
            return
        } catch {
            guard account.accountKey == services.account?.accountKey else { return }
            problem = error.readableMessage
        }
    }
}
