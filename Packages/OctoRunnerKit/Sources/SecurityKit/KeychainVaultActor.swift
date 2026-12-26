import CoreModels
import Foundation
import Security

/// Actor-isolated Keychain wrapper compliant with `swift-security-expert`:
/// - All `SecItem*` calls execute off `@MainActor` inside this actor.
/// - Exhaustive `OSStatus` switch covering `errSecSuccess`, `errSecDuplicateItem`, `errSecItemNotFound`, `errSecInteractionNotAllowed`.
/// - Uses Add-or-Update pattern with fresh dictionaries per call.
/// - Prefers the data protection keychain. It needs a keychain access group, and with it a provisioning
///   profile. The Developer ID release has neither, so `errSecMissingEntitlement` sends it to the login keychain.
/// - The login keychain is encrypted and asks before another program reads an item, but it ignores
///   `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`: the token can move to a new Mac with its keychain.
public actor KeychainVaultActor: SecretReading, SecretWriting, SecretDeleting {
    private let servicePrefix: String
    private let items: any KeychainItemStoring

    public init(servicePrefix: String = AppIdentity.identifier) {
        self.servicePrefix = servicePrefix
        items = SystemKeychainItemStore()
    }

    init(servicePrefix: String, items: any KeychainItemStoring) {
        self.servicePrefix = servicePrefix
        self.items = items
    }

    public func saveSecret(_ secret: String, account: String, category: String = "github-oauth") throws {
        try Task.checkCancellation()
        guard let data = secret.data(using: .utf8) else {
            throw KeychainError.invalidDataEncoding
        }
        let service = "\(servicePrefix).\(category)"

        let status = performSave(data: data, service: service, account: account, useDataProtection: true)
        let resolvedStatus: OSStatus
        if status == errSecMissingEntitlement {
            resolvedStatus = performSave(data: data, service: service, account: account, useDataProtection: false)
        } else {
            resolvedStatus = status
        }

        switch resolvedStatus {
        case errSecSuccess:
            return
        case errSecInteractionNotAllowed:
            throw KeychainError.interactionNotAllowed
        default:
            throw KeychainError.unexpectedStatus(resolvedStatus)
        }
    }

    public func readSecret(account: String, category: String = "github-oauth") throws -> String? {
        let service = "\(servicePrefix).\(category)"

        var item = items.read(service: service, account: account, useDataProtection: true)
        if item.status == errSecMissingEntitlement || item.status == errSecItemNotFound {
            item = items.read(service: service, account: account, useDataProtection: false)
        }

        switch item.status {
        case errSecSuccess:
            guard let data = item.data, let secret = String(data: data, encoding: .utf8) else {
                throw KeychainError.invalidDataEncoding
            }
            return secret
        case errSecItemNotFound:
            return nil
        case errSecInteractionNotAllowed:
            throw KeychainError.interactionNotAllowed
        default:
            throw KeychainError.unexpectedStatus(item.status)
        }
    }

    public func deleteSecret(account: String, category: String = "github-oauth") throws {
        let service = "\(servicePrefix).\(category)"

        // Reads support both macOS implementations. Removing only the preferred
        // copy could expose an older fallback credential on the next read.
        let modern = items.delete(service: service, account: account, useDataProtection: true)
        let legacy = items.delete(service: service, account: account, useDataProtection: false)
        for status in [modern == errSecMissingEntitlement ? errSecItemNotFound : modern, legacy] {
            switch status {
            case errSecSuccess, errSecItemNotFound:
                continue
            case errSecInteractionNotAllowed:
                throw KeychainError.interactionNotAllowed
            default:
                throw KeychainError.unexpectedStatus(status)
            }
        }
    }

    private func performSave(data: Data, service: String, account: String, useDataProtection: Bool) -> OSStatus {
        let status = items.add(data, service: service, account: account, useDataProtection: useDataProtection)
        guard status == errSecDuplicateItem else { return status }
        return items.update(data, service: service, account: account, useDataProtection: useDataProtection)
    }
}
