import CoreModels
import Foundation
import GitHubAPI
import Observation
import RunnerEngine
import SecurityKit
import SwiftData
import SyncKit

@MainActor
@Observable
public final class AddRunnerWizardViewModel {
    struct TargetAccount: Equatable {
        let key: String
        let revision: UUID
    }

    struct OrganizationSelection: Hashable {
        let key: String
        let revision: UUID?
        let scope: URL
    }

    public var selectedScope: RunnerScopeType = .repository {
        didSet {
            if selectedScope != oldValue { manualTargetInput = "" }
        }
    }
    public var repositories: [GitHubRepositorySummaryDTO] = []
    public var organizations: [GitHubOrganizationSummaryDTO] = []
    public var selectedRepositoryFullName: String = ""
    public var selectedRepositoryFullNames: Set<String> = []
    public var selectedOrganizationLogin: String = ""
    public var manualTargetInput: String = ""
    public var selectedRunnerGroupID: Int64?
    public private(set) var organizationGroups: [GitHubRunnerGroupDTO] = []
    private(set) var groupLookup: RunnerGroupInventory?
    @ObservationIgnored private var groupSelection: OrganizationSelection?
    @ObservationIgnored private var groupLoadID: UUID?
    @ObservationIgnored private var targetAccount: TargetAccount?
    @ObservationIgnored private var targetLoadID: UUID?

    public var instanceCount: Int = 2
    public var baseNamePrefix: String = {
        let rawHost = String(ProcessInfo.processInfo.hostName.split(separator: ".").first ?? "mac")
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
        if rawHost.isEmpty || rawHost.count > 16 {
            return "mac-runner"
        }
        return rawHost.hasSuffix("-runner") ? rawHost : "\(rawHost)-runner"
    }()

    public var availableDefaultLabels: [String] = [
        "self-hosted",
        "macos",
        "arm64",
        "apple-silicon",
        "xcode-27",
        "ios-simulator"
    ]
    public var selectedLabels: [String] = [
        "self-hosted",
        "macos",
        "arm64",
        "apple-silicon"
    ]
    /// Names in use on this Mac: stored runners and existing runner folders.
    public var takenNames: Set<String> = [] {
        didSet { takenServiceNames = Set(takenNames.map(RunnerServiceLabel.forRunner(named:))) }
    }
    private var takenServiceNames: Set<String> = []
    public var customLabelInput: String = ""
    public var registerLaunchAgent: Bool = true

    public var isLoadingTargets: Bool = false
    /// The lists are incomplete, and loading them again can help.
    public private(set) var hasTargetLoadFailed = false
    public var isProvisioning: Bool = false
    public private(set) var provisioningCompleted = false
    public var provisioningProgressMessage: RunnerProvisioningProgress?
    /// Until the first registration a cancelled setup leaves nothing behind. After that it would lose finished runners.
    public private(set) var canCancelProvisioning = false
    public var errorMessage: AppErrorMessage?

    private let provisioningClient: any RunnerTargetLoading
    private let provisionerActor: any RunnerProvisioning
    private let vault: KeychainVaultActor
    private let supervisor: RunnerSupervisorActor
    private let runnerSync: GitHubRunnerSyncActor
    private let runnersDirectory: URL

    public init(
        provisioningClient: any RunnerTargetLoading = GitHubRunnerProvisioningClient(),
        provisionerActor: any RunnerProvisioning = RunnerProvisionerActor(),
        vault: KeychainVaultActor = KeychainVaultActor(),
        supervisor: RunnerSupervisorActor = RunnerSupervisorActor(),
        runnerSync: GitHubRunnerSyncActor = GitHubRunnerSyncActor(),
        runnersDirectory: URL = AppIdentity.managedRunnersDirectory
    ) {
        self.provisioningClient = provisioningClient
        self.provisionerActor = provisionerActor
        self.vault = vault
        self.supervisor = supervisor
        self.runnerSync = runnerSync
        self.runnersDirectory = runnersDirectory
    }

    public var previewInstanceNames: [String] {
        let cleanedPrefix = baseNamePrefix
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
        let prefix = cleanedPrefix.isEmpty ? "mac-runner" : cleanedPrefix
        let targets = resolvedTargetSummaries
        let free = (1...).lazy.map { "\(prefix)-\($0)" }.filter { name in
            let names = targets.count > 1
                ? targets.flatMap { Self.instanceNames([name], owner: $0.owner, repository: $0.repo) } : [name]
            return names.allSatisfy { !self.takenServiceNames.contains(RunnerServiceLabel.forRunner(named: $0)) }
        }
        return Array(free.prefix(clampedInstanceCount))
    }

