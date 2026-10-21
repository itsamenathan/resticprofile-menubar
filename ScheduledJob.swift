import Foundation
import CryptoKit

struct ScheduledJob: Identifiable {
    let label: String
    let plistURL: URL
    let executableURL: URL
    let arguments: [String]
    let directory: URL
    let configURL: URL?
    let profile: String
    let command: String
    let logURL: URL?
    let environment: [String: String]
    let disabledByDefault: Bool
    var timing = ScheduleTiming()

    var id: String { label }
    var title: String { "\(profile) · \(command)" }
    var storageKey: String {
        SHA256.hash(data: Data(label.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func read(from url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> ScheduledJob? {
        let data = try Data(contentsOf: url)
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = root["Label"] as? String,
              let argv = root["ProgramArguments"] as? [String],
              let executable = (root["Program"] as? String) ?? argv.first,
              URL(fileURLWithPath: executable).lastPathComponent == "resticprofile",
              let runIndex = argv.firstIndex(of: "run-schedule"),
              argv.indices.contains(runIndex + 1) else { return nil }
        let schedule = argv[runIndex + 1].split(separator: "@", maxSplits: 1).map(String.init)
        guard schedule.count == 2, !schedule[0].isEmpty, !schedule[1].isEmpty else { return nil }
        let directory = URL(fileURLWithPath: root["WorkingDirectory"] as? String ?? home.path, isDirectory: true)
        func resolve(_ path: String) -> URL {
            let expanded = (path as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, relativeTo: directory).standardizedFileURL
        }
        var config: String?
        for (index, arg) in argv.enumerated() where index < runIndex {
            if ["--config", "-c"].contains(arg), argv.indices.contains(index + 1) {
                config = argv[index + 1]
            } else if arg.hasPrefix("--config=") {
                config = String(arg.dropFirst("--config=".count))
            } else if arg.hasPrefix("-c=") {
                config = String(arg.dropFirst(3))
            } else if arg.hasPrefix("-c"), arg.count > 2 {
                config = String(arg.dropFirst(2))
            }
        }
        return ScheduledJob(
            label: label, plistURL: url, executableURL: resolve(executable),
            arguments: Array(argv.dropFirst()), directory: directory,
            configURL: config.map(resolve), profile: schedule[1], command: schedule[0],
            logURL: (root["StandardOutPath"] as? String).map(resolve),
            environment: root["EnvironmentVariables"] as? [String: String] ?? [:],
            disabledByDefault: root["Disabled"] as? Bool ?? false,
            timing: ScheduleTiming(plist: root)
        )
    }

    static func discover(in directory: URL) -> (jobs: [ScheduledJob], errors: [String]) {
        var jobs: [ScheduledJob] = []
        var errors: [String] = []
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for file in files.sorted(by: { $0.path < $1.path }) where file.pathExtension == "plist" {
                do {
                    if let job = try read(from: file) { jobs.append(job) }
                } catch {
                    // Unrelated malformed LaunchAgents should not hide resticprofile schedules.
                    if file.lastPathComponent.localizedCaseInsensitiveContains("resticprofile") {
                        errors.append("Could not read \(file.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }
        } catch {
            if FileManager.default.fileExists(atPath: directory.path) {
                errors.append(error.localizedDescription)
            }
        }
        return (jobs, errors)
    }
}

struct ScheduleTiming {
    var calendars: [[String: Int]] = []
    var interval: Int?
    var runAtLoad = false

    init() {}
    init(plist: [String: Any]) {
        calendars = (plist["StartCalendarInterval"] as? [[String: Int]])
            ?? (plist["StartCalendarInterval"] as? [String: Int]).map { [$0] } ?? []
        if let seconds = plist["StartInterval"] as? Int, seconds > 0 { interval = seconds }
        runAtLoad = plist["RunAtLoad"] as? Bool ?? false
    }

    func nextRun(after date: Date, calendar: Calendar = .current) -> Date? {
        calendars.flatMap { rule -> [DateComponents] in
            let ranges = ["Minute": 0...59, "Hour": 0...23, "Day": 1...31, "Weekday": 0...7, "Month": 1...12]
            guard rule.allSatisfy({ ranges[$0.key]?.contains($0.value) == true }) else { return [] }
            var parts = DateComponents()
            parts.second = 0
            parts.minute = rule["Minute"]
            parts.hour = rule["Hour"]
            parts.month = rule["Month"]
            parts.day = rule["Day"]
            parts.weekday = rule["Weekday"].map { $0 % 7 + 1 }
            // launchd treats Day and Weekday as alternatives, unlike Calendar matching.
            if parts.day != nil && parts.weekday != nil {
                var day = parts; day.weekday = nil
                var weekday = parts; weekday.day = nil
                return [day, weekday]
            }
            return [parts]
        }.compactMap {
            calendar.nextDate(after: date, matching: $0, matchingPolicy: .strict, repeatedTimePolicy: .first)
        }.min()
    }

    var intervalDescription: String? {
        guard let interval else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.maximumUnitCount = 2
        return formatter.string(from: TimeInterval(interval)).map { "Every \($0)" }
    }
}

enum Launchctl {
    struct Result {
        let code: Int32
        let output: String
    }

    static func invoke(_ arguments: [String]) throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(code: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    @discardableResult
    static func run(_ arguments: [String]) throws -> String {
        let result = try invoke(arguments)
        guard result.code == 0 else {
            throw NSError(domain: "ResticBackupToggle", code: Int(result.code), userInfo: [NSLocalizedDescriptionKey:
                result.output.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
        return result.output
    }

    static func disabledOverride(label: String, output: String) -> Bool? {
        guard let line = output.components(separatedBy: .newlines).first(where: { $0.contains("\"\(label)\"") }) else { return nil }
        if line.contains("=> disabled") || line.contains("=> true") { return true }
        if line.contains("=> enabled") || line.contains("=> false") { return false }
        return nil
    }

    static func isRunning(output: String) -> Bool {
        output.components(separatedBy: .newlines).contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("pid = ") }
    }
}
