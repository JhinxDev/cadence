import Foundation
#if canImport(Security)
import Security
#endif

/// The signed-in account. Readable after the first unlock, so playback works on a locked phone.
public final class KeychainStore: AccountStoring {
    #if canImport(Security)
    private let service = "dev.jhinx.cadence.account"
    private let accountKey = "active_user_account"

    public init() {}

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey,
        ]
    }

    public func saveAccount(_ account: UserAccount) {
        guard let data = try? JSONEncoder().encode(account) else { return }
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    public func loadAccount() -> UserAccount? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(UserAccount.self, from: data)
    }

    public func clearAccount() {
        SecItemDelete(query as CFDictionary)
    }
    #else
    // No keychain off Apple platforms (tests): the account lives in memory.
    private let memory = MemoryAccountStore()

    public init() {}

    public func saveAccount(_ account: UserAccount) { memory.saveAccount(account) }
    public func loadAccount() -> UserAccount? { memory.loadAccount() }
    public func clearAccount() { memory.clearAccount() }
    #endif
}
