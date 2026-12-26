import Foundation
import Security

struct SystemKeychainItemStore: KeychainItemStoring {
    func add(_ data: Data, service: String, account: String, useDataProtection: Bool) -> OSStatus {
        var query = Self.query(service: service, account: account, useDataProtection: useDataProtection)
        query[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData] = data
        return SecItemAdd(query as CFDictionary, nil)
    }

    func update(_ data: Data, service: String, account: String, useDataProtection: Bool) -> OSStatus {
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        return SecItemUpdate(Self.query(service: service, account: account, useDataProtection: useDataProtection) as CFDictionary,
            attributes as CFDictionary)
    }

    func read(service: String, account: String, useDataProtection: Bool) -> (status: OSStatus, data: Data?) {
        var query = Self.query(service: service, account: account, useDataProtection: useDataProtection)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item as? Data)
    }

    func delete(service: String, account: String, useDataProtection: Bool) -> OSStatus {
        SecItemDelete(Self.query(service: service, account: account, useDataProtection: useDataProtection) as CFDictionary)
    }

    private static func query(service: String, account: String, useDataProtection: Bool) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        if useDataProtection { query[kSecUseDataProtectionKeychain] = true }
        return query
    }
}
