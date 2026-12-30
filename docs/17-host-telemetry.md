# Host Telemetry

Select **Host Telemetry** in the sidebar to see available local measurements. The host cards refresh every 1, 5, or 15 seconds while open. Mac health uses a separate one-minute interval. **Refresh telemetry** takes a new measurement. Leaving the view stops its periodic measurements.

- **CPU** shows total utilization from two Mach counter readings and the detected performance and efficiency core counts. The first reading needs a second sample before utilization can be calculated. Per-type utilization requires a verified mapping of CPU indices and is unavailable here.
- **Memory** shows total physical memory, memory in use, and app, wired, and compressed memory from host-wide VM statistics. The card excludes file system caches as a RAM category. An unknown measurement appears as a dash.
- **Storage and I/O** shows available and total capacity on the user volume. Read and write throughput uses the host's available `IOBlockStorageDriver` statistics across block devices. The calculation handles new devices, missing samples, and counter resets without reporting artificial spikes. Analyze cache sizes in **Settings → Cache & Storage**.
- **GitHub API** shows the last rate-limit headers observed by Jobs for the active account, including measurement age and reset time. Switching accounts shows only the selected account's observation. Refresh Jobs to update the measurement. Host Telemetry uses no additional GitHub API requests. Older responses cannot overwrite newer observations.

Queries read system counters, device metadata, and volume capacity. They leave Documents and runner work directories untouched. An unavailable reading stays unknown.

## Mac health

While OctoRunner is running it checks Mac health every minute, including when all windows are closed. The dashboard interval and manual refresh apply to the other host readings. Quitting the app stops Mac health monitoring.

The card shows the physical footprint of the file events service (`fseventsd`), swap used and allocated across the Mac, and the sample time. The footprint comes from the rounded MEM column of `top`. The process inspector shows resident memory instead. An unavailable reading breaks a streak but cannot establish recovery.

In **Settings → Notifications → Mac health**, choose the limit in GB (default 2 GB). Three consecutive readings above it trigger a warning in Host Telemetry. With macOS notifications enabled, the app sends one alert per episode. A reading at or below the limit or a replacement service process rearms the alert. If the warning persists, consider restarting the Mac after jobs finish.

### Restarting the file events service

On macOS 27, a current measurement above the limit enables **Restart service…**. Wait for jobs to finish. Confirm the brief interruption in file events and authenticate in the macOS administrator dialog. Time Machine behavior during the interruption is untested. A job starting at the last moment could miss events.

OctoRunner remeasures the process and checks every registered runner before requesting authorization. After authorization the command checks the PID, start time to the second, root ownership and executable path again, and refuses to proceed if a runner worker or Xcode build is running. It sends SIGTERM once to that PID. OctoRunner checks for a replacement with a readable footprint and records the request and outcome in the audit log. A job or PID can still change between the checks and the signal.

On other macOS major versions or if recovery cannot be verified, consider restarting the Mac once jobs finish. The automatic cleanup setting applies only to leftover runner processes.

### Leftover runner processes

A process needs ten minutes of observations with no worker for its runner. It must run under your account, have a parent chain back to launchd without a runner, and have an executable or working directory in exactly one managed workspace. Imported runners do not authorize a signal. A failed scan, changed identity or long gap interrupts the observation period. An unobservable process or a shared build service outside the workspace may be absent.

**End…** asks for confirmation. **Automatically end leftover runner processes** is off by default. When enabled it skips confirmation only during a sustained warning with a current reading above the limit. Both paths record intent, recheck eligibility, request SIGTERM for that single process and check for exit for up to two seconds. An unconfirmed exit means the process may still be running. Review the [audit log](16-audit-log.md) for the outcome. The same small PID race as in the process inspector applies.

## Verification

