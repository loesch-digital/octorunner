# Dialogs and workflows

OctoRunner manages GitHub Actions runners on the Mac where it is installed. [Install OctoRunner](../README.md#install) and [choose the GitHub permissions you need](../README.md#github-permissions).

## Runners

Open **All Runners** in the sidebar. Each runner shows its current availability and, when available, its last observed job result. A runner can be idle and ready for work after its previous job failed.

- **New Runner** opens the setup assistant. Choose a GitHub repository or organization, and set the name prefix, the number of instances, and the labels. The assistant shows the resulting names. Two or more instances for one target form a local pool named after the repository or organization. You can create a separate registration for each selected personal repository. Labels route jobs and organization runner groups govern repository access. Choose private repositories: see [Public repositories](#public-repositories).
- **Import Folder…** asks you to select an existing runner installation. OctoRunner requests access when you choose a folder. The runner stays under its existing process manager until you explicitly migrate it. Review the migration confirmation before proceeding.
- **Sync Runners** checks for local runners and refreshes the displayed state. GitHub-backed reconciliation uses the selected account and shows conflicts that need attention.
- **Remove Runner** opens a dialog with separate options for the local service, GitHub registration and local folders. Local folders are kept by default. The dialog displays the installation and working directories, plus their logical file sizes when available. Moving managed folders to Trash requires an unloaded and uninstalled service and no local runner process. If jobs are running, the dialog displays known job details and asks you to confirm the interruption. OctoRunner checks activity again before taking action and keeps the entry if any selected step fails. Use **Import Folder…** to bring back a removed runner whose files you kept. To reuse a managed runner name, complete the removal with all three options selected.
- **Runner Settings**, in the menu of a runner, shows the registration, labels and service configuration. For a runner with a background service, open **Autostart & Migration** to choose **Stop service**, **Restart service** or **Load service**. A stopped service starts again when you load it or sign in to macOS. For a directly managed runner, the controls are on **General & Labels**. OctoRunner stops or restarts a background service only while the runner is idle.
- **Live Log** shows local live output and available diagnostic logs. Choose a source, filter or pause the display, and copy or export the entries you need. The available sources depend on the runner and its log files.

### Public repositories

Anyone can open a pull request for a public repository. A changed workflow can then run code on your Mac with your user account: it can read your files and keys, reach the work folders of your other runners, and leave programs behind. GitHub advises against self-hosted runners for public repositories. [Security advice from GitHub](https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners)

**New Runner** marks public repositories, leaves them out of **Select All Private**, and asks before it creates a runner for one. It also asks for repositories that you type in and that are not in your list, because it cannot see whether they are public. If you need such a runner, open **Settings → Actions → General** in the repository on GitHub and require approval for all external contributors. For an organization, check on GitHub whether the runner group allows public repositories.

### Local runner pools

Switch between **List** and **By Pool** in **All Runners** or **Active Runners**. Each pool heading shows the number of runners visible in the selected view. The heading menu opens that pool directly. **Edit Runner Pools** opens all pools and lets you create one.

Select a pool to rename it, add an existing runner, or provision a new instance. Choose its repository or organization in the setup assistant. A pool can contain separate registrations from different repositories. Existing runners start under **No Pool** after the upgrade, with their history, GitHub registration, and filesystem paths preserved. Removing a runner from a pool or deleting the pool only removes its local membership.

Choose **Add GitHub Label…** and select all or individual members. OctoRunner appends the label to each selected runner through GitHub and displays the result per instance. GitHub requires write access for each runner’s registered scope. Jobs are scheduled according to the GitHub labels and organization group access of their registrations.

### Workflow configuration and work folders

For runners created through **New Runner** since OctoRunner 0.10.4, GitHub receives a separate absolute work folder under `~/Library/OctoRunnerWorkspaces` as its `--work` setting. All runners share your user account, so the folders do not protect repositories from each other. Checkouts, temporary step scripts and runner-local caches are stored there. The program, registration files and diagnostics are stored under `~/Library/Application Support/io.octorunner.macos/runners`. An app update preserves the work folder already configured in each runner. **New Runner → Workspace variables & build paths** shows how to configure build paths, including a Fastlane example.

Use `GITHUB_WORKSPACE` in a workflow to get the checkout directory. On GitHub's self-hosted runner, `RUNNER_WORKSPACE` points to the per-repository parent directory under the runner's work folder. Use an explicit cache or build directory there when a job needs files outside the checkout. With several runners, `RUNNER_NAME` identifies the assigned runner. Use unique paths or locking for any files deliberately shared between concurrent jobs.

Use `RUNNER_TEMP` for files needed only during a job, and quote each path you pass to a shell command. Let GitHub set its own path variables. For an existing runner whose temporary scripts live under a path with spaces, keep the quoted script placeholder in any workflow that still targets it. New runners with work folders free of spaces can use GitHub's default shell. Select tool versions and configure the toolchain PATH separately in each job as required. [GitHub runner issue #4404](https://github.com/actions/runner/issues/4404)

### Migrate an imported runner

Migration replaces an imported runner with a new one that OctoRunner manages. The original folder and its work files stay in place.

1. Wait for the current job to finish. Stop the original runner and turn off its autostart. If it runs as a service from GitHub’s installer, stop and uninstall that service and keep the GitHub registration. [GitHub’s macOS service instructions](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/configure-the-application?platform=mac)
2. Open **Runner Settings → Autostart & Migration → Review Runner Migration** and check the account, scope, group, labels and destination. OctoRunner requires that GitHub reports the original runner as offline. A conflicting service, a changed identity or an unsupported configuration blocks the migration.
3. Confirm **Replace GitHub Registration**. OctoRunner installs a verified runner, registers it under the same name, and gives it a new work folder. Do not change the registration on GitHub at the same time.

If the migration is interrupted, the recovery dialog shows the last step. It can discard an installation that is not registered yet, or continue after a verified registration. If GitHub may already have replaced the registration, check the runner settings on GitHub first. A copy of the original folder cannot restore overwritten GitHub credentials.

### Runner resources

Jobs of directly managed runners use the folder permissions that you give to OctoRunner, for example for Documents. Runners with a LaunchAgent do not.

In **All Runners**, CPU and RAM update every five seconds while the dashboard is active. CPU can exceed 100% because 100% represents one fully used logical core. RAM totals the resident memory reported for detected runner processes. Shared memory can be counted by more than one process. CPU appears once a second sample is available.

Select **Measure Runner Storage** to show the paths and logical file sizes for the runner’s work folder and its installation. When the work folder sits inside the installation, its files count only toward the work folder. The scan skips symbolic links and runs only when requested. macOS may ask for access if the folder is protected. Select the refresh button next to the result to measure it again.

## Menu bar

The menu bar icon summarizes runner availability while OctoRunner is open. Select it to see runner states or return to the dashboard. The yellow window button minimizes the window to the Dock. When you click the red button on the last dashboard window, choose **Close Window** to leave OctoRunner and its runners active or **Quit OctoRunner** to exit the app. **⌘Q** and the menu bar’s **Quit** action also exit the app after confirmation.

Installed runner LaunchAgents continue through `launchd` unless you select **Also stop runner services when quitting** in the window dialog. OctoRunner lists known active jobs and asks for confirmation before interrupting them. Unloading a LaunchAgent keeps its installed definition, so you can load it again from the runner settings. Directly managed runners are stopped when the app quits or installs an update, and start again with the next launch if they were running. If a quit is aborted, OctoRunner starts the runners again that it had already stopped. Only one copy of OctoRunner can run at a time. If enabled, local monitoring passes to the background helper.

## Jobs & Workflow Runs

Open **Jobs & Workflow Runs** in the sidebar to see stored observations and refresh history from GitHub. For an organization runner, use **History sources** to select the repositories you want to follow. Use the filters to focus on relevant repositories or outcomes. The displayed metrics describe the loaded history. The sidebar counts running workflows across the configured repositories. When a running job can be matched to a local runner, the dashboard links to its workflow details. Elapsed time updates while a workflow, job, or step is running and GitHub provides a start time.

Open a workflow run to see its GitHub link and associated pull request when GitHub provides the data. Expand jobs to see their steps and status. **Load job log** fetches the available log from GitHub on demand. Use **Live Log** for live output from a local runner.

When a job requests the `self-hosted` label and is queued without an assigned runner, expand it in the workflow details to see its queue hint. OctoRunner compares the requested labels with current GitHub observations of registered runners scoped to that repository. It shows the job’s age when GitHub supplies its creation time. GitHub assigns the job, and other runners and scheduling constraints may be outside OctoRunner’s view.

## Host Telemetry

Open **Host Telemetry** in the sidebar for CPU, memory, storage, and I/O measurements, plus the last observed GitHub API rate limit. Choose a sampling interval or refresh manually. When a runner process is available, inspect its resource usage and uptime. The process inspector asks for confirmation before terminating an identified process.

[Mac health](17-host-telemetry.md#mac-health) checks file service memory, swap and leftover runner processes every minute while the app runs. Set the warning limit and optional automatic clean-up in **Settings → Notifications → Mac health**. Automatic clean-up starts off and applies only to verified leftover processes during a memory warning. On macOS 27, **Restart service…** is available above the memory limit. It requires confirmation and administrator authorization each time.

## Audit Log

Select **Audit Log** in the dashboard toolbar. Filter by category, severity, or runner to find recorded application and runner events. Select an event to see its details, or export the filtered result as JSON.

## Settings

Open **OctoRunner → Settings** or press **⌘,**. Use Settings search to find the relevant page.

| Page | What you can configure |
| --- | --- |
| **General** | Interface language, menu bar and Dock visibility, and app update checks. The interface supports English and German, plus the macOS Light and Dark appearances. |
| **Autostart & Background** | Launch at macOS login, local background monitoring, runner shell and PATH, LaunchAgent inspection, and the capacity limit for directly managed runners. |
| **Failover** | Local restart policy, delay, quarantine threshold, and Low Power Mode behavior. |
| **Cache & Storage** | Workspace age, diagnostic log retention, automatic file cleanup, the free space limit for cleanup and notifications, and separate job history and audit retention. |
| **Auth & Tokens** | Connect, switch, reauthenticate, or sign out of GitHub accounts and inspect reported permissions. OctoRunner stores tokens in the macOS Keychain. |
| **Notifications** | Opt in to macOS notifications for runner availability or errors, local job failures, and low disk space. macOS controls delivery and presentation. |

### History retention

Under **Cache & Storage**, choose how long OctoRunner keeps completed jobs and workflows and how long it keeps audit entries. The defaults are 90 and 365 days respectively. Each setting offers **Unlimited**. OctoRunner applies the limits locally while the app is open, including after updating from a previous version. Active workflows and unreviewed local job failures stay available together with their associated attempt. GitHub's history and retention policies are independent.

### Local background monitoring

In **Autostart & Background**, enable **Monitor local runners after quitting**. Quit OctoRunner with **⌘Q** to hand local process monitoring to the background helper. Opening OctoRunner brings monitoring back into the app.

On macOS 27 and later, use **Stop Running in Background** in OctoRunner’s Dock menu to stop the current monitoring session. After you sign in again, monitoring starts when you open OctoRunner. Enable **Launch at macOS login** if you want that to happen automatically. On earlier macOS versions, approve or disable the helper under **System Settings → General → Login Items & Extensions**.

The helper observes registered runner processes on your Mac. GitHub refreshes and OctoRunner notifications run while the app is open. Runner LaunchAgents follow their own configuration. OctoRunner stops its background helper before replacing the app during an in-app update. Turn the monitoring setting back on after the update if you want it to continue.

If GitHub lists workflow write access under **Existing access** for OctoRunner, that permission is part of a prior OAuth grant. Revoke OctoRunner under **GitHub Settings → Applications → Authorized OAuth Apps** before reconnecting if you want to replace the prior grant. For monitoring a selected private repository, use a fine-grained token with **Actions: Read** and add **Pull requests: Read** if you want PR lookup. [Manage authorized OAuth apps](https://docs.github.com/en/apps/oauth-apps/using-oauth-apps/reviewing-your-authorized-oauth-apps)

## Uninstall

Runners keep running and stay registered with GitHub when you remove the app. [Remove them first](../README.md#uninstall).
