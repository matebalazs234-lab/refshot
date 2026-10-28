import Foundation
import Security

nonisolated enum KeychainRead: Sendable {
    case key(String)
    case missing
    /// macOS refused (the user clicked Deny, or the access prompt couldn't be shown).
    case blocked(OSStatus)
}

/// The Anthropic API key lives in the login Keychain, never in a file.
nonisolated enum Keychain {
    private static let service = "hu.matebalazs.refshot"
    private static let account = "anthropic-api-key"

    private static var baseQuery: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    /// Reading the secret itself; this is what can make macOS ask for permission.
    static func readAPIKey() -> KeychainRead {
        var query = baseQuery
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return .missing }
            return .key(key)
        case errSecItemNotFound:
            return .missing
        default:
            return .blocked(status)
        }
    }

    static var apiKey: String? {
        if case .key(let key) = readAPIKey() { return key }
        return nil
    }

    /// Whether a key is saved, checked without reading it, so it never triggers a Keychain prompt.
    static var hasAPIKey: Bool {
        var query = baseQuery
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    static func problem(for read: KeychainRead) -> String? {
        switch read {
        case .key: nil
        case .missing: "No API key is saved. Add one in Settings."
        case .blocked(let status):
            "macOS didn't let Refshot read the API key from the Keychain (code \(status)). Try again and choose Always Allow."
        }
    }

    @discardableResult
    static func setAPIKey(_ key: String?) -> Bool {
        SecItemDelete(baseQuery as CFDictionary)
        guard let key, !key.isEmpty else { return true }
        var query = baseQuery
        query[kSecValueData] = Data(key.utf8)
        query[kSecAttrLabel] = "Refshot — Anthropic API key"
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }
}
