import AppKit
import SwiftUI
import Combine

@MainActor
final class JobStatus: ObservableObject, Identifiable {
    let job: ScheduledJob
    nonisolated let id: String
    @Published var isPaused = false
    @Published var isLoaded = false
    @Published var isRunning = false
    @Published var pausePending = false
    @Published var errorMessage: String?
    @Published var lastRuns: [BackupRunRecord] = []
    @Published var statusAvailable = false
    @Published private(set) var nextScheduledRun: Date?
    private var timingCheckedAt: Date?
    var hasFailure: Bool { lastRuns.first?.succeeded == false }
    var nextRunDescription: String {
        guard statusAvailable else { return "Next run unavailable" }
        if pausePending || isPaused { return "Future runs paused" }
        guard isLoaded else { return "Schedule not loaded" }
        if let nextScheduledRun {
            let prefix = job.timing.interval == nil ? "Next" : "Next calendar run"
            return "\(prefix) · \(nextScheduledRun.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))"
        }
        return job.timing.intervalDescription ?? (job.timing.runAtLoad ? "Runs when loaded or at login" : "No timed schedule")
    }

    private var manualProcess: Process?
    private var scheduledRuns: [BackupRunRecord] = []
    private var logDate: Date?
    private let launchctl: ([String]) throws -> Launchctl.Result
    private let defaults: UserDefaults
    private let supportDirectory: URL
    private let domain = "gui/\(getuid())"
    private var target: String { "\(domain)/\(job.label)" }
    private var pendingKey: String { "pendingPause.\(job.label)" }
    private var savedRun: URL { supportDirectory.appendingPathComponent("last-run.json") }
    var manualLog: URL { supportDirectory.appendingPathComponent("latest-run.log") }
    var message: String {
        if !statusAvailable { return "Status unavailable" }
        if pausePending { return "Pausing after current run…" }
        if isRunning { return isPaused ? "Running · schedule paused" : "Running…" }
        if isPaused { return "Schedule paused" }
        return isLoaded ? "Schedule enabled" : "Schedule not loaded"
    }

    init(job: ScheduledJob, defaults: UserDefaults = .standard, launchctl: @escaping ([String]) throws -> Launchctl.Result = Launchctl.invoke) {
        self.job = job
        self.id = job.id
        self.launchctl = launchctl
        self.defaults = defaults
        self.supportDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ResticBackupToggle/jobs/\(job.storageKey)", isDirectory: true)
        pausePending = defaults.bool(forKey: "pendingPause.\(job.label)")
    }

    func refresh(disabledOutput: String?) {
        guard let disabledOutput else { statusAvailable = false; return }
        do {
            let state = try launchctl(["print", target])
            // launchctl returns 113 when a service is absent from the domain.
            guard state.code == 0 || state.code == 113 else {
                throw NSError(domain: "ResticBackupToggle", code: Int(state.code), userInfo: [NSLocalizedDescriptionKey: "Could not read the scheduled job state (launchctl \(state.code))."])
            }
            isLoaded = state.code == 0
            let scheduledRunActive = isLoaded && Launchctl.isRunning(output: state.output)
            isRunning = manualProcess != nil || scheduledRunActive
            isPaused = Launchctl.disabledOverride(label: job.label, output: disabledOutput) ?? job.disabledByDefault
            statusAvailable = true
            if pausePending && !scheduledRunActive {
                if isLoaded { try runLaunchctl(["bootout", target]) }
                isLoaded = false
                pausePending = false
                defaults.removeObject(forKey: pendingKey)
            }
        } catch {
            statusAvailable = false
            errorMessage = error.localizedDescription
        }
        refreshHistory()
        let now = Date()
        if timingCheckedAt == nil || now.timeIntervalSince(timingCheckedAt!) > 60 || nextScheduledRun.map({ $0 <= now }) == true {
            nextScheduledRun = job.timing.nextRun(after: now)
            timingCheckedAt = now
        }
    }

