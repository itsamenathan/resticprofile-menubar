import Foundation

@MainActor
@main
struct RegressionTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func writePlist(_ name: String, _ root: [String: Any]) throws -> URL {
            let url = directory.appendingPathComponent(name)
            try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0).write(to: url)
            return url
        }
        let root: [String: Any] = [
            "Label": "test.resticprofile.offsite.backup",
            "ProgramArguments": ["/usr/local/bin/resticprofile", "--config", "configs/work machine.yaml", "run-schedule", "backup@offsite"],
            "WorkingDirectory": directory.path,
            "StandardOutPath": "logs/backup.log",
            "EnvironmentVariables": ["PATH": "/custom/bin", "CUSTOM_OPTION": "test"],
        ]
        let plist = try writePlist("backup.plist", root)
        let job = try ScheduledJob.read(from: plist)!
        assert(job.profile == "offsite" && job.command == "backup")
        assert(job.executableURL.path == "/usr/local/bin/resticprofile")
        assert(job.configURL?.path == directory.appendingPathComponent("configs/work machine.yaml").path)
        assert(job.logURL?.path == directory.appendingPathComponent("logs/backup.log").path)
        assert(job.environment["CUSTOM_OPTION"] == "test")

        var maintenance = root
        maintenance["Label"] = "test.maintenance"
        maintenance["ProgramArguments"] = ["/another/bin/resticprofile", "--config=/tmp/other.toml", "run-schedule", "forget@maintenance"]
        let maintenanceURL = try writePlist("maintenance.plist", maintenance)
        let maintenanceJob = try ScheduledJob.read(from: maintenanceURL)!
        assert(maintenanceJob.command == "forget" && maintenanceJob.profile == "maintenance")
        assert(maintenanceJob.configURL?.path == "/tmp/other.toml")
        var unrelated = root
        unrelated["ProgramArguments"] = ["/bin/echo", "run-schedule", "backup@default"]
        _ = try writePlist("unrelated.plist", unrelated)
        let discovery = ScheduledJob.discover(in: directory)
        assert(discovery.jobs.count == 2 && discovery.errors.isEmpty)
        assert(job.storageKey != maintenanceJob.storageKey)

        assert(Launchctl.disabledOverride(label: job.label, output: "") == nil)
        assert(Launchctl.disabledOverride(label: job.label, output: "\"\(job.label)\" => false") == false)
        assert(Launchctl.disabledOverride(label: job.label, output: "\"\(job.label)\" => disabled") == true)

        let suite = "ResticBackupToggle-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var disabled = false
        var loaded = true
        var running = true
        var calls: [[String]] = []
        var bootstrapFails = false
        let status = JobStatus(job: job, defaults: defaults) { args in
            calls.append(args)
            switch args[0] {
            case "print-disabled":
                return Launchctl.Result(code: 0, output: "\"\(job.label)\" => \(disabled ? "true" : "false")")
            case "print":
                return Launchctl.Result(code: loaded ? 0 : 113, output: running ? "\tpid = 123\n" : "\tstate = not running\n")
            case "disable": disabled = true
            case "enable": disabled = false
            case "bootout":
                assert(!running, "Pausing must never bootout a running job")
                loaded = false
            case "bootstrap":
                if bootstrapFails { return Launchctl.Result(code: 5, output: "test bootstrap failure") }
                loaded = true
            default: preconditionFailure("Unexpected command")
            }
            return Launchctl.Result(code: 0, output: "")
        }
        status.refresh(disabledOutput: "")
        assert(status.statusAvailable && !status.isPaused && status.isRunning)
        status.toggle()
        assert(disabled && loaded && status.pausePending)
        assert(!calls.contains { $0[0] == "bootout" })
        assert(defaults.bool(forKey: "pendingPause.\(job.label)"))
        // A second click cancels the pending pause without restarting the running job.
        status.toggle()
        assert(!disabled && loaded && !status.pausePending)
        assert(!calls.contains { $0[0] == "bootstrap" })
        status.toggle()
        running = false
        status.refresh(disabledOutput: "\"\(job.label)\" => true")
        assert(status.isPaused && !loaded && !status.pausePending)
        assert(!defaults.bool(forKey: "pendingPause.\(job.label)"))
        status.toggle()
        assert(!disabled && loaded && !status.isPaused)
        // A failed resume restores the disabled override and leaves an actionable error.
        status.toggle()
        bootstrapFails = true
        status.toggle()
        assert(disabled && !loaded && status.errorMessage == "test bootstrap failure")
        // A restart resumes an interrupted deferred pause without stopping the run.
        defaults.set(true, forKey: "pendingPause.\(job.label)")
        var restartRunning = true
        var restartBootouts = 0
        let restarted = JobStatus(job: job, defaults: defaults) { args in
            if args[0] == "print" {
                return Launchctl.Result(code: 0, output: restartRunning ? "pid = 456\n" : "state = not running\n")
            }
            if args[0] == "bootout" { restartBootouts += 1 }
            return Launchctl.Result(code: 0, output: "")
        }
        restarted.refresh(disabledOutput: "\"\(job.label)\" => true")
        assert(restarted.pausePending && restartBootouts == 0)
        restartRunning = false
        restarted.refresh(disabledOutput: "\"\(job.label)\" => true")
        assert(!restarted.pausePending && restartBootouts == 1)

        let log = directory.appendingPathComponent("history.log")
        try """
        2026/10/21 10:00:00 profile 'offsite': starting 'backup'
        processed 10 files, 1.0 MiB in 0:01
        snapshot abcd1234 saved
        2026/10/21 10:00:01 profile 'offsite': finished 'backup'
        2026/10/21 11:00:00 profile 'maintenance': starting 'forget'
        2026/10/21 11:00:01 forget on profile 'maintenance': exit status 1
        2026/10/21 12:00:00 profile 'offsite': starting 'backup'
        2026/10/21 12:00:01 backup on profile 'offsite': exit status 3
        """.write(to: log, atomically: true, encoding: .utf8)
        let history = BackupHistory.readBackupHistory(from: log, profile: "offsite", command: "backup")
        assert(history.count == 2 && history[0].succeeded && !history[1].succeeded)
        assert(history[0].stats.last == "snapshot abcd1234 saved")
        let forgetHistory = BackupHistory.readBackupHistory(from: log, profile: "maintenance", command: "forget")
        assert(forgetHistory.count == 1 && !forgetHistory[0].succeeded)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let iso = ISO8601DateFormatter()
        func date(_ value: String) -> Date { iso.date(from: value)! }
        let now = date("2026-10-21T10:15:30Z")
        let daily = ScheduleTiming(plist: ["StartCalendarInterval": ["Hour": 11, "Minute": 0]])
        assert(daily.nextRun(after: now, calendar: calendar) == date("2026-10-21T11:00:00Z"))
        assert(daily.nextRun(after: date("2026-10-21T11:00:00Z"), calendar: calendar) == date("2026-10-22T11:00:00Z"))
        let wildcard = ScheduleTiming(plist: ["StartCalendarInterval": [String: Int]()])
        assert(wildcard.nextRun(after: now, calendar: calendar) == date("2026-10-21T10:16:00Z"))
        for sunday in [0, 7] {
            let weekly = ScheduleTiming(plist: ["StartCalendarInterval": ["Weekday": sunday, "Hour": 9, "Minute": 0]])
            assert(weekly.nextRun(after: now, calendar: calendar) == date("2026-10-25T09:00:00Z"))
        }
        let alternative = ScheduleTiming(plist: ["StartCalendarInterval": ["Day": 1, "Weekday": 4, "Hour": 8, "Minute": 0]])
        assert(alternative.nextRun(after: now, calendar: calendar) == date("2026-10-22T08:00:00Z"), "Day and weekday must use OR semantics")
        let multiple = ScheduleTiming(plist: ["StartCalendarInterval": [["Hour": 17, "Minute": 0], ["Hour": 12, "Minute": 30]]])
        assert(multiple.nextRun(after: now, calendar: calendar) == date("2026-10-21T12:30:00Z"))
        let invalid = ScheduleTiming(plist: ["StartCalendarInterval": ["Hour": 28]])
        assert(invalid.nextRun(after: now, calendar: calendar) == nil)
        let interval = ScheduleTiming(plist: ["StartInterval": 1800])
        assert(interval.nextRun(after: now, calendar: calendar) == nil && interval.intervalDescription != nil)
        let leapDay = ScheduleTiming(plist: ["StartCalendarInterval": ["Month": 2, "Day": 29, "Hour": 12, "Minute": 0]])
        assert(leapDay.nextRun(after: now, calendar: calendar) == date("2028-02-29T12:00:00Z"))
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        assert(daily.nextRun(after: now, calendar: calendar) == date("2026-10-21T17:00:00Z"))

        let detailed = BackupRunRecord(date: now, succeeded: true, stats: [
            "processed 1491163 files, 81.982 GiB in 4:19",
            "Added to the repository: 450.508 MiB (119.177 MiB stored)", "snapshot abcd saved"
        ])
        assert(detailed.metrics.count == 5)
        assert(detailed.metrics.first(where: { $0.label == "Duration" })?.value == "4:19")
        assert(detailed.metrics.first(where: { $0.label == "Added" })?.value == "450.508 MiB")
        let legacy = "{\"date\":0,\"succeeded\":true,\"stats\":[]}"
        let decodedLegacy = try JSONDecoder().decode(BackupRunRecord.self, from: Data(legacy.utf8))
        assert(decodedLegacy.errorDetail == nil)
        let failureLog = directory.appendingPathComponent("failure.log")
        try """
        2026/10/21 13:00:00 profile 'offsite': starting 'backup'
        Fatal: unable to open repository: permission denied
        2026/10/21 13:00:01 ERROR backup on profile 'offsite': exit status 1
        """.write(to: failureLog, atomically: true, encoding: .utf8)
        let failureRun = BackupHistory.readBackupHistory(from: failureLog, profile: "offsite", command: "backup").first!
        assert(failureRun.errorDetail?.contains("permission denied") == true)
        assert(BackupHistory.readError(from: failureLog)?.contains("permission denied") == true)
        let tracker = FailureTracker(defaults: defaults)
        assert(tracker.newFailures(jobID: "alerts", runs: [failureRun]).isEmpty, "Startup history must not notify")
        let newFailure = BackupRunRecord(date: failureRun.date.addingTimeInterval(60), succeeded: false, stats: ["exit status 1"])
        assert(tracker.newFailures(jobID: "alerts", runs: [newFailure, failureRun]).count == 1)
        assert(tracker.newFailures(jobID: "alerts", runs: [newFailure, failureRun]).isEmpty, "Refreshes must not repeat alerts")
        assert(tracker.newFailures(jobID: "empty", runs: []).isEmpty)
        let firstNewFailure = BackupRunRecord(date: Date().addingTimeInterval(2), succeeded: false, stats: [])
        assert(tracker.newFailures(jobID: "empty", runs: [firstNewFailure]).count == 1)
        status.lastRuns = [newFailure]
        assert(status.hasFailure)
        status.lastRuns = [detailed, newFailure]
        assert(!status.hasFailure)
        assert(ResticMenuIcon.State.resolve(jobCount: 2, pausedCount: 1, hasFailure: false, hasUnknownStatus: false, isRunning: true) == .mixed,
               "A running job must not hide a paused schedule")
        assert(ResticMenuIcon.State.resolve(jobCount: 2, pausedCount: 2, hasFailure: false, hasUnknownStatus: false, isRunning: true) == .paused)
        assert(ResticMenuIcon.State.resolve(jobCount: 2, pausedCount: 1, hasFailure: true, hasUnknownStatus: false, isRunning: false) == .failed)
        let checks = SetupCheck.inspect(job: job, statusAvailable: true, isLoaded: false, isPaused: false)
        assert(checks.first(where: { $0.id == "executable" })?.level == .failed)
        assert(checks.first(where: { $0.id == "config" })?.level == .failed)
        assert(checks.first(where: { $0.id == "launchd" })?.level == .warning)
        let pausedChecks = SetupCheck.inspect(job: job, statusAvailable: true, isLoaded: false, isPaused: true)
        assert(pausedChecks.first(where: { $0.id == "launchd" })?.level == .passed, "An intentionally paused job is healthy")
        let preferences = AppPreferences(defaults: defaults)
        var routed: [(String, TimeInterval)] = []
        preferences.receiveFailure(jobID: job.id, timestamp: 123)
        preferences.onOpenFailure = { routed.append(($0, $1)) }
        preferences.deliverPendingFailure()
        assert(routed.count == 1 && routed[0].0 == job.id && routed[0].1 == 123)
        preferences.deliverPendingFailure()
        assert(routed.count == 1, "A queued click must only route once")
        preferences.receiveFailure(jobID: maintenanceJob.id, timestamp: 456)
        assert(routed.count == 2 && routed[1].0 == maintenanceJob.id)
        print("Passed discovery, config resolution, launchctl state, graceful pause, resume rollback, and per-job history tests.")
        print("Passed calendar, time zone, structured metrics, error context, legacy history, and failure notification deduplication tests.")
        print("Passed pause icon priority, setup diagnostics, and notification click routing tests.")
        if CommandLine.arguments.contains("--live-discovery") {
            let launchAgents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
            let live = ScheduledJob.discover(in: launchAgents)
            assert(live.errors.isEmpty)
            let disabledOutput = try Launchctl.run(["print-disabled", "gui/\(getuid())"])
            for job in live.jobs {
                let status = JobStatus(job: job)
                // Do not complete persisted pause intents during a read-only smoke test.
                guard !status.pausePending else { continue }
                status.refresh(disabledOutput: disabledOutput)
                assert(status.statusAvailable, "Could not read live job status")
                print("Discovered \(job.title): \(status.message); config: \(job.configURL?.path ?? "implicit")")
            }
        }
    }
}
