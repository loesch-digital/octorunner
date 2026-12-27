import CoreModels
import Foundation
import SyncKit

public struct RunnerProvisioningResult: Sendable {
    public let runners: [ProvisionedRunnerSummary]
    /// Why some of the requested instances are missing.
    public let firstFailure: (any Error)?

    public init(runners: [ProvisionedRunnerSummary], firstFailure: (any Error)? = nil) {
        self.runners = runners
        self.firstFailure = firstFailure
    }
}

public protocol RunnerProvisioning: Sendable {
    func provisionRunners(
        instanceNames: [String],
        scopeType: RunnerScopeType,
        scopeURL: URL,
        labels: [String],
        registerLaunchAgent: Bool,
        accessToken: String,
        configuration: RunnerLaunchConfiguration,
        runnerGroup: GitHubRunnerGroupDTO?,
        verifyAccountSelection: @escaping @MainActor @Sendable () throws -> Void,
        onStatusUpdate: @MainActor @Sendable (RunnerProvisioningProgress) -> Void
    ) async throws -> RunnerProvisioningResult
}

extension RunnerProvisionerActor: RunnerProvisioning {}
