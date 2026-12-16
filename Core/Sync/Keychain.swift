import Foundation
import Security

/// The device bearer token, as a generic password readable after first unlock.
/// Lives in the App Group's keychain access group so the Safari extension can
/// read it. An App Group ID is a keychain access group on iOS without any
/// `keychain-access-groups` entitlement or team prefix.
enum Keychain {
    static let sharedGroup = CaptureIDs.appGroup

    private static func baseQuery(group: String?, account: String = "deviceToken") -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: CaptureIDs.hostBundleId,
            kSecAttrAccount as String: account
        ]
        #if os(macOS)
        // The iOS-style keychain, where an App Group is an access group; the Mac's older file keychain has none.
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        // nil searches (or deletes in) every group this process can access.
        if let group {
            query[kSecAttrAccessGroup as String] = group
        }
        return query
    }

    private static func read(group: String?, account: String = "deviceToken") -> String? {
        var query = baseQuery(group: group, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// The shared item, else any older one (1.2 kept it in the app's default
    /// group), so an upgrade never looks signed out before migration.
    static func token() -> String? {
        #if DEBUG
        if let screenshotToken { return screenshotToken }
        #endif
        return read(group: sharedGroup) ?? read(group: nil)
    }

    #if DEBUG
    /// Screenshot mode (Debug builds only): a stand-in token for the local
    /// mock server, as an unsigned simulator build has no keychain group.
    nonisolated(unsafe) static var screenshotToken: String?
    #endif

    /// `nil` deletes the token in every group, the 1.2 item included.
    static func setToken(_ token: String?) {
        SecItemDelete(baseQuery(group: nil) as CFDictionary)
        guard let token else { return }
        var query = baseQuery(group: sharedGroup)
        query[kSecValueData as String] = Data(token.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            CaptureLog.line("keychain-add-failed status=\(status)")
        }
    }

    /// A UUID made once per install and kept in the keychain, which survives
    /// an uninstall, so the server reuses this phone's device row on the next
    /// sign-in. `ThisDeviceOnly` keeps it out of backups to a new phone.
    /// Neither sign-out nor Developer reset deletes it.
    /// On the Mac a copy also goes in the App Group's defaults: a keychain reset (Dec 16) then keeps the ID, so the
    /// next sign-in reuses the device row instead of adding a second Mac. Not on iOS, where the defaults go into
    /// backups and a restored new phone would take the old phone's row.
    static func installId() -> String {
        if let existing = read(group: sharedGroup, account: installIdAccount) {
            #if os(macOS)
            if CaptureDefaults.installIdCopy != existing { CaptureDefaults.installIdCopy = existing }
            #endif
            return existing
        }
        #if os(macOS)
        let id = CaptureDefaults.installIdCopy ?? UUID().uuidString
        CaptureDefaults.installIdCopy = id
        #else
        let id = UUID().uuidString
        #endif
        var query = baseQuery(group: sharedGroup, account: installIdAccount)
        query[kSecValueData as String] = Data(id.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            CaptureLog.line("keychain-install-id-failed status=\(status)")
        }
        return id
    }

    private static let installIdAccount = "installId"

    /// App launch: copies a token from any other group (1.2's default group)
    /// into the App Group, re-reads it there, then deletes the old items by
    /// their returned access group.
    static func migrateToSharedGroup() {
        let legacyGroups = tokenGroups().filter { $0 != sharedGroup }
        guard !legacyGroups.isEmpty else { return }
        if read(group: sharedGroup) == nil,
           let old = legacyGroups.lazy.compactMap({ read(group: $0) }).first {
            var query = baseQuery(group: sharedGroup)
            query[kSecValueData as String] = Data(old.utf8)
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(query as CFDictionary, nil)
        }
        guard read(group: sharedGroup) != nil else {
            CaptureLog.line("keychain-migrate-failed")
            return
        }
        for group in legacyGroups {
            SecItemDelete(baseQuery(group: group) as CFDictionary)
        }
        CaptureLog.line("keychain-migrated")
    }

    /// Access groups holding a token item. Attributes only (no data), so
    /// `kSecMatchLimitAll` is valid.
    private static func tokenGroups() -> [String] {
        var query = baseQuery(group: nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else {
            return []
        }
        return list.compactMap { $0[kSecAttrAccessGroup as String] as? String }
    }
}
