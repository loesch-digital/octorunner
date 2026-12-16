import Foundation

public struct RunnerResourceUsage: Equatable, Sendable {
    public let cpuPercent: Double?
    public let residentBytes: UInt64?

    public init(cpuPercent: Double?, residentBytes: UInt64?) {
        self.cpuPercent = cpuPercent
        self.residentBytes = residentBytes
    }

    public static func byRunner(_ processes: [InspectedRunnerProcess]) -> [UUID: Self] {
        Dictionary(grouping: processes, by: \.runner.id).mapValues { group in
            let cpu = group.compactMap(\.cpuPercent)
            let bytes = group.compactMap(\.metadata.residentBytes)
            return Self(
                cpuPercent: cpu.isEmpty ? nil : cpu.reduce(0, +),
                residentBytes: bytes.isEmpty ? nil : bytes.reduce(0) { total, value in
                    let (sum, overflow) = total.addingReportingOverflow(value)
                    return overflow ? .max : sum
                }
            )
        }
    }

    /// Whether the dashboard would render `new` differently from `old`: CPU shows whole percent and memory is
    /// compared in whole MiB, so sub-visible jitter does not force every runner row to redraw.
    public static func displayedValuesDiffer(_ old: [UUID: Self], _ new: [UUID: Self]) -> Bool {
        guard old.count == new.count else { return true }
        for (id, value) in new {
            guard let previous = old[id], previous.displayBucket == value.displayBucket else { return true }
        }
        return false
    }

    private struct DisplayBucket: Equatable {
        let percent: Int?
        let mebibytes: UInt64?
    }

    private var displayBucket: DisplayBucket {
        DisplayBucket(percent: cpuPercent.map { Int($0.rounded()) }, mebibytes: residentBytes.map { $0 / 1_048_576 })
    }
}
