import Foundation
import Security

/// Persists a single blob of data in the Keychain rather than `UserDefaults` (iOS), or in the
/// app's own `UserDefaults` (macOS).
///
/// iOS: Keychain items are not stored inside the app's sandbox container, so they survive the app
/// being deleted and reinstalled on the same device — only an explicit delete or a full device
/// erase ("Erase All Content and Settings") removes them. That's the property saved LFO chips
/// need: they were getting wiped by ordinary reinstalls during development, and `UserDefaults` has
/// no way to survive that without iCloud sync.
///
/// macOS: the same calls reach the file-based login keychain, whose item only trusts the build
/// that created it. Any other signature (a development build, then the TestFlight or App Store
/// one) gets a password prompt on every read and write, and a chip change is a write (seen on the
/// first TestFlight build, 2026-12-06). A Mac app's sandbox container already survives deleting
/// the app, so the reason for the keychain does not apply there: it uses the container.
enum KeychainStore {
    private static let service = "com.andrewralon.op1-lfo-hero.settings"

    #if os(macOS)
    private static func defaultsKey(_ account: String) -> String { "\(service).\(account)" }

    static func load(account: String) -> Data? {
        UserDefaults.standard.data(forKey: defaultsKey(account))
    }

    static func save(_ data: Data, account: String) {
        UserDefaults.standard.set(data, forKey: defaultsKey(account))
    }

    static func delete(account: String) {
        UserDefaults.standard.removeObject(forKey: defaultsKey(account))
    }
    #else
    static func load(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    /// Upsert: most items already exist after the first save, so try update first and only add
    /// on a fresh account.
    static func save(_ data: Data, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        // ThisDeviceOnly: excluded from encrypted backups/iCloud restore-to-new-device, which is
        // the "no iCloud" half of the requirement — it still survives a plain delete+reinstall.
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
    #endif
}
