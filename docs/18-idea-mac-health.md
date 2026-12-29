# 0.14.0 plan: Mac health and clean-up in Host Telemetry

**Status: planned, awaiting approval to implement (2026-12-29).** The first milestone is measurement and notification. Each clean-up action has its own acceptance criteria below.

## Why

A Mac that runs self-hosted runners stays up for weeks. After 54 days without a restart the system service `fseventsd` held 60 GB, and swap was about 50 GB. After a restart it was 9 MB, and 11 MB after 1.5 hours of builds and tests. Cancelled CI runs also left processes behind (18 `workerd` processes of a server test setup).

Why `fseventsd` grew is unknown. Many build files and left-over processes that watch folders are a guess.

## What the owner wants

- Host Telemetry also shows the size of `fseventsd`, swap, and left-over processes.
- A threshold that can be set in the app (proposal: 2 GB for `fseventsd`).
- Above the threshold the app can clean up.
- Everything in OctoRunner: no separate daemon or script elsewhere on the Mac.

## Feasibility checks on macOS 27.2

| Question | Observation | Decision |
| --- | --- | --- |
| Can a regular user measure the service? | The service is `com.apple.fseventsd`, owned by root. The existing runner inspector filters by user. Even outside the development sandbox, direct `proc_pidinfo` calls for BSD, task and combined information failed with `EPERM`. Swift Foundation's `Process` running `/bin/ps` returned 3,712 KiB RSS three times for the same service PID. | Verify this route in the signed app. Keep the runner inspector's ownership checks intact. |
| Can the app measure swap? | A Swift probe using `sysctlbyname("vm.swapusage")` returned about 7 GiB used out of 8 GiB allocated outside the development sandbox. | Show host-wide swap separately. It cannot identify which process caused the usage. |
| Does the service restart? | The launchd job has `KeepAlive` enabled. Signal 0 failed with `EPERM` and sudo required a password. A build was running. The service stayed up throughout the probe. | Verify a real restart in a maintenance window before offering it in the app. |
| Do clients recover? | Spotlight indexing was enabled and found Xcode. Time Machine had no destination configured. | The effect on Xcode, Spotlight and Time Machine is still open. |

## 1. Complete the restart experiment

Use a test Mac with an approved maintenance window, administrator access, a disposable Xcode project and a working Time Machine destination. Keep runners stopped. Wait for builds and backups to finish. Run this manually, outside CI.

1. Establish a baseline with a working incremental build, a Spotlight search for a unique test file and a restore from a completed backup. Record the service PID, start time, RSS, swap and event stream position.
2. With Xcode and a file event observer open, create, edit, rename and delete different files before, during and after one authorized service restart. Record the time until a new PID appears and measurements resume. Compare delivered changes and rescan flags with the actual directory contents. [Apple's FSEvents guide](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/UsingtheFSEventsFramework/UsingtheFSEventsFramework.html)
3. Check that Xcode sees external edits and builds the expected result without manual intervention. Check that Spotlight finds the new names and drops deleted names. Complete an incremental backup and restore the test folder to another location. Compare names and contents.
4. Record results per supported macOS version tested. A failed relaunch, missed change, incorrect restore or missing evidence keeps the restart action disabled on that version. Repeat under elevated RSS before claiming a memory benefit.

## 2. Measure and warn

- Extend [Host Telemetry](17-host-telemetry.md) in TelemetryKit and AppShellFeature. Show resident memory for the system service, swap used and allocated, and the last measurement time. Where the source is missing, denied, ambiguous or malformed, show an unavailable value and reset the warning streak.
- Use a fixed executable and arguments without a shell. Match the root-owned system executable, discard unrelated rows and avoid collecting arguments or environments. Check the cost of polling on a busy host. Verify the signed app on macOS 15 and the current release.
- Store a configurable threshold in app preferences. Start at 2 GB (2,000,000,000 bytes). While the main app runs, sample once a minute even when the view is closed. Propose one notification after three consecutive readings above the threshold for the same process. Re-arm after recovery or a new process identity. Opening the view or refreshing rapidly must not accelerate the warning.
- Keep the existing background monitor observation-only. Explain in Settings when warnings run. Show the warning in the app if notification access is unavailable.

## 3. Identify left-over processes

Track verified descendants of OctoRunner's own runners during a job, including jobs that end by cancellation. Retain the runner, job, PID, precise start time, user and executable in memory. After job end and a grace period, show surviving candidates with their age and RSS. Re-parenting can preserve a previously observed association. A name such as `workerd` alone proves nothing.

Exclude shared services, processes with uncertain ownership and processes first seen after losing their parent chain from clean-up. Discard stale associations on PID reuse, identity changes or app restart. Require confirmation for each eligible process initially. A high service RSS alone never authorizes ending a runner process.

## 4. Gate clean-up on runner safety

The [runner lifecycle](ARCHITECTURE.md#who-controls-a-runner-process) permits a job to arrive between an idle check and a signal. Before enabling clean-up, demonstrate that new assignments can be prevented for the entire operation.

1. Block new starts and restarts, including recovery and LaunchAgents. Wait for idle runners to stop accepting work and verify that no worker is active. If any runner is busy, external and active, unreachable or of uncertain status, defer the action. Never interrupt a job to enter maintenance.
2. Recheck the threshold, process identity and runner state after any confirmation and immediately before acting. Send only SIGTERM to an individually verified left-over process. For the system service, require a successful experiment and explicit administrator confirmation. Verify exit or replacement and take a fresh measurement.
3. Record intent before acting and the outcome, refusal or failure in the [audit log](16-audit-log.md). Restore only the runners paused for this operation. Test cancellation, timeout, app interruption and failed recovery. Keep clean-up disabled wherever exclusive idle time cannot be guaranteed.

## Modes and release decision

- **Notify only** is the default for 0.14.0. Measurement, warnings and candidate display can ship independently of clean-up.
- **Ask** becomes available per action once its safety checks pass. Confirm the affected processes, runner interruption and expected effect. Cancelling discards the request.
- **Clean up automatically** stays off by default. Require separate owner approval for unattended actions. An unattended service restart would need a narrowly scoped, signed helper bundled in OctoRunner, approved in System Settings, with authenticated callers and a single fixed operation. Decide on that helper after evaluating the manual restart.

## Verification before release

- Write failing tests first for measurement parsing, denied access, stale samples, process replacement, threshold boundaries and repeat notifications. Use simulated time and injected samples.
- Cover cancelled jobs, re-parenting, PID reuse, unrelated processes with the same name, a job arriving during confirmation, loss of runner state, duplicate requests and incomplete audit entries. Simulate privileged actions and runner control in tests.
- Render German and English views with available and unavailable values in narrow and wide layouts. Run native UI tests on CI only. Record the manual experiment results here before enabling service restart.