    @discardableResult
    private func runLaunchctl(_ arguments: [String]) throws -> String {
        let result = try launchctl(arguments)
        guard result.code == 0 else {
            throw NSError(domain: "ResticBackupToggle", code: Int(result.code), userInfo: [NSLocalizedDescriptionKey: result.output.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
        return result.output
    }

    func toggle() {
        errorMessage = nil
        do {
            if isPaused {
                try runLaunchctl(["enable", target])
                if !isLoaded {
                    do { try runLaunchctl(["bootstrap", domain, job.plistURL.path]) }
                    catch {
                        _ = try? runLaunchctl(["disable", target])
                        throw error
                    }
                }
                pausePending = false
                defaults.removeObject(forKey: pendingKey)
            } else {
                try runLaunchctl(["disable", target])
                // Keep a running launchd job loaded until it exits. bootout would kill it.
                // Persist intent before unloading so an interrupted pause can be resumed.
                pausePending = true
                defaults.set(true, forKey: pendingKey)
            }
            refresh(disabledOutput: try runLaunchctl(["print-disabled", domain]))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func runNow() {
        refresh(disabledOutput: try? runLaunchctl(["print-disabled", domain]))
        guard statusAvailable, !isRunning, !pausePending else { return }
        errorMessage = nil
        do {
            try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: manualLog.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw NSError(domain: "ResticBackupToggle", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not create the run log."])
            }
            let output = try FileHandle(forWritingTo: manualLog)
            let process = Process()
            process.executableURL = job.executableURL
            process.arguments = ["--command-output", "console"] + job.arguments
            process.currentDirectoryURL = job.directory
            // Preserve the schedule's complete environment, including password-file,
            // cloud credentials, and PATH settings. Never persist it in app settings.
            process.environment = ProcessInfo.processInfo.environment.merging(job.environment) { _, schedule in schedule }
            process.standardOutput = output
            process.standardError = output
            let log = manualLog
            process.terminationHandler = { [weak self] finished in
                try? output.close()
                Task { @MainActor in
                    guard let self else { return }
                    let stats = BackupHistory.readBackupStats(from: log)
                    let succeeded = finished.terminationStatus == 0
                    self.save(BackupRunRecord(date: Date(), succeeded: succeeded, stats: stats.isEmpty
                        ? [succeeded ? "Completed; summary unavailable." : "Exit code \(finished.terminationStatus). See the run log for details."] : stats,
                        errorDetail: succeeded ? nil : BackupHistory.readError(from: log)))
                    self.manualProcess = nil
                    self.isRunning = false
                    self.refreshHistory(force: true)
                }
            }
            do { try process.run() }
            catch { try? output.close(); throw error }
            manualProcess = process
            isRunning = true
        } catch { errorMessage = error.localizedDescription }
    }

    private func refreshHistory(force: Bool = false) {
        if let log = job.logURL {
            let date = (try? FileManager.default.attributesOfItem(atPath: log.path))?[.modificationDate] as? Date
            if force || date != logDate {
                logDate = date
                scheduledRuns = BackupHistory.readBackupHistory(from: log, profile: job.profile, command: job.command)
            }
        }
        let manual = (try? Data(contentsOf: savedRun)).flatMap { try? JSONDecoder().decode(BackupRunRecord.self, from: $0) }
        var history = scheduledRuns
        if let manual, !history.contains(where: { abs($0.date.timeIntervalSince(manual.date)) < 1 }) { history.append(manual) }
        lastRuns = Array(history.sorted { $0.date > $1.date }.prefix(5))
    }

    private func save(_ record: BackupRunRecord) {
        do {
            try JSONEncoder().encode(record).write(to: savedRun, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: savedRun.path)
        } catch { errorMessage = "Could not save the last-run summary." }
    }

}

@MainActor
final class ScheduleStore: ObservableObject {
    let preferences: AppPreferences
    private let failureTracker: FailureTracker
    private let defaults: UserDefaults
    @Published var jobs: [JobStatus] = []
    @Published var notice: String?
    @Published var errorMessage: String?
    @Published var selectedConfig: URL?
    @Published var terminationRequested = false
    @Published var selectedJobID: String?
    @Published var focusedRunTimestamp: TimeInterval?
    @Published var failureFocusRevision = 0
    private var timer: Timer?
    private var subscriptions: [AnyCancellable] = []
    private let directory: URL

    var visibleJobs: [JobStatus] {
        guard let selectedConfig else { return jobs }
        return jobs.filter { $0.job.configURL?.resolvingSymlinksInPath() == selectedConfig.resolvingSymlinksInPath() }
    }
    var hasPendingPause: Bool { jobs.contains { $0.pausePending } }
    var hasRunningJobs: Bool { jobs.contains { $0.isRunning } }
    var hasFailures: Bool { jobs.contains { $0.hasFailure } }
    var allPaused: Bool { !jobs.isEmpty && jobs.allSatisfy { $0.isPaused && $0.statusAvailable } }
    var pauseCount: Int { jobs.filter { $0.isPaused || $0.pausePending }.count }

    func focusFailure(jobID: String, timestamp: TimeInterval) {
        showAll()
        rescan()
        selectedJobID = jobID
        focusedRunTimestamp = timestamp
        failureFocusRevision += 1
        if let job = jobs.first(where: { $0.id == jobID }) {
            if !job.lastRuns.contains(where: { abs($0.date.timeIntervalSince1970 - timestamp) < 1 }) {
                notice = "That run is no longer in recent history. Showing the job's current details."
            }
        } else { notice = "That scheduled job is no longer available. Showing existing jobs." }
    }
    var summary: String {
        if jobs.isEmpty { return "No scheduled jobs found" }
        let paused = jobs.filter { $0.isPaused }.count
        let running = jobs.filter { $0.isRunning }.count
        let failures = jobs.filter { $0.hasFailure }.count
        return "\(jobs.count) jobs · \(paused) paused" + (running > 0 ? " · \(running) running" : "") + (failures > 0 ? " · \(failures) failed" : "")
    }

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents", isDirectory: true), defaults: UserDefaults = .standard, automaticallyRefresh: Bool = true) {
        self.directory = directory
        self.defaults = defaults
        preferences = AppPreferences(defaults: defaults)
        failureTracker = FailureTracker(defaults: defaults)
        if let path = defaults.string(forKey: "selectedConfig") { selectedConfig = URL(fileURLWithPath: path) }
        rescan()
        if automaticallyRefresh {
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    func rescan() {
        let discovery = ScheduledJob.discover(in: directory)
        var updated: [JobStatus] = []
        for job in discovery.jobs {
            // Preserve in-flight processes and pending pauses during a rescan.
            if let existing = jobs.first(where: { $0.id == job.id }), existing.isRunning || existing.pausePending {
                updated.append(existing)
            } else { updated.append(JobStatus(job: job, defaults: defaults)) }
        }
        for active in jobs where !updated.contains(where: { $0.id == active.id }) && (active.isRunning || active.pausePending) { updated.append(active) }
        jobs = updated.sorted { $0.job.title.localizedStandardCompare($1.job.title) == .orderedAscending }
        subscriptions = jobs.map { job in job.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() } }
        errorMessage = discovery.errors.isEmpty ? nil : discovery.errors.joined(separator: "\n")
        refresh()
    }

    func refresh() {
        do {
            let disabled = try Launchctl.run(["print-disabled", "gui/\(getuid())"])
            jobs.forEach {
                $0.refresh(disabledOutput: disabled)
                for failure in failureTracker.newFailures(jobID: $0.id, runs: $0.lastRuns) {
                    preferences.notifyFailure(job: $0.job, run: failure)
                }
            }
            if terminationRequested && !hasPendingPause { NSApp.reply(toApplicationShouldTerminate: true) }
        } catch {
            errorMessage = error.localizedDescription
            jobs.forEach { $0.refresh(disabledOutput: nil) }
        }
    }

    func chooseConfig() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose a resticprofile configuration"
        panel.message = "Show existing LaunchAgent schedules that reference this file. This does not create schedules."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectedConfig = url.standardizedFileURL
        defaults.set(selectedConfig?.path, forKey: "selectedConfig")
        rescan()
        notice = visibleJobs.isEmpty ? "No existing schedules reference this file. Create schedules with resticprofile, then rescan." : nil
    }

    func showAll() {
        selectedConfig = nil
        notice = nil
        defaults.removeObject(forKey: "selectedConfig")
    }
}
