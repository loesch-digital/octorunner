import DesignSystem
import SwiftUI
import TelemetryKit

struct MacHealthCard: View {
    let latest: MacHealthSample?
    let warningActive: Bool
    let leftovers: [InspectedRunnerProcess]
    let scanFailed: Bool
    let isEnding: Bool
    let outcome: LeftoverOutcome?
    let end: (InspectedRunnerProcess) -> Void

    @State private var detail: InspectedRunnerProcess?
    @State private var confirmation: InspectedRunnerProcess?
    @State private var showingConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label { Text("Mac health", bundle: .module) } icon: { Image(systemName: "macmini") }
                .font(.headline).accessibilityAddTraits(.isHeader)
            if warningActive {
                Label {
                    Text("fseventsd exceeded the memory limit three times in a row. Consider restarting your Mac.", bundle: .module)
                } icon: { Image(systemName: "exclamationmark.triangle") }
                .foregroundStyle(OctoTheme.warningOrange)
            }
            Divider()
            measurement("fseventsd memory footprint", bytes: latest?.footprintBytes)
            measurement("Swap used", bytes: latest?.swapUsedBytes)
            measurement("Swap allocated", bytes: latest?.swapTotalBytes)
            LabeledContent {
                if let latest {
                    Text(latest.sampledAt, format: .dateTime.month().day().hour().minute().second())
                } else {
                    Text("Unavailable", bundle: .module)
                }
            } label: { Text("Measured at", bundle: .module) }
            Divider()
            Text("Leftover runner processes", bundle: .module).font(.headline).accessibilityAddTraits(.isHeader)
            if let outcome {
                status(outcome)
            }
            if scanFailed {
                Text("Could not check for leftover processes.", bundle: .module)
                    .foregroundStyle(OctoTheme.warningOrange)
            } else if latest == nil {
                Text("Unavailable", bundle: .module).foregroundStyle(OctoTheme.secondaryText)
            } else if leftovers.isEmpty {
                Text("No leftover processes found.", bundle: .module).foregroundStyle(OctoTheme.secondaryText)
            } else {
                ForEach(leftovers) { process in
                    RunnerProcessRow(
                        process: process, isTerminating: isEnding,
                        inspect: { detail = $0 },
                        terminate: { confirmation = $0; showingConfirmation = true },
                        isLeftover: true
                    )
                }
            }
        }
        .padding(20)
        .background(OctoTheme.surface, in: .rect(cornerRadius: 12))
        .sheet(item: $detail) { process in RunnerProcessDetailView(process: process) }
        .alert(Text("End leftover process?", bundle: .module), isPresented: $showingConfirmation, presenting: confirmation) { process in
            Button(role: .destructive) { end(process) } label: { Text("Send SIGTERM", bundle: .module) }
                .disabled(isEnding)
            Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
        } message: { process in
            Text("Ask \(process.name) (PID \(String(process.id.pid))) on \(process.runner.name) to quit? OctoRunner will recheck the process and runner before sending SIGTERM.", bundle: .module)
        }
    }

    private func measurement(_ title: LocalizedStringKey, bytes: UInt64?) -> some View {
        LabeledContent {
            if let bytes {
                Text(Int64(clamping: bytes), format: .byteCount(style: .decimal)).monospacedDigit()
            } else {
                Text("Unavailable", bundle: .module)
            }
        } label: { Text(title, bundle: .module) }
    }

    @ViewBuilder
    private func status(_ result: LeftoverOutcome) -> some View {
        switch result {
        case .ended:
            Text("The leftover process ended.", bundle: .module)
        case .stillRunning:
            Text("The process was still running after SIGTERM.", bundle: .module)
                .foregroundStyle(OctoTheme.warningOrange)
        case .failed:
            Text("The termination request could not be completed or fully recorded. Check the audit log and the next scan.", bundle: .module)
                .foregroundStyle(OctoTheme.warningOrange)
        }
    }
}
