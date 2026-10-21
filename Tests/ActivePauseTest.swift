import Foundation

@main
@MainActor
struct ActivePauseTest {
    static func main() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("ResticPauseTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let label = "com.itsamenathan.restic-pause-test.\(UUID().uuidString.lowercased())"
        let domain = "gui/\(getuid())"
        let target = "\(domain)/\(label)"
        let suite = "ResticPauseTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            _ = try? Launchctl.run(["bootout", target])
            _ = try? Launchctl.run(["enable", target])
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: directory)
        }

        @discardableResult
        func command(_ executable: String, _ args: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw NSError(domain: "ActivePauseTest", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let restic = try command("/usr/bin/which", ["restic"])
        let resticprofile = try command("/usr/bin/which", ["resticprofile"])
        let source = directory.appendingPathComponent("source", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        // A temporary random file keeps the real backup active long enough to pause it.
        let random = try FileHandle(forReadingFrom: URL(fileURLWithPath: "/dev/urandom"))
        defer { try? random.close() }
        let data = try random.read(upToCount: 32 * 1024 * 1024)!
        try data.write(to: source.appendingPathComponent("sample.bin"))
        let password = directory.appendingPathComponent("password")
        try Data("integration-only-not-a-user-secret".utf8).write(to: password)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: password.path)
        let repository = directory.appendingPathComponent("repository")
        try command(restic, ["--repo", repository.path, "--password-file", password.path, "init"])
        let config = directory.appendingPathComponent("profiles.json")
        let root: [String: Any] = ["version": "1", "pause-test": [
            "repository": repository.path, "password-file": password.path,
            "compression": "off", "limit-upload": 4096,
            "backup": ["source": [source.path], "schedule": "hourly"]
        ]]
        try JSONSerialization.data(withJSONObject: root).write(to: config)
        let log = directory.appendingPathComponent("backup.log")
        let plist = directory.appendingPathComponent("test.plist")
        let agent: [String: Any] = [
            "Label": label,
            "ProgramArguments": [resticprofile, "--no-prio", "--no-ansi", "--config", config.path, "run-schedule", "backup@pause-test"],
            "WorkingDirectory": directory.path,
            "EnvironmentVariables": ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"],
            "StandardOutPath": log.path, "StandardErrorPath": log.path,
            "StartInterval": 3, "ThrottleInterval": 1
        ]
        try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0).write(to: plist)
        let job = try ScheduledJob.read(from: plist)!
        try Launchctl.run(["bootstrap", domain, plist.path])
        try Launchctl.run(["kickstart", target])
        let status = JobStatus(job: job, defaults: defaults)
        func refresh() throws { status.refresh(disabledOutput: try Launchctl.run(["print-disabled", domain])) }
        let startDeadline = Date().addingTimeInterval(15)
        var observedRealBackup = false
        while Date() < startDeadline {
            try refresh()
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            if status.isRunning && text.contains("starting 'backup'") { observedRealBackup = true; break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard observedRealBackup else { throw NSError(domain: "ActivePauseTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Real backup did not start. \((try? String(contentsOf: log, encoding: .utf8)) ?? "")"]) }
        status.toggle()
        guard status.pausePending && status.isRunning && status.isLoaded else { throw NSError(domain: "ActivePauseTest", code: 3, userInfo: [NSLocalizedDescriptionKey: "Pause did not wait for the active run."]) }
        print("Paused a real resticprofile LaunchAgent while its backup was running; process remains active.")
        let finishDeadline = Date().addingTimeInterval(55)
        while Date() < finishDeadline && status.pausePending {
            Thread.sleep(forTimeInterval: 0.25)
            try refresh()
        }
        guard !status.pausePending && status.isPaused && !status.isLoaded,
              status.lastRuns.first?.succeeded == true else {
            throw NSError(domain: "ActivePauseTest", code: 4, userInfo: [NSLocalizedDescriptionKey: "Backup failed or graceful pause did not complete. \((try? String(contentsOf: log, encoding: .utf8)) ?? "")"])
        }
        let snapshotsText = try command(restic, ["--repo", repository.path, "--password-file", password.path, "snapshots", "--json"])
        let snapshots = try JSONSerialization.jsonObject(with: Data(snapshotsText.utf8)) as! [[String: Any]]
        guard snapshots.count == 1 else { throw NSError(domain: "ActivePauseTest", code: 5, userInfo: [NSLocalizedDescriptionKey: "Expected exactly one complete snapshot."]) }
        Thread.sleep(forTimeInterval: 4)
        try refresh()
        guard !status.isLoaded && !status.isRunning else { throw NSError(domain: "ActivePauseTest", code: 6) }
        print("PASS: backup finished with one snapshot; schedule unloaded; no subsequent interval run. Temporary job and repository cleaned up.")
    }
}
