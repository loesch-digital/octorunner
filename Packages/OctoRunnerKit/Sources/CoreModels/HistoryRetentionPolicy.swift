public struct HistoryRetentionPolicy: Codable, Equatable, Sendable {
    public static let periods = [30, 90, 180, 365, 730]

    public var jobDays: Int? = 90
    public var auditDays: Int? = 365

    public init() {}

    public var validJobDays: Int? {
        jobDays.map { Self.periods.contains($0) ? $0 : 90 }
    }

    public var validAuditDays: Int? {
        auditDays.map { Self.periods.contains($0) ? $0 : 365 }
    }
}
