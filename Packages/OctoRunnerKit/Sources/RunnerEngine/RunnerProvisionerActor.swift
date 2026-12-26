import CoreModels
import Darwin
import Foundation
import GitHubAPI
import SyncKit

public struct ProvisionedRunnerSummary: Sendable, Equatable {
    public let name: String
    public let scopeType: RunnerScopeType
    public let scopeURL: URL
    public let rootDirectory: URL
    public let workDirectory: URL
    public let labels: [String]
    public let runnerVersion: String
    public let launchdLabel: String?
    public let pid: Int32?
    public let remoteID: Int64?
    public let remoteGroupID: Int64?
    public let remoteGroupName: String?
    public let launchAgentFailed: Bool

    public init(
        name: String,
        scopeType: RunnerScopeType,
        scopeURL: URL,
        rootDirectory: URL,
        workDirectory: URL,
        labels: [String],
        runnerVersion: String,
        launchdLabel: String?,
        pid: Int32?,
        remoteID: Int64? = nil,
        remoteGroupID: Int64? = nil,
        remoteGroupName: String? = nil,
        launchAgentFailed: Bool = false
    ) {
        self.name = name
        self.scopeType = scopeType
        self.scopeURL = scopeURL
        self.rootDirectory = rootDirectory
        self.workDirectory = workDirectory
        self.labels = labels
        self.runnerVersion = runnerVersion
        self.launchdLabel = launchdLabel
        self.pid = pid
        self.remoteID = remoteID
        self.remoteGroupID = remoteGroupID
        self.remoteGroupName = remoteGroupName
        self.launchAgentFailed = launchAgentFailed
    }
}

