# OctoRunner architecture

OctoRunner is a SwiftUI and SwiftData macOS app for Apple Silicon and macOS 15 or later. XcodeGen generates the native project from [project.yml](../project.yml). The app and its local Swift package use Swift 6.

## Modules

| Module | Responsibilities |
| --- | --- |
| `App` | macOS scenes, app lifecycle, service composition, and update handoff at launch. |
| `AppShellFeature` | Dashboard, runner dialogs, Jobs & Workflow Runs, Settings, menu bar, telemetry, and audit UI. |
| `DesignSystem` | Shared theme, typography, and interface components. |
| `CoreModels` | SwiftData entities, migrations, preferences, and shared types. |
| `SecurityKit` | Credential storage in the macOS Keychain. |
| `GitHubAPI` | GitHub authentication, REST clients, and application update checks and installation. |
| `RunnerEngine` | Runner provisioning, process supervision, LaunchAgents, logs, and storage maintenance. |
| `SyncKit` | Local runner discovery and reconciliation with GitHub. |
| `TelemetryKit` | Host and process measurements. |
| `BackgroundMonitoringKit` | Hands the observation of local runners over between the app and the background helper. |
| `BackgroundMonitorAgent` | The helper `OctoRunnerBackgroundMonitor` inside the app bundle. It observes local runner processes after the app quits, if the user turned that on. |

[Swift package manifest](../Packages/OctoRunnerKit/Package.swift)

## Runtime boundaries

- UI and SwiftData view contexts are main-actor isolated. Asynchronous runner, network, and telemetry work crosses module boundaries through explicit values and actor APIs.
- Directly managed runners run as owned process groups. A user LaunchAgent can run without the UI. Imported external runners remain outside process supervision until migrated.
- The background helper only observes. It has no GitHub access, sends no notifications, and never starts or stops a runner. Only one process observes at a time, guarded by a lock.
- GitHub account credentials live in Keychain. The selected account governs GitHub requests and the associated history.
- The host grants access to external runner folders during explicit user selection. Update installation validates the signed app and protects the local store before replacing the bundle.

## Decisions

### App login item and runner services

`SMAppService.mainApp` opens OctoRunner at login. Runner services are not registered through `SMAppService.agent`, because that needs the plist inside the signed app bundle, and writing there breaks the signature. OctoRunner writes `~/Library/LaunchAgents/io.octorunner.agent.<name>.plist` instead and loads it with `launchctl bootstrap`.

### Who controls a runner process

| Runner | Control |
| --- | --- |
| Directly managed | `RunnerSupervisorActor` starts `run.sh` in its own process group. Stop and restart apply to exactly that start, and only after a fresh observation that the runner is idle. GitHub can still assign a job between that check and the signal. |
| LaunchAgent | `launchd` starts the runner and keeps it running after the app quits. OctoRunner acts only on a service whose plist it has verified. |
| Imported | OctoRunner only observes it until the user migrates it. |

- **Stop after current job** waits without a time limit until the runner is idle or the user cancels.
- An exit that nobody requested counts as a failure, whatever its status, because `run.sh` returns 0 after most listener failures. Quarantine limits the restart attempts per app session.
- Quitting or updating the app stops directly managed runners. The next launch starts those again that were running. An aborted quit starts them right away. A runner that outlived a crash of the app can be stopped in its settings while it is idle.
- The limit for concurrent runners applies to directly managed runners only.
- A directly managed runner inherits the app’s environment without variables that look like credentials, such as `GH_TOKEN`. Folder permissions that the user gives to OctoRunner also apply to its jobs, because macOS assigns them to the app that started the process. LaunchAgent runners do not use them.

### Access to files and credentials

- The app runs without App Sandbox, so that jobs can use Xcode, Git and Homebrew, and with the hardened runtime.
- Automatic discovery reads only `~/actions-runner`, `~/.octorunner/runners/*` and the managed runner folder. Any other folder needs an explicit choice by the user, so that no macOS permission prompt appears unasked.
- OctoRunner never reads or copies the private key of an imported runner (`.credentials_rsaparams`).
- The helper cannot read the GitHub token. A shared Keychain group needs a provisioning profile, which a standalone executable cannot carry and the Developer ID release does not have.

### GitHub scopes

GitHub registers runners for a repository, an organization or an enterprise, not for a personal account. For a personal account OctoRunner therefore creates one registration for each selected repository. It rejects ephemeral runners during migration.

### Debug builds

`AppIdentity` and `project.yml` give Debug builds and tests their own bundle ID, database, preferences, Keychain service, runner folders and service labels, so they leave an installed release alone.

[Development and acceptance](10-development-and-acceptance.md) · [Release signing](release-signing.md)
