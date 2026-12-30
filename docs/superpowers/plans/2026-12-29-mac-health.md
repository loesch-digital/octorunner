# Mac Health 0.14.0 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Warn about sustained service memory growth and safely end verified runner leftovers.

**Architecture:** TelemetryKit samples the Mac and revalidates process evidence off the main actor. An app-lifetime monitor owns episodes, settings, audit entries and the opt-in policy. SwiftUI shows snapshots.

**Tech Stack:** Swift 6, SwiftUI, SwiftData, Darwin, Foundation Process, Swift Testing.

**Spec:** [Owner decisions and experiment](../../18-idea-mac-health.md)

## Global Constraints

macOS 15+, English and German, no new daemon, no privileged restart until the owner experiment. Use injected snapshots, temporary directories and test-owned processes only. Paths below are relative to Packages/OctoRunnerKit unless indicated.

## Review Focus

- A changed service PID during top must discard the measurement.
- A missing reading must break the streak without rearming a warning.
- Ambiguous or nested work roots must block termination.
- A worker arriving during confirmation must invalidate the request.
- An audit failure before SIGTERM must prevent termination.

### Task 1: Physical footprint and warning episodes

- [x] Add Tests/OctoRunnerKitTests/MacHealthTests.swift checking top units, malformed output, identity replacement, equality, unknown samples and recovery.
- [x] Run swift test --package-path Packages/OctoRunnerKit --no-parallel --filter MacHealthTests and verify missing APIs.
- [x] Create Sources/TelemetryKit/MacHealth/ with SystemMacHealthSampler.sample() async -> MacHealthSample and FootprintWarning.observe(_:threshold:) -> Bool. Use fixed top arguments, vm.swapusage, and three high samples.
- [x] Repeat the filtered test and expect zero failures. Commit feat: measure Mac health.

### Task 2: Verified runner leftovers

- [x] Add Tests/OctoRunnerKitTests/LeftoverProcessTests.swift covering ambiguity, identity changes, missing metadata, new jobs, grace and SIGTERM.
- [x] Run swift test --package-path Packages/OctoRunnerKit --no-parallel --filter LeftoverProcessTests and verify missing APIs.
- [x] Create Sources/TelemetryKit/Processes/LeftoverProcessMonitor.swift and supporting evidence reader. Expose snapshot(targets:) and terminate(_:targets:) with fresh checks, ten minutes of observation and bounded exit verification.
- [x] Repeat the filtered test and expect zero failures. Commit feat: verify runner leftovers.

### Task 3: App lifetime, preferences, audit and controls

- [x] Add Tests/OctoRunnerKitTests/MacHealthMonitorTests.swift for opt-in defaults, warning delivery and audit failures. Add MacHealthViewTests.swift for bilingual layout.
- [x] Run swift test --package-path Packages/OctoRunnerKit --no-parallel --filter MacHealthMonitorTests and verify missing monitor.
- [x] Connect Sources/AppShellFeature/MacHealthMonitor.swift to AppServices, App/OctoRunnerApp.swift, Telemetry/HostTelemetryDashboardView and Settings/AlertsSettingsTab. Refresh every minute, audit before and after each request and use the same path for automatic mode. Expose MacHealthMonitor.refresh() async and end(_:) async.
- [x] Verify the full Swift suite and Python tests. Update Host Telemetry docs and commit feat: integrate Mac health in the app.

## Release checks

- [ ] Verify the GitHub Actions build and UI tests.

## Manual acceptance

Check the signed build's measurements. The owner completed the [experiment on macOS 27.2](../../18-idea-mac-health.md#3-restart-the-service-on-request).

### Task 4: Manual service restart

- [x] Add failing tests for the OS and threshold gates, runner activity, identity changes, cancelled or refused authorization, recovery, timeout and audit failures.
- [x] Recheck the root service and workers after authorization. Use a single SIGTERM, verify the replacement and record both audit entries. Simulate all privileged operations in tests.
- [x] Wire confirmation and results into the bilingual card, verify layout and run the suites.
- [ ] Verify the signed app prompt separately.
