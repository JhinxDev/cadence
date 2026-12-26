import Foundation

/// The files of one account. Nothing here is visible to another account.
public struct AccountStorage: Sendable {
    public let root: URL
    public let accountKey: String

    public init(accountKey: String, root: URL = AccountStorage.defaultRoot()) {
        self.accountKey = accountKey
        self.root = root
    }

    public init(account: UserAccount, root: URL = AccountStorage.defaultRoot()) {
        self.init(accountKey: account.accountKey, root: root)
    }

    /// `Application Support/Cadence`.
    public static func defaultRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Cadence", isDirectory: true)
    }

    /// Where earlier versions kept downloads. iOS may empty Caches at any time.
    public static func legacyDownloadsDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CadenceOfflineAudio", isDirectory: true)
    }

    public var folderName: String { MD5.hex(accountKey) }

    public var directory: URL {
        root.appendingPathComponent("accounts", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    public var contentCacheURL: URL { directory.appendingPathComponent("content-cache.json") }
    public var sessionURL: URL { directory.appendingPathComponent("playback-session.json") }
    public var outboxURL: URL { directory.appendingPathComponent("outbox.json") }
    public var downloadsDirectory: URL { directory.appendingPathComponent("downloads", isDirectory: true) }

    public func prepare() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Moves the single-account cache and session of earlier versions into this folder, once.
    /// A cache that belongs to someone else is deleted, and so is the session next to it.
    public func adoptLegacyFiles() {
        let manager = FileManager.default
        let oldCache = root.appendingPathComponent("content-cache.json")
        let oldSession = root.appendingPathComponent("playback-session.json")
        var isOwn = true
        if let data = try? Data(contentsOf: oldCache),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let owner = json["accountKey"] as? String {
            isOwn = owner == accountKey
        }
        prepare()
        for (old, new) in [(oldCache, contentCacheURL), (oldSession, sessionURL)] {
            guard manager.fileExists(atPath: old.path) else { continue }
            if isOwn && !manager.fileExists(atPath: new.path) {
                try? manager.moveItem(at: old, to: new)
            }
            try? manager.removeItem(at: old)
        }
    }

    public func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
