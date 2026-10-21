# Restic Backup Toggle

A small macOS menu bar controller for the `resticprofile` backup LaunchAgent.
The menu shows whether scheduled backups are enabled, lets you run a backup
immediately or pause and resume the schedule, and lists the five most recent
runs with their results and summaries.

The controller only changes the `local.resticprofile.default.backup`
LaunchAgent. Running a backup manually does not change the recurring schedule.

## Build

This app is currently built into the existing app bundle in `~/Applications`:

```sh
swiftc -parse-as-library -O -framework SwiftUI -framework AppKit \
  ResticBackupToggle.swift \
  -o "$HOME/Applications/Restic Backup Toggle.app/Contents/MacOS/ResticBackupToggle"
codesign --force --deep --sign - "$HOME/Applications/Restic Backup Toggle.app"
```

The app expects the Resticprofile LaunchAgent and configuration at their current
locations under the user's home directory, and `resticprofile` at
`/opt/homebrew/bin/resticprofile`.