    /// A folder without a stored runner still blocks its name.
    func runnerFolderNames() async -> Set<String> {
        let folder = runnersDirectory
        return await Task.detached { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []) }.value
    }

    private var clampedInstanceCount: Int { max(1, min(8, instanceCount)) }

    public var plannedRunnerCount: Int {
        resolvedTargetSummaries.count * clampedInstanceCount
    }

    var plannedNameExamples: [String] {
        let targets = resolvedTargetSummaries
        let names = previewInstanceNames
        guard targets.count > 1 else { return names }
        return targets.prefix(2).flatMap { target in
            Self.instanceNames(names, owner: target.owner, repository: target.repo).prefix(3)
        }
    }

    private static func instanceNames(_ names: [String], owner: String, repository: String?) -> [String] {
        guard let repository else { return names }
        return names.map { "\($0)-\(owner)_\(repository)" }
    }

    public var scopeExplanationText: String {
        switch selectedScope {
        case .repository:
            return "Single Repository: Registers runner instance(s) dedicated to one specific GitHub repository."
        case .personalMultiRepo:
            return "Personal Multi-Repo: Since GitHub personal accounts don't have org-wide runners, select multiple repositories below and OctoRunner will provision runners for all of them in one step."
        case .organization:
            return "Organization: Registers runner instance(s) once at the GitHub Organization level so all repositories in that organization can share the runner."
        }
    }

    public func toggleRepositorySelection(_ fullName: String) {
        if selectedRepositoryFullNames.contains(fullName) {
            selectedRepositoryFullNames.remove(fullName)
        } else {
            selectedRepositoryFullNames.insert(fullName)
        }
    }

    /// Public repositories are left out: anyone could get code onto this Mac through a pull request.
    public func selectAllPrivateRepositories() {
        selectedRepositoryFullNames.formUnion(repositories.filter(\.isPrivate).map(\.fullName))
    }

    /// Selected repositories that are public, or typed by hand and not in the list, so their visibility is unknown.
    var repositoriesOpenToOthers: (isPublic: [String], unknown: [String]) {
        let names = resolvedTargetSummaries.compactMap { target in target.repo.map { "\(target.owner)/\($0)" } }
        guard !names.isEmpty else { return ([], []) }
        let isPrivate = Dictionary(repositories.map { ($0.fullName.lowercased(), $0.isPrivate) }, uniquingKeysWith: { first, _ in first })
        return (names.filter { isPrivate[$0.lowercased()] == false }, names.filter { isPrivate[$0.lowercased()] == nil })
    }

    /// Why no runner, or not every entered one, can be created.
    var targetHint: AppErrorMessage? {
        let manual = manualTargetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if selectedScope == .personalMultiRepo, let invalidTarget { return Self.invalidEntry(invalidTarget) }
        guard !isLoadingTargets, resolvedTargetSummaries.isEmpty else { return nil }
        return switch (selectedScope, manual.isEmpty) {
        case (.organization, true): .key("Choose an organization or enter its name.")
        case (.organization, false): .key("Enter only the name of the organization, for example loesch-digital.")
        case (_, true): .key("Choose a repository or enter it as owner/repo.")
        case (_, false): .key("Enter the repository as owner/repo or paste its GitHub address.")
        }
    }

    private var invalidTarget: String? {
        manualRepositoryEntries.first { Self.parseRepoTarget($0) == nil }
    }

    private static func invalidEntry(_ entry: String) -> AppErrorMessage {
        .key("Enter repositories as owner/repo. Invalid entry: \(entry).")
    }

    public func deselectAllRepositories() {
        selectedRepositoryFullNames.removeAll()
    }

    public func toggleLabel(_ label: String) {
        if selectedLabels.contains(label) {
            guard label != "self-hosted" else { return }
            selectedLabels.removeAll { $0 == label }
        } else {
            selectedLabels.append(label)
        }
    }

    public func addCustomLabel() {
        let trimmed = customLabelInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
        guard !trimmed.isEmpty else { return }
        if !availableDefaultLabels.contains(trimmed) {
            availableDefaultLabels.append(trimmed)
        }
        if !selectedLabels.contains(trimmed) {
            selectedLabels.append(trimmed)
        }
        customLabelInput = ""
    }

    func targetAccount(forKey key: String?) -> TargetAccount? {
        guard let key, !key.isEmpty else { return nil }
        return TargetAccount(key: key, revision: GitHubAccountStore.selectionRevision)
    }

    public func loadGitHubTargets(forAccountKey key: String?, selectDefaults: Bool = true) async {
        guard !Task.isCancelled else { return }
        let requestID = UUID()
        targetLoadID = requestID
        let account = targetAccount(forKey: key)
        if let previous = targetAccount, previous != account {
            repositories = []
            organizations = []
            selectedRepositoryFullName = ""
            selectedRepositoryFullNames = []
            selectedOrganizationLogin = ""
            manualTargetInput = ""
            selectedRunnerGroupID = nil
        }
        targetAccount = account
        isLoadingTargets = false
        if hasTargetLoadFailed {
            hasTargetLoadFailed = false
            errorMessage = nil
        }
        guard let account else { return }
        isLoadingTargets = true
        defer {
            if targetLoadID == requestID { isLoadingTargets = false }
        }

        do {
            let token = try await provisioningClient.readToken(for: account.key)
            guard isCurrentTargetLoad(requestID, account: account) else { return }
            async let reposTask = provisioningClient.fetchUserRepositories(token: token)
            async let orgsTask = provisioningClient.fetchUserOrganizations(token: token)

            var failure: (any Error)?
            var fetchedRepos = repositories
            var fetchedOrgs = organizations
            do { fetchedRepos = try await reposTask } catch { failure = error }
            do { fetchedOrgs = try await orgsTask } catch { failure = failure ?? error }
            guard isCurrentTargetLoad(requestID, account: account) else { return }
            // A list that could not be read keeps its earlier entries: empty would mean that there are none.
            self.repositories = fetchedRepos
            self.organizations = fetchedOrgs
            if let failure {
                errorMessage = .failure(failure)
                hasTargetLoadFailed = true
            }
            guard selectDefaults else { return }

            let firstPrivate = fetchedRepos.first(where: \.isPrivate)
            if selectedRepositoryFullName.isEmpty, let firstRepo = firstPrivate {
                selectedRepositoryFullName = firstRepo.fullName
            }
            if selectedRepositoryFullNames.isEmpty, let firstRepo = firstPrivate {
                selectedRepositoryFullNames.insert(firstRepo.fullName)
            }
            if selectedOrganizationLogin.isEmpty, let firstOrg = fetchedOrgs.first {
                selectedOrganizationLogin = firstOrg.login
            }
        } catch {
            guard isCurrentTargetLoad(requestID, account: account) else { return }
            self.errorMessage = .failure(error)
            hasTargetLoadFailed = true
        }
    }

    private func isCurrentTargetLoad(_ requestID: UUID, account: TargetAccount) -> Bool {
        !Task.isCancelled && targetLoadID == requestID && GitHubAccountStore.selectionRevision == account.revision
    }

    func organizationSelection(forAccountKey key: String?) -> OrganizationSelection? {
        guard selectedScope == .organization, let key, !key.isEmpty, let scope = resolvedTargetSummary?.scopeURL else {
            return nil
        }
        return OrganizationSelection(key: key, revision: GitHubAccountStore.selectionRevision, scope: scope)
    }

    public func loadRunnerGroups(forAccountKey key: String?) async {
        guard !Task.isCancelled else { return }
        let requestID = UUID()
        groupLoadID = requestID
        let selection = organizationSelection(forAccountKey: key)
        if groupSelection != selection { selectedRunnerGroupID = nil }
        groupSelection = nil
        organizationGroups = []
        groupLookup = nil
        guard let selection else { return }
        do {
            let token = try await provisioningClient.readToken(for: selection.key)
            guard !Task.isCancelled, groupLoadID == requestID, organizationSelection(forAccountKey: key) == selection else { return }
            let result = try await runnerSync.groupInventory(for: selection.scope, token: token) {
                await self.isCurrentGroupLoad(requestID, selection: selection)
            }
            guard !Task.isCancelled, groupLoadID == requestID, organizationSelection(forAccountKey: key) == selection else { return }
            groupLookup = result
            if case .available(let groups, _, _) = result {
                groupSelection = selection
                organizationGroups = groups.filter { !$0.inherited && !$0.isDefault }
            }
        } catch {
            guard !Task.isCancelled, groupLoadID == requestID, organizationSelection(forAccountKey: key) == selection else { return }
            groupLookup = .unavailable
        }
    }

    private func isCurrentGroupLoad(_ id: UUID, selection: OrganizationSelection) -> Bool {
        groupLoadID == id && organizationSelection(forAccountKey: selection.key) == selection
    }

    public var resolvedTargetSummaries: [(owner: String, repo: String?, scopeURL: URL)] {
        let manual = manualTargetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        switch selectedScope {
        case .repository:
            let candidate = manual.isEmpty ? selectedRepositoryFullName : manual
            guard let parsed = Self.parseRepoTarget(candidate) else { return [] }
            return [parsed]

        case .personalMultiRepo:
            var targets: [(owner: String, repo: String?, scopeURL: URL)] = []
            var seen: Set<String> = []
            let candidates = selectedRepositoryFullNames.sorted() + manualRepositoryEntries
            for fullName in candidates {
                if let parsed = Self.parseRepoTarget(fullName), seen.insert(parsed.scopeURL.absoluteString.lowercased()).inserted {
                    targets.append(parsed)
                }
            }
            return targets

        case .organization:
            let org = manual.isEmpty ? selectedOrganizationLogin : Self.withoutGitHubAddress(manual)
            guard let url = URL(string: "https://github.com/\(org)"),
                  let target = try? GitHubRunnerProvisioningClient.parseOwnerAndRepo(from: url), target.repo == nil else {
                return []
            }
            return [(owner: target.owner, repo: nil, scopeURL: url)]
        }
    }

    public var resolvedTargetSummary: (owner: String, repo: String?, scopeURL: URL)? {
        resolvedTargetSummaries.first
    }

    private var manualRepositoryEntries: [String] {
        manualTargetInput.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ",")))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func parseRepoTarget(_ fullName: String) -> (owner: String, repo: String?, scopeURL: URL)? {
        let path = withoutGitHubAddress(fullName.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let url = URL(string: "https://github.com/\(path)"),
              let target = try? GitHubRunnerProvisioningClient.parseOwnerAndRepo(from: url), let repository = target.repo,
              let canonicalURL = URL(string: "https://github.com/\(target.owner)/\(repository)") else {
            return nil
        }
        return (owner: target.owner, repo: repository, scopeURL: canonicalURL)
    }

    /// People paste the address of the page or the one from the clone button.
    private static func withoutGitHubAddress(_ input: String) -> String {
        guard let prefix = input.prefixMatch(of: /https:\/\/(www\.)?github\.com\//.ignoresCase()) else { return input }
        let path = String(input[prefix.range.upperBound...])
        return path.hasSuffix(".git") ? String(path.dropLast(4)) : path
    }

    public func provisionAndPersistRunners(
        accountLogin: String?,
        keychainAccountKey: String?,
        modelContext: ModelContext,
        configuration: RunnerLaunchConfiguration = RunnerLaunchConfiguration(),
        poolID: UUID? = nil
    ) async -> Bool {
        guard !isProvisioning, !provisioningCompleted, !Task.isCancelled else { return false }
        errorMessage = nil
        guard let request = prepareProvisioning(accountLogin: accountLogin, keychainAccountKey: keychainAccountKey) else {
            return false
        }
        let (login, key, targets, names, scope, group) = request
        let accountRevision = GitHubAccountStore.selectionRevision
        let labels = selectedLabels
        let launchAgent = registerLaunchAgent

        isProvisioning = true
        canCancelProvisioning = true
        defer {
            canCancelProvisioning = false
            isProvisioning = false
            provisioningProgressMessage = nil
        }

        do {
            let token = try await provisioningClient.readToken(for: key)
            try Task.checkCancellation()
            var directRunners: [ManagedRunnerConfiguration] = []
            var failedTargets: [String] = []
            var firstFailure: (any Error)?
            var startFailures: [String] = []
            var serviceInstallFailures: [String] = []
            var savedCount = 0
            var poolWasRemoved = false
            let verifyAccountSelection: @MainActor @Sendable () throws -> Void = {
                try Task.checkCancellation()
                guard GitHubAccountStore.selectionRevision == accountRevision else { throw CancellationError() }
            }

            for target in targets {
                try Task.checkCancellation()
                guard GitHubAccountStore.selectionRevision == accountRevision else { break }
                if let poolID, try RunnerWizardProvisioning.pool(withID: poolID, in: modelContext) == nil {
                    poolWasRemoved = true
                    break
                }
                let namesForTarget = targets.count > 1
                    ? Self.instanceNames(names, owner: target.owner, repository: target.repo) : names

                let provisionedList: [ProvisionedRunnerSummary]
                do {
                    let result = try await provisionerActor.provisionRunners(
                        instanceNames: namesForTarget, scopeType: scope, scopeURL: target.scopeURL, labels: labels,
                        registerLaunchAgent: launchAgent, accessToken: token, configuration: configuration, runnerGroup: group,
                        verifyAccountSelection: verifyAccountSelection
                    ) { [weak self] message in
                        guard !Task.isCancelled else { return }
                        self?.provisioningProgressMessage = message
                        if case .registeringInstances = message { self?.canCancelProvisioning = false }
                    }
                    provisionedList = result.runners
                    firstFailure = firstFailure ?? result.firstFailure
                } catch is CancellationError {
                    try Task.checkCancellation()
                    break
                } catch RunnerMigrationError.groupChanged {
                    errorMessage = .key("The GitHub runner group is no longer available. Check the organization and select a group again.")
                    return false
                } catch {
                    guard targets.count > 1 else { throw error }
                    firstFailure = firstFailure ?? error
                    failedTargets.append(target.scopeURL.path().trimmingCharacters(in: CharacterSet(charactersIn: "/")))
                    continue
                }

                try Task.checkCancellation()
                if provisionedList.count < namesForTarget.count {
                    failedTargets.append(target.scopeURL.path().trimmingCharacters(in: CharacterSet(charactersIn: "/")))
                }
                let pool = try poolID.flatMap { try RunnerWizardProvisioning.pool(withID: $0, in: modelContext) }
                poolWasRemoved = poolID != nil && pool == nil
                // Several instances of one target form a local pool, unless the user chose one.
                let automaticPoolName = poolID == nil && names.count > 1 ? (target.repo ?? target.owner) : nil
                let persisted = try RunnerWizardProvisioning.persistProvisionedRunners(provisionedList, in: modelContext, accountLogin: login,
                    launchAgent: launchAgent, configuration: configuration, pool: pool, automaticPoolName: automaticPoolName)
                directRunners.append(contentsOf: persisted.directRunners)
                startFailures.append(contentsOf: persisted.startFailures)
                serviceInstallFailures.append(contentsOf: persisted.serviceInstallFailures)
                savedCount += provisionedList.count
                if poolWasRemoved { break }
            }
            provisioningCompleted = savedCount > 0
            guard GitHubAccountStore.selectionRevision == accountRevision else {
                errorMessage = .key("GitHub account changed during setup. Saved registrations: \(savedCount).")
                return provisioningCompleted
            }
            startFailures += try await RunnerWizardProvisioning.startDirectRunners(directRunners, in: modelContext,
                accountLogin: login, supervisor: supervisor)
            if poolWasRemoved {
                errorMessage = .key("The local pool was removed during setup. Saved registrations: \(savedCount).")
            } else if !failedTargets.isEmpty {
                errorMessage = .key("Runner setup incomplete for \(failedTargets.joined(separator: ", ")). Saved registrations: \(savedCount).",
                                    reason: firstFailure)
            } else if !serviceInstallFailures.isEmpty {
                errorMessage = .key("The background service could not be installed for \(serviceInstallFailures.joined(separator: ", ")). Start these runners manually from Runner Settings.")
            } else if !startFailures.isEmpty {
                errorMessage = .key("Registered but could not start: \(startFailures.joined(separator: ", ")). Open Runner Settings to retry.")
            }
            return provisioningCompleted
        } catch is CancellationError {
            return false
        } catch {
            guard !Task.isCancelled else { return false }
            errorMessage = .failure(error)
            return false
        }
    }

    private func prepareProvisioning(accountLogin: String?, keychainAccountKey: String?)
        -> (login: String, key: String, targets: [(owner: String, repo: String?, scopeURL: URL)],
            names: [String], scope: RunnerScopeType, group: GitHubRunnerGroupDTO?)? {
        guard let login = accountLogin, let key = keychainAccountKey, !key.isEmpty else {
            errorMessage = .key("Please sign in with GitHub before provisioning a runner.")
            return nil
        }
        if selectedScope == .personalMultiRepo, let invalidTarget {
            errorMessage = Self.invalidEntry(invalidTarget)
            return nil
        }
        let targets = resolvedTargetSummaries
        guard !targets.isEmpty else {
            errorMessage = .key("Please select at least one GitHub Repository or Organization.")
            return nil
        }
        // Freeze form input before credential loading suspends this actor.
        let names = previewInstanceNames
        let scope: RunnerScopeType = selectedScope == .organization ? .organization : .repository
        let group: GitHubRunnerGroupDTO?
        if scope == .organization, let selectedRunnerGroupID {
            guard groupSelection == organizationSelection(forAccountKey: key),
                  let matched = organizationGroups.first(where: { $0.id == selectedRunnerGroupID }) else {
                errorMessage = .key("The GitHub runner group is no longer available. Check the organization and select a group again.")
                return nil
            }
            group = matched
        } else {
            group = nil
        }
        return (login, key, targets, names, scope, group)
    }
}
