# Mac Health 0.14.0 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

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

- [ ] Add Tests/OctoRunnerKitTests/MacHealthTests.swift checking top units, malformed output, identity replacement, equality, unknown samples and recovery.
- [ ] Run swift test --package-path Packages/OctoRunnerKit --no-parallel --filter MacHealthTests and verify missing APIs.
- [ ] Create Sources/TelemetryKit/MacHealth/ with SystemMacHealthSampler.sample() async -> MacHealthSample and FootprintWarning.observe(_:threshold:) -> Bool. Use fixed top arguments, vm.swapusage, and three high samples.
- [ ] Repeat the filtered test and expect zero failures. Commit feat: measure Mac health.

### Task 2: Verified runner leftovers

- [ ] Add Tests/OctoRunnerKitTests/LeftoverProcessTests.swift covering ambiguity, identity changes, missing metadata, new jobs, grace and SIGTERM.
- [ ] Run swift test --package-path Packages/OctoRunnerKit --no-parallel --filter LeftoverProcessTests and verify missing APIs.
- [ ] Create Sources/TelemetryKit/Processes/LeftoverProcessMonitor.swift and supporting evidence reader. Expose snapshot(targets:) and terminate(_:targets:) with fresh checks, ten minutes of observation and bounded exit verification.
- [ ] Repeat the filtered test and expect zero failures. Commit feat: verify runner leftovers.

### Task 3: App lifetime, preferences, audit and controls

- [ ] Add Tests/OctoRunnerKitTests/MacHealthMonitorTests.swift for opt-in defaults, warning delivery, audit failures and bilingual layout.
- [ ] Run swift test --package-path Packages/OctoRunnerKit --no-parallel --filter MacHealthMonitorTests and verify missing monitor.
- [ ] Connect Sources/AppShellFeature/MacHealthMonitor.swift to AppServices, App/OctoRunnerApp.swift, MainShellView, Telemetry/HostTelemetryDashboardView and Settings/AlertsSettingsTab. Refresh every minute, audit before and after each request and use the same path for automatic mode. Expose MacHealthMonitor.refresh() async and end(_:) async.
- [ ] Verify the full Swift suite, Python tests and CI. Update Host Telemetry docs and commit feat: integrate Mac health in the app.

## Manual acceptance

Check the signed build's measurements. Guide the owner one step at a time through the experiment in the spec. Record the outcome before implementing step 3 of the spec.
