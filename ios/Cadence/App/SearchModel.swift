import CadenceCore
import Foundation

@MainActor
@Observable
final class SearchModel {
    var query = ""
    private(set) var results: SearchResults?
    private(set) var isSearching = false
    private(set) var problem: String?
    /// Suggestions and tiles from a Cadence server.
    private(set) var home: SearchHome?
    private(set) var recents: [String] = []

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let services: CadenceServices

    init(services: CadenceServices) {
        self.services = services
    }

    func reset() {
        generation += 1
        query = ""
        results = nil
        isSearching = false
        problem = nil
        home = nil
        recents = []
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Waits for a pause in typing. An older search never replaces a newer one.
    func search() async {
        generation += 1
        let mine = generation
        let text = trimmed
        guard !text.isEmpty, let account = services.account else {
            results = nil
            isSearching = false
            problem = nil
            return
        }
        guard text != results?.query else {
            isSearching = false
            problem = nil
            return
        }
        isSearching = true
        try? await Task.sleep(for: .milliseconds(250))
        guard mine == generation, !Task.isCancelled else { return }
        do {
            let found = try await (services.isCompanion
                ? services.api.search(account: account, query: text)
                : services.subsonic.search(
                    account: account, query: text, songCount: 60, albumCount: 30, artistCount: 20
                ))
            guard mine == generation else { return }
            results = SearchResults(
                query: text,
                libraryTracks: found.libraryTracks,
                discoveryTracks: found.discoveryTracks,
                libraryAlbums: found.libraryAlbums,
                artists: found.artists
            )
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            guard mine == generation else { return }
            results = nil
            problem = error.readableMessage
        }
        isSearching = false
    }

    // MARK: - Before typing

    private var recentsKey: String { "cadence.recentSearches.\(services.account?.accountKey ?? "")" }

    func loadIdle() async {
        guard let account = services.account else { return }
        guard services.isCompanion else {
            recents = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
            return
        }
        guard let fresh = try? await services.api.fetchSearchHome(account: account),
              account.accountKey == services.account?.accountKey else { return }
        home = fresh
        recents = fresh.recentSearches.map(\.query)
    }

    /// Call when a search led somewhere.
    func remember(_ text: String? = nil) {
        let text = (text ?? trimmed).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let account = services.account else { return }
        recents.removeAll { $0.caseInsensitiveCompare(text) == .orderedSame }
        recents.insert(text, at: 0)
        recents = Array(recents.prefix(8))
        if services.isCompanion {
            let api = services.api
            Task { await api.recordSearchHistory(account: account, query: text) }
        } else {
            UserDefaults.standard.set(recents, forKey: recentsKey)
        }
    }

    /// Nil removes all of them.
    func removeRecent(_ text: String?) {
        guard let account = services.account else { return }
        if let text {
            recents.removeAll { $0 == text }
        } else {
            recents = []
        }
        if services.isCompanion {
            let api = services.api
            Task { await api.clearSearchHistory(account: account, query: text) }
        } else {
            UserDefaults.standard.set(recents, forKey: recentsKey)
        }
    }
}
