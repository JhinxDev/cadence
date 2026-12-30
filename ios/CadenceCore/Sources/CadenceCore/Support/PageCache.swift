import Foundation

/// Pages opened before, kept in memory so that going back shows them at once.
@MainActor
public final class PageCache {
    public struct Entry<Value> {
        public let value: Value
        /// False once the page is older than asked for; show it and load it again.
        public let isFresh: Bool
    }

    private struct Page {
        let value: Any
        let storedAt: Date
    }

    private let limit: Int
    private let now: () -> Date
    private var pages: [String: Page] = [:]
    /// The keys, the one used longest ago first.
    private var used: [String] = []

    public init(limit: Int = 60, now: @escaping () -> Date = Date.init) {
        self.limit = max(1, limit)
        self.now = now
    }

    /// Nil when the page is not kept, or is of another type.
    public func entry<Value>(
        _ key: String, as type: Value.Type = Value.self, maxAge: TimeInterval = 300
    ) -> Entry<Value>? {
        guard let page = pages[key], let value = page.value as? Value else { return nil }
        touch(key)
        return Entry(value: value, isFresh: now().timeIntervalSince(page.storedAt) < maxAge)
    }

    public func store<Value>(_ value: Value, for key: String) {
        pages[key] = Page(value: value, storedAt: now())
        touch(key)
        while used.count > limit { pages[used.removeFirst()] = nil }
    }

    public func remove(_ key: String) {
        pages[key] = nil
        used.removeAll { $0 == key }
    }

    public func removeAll() {
        pages = [:]
        used = []
    }

    private func touch(_ key: String) {
        used.removeAll { $0 == key }
        used.append(key)
    }
}
