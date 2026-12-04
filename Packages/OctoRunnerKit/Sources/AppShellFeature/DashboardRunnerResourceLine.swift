import DesignSystem
import SwiftUI
import TelemetryKit

struct DashboardRunnerResourceLine<Status: View>: View {
    @Environment(\.locale) private var locale
    @State private var request: UUID?
    @State private var folderSize: Int64?
    @State private var installationSize: Int64?
    @State private var measurementFailed = false

    let runnerName: String
    let usage: RunnerResourceUsage?
    let workFolderPath: String
    var installationPath: String? = nil
    @ViewBuilder let status: () -> Status

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                status().fixedSize(horizontal: true, vertical: false)
                metrics
                workFolder
            }
            VStack(alignment: .leading, spacing: 6) {
                status()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        metrics
                        workFolder
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        metrics
                        workFolder
                    }
                }
            }
        }
        .font(.caption.monospaced())
        .foregroundStyle(OctoTheme.secondaryText)
        .task(id: request) { await measure(request, path: workFolderPath, installation: installationPath) }
        .onDisappear { request = nil }
        .onChange(of: [workFolderPath, installationPath ?? ""]) {
            request = nil
            folderSize = nil
            installationSize = nil
            measurementFailed = false
        }
        if let folderSize {
            VStack(alignment: .leading, spacing: 5) {
                storagePath("Job working directory", path: workFolderPath, size: folderSize)
                if let installationPath {
                    storagePath("Runner installation", path: installationPath, size: installationSize)
                }
            }
        }
    }

    private var metrics: some View {
        HStack(spacing: 8) {
            if let cpu = usage?.cpuPercent {
                let value = (cpu / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
                Text("CPU \(value)")
                    .help(AppLocalization.string("100% means one fully used logical CPU core.", locale: locale))
            }
            if let bytes = usage?.residentBytes {
                let value = Int64(clamping: bytes).formatted(.byteCount(style: .memory).locale(locale))
                Text("RAM \(value)")
                    .help(AppLocalization.string("Resident memory of detected runner processes.", locale: locale))
            }
        }
        .monospacedDigit()
        .fixedSize()
    }

    @ViewBuilder
    private var workFolder: some View {
        if workFolderPath.hasPrefix("/"), workFolderPath != "/" {
            if request != nil {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(AppLocalization.string("Measuring Runner Storage", locale: locale))
            } else if folderSize != nil {
                measureButton(iconOnly: true)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    if measurementFailed {
                        Text(AppLocalization.string("Could not measure the work folder.", locale: locale))
                    }
                    measureButton(iconOnly: false)
                }
            }
        }
    }

    private func storagePath(_ title: String.LocalizationValue, path: String, size: Int64?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(AppLocalization.string(title, locale: locale))
            Text(verbatim: path)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
                .help(path)
            if let size {
                Text(size.formatted(.byteCount(style: .file).locale(locale)))
            }
        }
        .font(.caption)
    }

    private func measureButton(iconOnly: Bool) -> some View {
        let title = AppLocalization.string("Measure Runner Storage", locale: locale)
        return Button {
            measurementFailed = false
            request = UUID()
        } label: {
            if iconOnly {
                Image(systemName: "arrow.clockwise")
            } else {
                Label(title, systemImage: "folder")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .help(title)
        .accessibilityLabel(AppLocalization.string("Measure Runner Storage for \(runnerName)", locale: locale))
        .accessibilityHint(AppLocalization.string("Shows paths and file sizes for this runner’s work folder and installation.", locale: locale))
    }

    private func measure(_ token: UUID?, path: String, installation: String?) async {
        guard let token, !Task.isCancelled else { return }
        do {
            let measurer = RunnerWorkFolderMeasurer()
            let bytes = try await measurer.measure(path: path)
            guard !Task.isCancelled, request == token else { return }
            if let installation,
               URL(filePath: installation).standardizedFileURL.pathComponents != URL(filePath: path).standardizedFileURL.pathComponents {
                let installationBytes = try? await measurer.measure(path: installation, excluding: path)
                guard !Task.isCancelled, request == token else { return }
                installationSize = installationBytes
            }
            folderSize = bytes
        } catch {
            guard !Task.isCancelled, request == token else { return }
            folderSize = nil
            measurementFailed = true
        }
        request = nil
    }
}
