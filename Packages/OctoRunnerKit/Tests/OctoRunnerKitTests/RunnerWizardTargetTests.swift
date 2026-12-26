@testable import AppShellFeature
import CoreModels
import Foundation
import GitHubAPI
import RunnerEngine
import SwiftUI
import Testing

@MainActor
struct RunnerWizardTargetTests {
    private static let english = Locale(identifier: "en")

    private func repositories(_ entries: [(String, Bool)]) throws -> [GitHubRepositorySummaryDTO] {
        try JSONDecoder().decode([GitHubRepositorySummaryDTO].self, from: JSONSerialization.data(withJSONObject:
            entries.enumerated().map { index, entry in
                ["id": index, "name": entry.0, "full_name": entry.0, "html_url": "https://github.com/\(entry.0)", "private": entry.1] as [String: Any]
            }))
    }

    @Test("Select All leaves public repositories out and keeps what the user chose")
    func selectAllSkipsPublic() throws {
        let vm = AddRunnerWizardViewModel()
        vm.selectedScope = .personalMultiRepo
        vm.repositories = try repositories([("acme/open", false), ("acme/closed", true), ("acme/site", false), ("acme/api", true)])
        vm.selectedRepositoryFullNames = ["acme/site"]
        vm.selectAllPrivateRepositories()
        #expect(vm.selectedRepositoryFullNames == ["acme/site", "acme/closed", "acme/api"])
        #expect(vm.repositoriesOpenToOthers.isPublic == ["acme/site"])
        #expect(vm.repositoriesOpenToOthers.unknown.isEmpty)
    }

    @Test("The first private repository is preselected, a public one never", arguments: [false, true])
    func preselection(hasPrivate: Bool) async throws {
        let vm = AddRunnerWizardViewModel(provisioningClient: ListClient(
            repositories: try repositories([("acme/open", false)] + (hasPrivate ? [("acme/closed", true)] : []))))
        await vm.loadGitHubTargets(forAccountKey: "github-user:7")
        #expect(vm.selectedRepositoryFullName == (hasPrivate ? "acme/closed" : ""))
        #expect(vm.selectedRepositoryFullNames == (hasPrivate ? ["acme/closed"] : []))
        #expect((vm.targetHint == nil) == hasPrivate)
    }

    @Test("A typed repository counts as possibly public until the list shows that it is private")
    func typedRepository() throws {
        let vm = AddRunnerWizardViewModel()
        vm.repositories = try repositories([("acme/closed", true), ("acme/open", false)])
        vm.manualTargetInput = "other/project"
        #expect(vm.repositoriesOpenToOthers.unknown == ["other/project"])
        vm.manualTargetInput = "Acme/Closed"
        #expect(vm.repositoriesOpenToOthers.unknown.isEmpty && vm.repositoriesOpenToOthers.isPublic.isEmpty)
        vm.manualTargetInput = "acme/open"
        #expect(vm.repositoriesOpenToOthers.isPublic == ["acme/open"])
        vm.selectedScope = .organization
        vm.manualTargetInput = "acme"
        #expect(vm.repositoriesOpenToOthers.isPublic.isEmpty && vm.repositoriesOpenToOthers.unknown.isEmpty)
    }

    @Test("A pasted GitHub address is the same target as owner/repo", arguments: [
        "Acme/App", "https://github.com/Acme/App", "https://github.com/Acme/App/", "https://www.github.com/Acme/App.git", " https://GitHub.com/Acme/App "
    ])
    func pastedAddress(input: String) {
        let vm = AddRunnerWizardViewModel()
        vm.manualTargetInput = input
        #expect(vm.resolvedTargetSummary?.scopeURL.absoluteString == "https://github.com/Acme/App")
        #expect(vm.targetHint == nil)
        vm.selectedScope = .organization
        vm.manualTargetInput = "https://github.com/acme"
        #expect(vm.resolvedTargetSummary?.owner == "acme")
    }

    @Test("An unusable entry is explained while the button is off", arguments: ["app", "https://example.com/acme/app", "https://github.com/acme"])
    func invalidEntry(input: String) {
        let vm = AddRunnerWizardViewModel()
        vm.manualTargetInput = input
        #expect(vm.plannedRunnerCount == 0)
        #expect(vm.targetHint?.localized(locale: Self.english) == "Enter the repository as owner/repo or paste its GitHub address.")
        vm.selectedScope = .personalMultiRepo
        vm.manualTargetInput = "acme/app, " + input
        #expect(vm.targetHint?.localized(locale: Self.english).contains(input) == true)
    }

    @Test("Names continue after the runners and folders that exist")
    func freeNames() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "octorunner-names-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "x-3"), withIntermediateDirectories: true)
        let vm = AddRunnerWizardViewModel(runnersDirectory: folder)
        vm.baseNamePrefix = "x"
        vm.instanceCount = 2
        #expect(vm.previewInstanceNames == ["x-1", "x-2"])
        vm.takenNames = await vm.runnerFolderNames().union(["X-1", "x-2"])
        #expect(vm.previewInstanceNames == ["x-4", "x-5"])
        vm.selectedScope = .personalMultiRepo
        vm.selectedRepositoryFullNames = ["a/one", "a/two"]
        #expect(vm.previewInstanceNames == ["x-1", "x-2"])
        vm.takenNames = ["x-1-a_two"]
        #expect(vm.previewInstanceNames == ["x-2", "x-3"])
    }

    @Test("Only labels that are true for every supported Mac are preselected")
    func defaultLabels() {
        #expect(AddRunnerWizardViewModel().selectedLabels == ["self-hosted", "macos", "arm64", "apple-silicon"])
    }

    @Test("Labels wrap onto further rows, so a new one stays visible")
    func labelsWrap() {
        let width = 612.0
        let labels = AddRunnerWizardViewModel().availableDefaultLabels + ["fastlane"]
        let view = WrappingLayout { ForEach(labels, id: \.self) { Text($0).frame(width: 110, height: 20) } }.frame(width: width)
        let size = NSHostingView(rootView: view).fittingSize
        #expect(size.width == width && size.height == 46)
    }

    @Test("Setup errors name the next step in both languages")
    func errors() {
        let error = AppErrorMessage.failure(RunnerEngineError.configurationFailed(1, "Configuration output was omitted."))
        for (language, word) in [("en", "GitHub"), ("de", "Einrichtungsskript")] {
            let text = error.localized(locale: Locale(identifier: language))
            #expect(text.contains(word) && !text.contains("omitted"))
        }
    }
}

private struct ListClient: RunnerTargetLoading {
    let repositories: [GitHubRepositorySummaryDTO]
    func readToken(for accountLogin: String) async throws -> String { "test-only-credential" }
    func fetchUserRepositories(token: String) async throws -> [GitHubRepositorySummaryDTO] { repositories }
    func fetchUserOrganizations(token: String) async throws -> [GitHubOrganizationSummaryDTO] { [] }
}
