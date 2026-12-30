import Foundation

public struct MacHealthSample: Equatable, Sendable {
    public let sampledAt: Date
    public let identity: ProcessIdentity?
    public let footprintBytes: UInt64?
    public let swapUsedBytes: UInt64?
    public let swapTotalBytes: UInt64?

    public init(sampledAt: Date, identity: ProcessIdentity?, footprintBytes: UInt64?,
                swapUsedBytes: UInt64?, swapTotalBytes: UInt64?) {
        self.sampledAt = sampledAt
        self.identity = identity
        self.footprintBytes = footprintBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
    }
}
