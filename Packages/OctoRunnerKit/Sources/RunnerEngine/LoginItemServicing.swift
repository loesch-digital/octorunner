import Foundation
import ServiceManagement

public protocol LoginItemServicing: Sendable {
    func status() async -> LoginItemState
    func setEnabled(_ enabled: Bool) async throws
}

public struct SystemLoginItemService: LoginItemServicing {
    public init() {}

    public func status() async -> LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .disabled
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    public func setEnabled(_ enabled: Bool) async throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try await SMAppService.mainApp.unregister()
        }
    }
}
