import Foundation

public struct StorageUsageSnapshot: Sendable {
    public let logicalBytesByCategory: [String: Int64]
    public let candidates: [StorageCleanupCandidate]
    public let observedAt: Date
    /// Runners with folders that could not be measured completely. Those folders are never candidates.
    public var incompleteRunnerIDs: Set<UUID> = []
}
