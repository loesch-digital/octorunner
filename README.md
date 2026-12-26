# OctoRunner

<img src="docs/assets/app_icon.png" width="88" height="88" alt="OctoRunner logo" />

Run GitHub Actions CI/CD on your own Apple Silicon Mac. OctoRunner gives developers and DevOps teams a native macOS app to set up self-hosted runners, check availability from the menu bar, and trace a failed build from the workflow to its pull request, job, step, and log.

[Download](https://github.com/loesch-digital/octorunner/releases/latest) · [User guide](docs/user-guide.md) · [Report an issue](https://github.com/loesch-digital/octorunner/issues/new/choose) · [Apache 2.0 license](LICENSE)

[![CI](https://github.com/loesch-digital/octorunner/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/loesch-digital/octorunner/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/loesch-digital/octorunner?label=release&sort=semver)](https://github.com/loesch-digital/octorunner/releases/latest)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

![OctoRunner dashboard showing runners from two repositories grouped in the App Builds pool and a separate runner without a pool](docs/assets/app-screens/dashboard.png)

## Install

OctoRunner requires **macOS 15 or later** and an **Apple Silicon Mac**.

### Homebrew

```sh
brew install --cask loesch-digital/tap/octorunner
```

If Homebrew asks you to trust the cask:

```sh
brew tap loesch-digital/tap
brew trust --cask loesch-digital/tap/octorunner
brew install --cask loesch-digital/tap/octorunner
```

To upgrade after switching to the shared tap:

```sh
brew update
brew upgrade --cask loesch-digital/tap/octorunner
```

### Signed download

Download `OctoRunner-<version>-arm64.zip` from the latest GitHub release, extract it, and move **OctoRunner.app** to **Applications**. Open it from Finder. Published Mac builds are signed with Developer ID and notarized by Apple. [Latest release](https://github.com/loesch-digital/octorunner/releases/latest)

To verify a downloaded installation:

```sh
spctl --assess --type execute -vv /Applications/OctoRunner.app
```

### Uninstall

Runners are independent of the app: they stay registered with GitHub, keep running, and start at every login, even after OctoRunner is gone. Remove them before you uninstall:

1. In the dashboard, open the menu of each runner and choose **Remove Runner** with all three options selected.
2. Open **Settings → Auth & Tokens** and choose **Sign Out…** for each account. This deletes its token from the macOS Keychain.
3. In **Settings → Autostart & Background**, turn off **Launch at macOS login** and **Monitor local runners after quitting**.
4. Quit OctoRunner and run `brew uninstall --cask octorunner`, or move the app to the Trash.

If you uninstalled the app first, install it again and follow these steps. To delete what is left after that, run `brew uninstall --zap --cask octorunner`, which also stops all background runners, even during a job, and moves their folders to the Trash. Without Homebrew, remove these items in your Library folder: `Application Support/io.octorunner.macos`, `Application Support/io.octorunner.macos-update`, `OctoRunnerWorkspaces`, `Caches/io.octorunner.macos`, and `Preferences/io.octorunner.macos.plist`.

## Get started

1. **Connect GitHub.** Sign in with a GitHub device code or a personal access token. To switch accounts, open **Settings → Auth & Tokens** and select a connected account. Tokens are stored in the macOS Keychain.
2. **Add a runner.** Open **New Runner** and choose a repository, an organization, or multiple repositories. The base name prefix names your local runners. Add a shared label such as `mac-build` to route jobs to matching runners. Use **Import Folder…** to add a runner from an existing installation.
   > **Use private repositories.** Anyone can open a pull request for a public repository, and its workflow can then run code on your Mac with your user account. GitHub advises against self-hosted runners for public repositories. OctoRunner warns you and asks before it creates such a runner. [Security advice from GitHub](https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners)

3. **Route your workflow.** In GitHub Actions, use a label or runner group that matches the intended runners. GitHub assigns the job to an available matching runner. [Using self-hosted runners in a workflow](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/use-in-a-workflow)

   ```yaml
   jobs:
     build:
       runs-on: [self-hosted, macOS, ARM64, mac-build]
       steps:
         - run: xcodebuild -version
   ```

4. **Watch a run.** The dashboard shows runner availability separately from the last job result. Open **Jobs & Workflow Runs** to view runs, related pull requests, jobs, steps, and available GitHub logs. For organization runners, add the repositories you want to follow under **History sources**.

### Organize runners into pools

In **All Runners** or **Active Runners**, choose **By Pool** to show local pools and their visible instance counts. Open **Edit Runner Pools** to create a pool or assign existing runners, including runners from different repositories. Use the menu on a pool heading to edit it directly.

From the pool editor, add a new instance and choose its GitHub target, or add a GitHub label to selected members. The pool is stored locally. GitHub continues to route jobs using the labels and organization groups on each registration. After an upgrade, existing runners appear under **No Pool** until you assign them.

### Where runner files live

Runners created through **New Runner** in OctoRunner 0.10.4 or later, and runners migrated from 0.13.1 onward, have their own work folder under `~/Library/OctoRunnerWorkspaces`. All runners share your user account, so separate folders do not protect repositories from each other. GitHub uses it for checkouts, temporary step scripts, and runner-local caches. The runner program, registration files and logs live under `~/Library/Application Support/io.octorunner.macos/runners`. Upgrading OctoRunner preserves the work folders of existing runners.

Use `GITHUB_WORKSPACE` for the checkout and `RUNNER_TEMP` for temporary files. Quote path variables in shell scripts and set up tools such as Ruby in the workflow. [Workflow configuration and work folders](docs/user-guide.md#workflow-configuration-and-work-folders)

### GitHub permissions

If you sign in with a fine-grained personal access token, grant access to the repositories or organization you plan to use. Select the permissions for the features you need.

| To use this feature | Scope | Token permission |
| --- | --- | --- |
| View workflow runs, jobs, and job logs | Repository | **Actions** · Read |
| Look up pull requests related to workflow runs | Repository | **Pull requests** · Read |
| View repository runner inventory and status | Repository | **Administration** · Read |
| Register, label or remove repository runners | Repository | **Administration** · Write |
| View organization runner inventory and status | Organization | **Self-hosted runners** · Read |
| Register, label or remove organization runners | Organization | **Self-hosted runners** · Write |

Your GitHub account needs the corresponding access. Organization policies and runner group access still apply. [GitHub runner permissions](https://docs.github.com/en/rest/actions/self-hosted-runners?apiVersion=2026-03-10) · [GitHub workflow run permissions](https://docs.github.com/en/rest/actions/workflow-runs?apiVersion=2026-03-10)

## What you can do

- **Operate runners.** Start, stop, or restart managed runners and follow local log output. OctoRunner stops or restarts a background service only while its runner is idle. Directly managed runners support restart policies, backoff, quarantine, and a local concurrency limit.
- **Keep runners running after you quit.** Installed user LaunchAgents run independently through `launchd`. Directly managed runners depend on the app. Imported external runners stay with their existing process manager until you migrate them.
- **Monitor from the menu bar.** See fleet health while the main window is closed. Enable native macOS notifications for runner availability, local job failures, and low disk space in Settings.
- **Diagnose queued jobs.** See which observed repository runners match a queued job’s labels and whether GitHub reports them idle, busy, or offline. OctoRunner indicates when it lacks enough data to explain the wait.
- **Investigate workflow failures.** See job results separately from runner health. Review workflow details and logs from GitHub, inspect local runner diagnostics, or search and export the audit log.
- **See resources per runner.** Check current CPU and RAM from the dashboard and measure the configured work folder on demand.
- **Inspect your Mac.** Open **Host Telemetry** for CPU, memory, disk and I/O measurements, runner process details, and the last observed GitHub API rate limit. Review available cleanup actions before applying them to managed runner storage.

## Screenshots

These screens use example data. OctoRunner follows the macOS appearance setting and supports Light and Dark Mode.

[![Runner Pools editor showing two instances from different repositories](docs/assets/app-screens/runner-pools.png)](docs/assets/app-screens/runner-pools.png)

| Runner setup | Host telemetry |
| --- | --- |
| [![New Runner wizard showing runner naming, labels, and notes about GitHub Actions workspace variables](docs/assets/app-screens/runner-setup.png)](docs/assets/app-screens/runner-setup.png) | [![Host telemetry cards for CPU, memory, storage, and the GitHub API](docs/assets/app-screens/telemetry.png)](docs/assets/app-screens/telemetry.png) |

## Build and run from Xcode

Install the current supported Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen#installing). Generate the project and run the OctoRunner scheme on **My Mac** using Xcode. You can run a development build without installing the Homebrew cask.

```sh
xcodegen generate
open OctoRunner.xcodeproj
```

The Debug app has its own bundle ID, data, Keychain items, and runner folders, so it can run next to an installed release. [Development and acceptance](docs/10-development-and-acceptance.md) · [Architecture](docs/ARCHITECTURE.md) · [Interface design](docs/DESIGN.md)

```sh
swift test --package-path Packages/OctoRunnerKit --no-parallel
python3 -m unittest discover -s scripts/tests
```

## Feedback and contributions

Found a bug? [Open an issue](https://github.com/loesch-digital/octorunner/issues/new/choose) with your OctoRunner and macOS versions, steps to reproduce it, and what you expected to happen. Remove credentials and private repository details from screenshots or logs before posting.

Pull requests are welcome. Fork the repository, create a branch in your fork, and open a pull request against `main`. The repository owner reviews and merges changes after CI passes.

## License

Copyright © 2026 loesch-digital. OctoRunner is licensed under the [Apache License, Version 2.0](LICENSE).
