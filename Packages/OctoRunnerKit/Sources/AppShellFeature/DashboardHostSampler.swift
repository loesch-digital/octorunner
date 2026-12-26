import DesignSystem
import Observation
import SwiftUI
import TelemetryKit

/// Holds the host readings outside of the dashboard root. Only the small views below read them,
/// so a new sample redraws those and not the complete runner list.
@MainActor
@Observable
final class DashboardHostSampler {
    private(set) var snapshot: HostTelemetrySnapshot?
    @ObservationIgnored private let sampler: any HostTelemetrySampling

    init(sampler: any HostTelemetrySampling = SystemHostTelemetrySampler()) { self.sampler = sampler }

    func run(isVisible: Bool, interval: Duration = .seconds(5)) async {
        guard isVisible else { return }
        let actor = HostTelemetryActor(sampler: sampler)
        while !Task.isCancelled {
            let next = await actor.currentSnapshot()
            guard !Task.isCancelled else { return }
            snapshot = next
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }
}

struct DashboardHostMetricsSection: View {
    @Environment(\.locale) private var locale
    let sampler: DashboardHostSampler
    let runnerCount: Int
    let activeRunnerCount: Int

    var body: some View {
        DashboardHostMetrics(runnerCount: runnerCount, activeRunnerCount: activeRunnerCount,
            hostDisplay: HostTelemetryDisplay(snapshot: sampler.snapshot, locale: locale))
    }
}

struct DashboardStatusBarSection: View {
    @Environment(\.locale) private var locale
    let sampler: DashboardHostSampler
    let engineIndicatorColor: Color
    let engineStatusText: String

    var body: some View {
        DashboardStatusBar(engineIndicatorColor: engineIndicatorColor, engineStatusText: engineStatusText,
            hostDisplay: HostTelemetryDisplay(snapshot: sampler.snapshot, locale: locale))
    }
}
