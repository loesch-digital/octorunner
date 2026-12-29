# 0.14.0 plan: Mac health and clean-up in Host Telemetry

**Status: planned, awaiting approval to implement (2026-12-29).** Steps 1 and 2 have no external gate. Step 3 waits for one manual experiment. Step 4 waits for an owner decision.

## Why

A Mac that runs self-hosted runners stays up for weeks. After 54 days without a restart the system service `fseventsd` held 60 GB, and swap was about 50 GB. After a restart it was 9 MB, and 11 MB after 1.5 hours of builds and tests. Cancelled CI runs also left processes behind (18 `workerd` processes of a server test setup).

Why `fseventsd` grew here is unknown. A [developer report about macOS 26.7.1](https://developer.apple.com/forums/thread/849819) describes a similar case with large build trees: 2.31 GB within minutes, and about 5 MB after restarting only this service. Apple has not confirmed it as far as we know.

## What the owner wants

- Host Telemetry also shows the size of `fseventsd`, swap, and left-over processes.
- A threshold that can be set in the app (proposal: 2 GB for `fseventsd`).
- Above the threshold the app can clean up, also automatically if chosen.
- Everything in OctoRunner: no separate daemon or script elsewhere on the Mac.

## Checked on macOS 27.2

| Question | Finding | Consequence |
| --- | --- | --- |
| Which number? | Resident memory (RSS, `ps`) leaves out compressed and swapped memory. A leak that sits in swap can stay below the threshold. | Use the physical footprint, which `top` calls `MEM`. Do not use RSS for this service. |
| Can a regular user read it? | `proc_pidinfo` and `proc_pid_rusage` fail with `EPERM`, because the service belongs to root. `/usr/bin/top -l 1 -pid <pid> -stats pid,mem` works without extra rights and took 0.5 s on a busy Mac. PID, path and start time are readable directly. | Run `top` with fixed arguments and no shell. Its output is rounded text, so test the parser. |
| Swap? | `sysctlbyname("vm.swapusage")` works. | Show it for the whole Mac. It does not name a culprit. |
| Does the service come back? | Its launchd job has `KeepAlive`. | launchd should start it again. The experiment confirms it. |
| How can it be restarted? | Ending it needs root. Since macOS 14.4 `launchctl kickstart -k` is refused for critical system processes, and [Apple recommends `kill`](https://developer.apple.com/documentation/macos-release-notes/macos-14_4-release-notes). | Send SIGTERM to the verified PID. Not tried yet. |

## 1. Measure and warn

- Add a card to [Host Telemetry](17-host-telemetry.md) with the footprint of `fseventsd`, swap used and allocated, and the measurement time. A missing or unreadable value shows as unavailable.
- Sample once a minute while the app runs, also with the window closed. Follow `DiskSpaceMonitor`: one notification per episode, re-armed after recovery or a new service process. Warn after three readings in a row above the threshold. An unavailable value neither warns nor counts as recovery.
- The threshold is a setting and starts at 2 GB. Also show the warning in the app, because notifications are off by default. After the app quits there is no warning, and Settings says so.

## 2. Find and end left-over processes

The process inspector follows live parent chains, so it cannot see a process whose parent has ended. Observing jobs in memory would miss short-lived parents and forget everything when the app restarts. Use evidence that can be read at any time instead. A process is left over only if all of this is true:

- It belongs to the same user, and its parent chain ends at launchd without passing a runner.
- Its executable or working directory is inside the work folder of exactly one runner that OctoRunner manages. A name such as `workerd` proves nothing.
- That runner has no `Runner.Worker`, and this has been so for a grace period (proposal: 10 minutes).

Anything uncertain is not listed. Processes that work outside the runner folder, such as shared build daemons, are therefore missed on purpose. The GitHub runner cleans up after jobs itself, so this covers only what it misses.

The list shows name, runner, age and memory. **End…** asks first, then checks identity and all conditions again, sends SIGTERM to that single process and checks whether it is gone. The audit log records intent and result, as **Terminate…** does today. No runner has to be paused: a job that arrives meanwhile starts new processes, and the signal goes only to the old, verified one. The small PID race described in Host Telemetry remains.

## 3. Restart the service on request

**Experiment first.** The owner runs it once by hand in a maintenance window, with runners idle and no backup running:

1. Note PID and footprint. Send SIGTERM as administrator. Note whether SIP allows it, and when a new PID appears.
2. With Xcode open throughout, change files outside Xcode before, during and after the restart. Check that Xcode builds the current contents and Spotlight finds a new file.
3. If Time Machine is in use, complete a backup afterwards and check that it contains the new file.

Record the result and macOS version here. If the service does not return or a client misses changes, OctoRunner only recommends restarting the Mac. On a macOS major version without a result, it does the same.

**Then in the app:** above the threshold, **Restart service…** explains the effect and asks for an administrator password. It continues only if no runner that OctoRunner knows is running a job, and otherwise offers to try again later. Right before the signal it checks PID, start time, path and jobs again. It then measures the new process and writes intent and result to the audit log.

A job can still arrive in the last moment ([runner lifecycle](ARCHITECTURE.md#who-controls-a-runner-process)). This is accepted: no runner is stopped, and the job at most sees a short gap in file events. The confirmation says so.

## 4. Clean up automatically

One setting per action, both off by default:

- **Left-over processes:** the same checks as in step 2, without the question. Needs no extra rights.
- **`fseventsd`:** the same checks as in step 3, at most once a day. Without a password prompt this needs a privileged helper: a small root service inside the signed app bundle, registered with [`SMAppService.daemon`](https://developer.apple.com/documentation/servicemanagement/smappservice/daemon(plistname:)) and approved once by an administrator in System Settings. It accepts only calls from OctoRunner, offers only this restart, and checks the target itself.

## Questions for the owner

1. May automatic ending of left-over processes ship in 0.14.0, off by default? Recommendation: yes.
2. Is a privileged helper inside OctoRunner acceptable, although it is technically a daemon? It is the only way found to restart `fseventsd` unattended. Recommendation: ship the password version first and add the helper in a later release if the warning really recurs.
3. If the experiment is not done in time, may 0.14.0 ship without step 3? Recommendation: yes, with the advice to restart the Mac.
4. When can the experiment run, and is Time Machine used on that Mac?

## Verification

- Failing tests first, with injected samples and simulated time: parsing `top` including units and unexpected output, threshold and repeat rules, a replaced service process.
- Left-over rules: ended parent, same name elsewhere, two matching runners, reused PID, active worker, job arriving during the question. Signals in tests go only to processes the test created.
- Service restart: privileged step simulated, with cancelled password, refused signal, service not returning and active job.
- Check `top` and the password prompt in the signed app, on macOS 15 and the current release.
- Views in German and English, narrow and wide, with and without values. UI tests on CI only.
