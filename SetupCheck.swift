import Foundation

struct SetupCheck: Identifiable {
    enum Level { case passed, info, warning, failed }
    let id: String
    let level: Level
    let title: String
    let detail: String

    static func inspect(job: ScheduledJob, statusAvailable: Bool, isLoaded: Bool, isPaused: Bool, fileManager: FileManager = .default) -> [SetupCheck] {
        var checks: [SetupCheck] = []
        func readableFile(_ url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue && fileManager.isReadableFile(atPath: url.path)
        }
        checks.append(SetupCheck(id: "executable", level: fileManager.isExecutableFile(atPath: job.executableURL.path) ? .passed : .failed,
                                 title: "Resticprofile executable", detail: fileManager.isExecutableFile(atPath: job.executableURL.path)
                                    ? job.executableURL.path : "Missing or not executable: \(job.executableURL.path). Reinstall resticprofile or regenerate this LaunchAgent with the correct path."))
        var isDirectory: ObjCBool = false
        let directoryOK = fileManager.fileExists(atPath: job.directory.path, isDirectory: &isDirectory) && isDirectory.boolValue && fileManager.isReadableFile(atPath: job.directory.path)
        checks.append(SetupCheck(id: "directory", level: directoryOK ? .passed : .failed, title: "Working directory",
                                 detail: directoryOK ? job.directory.path : "Missing or unreadable: \(job.directory.path). Restore this directory or update the LaunchAgent."))
        if let config = job.configURL {
            let readable = readableFile(config)
            let lookupMatch = config.pathExtension.isEmpty && ["yaml", "yml", "toml", "json", "conf"].contains { readableFile(config.appendingPathExtension($0)) }
            checks.append(SetupCheck(id: "config", level: readable ? .passed : lookupMatch ? .info : .failed, title: "Configuration file",
                                     detail: readable ? "Readable: \(config.path). Configuration syntax and included files are not checked."
                                        : lookupMatch ? "\(config.path) uses extension lookup; a matching config file exists."
                                        : "Missing or unreadable: \(config.path). Restore the file or regenerate this schedule using the correct configuration."))
        } else {
            checks.append(SetupCheck(id: "config", level: .info, title: "Configuration lookup", detail: "No explicit --config path. Resticprofile will use its default lookup from \(job.directory.path)."))
        }
        let plistReadable = readableFile(job.plistURL)
        checks.append(SetupCheck(id: "plist", level: plistReadable ? .passed : .failed, title: "LaunchAgent file",
                                 detail: plistReadable ? job.plistURL.path : "The LaunchAgent file is no longer readable. Restore or regenerate the schedule, then rescan."))
        checks.append(SetupCheck(id: "launchd", level: !statusAvailable ? .failed : isPaused || isLoaded ? .passed : .warning,
                                 title: "Schedule state", detail: !statusAvailable ? "Unable to read launchd status. Rescan and check the job's displayed error."
                                    : isPaused ? "Intentionally paused. Resume when you want future runs."
                                    : isLoaded ? "Enabled and loaded in your login session."
                                    : "Enabled but not loaded. Pause and resume this job to load it, or regenerate the schedule with resticprofile."))
        if let log = job.logURL {
            let exists = fileManager.fileExists(atPath: log.path)
            let readable = fileManager.isReadableFile(atPath: log.path)
            checks.append(SetupCheck(id: "log", level: !exists ? .info : readable ? .passed : .warning, title: "Scheduled run log",
                                     detail: !exists ? "No log yet at \(log.path). This is normal before the first run."
                                        : readable ? log.path : "The log exists but is unreadable: \(log.path). Check its permissions."))
        }
        return checks
    }
}
