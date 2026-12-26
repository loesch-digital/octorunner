import Foundation
import Security
@testable import SecurityKit
import Synchronization

/// Behaves like the login keychain fallback of a build without entitlements,
/// but keeps every item in the memory of this test process.
final class InMemoryKeychain: KeychainItemStoring {
    private let items = Mutex<[String: Data]>([:])

    static func vault() -> KeychainVaultActor {
        KeychainVaultActor(servicePrefix: "synthetic-service", items: InMemoryKeychain())
    }

    private func key(_ service: String, _ account: String) -> String { service + "\n" + account }

    func add(_ data: Data, service: String, account: String, useDataProtection: Bool) -> OSStatus {
        guard !useDataProtection else { return errSecMissingEntitlement }
        return items.withLock { items in
            guard items[key(service, account)] == nil else { return errSecDuplicateItem }
            items[key(service, account)] = data
            return errSecSuccess
        }
    }

    func update(_ data: Data, service: String, account: String, useDataProtection: Bool) -> OSStatus {
        guard !useDataProtection else { return errSecMissingEntitlement }
        return items.withLock { items in
            guard items[key(service, account)] != nil else { return errSecItemNotFound }
            items[key(service, account)] = data
            return errSecSuccess
        }
    }

    func read(service: String, account: String, useDataProtection: Bool) -> (status: OSStatus, data: Data?) {
        guard !useDataProtection else { return (errSecMissingEntitlement, nil) }
        let data = items.withLock { $0[key(service, account)] }
        return (data == nil ? errSecItemNotFound : errSecSuccess, data)
    }

    func delete(service: String, account: String, useDataProtection: Bool) -> OSStatus {
        guard !useDataProtection else { return errSecMissingEntitlement }
        return items.withLock { $0.removeValue(forKey: key(service, account)) } == nil ? errSecItemNotFound : errSecSuccess
    }
}
