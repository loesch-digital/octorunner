import Foundation
import Security

/// A synchronous Security boundary; the vault invokes it exclusively on its actor.
/// Tests replace it, so they never touch the login keychain of this Mac.
protocol KeychainItemStoring: Sendable {
    func add(_ data: Data, service: String, account: String, useDataProtection: Bool) -> OSStatus
    func update(_ data: Data, service: String, account: String, useDataProtection: Bool) -> OSStatus
    func read(service: String, account: String, useDataProtection: Bool) -> (status: OSStatus, data: Data?)
    func delete(service: String, account: String, useDataProtection: Bool) -> OSStatus
}
