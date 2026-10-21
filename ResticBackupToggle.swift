import AppKit
import SwiftUI

struct BackupRunRecord: Codable, Identifiable {
    let date: Date
    let succeeded: Bool
    let stats: [String]

    var id: String {
        "\(date.timeIntervalSince1970)-\(succeeded)-\(stats.last ?? "")"
    }

    var displayDate: String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    var displayStats: [String] {
        stats.map { line in
            if line.hasPrefix("processed ") {
                let parts = line.split(separator: " ")
                if parts.count >= 7, let count = Int(parts[1]) {
                    let files = NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal)
                    let size = "\(parts[3]) \(parts[4])"
                    let duration = String(parts[6])
                    return "\(files) files · \(size) · \(duration)"
                }
            }
            if line.hasPrefix("Added to the repository:") {
                let pattern = #"(\d+(?:\.\d+)?)\s+([KMGT]iB)"#
                let range = NSRange(line.startIndex..., in: line)
                let matches = (try? NSRegularExpression(pattern: pattern).matches(in: line, range: range)) ?? []
                if matches.count >= 2,
                   let firstValue = Range(matches[0].range, in: line),
                   let secondValue = Range(matches[1].range, in: line) {
                    return "\(line[firstValue]) added · \(line[secondValue]) stored"
                }
            }
            if line.hasPrefix("Files:") {
                let pattern = #"Files:\s+([\d,]+) new,\s+([\d,]+) changed,\s+([\d,]+) unmodified"#
                if let match = line.range(of: pattern, options: .regularExpression) {
                    return String(line[match]).replacingOccurrences(of: ", ", with: " · ")
                        .replacingOccurrences(of: " unmodified", with: " unchanged")
                }
            }
            if line.hasPrefix("snapshot ") {
                let id = line.split(separator: " ").dropFirst().first ?? ""
                return "Snapshot \(id)"
            }
            return line
        }
    }
}

@MainActor
final class BackupStatus: ObservableObject {
    @Published var isPaused = true
    @Published var message = "Checking backup status…"
    @Published var errorMessage: String?
    @Published var isRunningBackup = false
    @Published var isAnotherBackupRunning = false
    @Published var lastBackups: [BackupRunRecord] = []

    private let label = "local.resticprofile.default.backup"
    private let domain: String
    private let plist = "/Users/nwarner/Library/LaunchAgents/local.resticprofile.default.backup.agent.plist"
    private let configDirectory = URL(fileURLWithPath: "/Users/nwarner/.config/resticprofile", isDirectory: true)
    private let scheduledLog = URL(fileURLWithPath: "/Users/nwarner/.config/resticprofile/local.resticprofile.default.backup.log")
    private let resticprofile = URL(fileURLWithPath: "/opt/homebrew/bin/resticprofile")
    private var refreshTimer: Timer?
    private var backupProcess: Process?
    private var scheduledRuns: [BackupRunRecord] = []
    private var scheduledLogDate: Date?

