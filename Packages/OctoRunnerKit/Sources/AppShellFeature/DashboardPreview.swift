import CoreModels
import Foundation
import SwiftData
import SwiftUI
import TelemetryKit

@MainActor
struct DashboardPreview: View {
    let container: ModelContainer
    let language: AppLanguage
    var groupsRunners = false
    var section: SidebarSection = .allRunners

    static let resourceUsage = [
        "mac-studio-1": RunnerResourceUsage(cpuPercent: 164, residentBytes: 3_800_000_000),
        "mac-studio-2": RunnerResourceUsage(cpuPercent: 2, residentBytes: 312_000_000)
    ]

    var body: some View {
        MainShellView(section: section, groupRunnersByPool: groupsRunners)
            .modelContainer(container)
            .environment(\.usesDashboardSampleData, true)
            .environment(\.locale, language.locale)
            .allowsHitTesting(false)
    }

    static func makeContainer(withPools: Bool = false) throws -> ModelContainer {
        let container = try OctoRunnerPersistence.makeInMemoryContainer()
        let context = container.mainContext
        context.insert(GitHubAccountEntity(
            githubUserId: 1, login: "build-example", displayName: "Build Example",
            scopes: [], keychainAccountKey: ""
        ))
        let pool = withPools ? RunnerPoolEntity(name: "App Builds") : nil
        if let pool { context.insert(pool) }
        let samples: [(String, String, RunnerStatus, [String])] = [
            ("mac-studio-1", "mobile", .busy, ["self-hosted", "macOS", "ARM64", "ios"]),
            ("mac-studio-2", withPools ? "desktop" : "mobile", .idle, ["self-hosted", "macOS", "ARM64", "ios"]),
            ("mac-mini-1", "desktop", .offline, ["self-hosted", "macOS", "ARM64"])
        ]
        for (name, repository, status, labels) in samples {
            let root = URL(filePath: "/tmp/octorunner-preview/\(name)")
            let runner = RunnerEntity(
                name: name, scopeUrl: URL(string: "https://github.com/build-example/\(repository)")!,
                status: status, labels: labels, workDirectory: root.appending(path: "_work"),
                executionMode: .external
            )
            if status != .offline { runner.pool = pool }
            if status == .busy {
                runner.currentJobName = "Build and Test"
                runner.currentRepo = "build-example/\(repository)"
            }
            context.insert(runner)
        }
        try context.save()
        return container
    }
}

#if DEBUG
#Preview("Dashboard · English · Dark") {
    if let container = try? DashboardPreview.makeContainer() {
        DashboardPreview(container: container, language: .english)
            .frame(width: 1120, height: 740)
            .preferredColorScheme(.dark)
    }
}

#Preview("Dashboard · Deutsch · Hell") {
    if let container = try? DashboardPreview.makeContainer() {
        DashboardPreview(container: container, language: .german)
            .frame(width: 960, height: 620)
            .preferredColorScheme(.light)
    }
}
#endif
