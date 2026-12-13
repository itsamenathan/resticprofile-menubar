import AppKit
import ServiceManagement
import UserNotifications
import SwiftUI

@MainActor
final class AppPreferences: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var notificationsEnabled: Bool
    @Published private(set) var notificationStatus = "Off"
    @Published private(set) var loginEnabled = false
    @Published private(set) var loginNeedsApproval = false
    @Published private(set) var isRequestingNotifications = false
    @Published var settingsError: String?
    var onOpenFailure: ((String, TimeInterval) -> Void)?
    private var pendingFailure: (jobID: String, timestamp: TimeInterval)?
    private let defaults: UserDefaults
    private var isAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        notificationsEnabled = defaults.bool(forKey: "failureNotifications")
        super.init()
        if isAppBundle { UNUserNotificationCenter.current().delegate = self }
        refreshLogin()
    }

    func refreshLogin() {
        guard isAppBundle else { return }
        let status = SMAppService.mainApp.status
        loginEnabled = status == .enabled || status == .requiresApproval
        loginNeedsApproval = status == .requiresApproval
    }

    func setLoginEnabled(_ enabled: Bool) {
        settingsError = nil
        guard isAppBundle else { settingsError = "Open the installed app to change login settings."; return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { settingsError = "Could not change launch at login: \(error.localizedDescription)" }
        refreshLogin()
    }

    func setNotificationsEnabled(_ enabled: Bool) async {
        settingsError = nil
        if !enabled {
            notificationsEnabled = false
            defaults.set(false, forKey: "failureNotifications")
            notificationStatus = "Off"
            return
        }
        guard isAppBundle else { settingsError = "Open the installed app to enable notifications."; return }
        isRequestingNotifications = true
        defer { isRequestingNotifications = false }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            notificationsEnabled = granted
            defaults.set(granted, forKey: "failureNotifications")
            if !granted { settingsError = "Notifications are blocked. Allow Restic Backup Toggle in System Settings → Notifications." }
        } catch { settingsError = "Could not enable notifications: \(error.localizedDescription)" }
        await refreshNotifications()
    }

    func refreshNotifications() async {
        guard isAppBundle else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: notificationStatus = notificationsEnabled ? "On" : "Off"
        case .denied: notificationStatus = "Blocked in System Settings"
        case .notDetermined: notificationStatus = "Off"
        @unknown default: notificationStatus = "Unavailable"
        }
    }

    func notifyFailure(job: ScheduledJob, run: BackupRunRecord) {
        guard notificationsEnabled, isAppBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = "Restic job failed"
        content.body = "\(job.profile) · \(job.command) failed. Open Restic for run details and logs."
        content.sound = .default
        content.userInfo = ["jobID": job.label, "runTimestamp": run.date.timeIntervalSince1970]
        let request = UNNotificationRequest(identifier: "\(job.storageKey)-\(run.date.timeIntervalSince1970)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor [weak self] in
                self?.settingsError = "A failure notification could not be delivered. Check notification permissions in System Settings."
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if response.actionIdentifier != UNNotificationDismissActionIdentifier,
           let jobID = info["jobID"] as? String, let timestamp = info["runTimestamp"] as? Double {
            Task { @MainActor [weak self] in self?.receiveFailure(jobID: jobID, timestamp: timestamp) }
        }
        completionHandler()
    }

    func receiveFailure(jobID: String, timestamp: TimeInterval) {
        pendingFailure = (jobID, timestamp)
        deliverPendingFailure()
    }

    func deliverPendingFailure() {
        guard let pendingFailure, let onOpenFailure else { return }
        self.pendingFailure = nil
        onOpenFailure(pendingFailure.jobID, pendingFailure.timestamp)
    }

    func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }
    func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
    }
}

/// A persisted timestamp per job prevents startup history and rescan duplicates from alerting.
struct FailureTracker {
    let defaults: UserDefaults

    func newFailures(jobID: String, runs: [BackupRunRecord]) -> [BackupRunRecord] {
        let key = "observedRun.\(jobID)"
        guard let newest = runs.map(\.date).max() else {
            if defaults.object(forKey: key) == nil { defaults.set(Date().timeIntervalSince1970, forKey: key) }
            return []
        }
        guard let previous = defaults.object(forKey: key) as? Double else {
            defaults.set(newest.timeIntervalSince1970, forKey: key)
            return []
        }
        if newest.timeIntervalSince1970 > previous { defaults.set(newest.timeIntervalSince1970, forKey: key) }
        return runs.filter { !$0.succeeded && $0.date.timeIntervalSince1970 > previous }
    }
}
