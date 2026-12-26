# Cache & Storage

The sixth settings page uses the existing card layout. Click **Analyze storage** to start. The default policy, **Manual only**, leaves directory analysis and cleanup to the user. The feature requires no additional GitHub or macOS notification permissions.

## Scope

Analysis covers only direct runner subdirectories under `~/Library/Application Support/io.octorunner.macos/runners`. It includes their dedicated, validated `~/Library/OctoRunnerWorkspaces` directories and excludes imported runners and unrelated external paths. After migration, cleanup also requires the saved service name to match the canonical provisioned name. Stale or mismatched service associations are ineligible.

Analysis checks `_work` and `_diag` for workspaces, tools, the Actions cache, temporary files, and diagnostic logs. It reports logical file sizes. Actual reclaimed APFS space can differ. Available capacity comes from volume metadata.

The preview lists each candidate with its runner ID and relative path. Eligible items are old workspaces, `_actions`, `_temp`, and `Runner_*.log` or `Worker_*.log` files. In a repository workspace, each direct `DerivedData/<slot>` directory and the `SPMCache` directory can expire independently of recent activity elsewhere in the workspace. Age uses the newest modification time of the directory and its contents. An expired whole workspace appears only once in the preview, including its caches. Cleanup preserves the newest diagnostic log, `_tool`, other reserved directories, runner configuration, binaries, and launchd output logs. It skips symlinks. An item that contains a mounted volume, or that cannot be measured completely, is never eligible. The storage page then says that the measurement is incomplete, and other items and runners are not affected.

## Protecting Active Jobs

Before deleting anything, cleanup verifies the current model identity, checks that listener and worker processes are absent, and confirms that the LaunchAgent is unloaded. An idle runner may still be running. Cleanup skips unknown states. After asynchronous checks, the app rereads age, size, and file identity. It skips any item that changed since the preview or cannot be removed, and continues with the next one. Later start and stop controls must coordinate cleanup with runner state.

## Policies

- **Manual only** requires a preview and explicit confirmation.
- **Remove old data automatically** runs once an hour while the app is running. It measures and cleans only stopped runners. A runner with a loaded LaunchAgent never counts as stopped.
- **Only when disk space is low** first reads the available capacity and does nothing while it is sufficient. Otherwise it uses the same limits and stops once the configured capacity is available. It requires a reliable capacity measurement before deleting anything.

The existing AppPreferencesStore saves workspace age, log retention, and minimum capacity. New installations default to 14 days for workspace and build-cache retention, and previously saved ages are retained. Changing the policy during cleanup stops further deletions. The audit log records cleanup success and errors. The app saves a start entry before the first possible deletion. Cancellation retains that entry and discards the preview. The completion entry records the final counts.

## Differences From the Mockup

Global DerivedData directories and host caches are outside the scope of automatic analysis and cleanup. Other Xcode processes may use them, and there is currently no reliable way to associate them with runner jobs. Checking that no runner is busy cannot establish that those files are safe to remove. Imported Documents folders are also outside the cleanup scope.

The cleanup feature requires the runner to be stopped and unloaded. The v0.6.0 engine controls provide that operation. A preview can therefore include candidates that cleanup later skips because their LaunchAgent is still loaded. Cleanup reports deleted and skipped items separately.

## Local history retention

**Cache & Storage** also includes independent age limits for the database tables holding workflow attempts and jobs, and the audit log. The defaults are 90 and 365 days respectively. Both support unlimited retention. These limits apply while the app is open, independently of the automatic file cleanup setting. An attempt remains available while any of its records is active, within the retention period, or needed for a local unreviewed failure. A history refresh applies the job limit before saving its page. The cleanup targets OctoRunner's local data. Export audit events from the audit dialog if you need to keep them elsewhere.

## Developer checkout cleanup

CI and release jobs remove repo-local `DerivedData` and `Packages/OctoRunnerKit/.build` after saving diagnostics and publishing artifacts. After merging a feature, remove its development worktree with `git worktree remove <path>` and run `git worktree prune` from another checkout.

Run `scripts/disk-report.sh [checkout-path]` for a read-only disk usage report. It lists repo-local build artifacts and shared host storage, including Xcode archives, DerivedData, simulator devices and runtimes. Shared storage belongs to all projects on the host.