    private var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ResticBackupToggle", isDirectory: true)
    }

    private var savedRunRecord: URL {
        supportDirectory.appendingPathComponent("last-run.json")
    }

    init() {
        domain = "gui/\(getuid())"
        refresh()
        refreshBackupHistory(force: true)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
                self?.refreshBackupHistory()
            }
        }
    }

    func refresh() {
        isAnotherBackupRunning = isResticprofileRunning() && !isRunningBackup
        do {
            let output = try runLaunchctl(["print-disabled", domain])
            let stateLine = output.components(separatedBy: .newlines).first {
                $0.contains("\"\(label)\"")
            }
            guard let stateLine else {
                errorMessage = "Could not find the backup job state."
                message = "Status unavailable"
                return
            }
            isPaused = stateLine.contains("=> disabled")
            message = isPaused ? "Backups are paused" : "Backups are enabled"
            errorMessage = nil
        } catch {
            message = "Status unavailable"
            errorMessage = error.localizedDescription
        }
    }

    func runBackupNow() {
        guard !isRunningBackup else { return }
        guard !isResticprofileRunning() else {
            errorMessage = "A Resticprofile task is already running. Try again when it finishes."
            return
        }

        do {
            let environment = try backupEnvironment()
            try FileManager.default.createDirectory(
                at: supportDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let outputURL = supportDirectory.appendingPathComponent("latest-backup.log")
            FileManager.default.createFile(
                atPath: outputURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
            let output = try FileHandle(forWritingTo: outputURL)

            let process = Process()
            process.executableURL = resticprofile
            process.arguments = [
                "--no-prio", "--no-ansi", "--command-output", "console",
                "--config", "work.yaml", "run-schedule", "backup@default"
            ]
            process.currentDirectoryURL = configDirectory
            process.environment = environment
            process.standardOutput = output
            process.standardError = output

            errorMessage = nil
            isRunningBackup = true
            process.terminationHandler = { [weak self] finished in
                try? output.close()
                Task { @MainActor in
                    guard let self else { return }
                    let date = Date()
                    let summary = Self.readBackupStats(from: outputURL)
                    let record = BackupRunRecord(
                        date: date,
                        succeeded: finished.terminationStatus == 0,
                        stats: summary.isEmpty
                            ? [finished.terminationStatus == 0 ? "Completed; summary unavailable." : "See the backup log for details."]
                            : summary
                    )
                    self.save(record)
                    self.backupProcess = nil
                    self.isRunningBackup = false
                    if finished.terminationStatus == 0 {
                        self.errorMessage = nil
                    } else {
                        self.errorMessage = "Backup failed (exit code \(finished.terminationStatus)). See the backup log for details."
                    }
                    self.refreshBackupHistory(force: true)
                }
            }
            try process.run()
            backupProcess = process
        } catch {
            isRunningBackup = false
            errorMessage = error.localizedDescription
        }
    }

    private func backupEnvironment() throws -> [String: String] {
        let data = try Data(contentsOf: URL(fileURLWithPath: plist))
        let propertyList = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let root = propertyList as? [String: Any],
              let variables = root["EnvironmentVariables"] as? [String: String] else {
            throw NSError(domain: "ResticBackupToggle", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not read the backup job environment."])
        }
        var environment = ProcessInfo.processInfo.environment
        for key in ["PATH", "RESTIC_PASSWORD", "RESTICPROFILE_SCHEDULE_ID"] {
            if let value = variables[key] { environment[key] = value }
        }
        return environment
    }

    private func isResticprofileRunning() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", "resticprofile"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func refreshBackupHistory(force: Bool = false) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: scheduledLog.path)
        let logDate = attributes?[.modificationDate] as? Date
        if force || logDate != scheduledLogDate {
            scheduledLogDate = logDate
            scheduledRuns = Self.readBackupHistory(from: scheduledLog)
        }

        let manual = (try? Data(contentsOf: savedRunRecord)).flatMap { try? JSONDecoder().decode(BackupRunRecord.self, from: $0) }
        var history = scheduledRuns
        if let manual, !history.contains(where: { abs($0.date.timeIntervalSince(manual.date)) < 1 }) {
            history.append(manual)
        }
        lastBackups = Array(history.sorted { $0.date > $1.date }.prefix(5))
    }

    private static func readBackupStats(from url: URL) -> [String] {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let lines = contents.components(separatedBy: .newlines)
        guard let snapshotIndex = lines.lastIndex(where: {
            $0.range(of: "^snapshot [0-9a-fA-F]+ saved$", options: .regularExpression) != nil
        }) else { return [] }

        let preceding = lines[..<snapshotIndex]
        var result: [String] = []
        if let processed = preceding.last(where: { $0.hasPrefix("processed ") }) {
            result.append(processed.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let added = preceding.last(where: { $0.hasPrefix("Added to the repository:") }) {
            result.append(added.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let files = preceding.last(where: { $0.hasPrefix("Files:") }) {
            result.append(files.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        result.append(lines[snapshotIndex].trimmingCharacters(in: .whitespacesAndNewlines))
        return result
    }

    private static func readBackupHistory(from url: URL) -> [BackupRunRecord] {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var history: [BackupRunRecord] = []
        var startDate: Date?
        var stats: [String] = []

        for line in contents.components(separatedBy: .newlines) {
            if line.contains("profile 'default': starting 'backup'") {
                startDate = parseLogDate(from: line)
                stats = []
                continue
            }

            guard startDate != nil else { continue }
            if line.hasPrefix("processed ") || line.hasPrefix("Added to the repository:") || line.hasPrefix("Files:") || line.range(of: #"^snapshot [0-9a-fA-F]+ saved$"#, options: .regularExpression) != nil {
                stats.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
            }

            if line.contains("profile 'default': finished 'backup'") {
                history.append(BackupRunRecord(
                    date: parseLogDate(from: line) ?? startDate!,
                    succeeded: true,
                    stats: stats.isEmpty ? ["Completed; summary unavailable."] : stats
                ))
                startDate = nil
                stats = []
            } else if line.contains("backup on profile 'default': exit status") {
                let status = line.range(of: #"exit status \d+"#, options: .regularExpression).map { String(line[$0]) } ?? "Backup failed"
                history.append(BackupRunRecord(
                    date: parseLogDate(from: line) ?? startDate!,
                    succeeded: false,
                    stats: [status]
                ))
                startDate = nil
                stats = []
            }
        }
        return history
    }

    private static func parseLogDate(from line: String) -> Date? {
        guard let timestampRange = line.range(of: #"^\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2}"#, options: .regularExpression) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
        return formatter.date(from: String(line[timestampRange]))
    }

    private func save(_ record: BackupRunRecord) {
        do {
            try FileManager.default.createDirectory(
                at: supportDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let data = try JSONEncoder().encode(record)
            try data.write(to: savedRunRecord, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: savedRunRecord.path)
        } catch {
            errorMessage = "Could not save the last-run summary."
        }
    }

    func toggle() {
        errorMessage = nil
        do {
            if isPaused {
                _ = try runLaunchctl(["enable", "\(domain)/\(label)"])
                do {
                    _ = try runLaunchctl(["bootstrap", domain, plist])
                } catch {
                    _ = try? runLaunchctl(["disable", "\(domain)/\(label)"])
                    throw error
                }
            } else {
                _ = try runLaunchctl(["disable", "\(domain)/\(label)"])
                // bootout also stops a backup that is already running.
                _ = try? runLaunchctl(["bootout", "\(domain)/\(label)"])
            }
            refresh()
        } catch {
            errorMessage = error.localizedDescription
            refresh()
        }
    }

    private func runLaunchctl(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        let stdout = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "ResticBackupToggle", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: detail.isEmpty ? "launchctl failed." : detail])
        }
        return stdout
    }
}

@main
struct ResticBackupToggleApp: App {
    @StateObject private var status = BackupStatus()

    var body: some Scene {
        MenuBarExtra {
            Label(status.isRunningBackup || status.isAnotherBackupRunning ? "Backup running…" : status.message,
                  systemImage: status.isPaused ? "pause.circle" : "checkmark.circle")
            if let error = status.errorMessage {
                Text(error).foregroundStyle(.red)
            }
            Divider()
            if let latestBackup = status.lastBackups.first {
                Menu {
                    ForEach(status.lastBackups) { backup in
                        Menu {
                            Text("\(backup.succeeded ? "Completed" : "Failed") · \(backup.displayDate)")
                            Divider()
                            ForEach(backup.displayStats, id: \.self) { stat in
                                Text(stat)
                            }
                        } label: {
                            Label {
                                Text("\(backup.succeeded ? "Completed" : "Failed") · \(backup.displayDate)")
                            } icon: {
                                Image(systemName: backup.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(backup.succeeded ? .green : .red)
                            }
                        }
                    }
                } label: {
                    Label {
                        Text("Last backup · \(latestBackup.displayDate)")
                    } icon: {
                        Image(systemName: latestBackup.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(latestBackup.succeeded ? .green : .red)
                    }
                }
            } else {
                Label("Last backup · No history found", systemImage: "questionmark.circle")
            }
            Divider()
            Button(status.isRunningBackup || status.isAnotherBackupRunning ? "Backup running…" : "Run backup now") {
                status.runBackupNow()
            }
            .disabled(status.isRunningBackup || status.isAnotherBackupRunning)
            Button(status.isPaused ? "Resume backups" : "Pause backups") {
                status.toggle()
            }
            Divider()
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        } label: {
            ResticMenuIcon(isPaused: status.isPaused)
                .help(status.isPaused ? "Restic backups paused" : "Restic backups enabled")
        }
        .menuBarExtraStyle(.menu)
        .onChange(of: status.errorMessage) { _, error in
            if let error {
                NSLog("Restic Backup Toggle: %@", error)
            }
        }
    }
}


struct ResticMenuIcon: View {
    let isPaused: Bool

    var body: some View {
        Image(nsImage: Self.makeImage(isPaused: isPaused))
            .renderingMode(.original)
            .frame(width: 22, height: 22)
            .help(isPaused ? "Restic backups paused" : "Restic backups enabled")
    }

    private static func makeImage(isPaused: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { _ in
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }

            let slate = NSColor(calibratedRed: 0x59 / 255, green: 0x65 / 255, blue: 0x7f / 255, alpha: 1)
            let state = isPaused
                ? NSColor(calibratedRed: 0.95, green: 0.23, blue: 0.25, alpha: 1)
                : NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.35, alpha: 1)

            slate.setFill()
            NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 20, height: 20)).fill()

            let letter = NSBezierPath()
            letter.move(to: NSPoint(x: 6.2, y: 5))
            letter.line(to: NSPoint(x: 6.2, y: 17))
            letter.line(to: NSPoint(x: 10.2, y: 17))
            letter.curve(to: NSPoint(x: 10.2, y: 12), controlPoint1: NSPoint(x: 14, y: 17), controlPoint2: NSPoint(x: 14, y: 12))
            letter.line(to: NSPoint(x: 6.2, y: 12))
            letter.move(to: NSPoint(x: 9.8, y: 12))
            letter.line(to: NSPoint(x: 15.5, y: 5))
            letter.lineWidth = 2.25
            letter.lineCapStyle = .round
            letter.lineJoinStyle = .round
            NSColor.white.setStroke()
            letter.stroke()

            let badge = NSBezierPath(ovalIn: NSRect(x: 14.7, y: 14.7, width: 7, height: 7))
            state.setFill()
            badge.fill()
            NSColor.white.setStroke()
            badge.lineWidth = 1.2
            badge.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }
}
