import AppKit
import CoreModels
import RunnerEngine
import SwiftData
@testable import AppShellFeature
import SwiftUI
import Testing

@MainActor
struct DashboardScreenshotTests {
    @Test("Grouping uses the saved pool ID and keeps the supplied runner selection")
    func groupsVisibleRunners() throws {
        let container = try DashboardPreview.makeContainer()
        let context = container.mainContext
        let runners = try context.fetch(FetchDescriptor<RunnerEntity>(sortBy: [SortDescriptor(\.name)]))
        let first = RunnerPoolEntity(name: "Builds")
        let second = RunnerPoolEntity(name: "Builds")
        context.insert(first)
        context.insert(second)
        runners[0].pool = first
        runners[1].pool = first
        runners[2].pool = second
        try context.save()

        let groups = RunnerDashboardGroup.make(from: runners)
        #expect(groups.count == 2)
        #expect(groups.first { $0.id == first.id }?.runners.map(\.id) == [runners[0].id, runners[1].id])
        let active = runners.filter { $0.status != .offline }
        let activeGroups = RunnerDashboardGroup.make(from: active)
        #expect(activeGroups.flatMap(\.runners).map(\.id).sorted() == active.map(\.id).sorted())
        #expect(RunnerDashboardGroup.make(from: []).isEmpty)
    }

    @Test("The public screenshot uses example runner resource readings")
    func dashboardSampleReadings() throws {
        let usage = try #require(DashboardPreview.resourceUsage["mac-studio-1"])
        #expect(usage.cpuPercent == 164)
        #expect((usage.residentBytes ?? 0) > 0)
        #expect(DashboardPreview.resourceUsage["mac-mini-1"] == nil)
    }

    @Test("The dashboard screenshot is exported on request", .enabled(if: DashboardScreenshotTests.isRequested("OCTORUNNER_DASHBOARD_SCREENSHOT")))
    func exportDashboard() throws {
        let output = try #require(ProcessInfo.processInfo.environment["OCTORUNNER_DASHBOARD_SCREENSHOT"])
        try export(DashboardPreview(container: DashboardPreview.makeContainer(), language: .english), to: output)
    }

    @Test("The grouped dashboard renders with a cross-repository sample pool", .enabled(if: DashboardScreenshotTests.isRequested("OCTORUNNER_POOLS_SCREENSHOT")))
    func exportGroupedDashboard() throws {
        let output = try #require(ProcessInfo.processInfo.environment["OCTORUNNER_POOLS_SCREENSHOT"])
        let container = try DashboardPreview.makeContainer(withPools: true)
        let view = DashboardPreview(container: container, language: .german, groupsRunners: true)
        try export(view, to: output, size: CGSize(width: 1120, height: 840))
    }

    @Test("The public pool screenshots use the dashboard and pool editor with synthetic data",
          .enabled(if: DashboardScreenshotTests.isRequested("OCTORUNNER_GROUPED_DASHBOARD_SCREENSHOT") || DashboardScreenshotTests.isRequested("OCTORUNNER_POOL_EDITOR_SCREENSHOT")))
    func exportPublicPoolScreenshots() throws {
        let environment = ProcessInfo.processInfo.environment
        let dashboardOutput = environment["OCTORUNNER_GROUPED_DASHBOARD_SCREENSHOT"]
        let editorOutput = environment["OCTORUNNER_POOL_EDITOR_SCREENSHOT"]
        let container = try DashboardPreview.makeContainer(withPools: true)
        if let dashboardOutput {
            let view = DashboardPreview(container: container, language: .english, groupsRunners: true)
            try export(view, to: dashboardOutput, size: CGSize(width: 1120, height: 840))
        }
        if let editorOutput {
            let pool = try #require(container.mainContext.fetch(FetchDescriptor<RunnerPoolEntity>()).first)
            let view = RunnerPoolsSheet(supervisor: RunnerSupervisorActor(), poolID: pool.id)
                .environment(RunnerRemoteSyncMonitor())
                .environment(\.locale, AppLanguage.english.locale)
                .modelContainer(container)
            try export(view, to: editorOutput, size: CGSize(width: 760, height: 480))
        }
    }

    private nonisolated static func isRequested(_ variable: String) -> Bool {
        ProcessInfo.processInfo.environment[variable] != nil
    }

    private func export(_ content: some View, to output: String, size: CGSize = CGSize(width: 1120, height: 772)) throws {
        let view = content
            .environment(\.colorScheme, .light)
            .frame(width: size.width, height: size.height)
        let bounds = CGRect(origin: .zero, size: size)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: bounds))
        host.cacheDisplay(in: bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(filePath: output), options: .atomic)
    }
}