Unit tests cover device deltas, device additions and removals, counter resets, missing samples, and time baselines. Other tests verify that Jobs supplies actual API headers and that account observations stay isolated. NSHostingView renders cover available and missing values in narrow and wide layouts, in German and English and Light and Dark appearances. A native UI test checks navigation, measurement cards, and refresh. [Apple's IOBlockStorageDriver statistics](https://developer.apple.com/documentation/iokit/ioblockstoragedriver_h_user-space/defines) · [Apple's system capabilities documentation](https://developer.apple.com/documentation/kernel/1387446-sysctlbyname/determining_system_capabilities)

## Per-Runner Process Inspector

Below the host cards, **Processes by Runner** lists uniquely matched `Runner.Listener` and `Runner.Worker` processes and their identifiable child processes under the same macOS user. Use the dropdown to filter by runner. PID, process name, runner, CPU, resident memory, and uptime refresh at the selected interval. **Details** opens a snapshot with the start time, parent PID, user ID, executable, and measurement time.

CPU utilization uses two cumulative libproc samples and monotonic elapsed time. The app converts Mach ticks to seconds with `mach_timebase_info`. A fully utilized core is 100%, so values can exceed 100%. A dash indicates the first sample, missing counters, a reused PID, or a counter reset. Matching excludes unreadable or missing processes, incomplete parent chains, other users' processes, and duplicate runner paths. The inspector reads process metadata without process arguments, environment variables, or runner directory scans.

**Terminate…** asks you to confirm the process, PID, runner, and effect on active jobs. The app then checks the current process tree, PID and start time, user, executable, and parent PID again. It sends only `SIGTERM` to that individual process. The app excludes its own GUI PID and system PIDs. The POSIX API can only address a PID, so a small race remains between the last identity check and the signal.

The app records the intent in the audit log before requesting termination. It then records **Process termination signal sent** or **Process termination refused or failed**. An interrupted request may leave only the intent entry. A successfully sent signal records delivery of the request. The process can still be running, and a LaunchAgent can restart it. Canceling the view stops further SwiftData access.

A `CoreSimulatorService` appears only if its actual parent chain proves the association. A service reparented to `launchd` may therefore be absent. The app reports verified processes, core counts, and VM categories. It uses public libproc and Darwin interfaces for process metadata and signals under the existing GitHub permissions.

### Technical References and Tests

- Public process metadata calls. [Apple's libproc interface](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.h)
- Cumulative user and system time from `recount_times_mach` and resident memory. [Apple XNU's `fill_taskprocinfo`](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/bsd_kern.c)
- Unit tests cover unique matches, unrelated and other users' processes, duplicate roots and PIDs, cyclic parent chains, start time verification, CPU deltas and resets, changed identity or association before SIGTERM, and cancellation.
- Native libproc and SIGTERM tests use only a dedicated process created by the test.
- NSHostingView tests cover empty and populated lists and the detail view at 680 and 1,100 points, in German and English and Light and Dark appearances. CI also runs native UI tests for navigation and the runner dropdown.

## Memory Pressure and Thermal State

The memory card shows current **Memory pressure** (Normal, Elevated, or Critical). The CPU card shows **Thermal state** (Normal, Slightly elevated, High, or Critical). Both refresh at the selected interval and on manual refresh. A failed or unknown reading replaces the prior value with **Unavailable**. Memory pressure comes from its own system reading.

The read-only sysctl `kern.memorystatus_vm_pressure_level` provides Dispatch flags **1, 2, and 4**. Missing, denied, incorrectly sized, and unknown future values remain unknown. Thermal state comes from `ProcessInfo.thermalState`, a system-wide stress level. These checks use public interfaces and require no settings changes or additional permissions. [Apple XNU's sysctl output and Dispatch mapping](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_memorystatus_notify.c) · [Apple's ProcessInfo.ThermalState documentation](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.enum)

Tests cover level mapping, independent readings, missing and unknown follow-up readings, and localized labels. NSHostingView renders cover elevated and unavailable states at 680 and 1,100 points, in German and English and Light and Dark appearances. Native CI checks both status rows. Tests simulate pressure and thermal states.
