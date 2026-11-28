#if os(macOS)
import CryptoKit
import Foundation
import LocalAuthentication
import Security

nonisolated struct SVNKeychain {
    private static let writeLock = NSLock()
    let service = (Bundle.main.bundleIdentifier ?? "MSvn") + ".svn-login"

    func load(for realm: String) -> SVNCredentials? {
        let (status, credentials) = read(realm, dataProtected: true)
        if status == errSecMissingEntitlement || status == errSecItemNotFound {
            return read(realm, dataProtected: false).1
        }
        return credentials
    }

    func save(_ credentials: SVNCredentials, for realm: String) -> Bool {
        guard let data = try? JSONEncoder().encode(credentials) else { return false }
        return Self.writeLock.withLock {
            let status = write(data, for: realm, dataProtected: true)
            if status == errSecSuccess { return true }
            // Development builds without a provisioned identity use the login keychain's app ACL.
            return status == errSecMissingEntitlement && write(data, for: realm, dataProtected: false) == errSecSuccess
        }
    }

    func remove(_ realm: String, matching credentials: SVNCredentials) {
        Self.writeLock.withLock {
            for dataProtected in [true, false] where read(realm, dataProtected: dataProtected).1 == credentials {
                _ = SecItemDelete(query(for: realm, dataProtected: dataProtected) as CFDictionary)
            }
        }
    }

    private func read(_ realm: String, dataProtected: Bool) -> (OSStatus, SVNCredentials?) {
        var search = query(for: realm, dataProtected: dataProtected)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return (status, nil) }
        return (status, try? JSONDecoder().decode(SVNCredentials.self, from: data))
    }

    private func write(_ data: Data, for realm: String, dataProtected: Bool) -> OSStatus {
        let match = query(for: realm, dataProtected: dataProtected)
        var item = match
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "MSvn SVN Login"
        if dataProtected {
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecDuplicateItem else { return status }
        return SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    }

    private func query(for realm: String, dataProtected: Bool) -> [String: Any] {
        let identity = SHA256.hash(data: Data(realm.utf8)).map { String(format: "%02x", $0) }.joined()
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: identity
        ]
        if dataProtected {
            query[kSecUseDataProtectionKeychain as String] = true
            query[kSecAttrSynchronizable as String] = false
        }
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        return query
    }
}
#endif
