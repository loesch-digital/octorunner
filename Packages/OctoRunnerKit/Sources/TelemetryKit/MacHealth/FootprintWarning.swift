public struct FootprintWarning: Sendable {
    public private(set) var isActive = false
    private var identity: ProcessIdentity?
    private var lastThreshold: UInt64?
    private var consecutiveHigh = 0

    public init() {}

    /// Returns true only on entry into a sustained high-footprint episode.
    public mutating func observe(_ sample: MacHealthSample, threshold: UInt64) -> Bool {
        if threshold != lastThreshold {
            lastThreshold = threshold
            consecutiveHigh = 0
        }
        if let current = sample.identity, identity != current {
            identity = current
            isActive = false
            consecutiveHigh = 0
        }
        guard sample.identity != nil, let bytes = sample.footprintBytes else {
            // Missing data breaks a streak but cannot establish recovery.
            consecutiveHigh = 0
            return false
        }
        guard bytes > threshold else {
            isActive = false
            consecutiveHigh = 0
            return false
        }
        guard !isActive else { return false }
        consecutiveHigh += 1
        isActive = consecutiveHigh == 3
        return isActive
    }
}
