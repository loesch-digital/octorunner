import AppKit
@testable import AppShellFeature
import CoreModels
import Foundation
import GitHubAPI
import RunnerEngine
import SwiftData
import SwiftUI
import Synchronization
import SyncKit
import Testing

@MainActor
struct ResponsiveLayoutTests {
    private static var retainedContainers: [ModelContainer] = []

    @Test("Workflow history fits small windows with long names and many loaded jobs")
    func workflowHistoryFits() throws {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        Self.retainedContainers.append(container)
        let run = JobRunEntity(githubRunId: 42, workflowName: String(repeating: "Long workflow name ", count: 8), repositoryFullName: "organization-with-a-long-name/repository-with-a-long-name", branchName: String(repeating: "branch-", count: 20), commitSha: String(repeating: "a", count: 40), statusRaw: "in_progress")
        run.accountGitHubUserID = 7
        run.runAttempt = 1
        run.observedAt = .now
        container.mainContext.insert(run)
        run.sourceRaw = "github"
        var entries = [WorkflowHistoryEntry(run)]
        for number in 1...80 {
            let job = JobRunEntity(githubRunId: 42, workflowName: run.workflowName, repositoryFullName: run.repositoryFullName, branchName: run.branchName, commitSha: run.commitSha, statusRaw: "in_progress")
            job.recordKindRaw = "job"
            job.accountGitHubUserID = 7
            job.runAttempt = 1
            job.githubJobId = Int64(number)
            job.jobName = String(repeating: "matrix-build-name-", count: 8)
            job.runnerNameSnapshot = String(repeating: "runner-name-", count: 8)
            job.observedAt = .now
            job.sourceRaw = "github"
            container.mainContext.insert(job)
            entries.append(WorkflowHistoryEntry(job))
        }
        for scheme in [ColorScheme.light, .dark] {
            for viewport in [CGSize(width: 560, height: 480), CGSize(width: 900, height: 800)] {
                let measurement = LayoutMeasurement()
                let host = NSHostingView(rootView: FixedTestViewport(size: viewport, measurement: measurement) {
                    WorkflowHistoryContent(entries: entries, repositories: [run.repositoryFullName] + (1...80).map { "long-organization/repository-\($0)" }, repository: .constant(run.repositoryFullName), filter: .constant(WorkflowHistoryFilter()), durationTarget: .constant(nil), isLoading: false, errorMessage: "Einige Repositories konnten nicht aktualisiert werden:\n\(run.repositoryFullName): Die Verbindung ist fehlgeschlagen.", lastRefresh: .now, rateLimitRemaining: 4990, canLoadOlder: false, refresh: {}, loadOlder: {})
                }.preferredColorScheme(scheme).environment(\.locale, Locale(identifier: "de")))
                host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                host.frame = CGRect(origin: .zero, size: viewport)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let measured = try #require(measurement.size.withLock { $0 })
                #expect(measured.width <= viewport.width && measured.height <= viewport.height)
                if let path = ProcessInfo.processInfo.environment["OCTORUNNER_LAYOUT_CAPTURE_DIR"] {
                    try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appending(path: "history-\(Int(viewport.width))-\(scheme == .dark ? "dark" : "light").png"))
                }
            }
        }
    }

    @Test("The empty workflow history appears in the horizontal center of the detail pane")
    func emptyWorkflowHistoryIsCentered() throws {
        let size = CGSize(width: 900, height: 640)
        let host = NSHostingView(rootView: WorkflowHistoryContent(
            entries: [], repositories: [], repository: .constant(""), filter: .constant(WorkflowHistoryFilter()),
            durationTarget: .constant(nil), isLoading: false, errorMessage: nil, lastRefresh: nil,
            rateLimitRemaining: nil, canLoadOlder: false, refresh: {}, loadOlder: {}
        ).environment(\.locale, Locale(identifier: "en")).preferredColorScheme(.dark))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = Double(bitmap.pixelsHigh) / size.height
        // With this viewport, the title and description occupy the band below the filters.
        let textBand = Int(390 * scale)..<Int(450 * scale)
        let emptyStatePixels = (0..<bitmap.pixelsWide).filter { x in
            textBand.contains { y in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.redComponent > 0.5 && color.greenComponent > 0.5 && color.blueComponent > 0.5
            }
        }
        let left = try #require(emptyStatePixels.first)
        let right = try #require(emptyStatePixels.last)
        #expect(abs(Double(left + right) / 2 - Double(bitmap.pixelsWide) / 2) < 8 * scale)
    }

    @Test("Copying a workflow warning preserves the complete multiline message")
    func copyWorkflowWarning() {
        let message = "Einige Repositories konnten nicht aktualisiert werden:\nexample/repo: Historie konnte nicht geladen werden."
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let banner = WorkflowHistoryErrorBanner(message: message)
        #expect(banner.copy(to: pasteboard))
        #expect(pasteboard.string(forType: .string) == message)
    }

    @Test("Dashboard runner rows stay within narrow and wide viewports with long metadata")
    func dashboardRunnerRowsFit() throws {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        Self.retainedContainers.append(container)
        let runner = RunnerEntity(name: String(repeating: "long-runner-name-", count: 6),
            scopeUrl: try #require(URL(string: "https://github.com/organization-with-a-long-name/repository-with-a-long-name")),
            status: .busy, labels: (1...30).map { "long-capability-label-\($0)" },
            workDirectory: URL(fileURLWithPath: "/tmp/layout-fixture"), runnerVersion: "2.999.123", isImportedLocal: true, pid: 12345)
        container.mainContext.insert(runner)
        for width in [320.0, 560, 900] {
            let viewport = CGSize(width: width, height: 200)
            let measurement = LayoutMeasurement()
            let host = NSHostingView(rootView: FixedTestViewport(size: viewport, measurement: measurement) {
                DashboardRunnerRow(runner: runner, openLog: {}, openSettings: {}, migrate: {}, remove: {})
            }.modelContainer(container))
            host.frame = CGRect(origin: .zero, size: viewport)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let measured = try #require(measurement.size.withLock { $0 })
            #expect(measured.width <= width)
            #expect(measured.height <= 200)
            if let path = ProcessInfo.processInfo.environment["OCTORUNNER_LAYOUT_CAPTURE_DIR"] {
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appending(path: "dashboard-row-\(Int(width)).png"))
            }
        }
    }

    @Test("Wizard reports the total across targets rather than instances per repository")
    func plannedRunnerCountIncludesEveryTarget() {
        let vm = AddRunnerWizardViewModel()
        #expect(vm.plannedRunnerCount == 0)
        vm.selectedScope = .personalMultiRepo
        vm.selectedRepositoryFullNames = Set((1...80).map { "owner/repo-\($0)" })
        vm.instanceCount = 8
        #expect(vm.plannedRunnerCount == 640)
        vm.selectedRepositoryFullNames.insert("invalid")
        #expect(vm.plannedRunnerCount == 640)
        vm.selectedScope = .repository
        vm.manualTargetInput = "owner/single"
        #expect(vm.plannedRunnerCount == 8)
        vm.selectedScope = .organization
        vm.selectedOrganizationLogin = "organization"
        vm.instanceCount = 1
        #expect(vm.plannedRunnerCount == 1)
    }

    @Test("New Runner honors finite viewport sizes with many repositories, labels and long names", arguments: ["de", "en"])
    func populatedWizardFitsViewport(language: String) throws {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        Self.retainedContainers.append(container)
        let vm = AddRunnerWizardViewModel()
        vm.selectedScope = .personalMultiRepo
        vm.instanceCount = 8
        vm.baseNamePrefix = "mac-studio-with-a-long-descriptive-runner-name-for-builds"
        vm.repositories = try JSONDecoder().decode([GitHubRepositorySummaryDTO].self, from: JSONSerialization.data(withJSONObject: (1...80).map {
            ["id": $0, "name": "repository-\($0)", "full_name": "organization-with-a-long-name/repository-with-a-long-descriptive-name-\($0)",
             "html_url": "https://github.com/example/repository-\($0)", "private": $0 > 1] as [String: Any]
        }))
        vm.selectedRepositoryFullNames = Set(vm.repositories.map(\.fullName))
        vm.availableDefaultLabels += (1...20).map { "long-custom-build-capability-label-\($0)" }
        let defaultsName = "octorunner-layout-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let preferences = AppPreferencesStore(defaults: defaults)
        for appearance in [ColorScheme.light, .dark] {
            for feedbackVisible in [false, true] {
                vm.errorMessage = feedbackVisible ? .failure(RunnerEngineError.downloadFailed(String(repeating: "Example diagnostic detail. ", count: 20))) : nil
                vm.provisioningProgressMessage = feedbackVisible ? .verifyingBinary(filename: String(repeating: "long-archive-name-", count: 15)) : nil
                for viewport in [CGSize(width: 560, height: 480), CGSize(width: 640, height: 640), CGSize(width: 900, height: 800)] {
                    let measurement = LayoutMeasurement()
                    let host = NSHostingView(rootView: FixedTestViewport(size: viewport, measurement: measurement) {
                        AddRunnerWizardSheet(viewModel: vm)
                    }.environment(preferences).modelContainer(container).environment(\.locale, Locale(identifier: language)).preferredColorScheme(appearance))
                    host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
                    host.frame = CGRect(origin: .zero, size: viewport)
                    host.layoutSubtreeIfNeeded()
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let measured = try #require(measurement.size.withLock { $0 })
                    // This is the child's response to a finite proposed viewport, not
                    // NSHostingView's unconstrained intrinsic/ideal fittingSize.
                    #expect(measured.width <= viewport.width, "Proposed: \(viewport), child: \(measured)")
                    #expect(measured.height <= viewport.height, "Proposed: \(viewport), child: \(measured)")
                    #expect(measured.width > 0 && measured.height > 0)
                    if let path = ProcessInfo.processInfo.environment["OCTORUNNER_LAYOUT_CAPTURE_DIR"] {
                        let url = URL(fileURLWithPath: path).appending(path: "wizard-\(language)-\(Int(viewport.width))x\(Int(viewport.height))-\(appearance == .dark ? "dark" : "light")-\(feedbackVisible ? "feedback" : "normal").png")
                        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
                    }
                }
            }
        }
    }

    @Test("Runner access and group controls fit narrow settings in both languages", arguments: ["de", "en"])
    func runnerAccessFitsViewport(language: String) throws {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        Self.retainedContainers.append(container)
        let scope = try #require(URL(string: "https://github.com/organization-with-a-long-name"))
        let account = GitHubAccountEntity(githubUserId: 7, login: "fixture", scopes: [], keychainAccountKey: "github-user:7")
        container.mainContext.insert(account)
        container.mainContext.insert(RunnerEntity(name: "Fixture", scopeType: .organization, scopeUrl: scope,
            workDirectory: URL(filePath: "/tmp/layout-fixture/_work")))
        let configuration = LocalDotRunnerConfig(agentId: 21, agentName: "Fixture", gitHubUrl: scope)
        let viewport = CGSize(width: 340, height: 520)

        for appearance in [ColorScheme.light, .dark] {
            let measurement = LayoutMeasurement()
            let host = NSHostingView(rootView: FixedTestViewport(size: viewport, measurement: measurement) {
                VStack(alignment: .leading) {
                    RunnerAccessSettingsCard(account: account)
                    RunnerGroupStatusView(configuration: configuration, groupID: 3,
                        groupName: String(repeating: "Long runner group name ", count: 6), account: RunnerSyncAccount(account))
                }
            }.modelContainer(container).environment(\.locale, Locale(identifier: language)).preferredColorScheme(appearance))
            host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
            host.frame = CGRect(origin: .zero, size: viewport)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let measured = try #require(measurement.size.withLock { $0 })
            #expect(measured.width <= viewport.width && measured.height <= viewport.height)
            #expect(measured.width > 0 && measured.height > 0)
        }
    }
}

private final class LayoutMeasurement: Sendable {
    let size = Mutex<CGSize?>(nil)
}

private struct FixedTestViewport: Layout {
    let size: CGSize
    let measurement: LayoutMeasurement
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let childProposal = ProposedViewSize(size)
        measurement.size.withLock { $0 = child.sizeThatFits(childProposal) }
        child.place(at: bounds.origin, anchor: .topLeading, proposal: childProposal)
    }
}