/// Provisions 1..N GitHub Actions runner instances concurrently using `withThrowingTaskGroup`.
public actor RunnerProvisionerActor {
    private let provisioningClient: GitHubRunnerProvisioningClient
    private let binaryCache: RunnerBinaryCacheActor
    private let baseRunnersDirectory: URL
    private let baseWorkspacesDirectory: URL
    private let runnerSync: GitHubRunnerSyncActor

    public init(
        provisioningClient: GitHubRunnerProvisioningClient = GitHubRunnerProvisioningClient(),
        binaryCache: RunnerBinaryCacheActor? = nil,
        baseRunnersDirectory: URL? = nil,
        runnerSync: GitHubRunnerSyncActor = GitHubRunnerSyncActor(),
        baseWorkspacesDirectory: URL? = nil
    ) {
        self.provisioningClient = provisioningClient
        self.binaryCache = binaryCache ?? .shared
        self.runnerSync = runnerSync
        self.baseWorkspacesDirectory = baseWorkspacesDirectory ?? RunnerWorkspaceDirectory.base
        self.baseRunnersDirectory = baseRunnersDirectory ?? AppIdentity.managedRunnersDirectory
    }

    public func prepareMigration(_ request: RunnerMigrationRequest) async throws -> RunnerMigrationPlan {
        guard try migrationJournal.pending(request.runnerID) == nil else { throw RunnerMigrationError.recoveryRequired }
        return try await recheckMigration(request)
    }

    public func migrationRecovery(for runnerID: UUID) async throws -> RunnerMigrationRecovery? {
        try await migrationCoordinator.recovery(for: runnerID)
    }

    public func migrationProtectedPaths() throws -> Set<String> {
        try migrationJournal.protectedPaths()
    }

    public func discardInterruptedMigrationPreparation(for runnerID: UUID) async throws {
        try await migrationCoordinator.discardPreparation(for: runnerID, in: baseRunnersDirectory)
    }

    public func retryMigrationStartup(
        configuration: ManagedRunnerConfiguration, remoteID: Int64, scope: URL,
        labels: [String], accountKey: String, supervisor: RunnerSupervisorActor, launchAgents: RunnerLaunchAgentInspector?,
        commit: (@MainActor @Sendable (RunnerMigrationRecovery, RunnerMigrationRegistration) throws -> Void)? = nil
    ) async throws {
        guard configuration.mode == .direct || configuration.mode == .launchAgent,
              configuration.rootDirectory.deletingLastPathComponent().standardizedFileURL.path == baseRunnersDirectory.standardizedFileURL.path,
              LocalDotRunnerConfig.isGitHubScope(scope) else {
            throw RunnerMigrationError.recoveryRequired
        }
        let client = provisioningClient
        let workspaceBase = baseWorkspacesDirectory
        let verify: @Sendable (RunnerMigrationRecovery) async throws -> (GitHubRemoteRunnerDTO, RunnerMigrationGroup?, URL?) = { entry in
            let loaded = try RunnerMigrationSource.inspect(entry.destination).configuration
            let workDirectory: URL?
            if let artifact = entry.workspaceArtifact {
                guard let workspace = try RunnerWorkspaceDirectory.recover(for: entry.destination, in: workspaceBase, matching: artifact) else {
                    throw RunnerMigrationError.recoveryRequired
                }
                workDirectory = workspace.url
            } else {
                workDirectory = nil
            }
            guard loaded.agentName == configuration.name, loaded.agentId == remoteID,
                  loaded.workFolder == (workDirectory.map(LocalRunnerDiscoveryActor.normalizedDirectoryPath(for:)) ?? "_work"),
                  RunnerMigrationPreflight.matchesScope(scope, actual: loaded.gitHubUrl),
                  entry.launchAgent == (configuration.mode == .launchAgent) else {
                throw RunnerMigrationError.runnerIdentityMismatch
            }
            let oauth = try await client.readToken(for: accountKey)
            let checks = RunnerMigrationGitHubChecks()
            let expected = RunnerMigrationPreflight.arm64MacLabels.union(labels.map { $0.lowercased() })
            guard let remote = try await checks.runner(for: loaded, token: oauth),
                  remote.id == remoteID, remote.name == loaded.agentName,
                  Set(remote.labelNames.map { $0.lowercased() }) == expected else {
                throw RunnerMigrationError.runnerNotAccessible
            }
            if remote.id != entry.oldRemoteID,
               try await !checks.previousRunnerIsAbsent(for: loaded, previousID: entry.oldRemoteID, token: oauth) {
                throw RunnerMigrationError.runnerIdentityMismatch
            }
            if loaded.inferredScopeType == .organization {
                guard let group = try await checks.group(for: loaded, runnerID: remoteID, token: oauth),
                      group.id == loaded.poolId, group.name == loaded.poolName else { throw RunnerMigrationError.groupChanged }
                return (remote, group, workDirectory)
            }
            return (remote, nil, workDirectory)
        }
        let finalize: (@Sendable (RunnerMigrationRecovery) async throws -> Void)?
        if let commit {
            finalize = { entry in
                let (remote, group, workDirectory) = try await verify(entry)
                guard let version = entry.version, remote.status == "offline", !remote.busy else {
                    throw RunnerMigrationError.recoveryRequired
                }
                try await commit(entry, .init(remoteID: remoteID, version: version, verifiedGroup: group, workDirectory: workDirectory))
            }
        } else {
            finalize = nil
        }
        try await migrationCoordinator.retryStartup(
            for: configuration.runnerID, destination: configuration.rootDirectory, remoteID: remoteID, commit: finalize
        ) { entry in
            let (remote, _, _) = try await verify(entry)
            try await RunnerMigrationStartup.start(
                runnerID: entry.runnerID, name: configuration.name, original: entry.source, destination: entry.destination,
                launchInBackground: configuration.mode == .launchAgent, launch: configuration.launch,
                supervisor: supervisor, launchAgents: launchAgents, mayLaunchNewProcess: remote.status == "offline" && !remote.busy
            )
        }
    }

    public func confirmMigration(
        _ plan: RunnerMigrationPlan,
        launch: RunnerLaunchConfiguration,
        supervisor: RunnerSupervisorActor,
        launchAgents: RunnerLaunchAgentInspector?,
        commit: @escaping @MainActor @Sendable (RunnerMigrationRegistration) throws -> Void
    ) async throws {
        guard !plan.launchAgent || launchAgents != nil else { throw RunnerSupervisionError.notManaged }
        let operations = RunnerProvisioningMigrationOperations(
            plan: plan, launch: launch, provisioning: provisioningClient, binaryCache: binaryCache,
            supervisor: supervisor, launchAgents: launchAgents, commit: commit,
            preflight: { try await self.recheckMigration($0) }
        )
        _ = try await migrationCoordinator.migrate(plan, operations: operations)
    }

    private var migrationCoordinator: RunnerMigrationCoordinator {
        RunnerMigrationCoordinator(journal: migrationJournal, workspaceBase: baseWorkspacesDirectory)
    }

    private var migrationJournal: RunnerMigrationJournal {
        RunnerMigrationJournal(directory: baseRunnersDirectory.deletingLastPathComponent()
            .appending(path: "migration-journals", directoryHint: .isDirectory))
    }

    // Only the coordinator may recheck a plan after reserving its journal.
    private func recheckMigration(_ request: RunnerMigrationRequest) async throws -> RunnerMigrationPlan {
        let client = provisioningClient
        let checks = RunnerMigrationGitHubChecks()
        let sampler = RunnerProcessSampler()
        let preflight = RunnerMigrationPreflight(
            baseRunnersDirectory: baseRunnersDirectory,
            fetchRemote: { config, account in
                let token = try await client.readToken(for: account)
                return try await checks.runner(for: config, token: token)
            },
            fetchGroup: { config, account, runnerID in
                let token = try await client.readToken(for: account)
                return try await checks.group(for: config, runnerID: runnerID, token: token)
            },
            sampleProcesses: { try await sampler.sample() }
        )
        var plan = try await preflight.prepare(request)
        plan.workDirectory = RunnerWorkspaceDirectory.location(for: plan.destination, in: baseWorkspacesDirectory)
        return plan
    }

    public func provisionRunners(
        instanceNames: [String],
        scopeType: RunnerScopeType,
        scopeURL: URL,
        labels: [String],
        registerLaunchAgent: Bool,
        accessToken: String,
        configuration: RunnerLaunchConfiguration = RunnerLaunchConfiguration(),
        runnerGroup: GitHubRunnerGroupDTO? = nil,
        verifyAccountSelection: @escaping @MainActor @Sendable () throws -> Void = { try Task.checkCancellation() },
        onStatusUpdate: @MainActor @Sendable (RunnerProvisioningProgress) -> Void
    ) async throws -> RunnerProvisioningResult {
        let (archiveURL, version) = try await prepareRunnerArchive(instanceNames: instanceNames, scopeType: scopeType,
            scopeURL: scopeURL, runnerGroup: runnerGroup, accessToken: accessToken,
            verifyAccountSelection: verifyAccountSelection, onStatusUpdate: onStatusUpdate)

        let baseDir = self.baseRunnersDirectory
        let workspaceBase = self.baseWorkspacesDirectory
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)

        await onStatusUpdate(.registeringInstances(count: instanceNames.count))
        let client = self.provisioningClient

        return try await withThrowingTaskGroup(of: ProvisionedRunnerSummary.self) { group in
            for instanceName in instanceNames {
                group.addTask {
                    try await verifyAccountSelection()
                    let tokenDTO = try await client.createRegistrationToken(
                        scopeURL: scopeURL,
                        token: accessToken
                    )
                    let instanceRoot = try Self.createInstanceDirectory(name: instanceName, in: baseDir)
                    let instanceParent = RunnerDirectoryFiles.openDirectory(baseDir)
                    guard instanceParent >= 0 else { throw CocoaError(.fileReadNoPermission) }
                    defer { close(instanceParent) }
                    guard let instanceIdentity = RunnerDirectoryFiles.info(instanceName, in: instanceParent) else {
                        throw CocoaError(.fileReadNoPermission)
                    }
                    var reservedWorkspace: RunnerWorkspaceDirectory.Reservation?
                    let reservation: RunnerWorkspaceDirectory.Reservation
                    do {
                        reservation = try RunnerWorkspaceDirectory.reserve(for: instanceRoot, in: workspaceBase)
                        reservedWorkspace = reservation
                        let diagDir = instanceRoot.appending(path: "_diag", directoryHint: .isDirectory)
                        try FileManager.default.createDirectory(at: diagDir, withIntermediateDirectories: true)
                        try await Self.extractArchive(archiveURL: archiveURL, into: instanceRoot)
                        try await verifyAccountSelection()
                        guard reservation.isCurrent else { throw RunnerEngineError.invalidWorkspacePath }
                    } catch {
                        // Before config.sh starts, we own both reservations and can discard them.
                        reservedWorkspace?.discardIfEmpty()
                        _ = try? RunnerDirectoryFiles.remove(instanceName, in: instanceParent, expected: instanceIdentity)
                        throw error
                    }
                    let workDir = reservation.url
                    let workFolder = LocalRunnerDiscoveryActor.normalizedDirectoryPath(for: workDir)
                    do {
                        try await Self.runConfigScript(
                            in: instanceRoot,
                            scopeURL: scopeURL,
                            registrationToken: tokenDTO.token,
                            runnerName: instanceName,
                            labels: labels,
                            configuration: configuration, runnerGroup: runnerGroup?.name,
                            workFolder: workFolder,
                            onFailureBeforeLaunch: {
                                reservation.discardIfEmpty()
                                _ = try? RunnerDirectoryFiles.remove(instanceName, in: instanceParent, expected: instanceIdentity)
                            }
                        )
                    } catch let error as RunnerEngineError {
                        // The script has ended. Without an identity on disk this folder can never run,
                        // and left behind it would only block its name for the next try.
                        if !Self.holdsRegistration(in: instanceParent, name: instanceName) {
                            reservation.discardIfEmpty()
                            _ = try? RunnerDirectoryFiles.remove(instanceName, in: instanceParent, expected: instanceIdentity)
                        }
                        throw error
                    }

                    let registered = try RunnerMigrationSource.inspect(instanceRoot).configuration
                    guard registered.agentName == instanceName, registered.workFolder == workFolder,
                          RunnerMigrationPreflight.matchesScope(scopeURL, actual: registered.gitHubUrl),
                          runnerGroup.map({ Int64(registered.poolId ?? 0) == $0.id }) ?? true else {
                        throw RunnerMigrationError.runnerIdentityMismatch
                    }
                    let service = await Self.registerBackgroundService(enabled: registerLaunchAgent, instanceName: instanceName,
                        instanceRoot: instanceRoot, configuration: configuration, verifyAccountSelection: verifyAccountSelection)

                    return ProvisionedRunnerSummary(
                        name: instanceName,
                        scopeType: scopeType,
                        scopeURL: scopeURL,
                        rootDirectory: instanceRoot,
                        workDirectory: workDir,
                        labels: labels,
                        runnerVersion: version,
                        launchdLabel: service.label,
                        pid: service.pid,
                        remoteID: registered.agentId,
                        remoteGroupID: scopeType == .organization ? registered.poolId.map(Int64.init) : nil,
                        remoteGroupName: scopeType == .organization ? registered.poolName : nil,
                        launchAgentFailed: service.failed
                    )
                }
            }

            var provisioned: [ProvisionedRunnerSummary] = []
            var firstFailure: (any Error)?
            while let result = await group.nextResult() {
                switch result {
                case .success(let summary): provisioned.append(summary)
                case .failure(let error):
                    if firstFailure == nil { firstFailure = error }
                }
            }
            try Task.checkCancellation()
            if provisioned.isEmpty, let firstFailure { throw firstFailure }
            return .init(runners: provisioned.sorted { $0.name < $1.name }, firstFailure: firstFailure)
        }
    }

    /// Counts an unreadable folder as registered, so it is kept.
    private static func holdsRegistration(in parent: Int32, name: String) -> Bool {
        let folder = RunnerDirectoryFiles.openChild(name, in: parent)
        guard folder >= 0 else { return true }
        defer { close(folder) }
        return [".runner", ".credentials"].contains { file in
            RunnerDirectoryFiles.info(file, in: folder) != nil || errno != ENOENT
        }
    }

    private func prepareRunnerArchive(instanceNames: [String], scopeType: RunnerScopeType, scopeURL: URL,
        runnerGroup: GitHubRunnerGroupDTO?, accessToken: String,
        verifyAccountSelection: @escaping @MainActor @Sendable () throws -> Void,
        onStatusUpdate: @MainActor @Sendable (RunnerProvisioningProgress) -> Void
    ) async throws -> (url: URL, version: String) {
        for name in instanceNames {
            try Self.validateRunnerName(name)
        }
        try await verifyAccountSelection()
        if let runnerGroup {
            guard scopeType == .organization,
                  case .available(let groups, _, _) = try await runnerSync.groupInventory(
                    for: scopeURL, token: accessToken, isCurrent: { (try? await verifyAccountSelection()) != nil }
                  ),
                  groups.contains(where: { $0.id == runnerGroup.id && $0.name == runnerGroup.name && !$0.inherited }) else {
                throw RunnerMigrationError.groupChanged
            }
        }
        await onStatusUpdate(.fetchingMetadata)
        try await verifyAccountSelection()
        let candidate = try await provisioningClient.fetchArm64RunnerDownload(
            scopeURL: scopeURL,
            token: accessToken
        )

        let version = Self.extractVersion(fromFilename: candidate.filename) ?? "latest"
        await onStatusUpdate(.verifyingBinary(filename: candidate.filename))
        let archiveURL = try await binaryCache.ensureBinaryDownloadedAndVerified(package: candidate)
        return (archiveURL, version)
    }

    private static func registerBackgroundService(enabled: Bool, instanceName: String, instanceRoot: URL,
        configuration: RunnerLaunchConfiguration, verifyAccountSelection: @MainActor @Sendable () throws -> Void
    ) async -> (label: String?, pid: Int32?, failed: Bool) {
        var launchdLabel: String?
        var launchedPID: Int32?
        var launchAgentFailed = false

        if enabled {
            let label = RunnerServiceLabel.forRunner(named: instanceName)
            let plistURL = LaunchAgentPlistGenerator.launchAgentPlistURL(for: label)
            do {
                try await verifyAccountSelection()
                guard try await LaunchAgentServiceStateReader().isUnloaded(label: label) else {
                    throw RunnerMigrationError.conflictingService
                }
                try await verifyAccountSelection()
                try RunnerMigrationStartup.installDefinition(
                    target: .init(name: instanceName, rootDirectory: instanceRoot, label: label),
                    launch: configuration
                )
                launchdLabel = label
                launchedPID = try await Self.bootstrapLaunchAgent(plistURL: plistURL)
            } catch {
                // The registration has already completed. Keep its identity so
                // the user can retry startup without registering again.
                launchAgentFailed = true
            }
        }
        return (launchdLabel, launchedPID, launchAgentFailed)
    }

    static func createInstanceDirectory(name: String, in base: URL) throws -> URL {
        try validateRunnerName(name)
        let root = base.appending(path: name, directoryHint: .isDirectory)
        guard mkdir(root.path, 0o700) == 0 else {
            if errno == EEXIST { throw RunnerEngineError.runnerDirectoryAlreadyExists }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return root
    }

    static func validateRunnerName(_ name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", name.utf8.count <= 200,
              !name.contains("/"), !name.contains("\\"),
              name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw RunnerEngineError.invalidRunnerName
        }
    }

    public static func extractVersion(fromFilename filename: String) -> String? {
        let stripped = filename
            .replacingOccurrences(of: "actions-runner-osx-arm64-", with: "")
            .replacingOccurrences(of: "actions-runner-osx-x64-", with: "")
            .replacingOccurrences(of: ".tar.gz", with: "")
        return stripped.isEmpty ? nil : stripped
    }

    static func extractArchive(archiveURL: URL, into destination: URL) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        // The archive's root entry can overwrite the reserved directory's birth time on macOS.
        process.arguments = ["-m", "-xzf", archiveURL.path(percentEncoded: false), "-C", destination.path(percentEncoded: false)]
        let status = try await ConfigurationProcessRunner.run(process, timeout: .seconds(600))

        guard status == 0 else {
            throw RunnerEngineError.extractionFailed(status)
        }
    }

    static func runConfigScript(
        in instanceRoot: URL,
        scopeURL: URL,
        registrationToken: String,
        runnerName: String,
        labels: [String],
        configuration: RunnerLaunchConfiguration,
        runnerGroup: String? = nil,
        replaceExisting: Bool = false,
        workFolder: String = "_work",
        onFailureBeforeLaunch: @Sendable () -> Void = {}
    ) async throws {
        let configScript = instanceRoot.appending(path: "config.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.currentDirectoryURL = instanceRoot
        process.arguments = [
            configScript.path(percentEncoded: false),
            "--unattended",
            "--url", scopeURL.absoluteString,
            "--name", runnerName,
            "--labels", labels.joined(separator: ","),
            "--work", workFolder
        ]
        if replaceExisting { process.arguments?.append("--replace") }
        var environment = configuration.processEnvironment()
        environment["ACTIONS_RUNNER_INPUT_TOKEN"] = registrationToken
        environment["ACTIONS_RUNNER_INPUT_RUNNERGROUP"] = runnerGroup
        process.environment = environment
        // Unattended setup has no interactive input. Its output can contain the
        // registration credential, so never retain it in errors or diagnostic logs.
        // Null handles also avoid filling an undrained pipe while awaiting exit.
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let status = try await ConfigurationProcessRunner.run(process, timeout: .seconds(600), onFailureBeforeLaunch: onFailureBeforeLaunch)

        guard status == 0 else {
            throw RunnerEngineError.configurationFailed(
                status,
                "Configuration output was omitted to protect registration credentials."
            )
        }
    }

    static func bootstrapLaunchAgent(plistURL: URL, executableURL: URL = URL(fileURLWithPath: "/bin/launchctl")) async throws -> Int32? {
        let uid = getuid()
        let bootstrap = Process()
        bootstrap.executableURL = executableURL
        bootstrap.arguments = ["bootstrap", "gui/\(uid)", plistURL.path(percentEncoded: false)]
        bootstrap.standardInput = FileHandle.nullDevice
        bootstrap.standardOutput = FileHandle.nullDevice
        bootstrap.standardError = FileHandle.nullDevice
        let status = try await ConfigurationProcessRunner.run(bootstrap)
        guard status == 0 else {
            throw RunnerEngineError.launchAgentRegistrationFailed(status, "The service was not registered. Registration output was omitted.")
        }
        return nil
    }

}
