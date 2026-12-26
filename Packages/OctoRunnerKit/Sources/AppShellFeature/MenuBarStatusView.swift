import AppKit
import CoreModels
import DesignSystem
import GitHubAPI
import SwiftData
import SwiftUI

public struct MenuBarStatusView: View {
    @Query(sort: \RunnerEntity.name) private var runners: [RunnerEntity]
    @Environment(\.openWindow) private var openWindow
    @Environment(\.locale) private var locale
    private let monitor: RunnerHealthMonitor?

    public init(monitor: RunnerHealthMonitor? = nil) { self.monitor = monitor }

    public var body: some View {
        LocalJobResultsSource { results in
        VStack(alignment: .leading, spacing: 12) {
            headerBar

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    JobFailureNotice(results: results)
                    workpoolRunnersSection(results: results)
                    Divider()
                    systemPoliciesSection
                }
            }

            Divider()

            footerBar
        }
        .padding(14)
        .frame(width: 350, height: 460)
        .background(OctoTheme.surfaceLowest)
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "infinity.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(OctoTheme.accentBlue)
                    .accessibilityHidden(true)
                Text(AppLocalization.string("OctoRunner Engine", locale: locale))
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Button(AppLocalization.string("Dashboard", locale: locale), systemImage: "macwindow") {
                    DashboardWindowCoordinator.activateOrOpenDashboard(openWindow: openWindow)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .accessibilityLabel(AppLocalization.string("Open Dashboard Window", locale: locale))
                .accessibilityHint(AppLocalization.string("Brings the existing OctoRunner dashboard window to the front", locale: locale))
            }

            TimelineView(.periodic(from: .now, by: 15)) { context in
                let health = monitor?.health(at: context.date) ?? .unknown
                Label(health.localizedTitle(locale: locale), systemImage: health.symbolName)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(OctoTheme.secondaryText)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Local runner status", bundle: .module))
                    .accessibilityValue(health.localizedTitle(locale: locale))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OctoTheme.surface, in: .rect(cornerRadius: 6))
        }
    }

    // MARK: - Runners List

    private func currentStatus(of runner: RunnerEntity) -> RunnerStatus? {
        monitor?.isStatusUnknown == true ? nil : runner.status
    }

    private func workpoolRunnersSection(results: LocalJobResults) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AppLocalization.string("LOCAL RUNNERS", locale: locale))
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(OctoTheme.secondaryText)

            if runners.isEmpty {
                Text(AppLocalization.string("No local runners configured yet.", locale: locale))
                    .font(.system(size: 12))
                    .foregroundStyle(OctoTheme.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .background(OctoTheme.surface, in: .rect(cornerRadius: 8))
            } else {
                    VStack(spacing: 6) {
                        ForEach(runners) { runner in
                            VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(runner.name)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .help(runner.name)
                                        if monitor?.isStatusUnknown != true, let pid = runner.pid {
                                            Text("PID \(String(pid))")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(OctoTheme.secondaryText)
                                                .fixedSize()
                                        }
                                    }
                                    Text(runner.scopeDisplayName)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(OctoTheme.secondaryText)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(runner.scopeUrlString)
                                }

                                Spacer()

                                RunnerCurrentStatus(status: currentStatus(of: runner))
                            }
                            Divider()
                            RunnerLastJobView(entry: results.latestByRunner[runner.id])
                            }
                            .padding(8)
                            .background(OctoTheme.surface, in: .rect(cornerRadius: 7))
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("Runner \(runner.name)")
                            .accessibilityValue("\(currentStatus(of: runner)?.localizedBadgeTitle(locale: locale) ?? RunnerFleetHealth.unknown.localizedTitle(locale: locale)), \(runner.scopeDisplayName)")
                        }
                    }
            }
        }
    }

    // MARK: - Policies

    private var systemPoliciesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppLocalization.string("AUTOSTART & SYSTEM POLICIES", locale: locale))
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(OctoTheme.secondaryText)

            LoginItemSettingsControl()
                .toggleStyle(.checkbox)
                .font(.callout)
            SettingsLink {
                Text("Settings…", bundle: .module)
            }
            .accessibilityLabel(Text("Open OctoRunner settings", bundle: .module))
            .accessibilityHint(Text("Opens app preferences in a separate settings window.", bundle: .module))

        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            Text("OctoRunner v\(AppUpdaterActor.currentBundleVersion)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(OctoTheme.secondaryText)

            Spacer()

            Button(AppLocalization.string("Hide Window", locale: locale), systemImage: "eye.slash") {
                DashboardWindowCoordinator.hideDashboardWindowToMenuBar()
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11, weight: .medium))
            .help(AppLocalization.string("Closes the Dashboard window while keeping OctoRunner active in the Menu Bar", locale: locale))
            .accessibilityLabel(AppLocalization.string("Hide Dashboard Window to Menu Bar", locale: locale))

            Button(AppLocalization.string("Quit", locale: locale), systemImage: "power", role: .destructive) {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11, weight: .medium))
            .help(AppLocalization.string("Quits OctoRunner and removes its menu bar item. Installed runner LaunchAgents continue running; imported runners may require migration.", locale: locale))
            .accessibilityLabel(AppLocalization.string("Quit OctoRunner GUI", locale: locale))
        }
    }

}
