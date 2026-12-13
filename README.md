# Restic Backup Toggle

A native macOS menu bar app for existing `resticprofile` schedules. Each job has
its own pause/resume control, run-now action, recent history, and links to its
configuration and logs. Backup and maintenance commands such as `forget` appear
separately, with their profile and command names.

## Requirements

- macOS 14 or later and Xcode with Swift 6 to build. Command Line Tools alone do
  not include the SwiftUI macro implementation required by the app.
- `resticprofile` schedules installed as user LaunchAgents in
  `~/Library/LaunchAgents`.

The app reads each LaunchAgent's executable, arguments, working directory,
environment, and log path. It supports different executable locations and
multiple configuration files without a hardcoded username or Homebrew path.
System LaunchDaemons and schedules belonging to other users are outside its scope.

## Use

Select a job in the panel's sidebar to run its command, pause or resume its schedule,
or view its five most recent runs. The latest run expands automatically; click any
activity row to show or hide its statistics. A manual run leaves the recurring schedule's state alone.
Resticprofile and restic retain responsibility for repository and profile locking.

Each job shows its next calendar run in the Mac's current time zone. Calendar
rules come from the LaunchAgent, including multiple times and weekdays. Jobs
using `StartInterval` show their interval instead of an estimated deadline because
launchd owns that timer. Sleep, running jobs, and unloaded schedules can affect
actual execution. Paused and unloaded schedules are labeled accordingly.

Expanded backup runs show files processed, total data processed, duration, data
added, and data stored when those values are present in the log. Failed runs show
the relevant error lines, with the full log still available. A red warning badge
in the menu bar and sidebar identifies jobs whose latest run failed; the badge
clears after that job succeeds.

Open the gear menu and choose Settings to enable launch at login or failure
notifications. Both are optional. Launch at login uses macOS Login Items and
shows an approval link if macOS requires it. Notifications request permission
only when enabled, report new failures while the app is running, and omit log
contents. Clicking a failure notification opens a details window focused on that job and run,
clearing any configuration filter that would hide it. If the run or job is no longer
available, the app explains this and shows current details.
Existing history does not trigger alerts on first launch; observed
runs are remembered to avoid duplicates after rescans and restarts.

Pausing disables the job and unloads it from launchd. If a scheduled run is active,
the app waits for it to finish before unloading the job. The menu shows
"Pausing after current run" during this wait. Quit waits for pending pauses to
finish. Keep the app running until a pending pause completes; a force quit or
crash can leave the job loaded until the app opens again. Pending pauses are
saved and completed on restart. A manually started run also continues when its
schedule is paused.

The menu bar uses a native backup-drive glyph that adapts to light and dark menu
bars. A small activity mark appears while a job runs. An amber pause circle indicates all jobs are paused;
an amber drive with a pause mark indicates some jobs are paused. Pause states take
priority over running animations. A question mark indicates unavailable state.
A red exclamation mark takes priority when a job's latest run failed. Finder and
Login Items use a matching mint-and-graphite app icon, generated at every required
resolution during the build.
An enabled but unloaded job is identified in its status badge; pause and resume it to
load the schedule again.

The settings button at the bottom right contains configuration filtering and Quit.
"Choose configuration file" filters the discovered jobs to those that explicitly
reference that file. "Show all configurations" clears the filter. Choosing a file
does not create or edit schedules. To add a new schedule, configure it with
`resticprofile` first, then choose "Rescan schedules". Jobs using resticprofile's
implicit config lookup show their working directory instead of guessing a file.

The Configuration card stays visible below recent activity. Its folder button
reveals the config in Finder; its options menu opens the file or reveals the
LaunchAgent. Relative config and log paths resolve
against the LaunchAgent's working directory.

History comes from each job's scheduled log, plus its latest manual run. Maintenance
runs may show only their outcome when restic does not emit backup statistics.
Manual logs and summaries are private to the current user under
`~/Library/Application Support/ResticBackupToggle/jobs/`. The app uses each
LaunchAgent's environment for manual runs and does not copy credentials into
preferences or run summaries.

The gear menu's Check setup action checks each job's executable, working directory,
configuration file, LaunchAgent file, loaded state, and log readability. It explains
missing files and unloaded schedules and treats intentional pauses as healthy.
It does not execute backup commands or validate configuration syntax, credentials,
repository connectivity, or included files.

## Build and install

```sh
make build
open "build/Restic Backup Toggle.app"
```

Quit any older copy before opening the new one. To copy the built app into
`~/Applications`, run `make install`. Builds use ad-hoc code signing for local use.

## Tests

```sh
make test
```

The tests use temporary LaunchAgents and a simulated launchctl client. They cover
discovery, relative config paths, multiple commands, per-job history, missing
disabled overrides, graceful pause, cancellation, and failed-resume rollback.
They do not change real schedules or run restic commands.

`make test-integration` additionally tests pausing an active, real resticprofile
backup. It requires `restic` and `resticprofile` on PATH and an active GUI login.
It creates a temporary local repository, a 32 MiB random source file, and a uniquely
named LaunchAgent. It checks that pausing preserves the current run, produces a
complete snapshot, unloads the schedule, and prevents the next interval run.
It removes the temporary job and files on exit. Existing backup jobs are untouched.

`make test-native-ui` creates a temporary native status item and checks the actual
`NSStatusBarButton` image after model changes for enabled, partial pause, full
pause, and resume. It uses isolated fixture files and preferences, without
installing or changing any real schedules. The menu bar icon is one composed
AppKit image so macOS cannot discard an accessory glyph from a SwiftUI label.
