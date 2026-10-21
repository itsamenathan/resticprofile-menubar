import AppKit
import SwiftUI

private enum PanelStyle {
    static let background = Color(red: 0.10, green: 0.12, blue: 0.14)
    static let sidebar = Color(red: 0.08, green: 0.10, blue: 0.12)
    static let surface = Color.white.opacity(0.045)
    static let accent = Color(red: 0.49, green: 0.86, blue: 0.72)
    static let muted = Color.white.opacity(0.52)
}

struct BackupPanel: View {
    @ObservedObject var store: ScheduleStore
    @State private var showingSettings = false
    @State private var showingSetup = false

    init(store: ScheduleStore, showingSettings: Bool = false, showingSetup: Bool = false) {
        self.store = store
        _showingSettings = State(initialValue: showingSettings)
        _showingSetup = State(initialValue: showingSetup)
    }

    private var selected: JobStatus? {
        store.visibleJobs.first(where: { $0.id == store.selectedJobID }) ?? store.visibleJobs.first
    }

    var body: some View {
        Group {
            if showingSettings {
                AppSettingsView(preferences: store.preferences) { showingSettings = false }
            } else if showingSetup {
                SetupCheckView(store: store) { showingSetup = false }
            } else {
                dashboard
            }
        }
        .frame(width: 700, height: 640)
        .background(PanelStyle.background)
        .preferredColorScheme(.dark)
        .tint(PanelStyle.accent)
        .onChange(of: store.failureFocusRevision) { _, _ in showingSetup = false; showingSettings = false }
    }

    private func focusedRunID(for status: JobStatus) -> String? {
        guard let timestamp = store.focusedRunTimestamp else { return nil }
        return status.lastRuns.first(where: { abs($0.date.timeIntervalSince1970 - timestamp) < 1 })?.id
    }

    private var dashboard: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: ResticBrand.symbol)
                    .font(.system(size: 23)).foregroundStyle(PanelStyle.accent)
                    .frame(width: 42, height: 42).background(PanelStyle.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Restic").font(.system(size: 22, weight: .semibold, design: .rounded))
                    Text("Scheduled jobs").font(.system(size: 12)).foregroundStyle(PanelStyle.muted)
                }
                Spacer()
                Text(store.summary).font(.system(size: 11, weight: .medium)).foregroundStyle(PanelStyle.muted)
                Button { store.rescan() } label: { Image(systemName: "arrow.clockwise").frame(width: 28, height: 28) }
                    .buttonStyle(.plain).help("Rescan schedules").accessibilityLabel("Rescan schedules")
            }
            .padding(.horizontal, 22).padding(.vertical, 18)
            Divider().overlay(.white.opacity(0.06))
            HStack(spacing: 0) {
                sidebar
                Rectangle().fill(.white.opacity(0.07)).frame(width: 1)
                if let selected {
                    JobDetail(status: selected, focusedRunID: focusedRunID(for: selected))
                        .id("\(selected.id)-\(store.failureFocusRevision)")
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "externaldrive.badge.questionmark").font(.system(size: 32)).foregroundStyle(PanelStyle.muted)
                        Text("No scheduled jobs").font(.headline)
                        Text("Create a schedule with resticprofile, then rescan to see it here.")
                            .foregroundStyle(PanelStyle.muted).multilineTextAlignment(.center)
                        Button("Rescan schedules") { store.rescan() }.tint(PanelStyle.accent)
                    }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider().overlay(.white.opacity(0.06))
            if let error = store.errorMessage { banner(error, icon: "exclamationmark.triangle", color: .orange) }
            if let notice = store.notice { banner(notice, icon: "info.circle", color: PanelStyle.accent) }
            if store.terminationRequested { banner("Will quit when pending pauses finish.", icon: "clock", color: .orange) }
            HStack {
                Image(systemName: "checkmark.shield").foregroundStyle(PanelStyle.accent)
                Text("Pausing lets the current run finish.").foregroundStyle(PanelStyle.muted)
                Spacer()
                Menu {
                    Button("Check setup…") { store.rescan(); showingSetup = true }
                    Button("Settings…") { showingSettings = true }
                    Divider()
                    Button("Choose configuration file…") { store.chooseConfig() }
                    if store.selectedConfig != nil { Button("Show all configurations") { store.showAll() } }
                    Button("Open LaunchAgents folder") {
                        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents"))
                    }
                    Divider()
                    Button(store.hasPendingPause ? "Quit after pending pauses finish" : "Quit Restic") { NSApp.terminate(nil) }
                } label: { Image(systemName: "gearshape").frame(width: 24, height: 24) }
                .menuStyle(.borderlessButton).fixedSize().help("Settings and quit")
            }
            .font(.system(size: 11)).padding(.horizontal, 20).padding(.vertical, 10)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("PROFILES").font(.system(size: 10, weight: .semibold)).tracking(1.4)
                Spacer()
                Text("\(store.visibleJobs.count)").font(.system(size: 10, design: .monospaced))
            }.foregroundStyle(PanelStyle.muted).padding(.horizontal, 10)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(store.visibleJobs) { status in
                        JobSidebarRow(status: status, selected: selected?.id == status.id) {
                            store.selectedJobID = status.id
                            store.focusedRunTimestamp = nil
                        }
                    }
                }
            }
            if let config = store.selectedConfig {
                VStack(alignment: .leading, spacing: 6) {
                    Label(config.lastPathComponent, systemImage: "line.3.horizontal.decrease.circle").lineLimit(1).help(config.path)
                    Button("Clear filter") { store.showAll() }.buttonStyle(.plain).foregroundStyle(PanelStyle.accent)
                }.font(.system(size: 11)).foregroundStyle(PanelStyle.muted).padding(10)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 20)
        .frame(width: 184).background(PanelStyle.sidebar)
    }

    private func banner(_ text: String, icon: String, color: Color) -> some View {
        Label(text, systemImage: icon).font(.system(size: 11)).foregroundStyle(color)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(color.opacity(0.08))
    }
}

private struct JobSidebarRow: View {
    @ObservedObject var status: JobStatus
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: status.hasFailure ? "exclamationmark.circle.fill" : "circle.fill")
                    .font(.system(size: status.hasFailure ? 9 : 6))
                    .foregroundStyle(status.hasFailure ? .red : status.statusAvailable ? (status.isPaused ? Color.orange : PanelStyle.accent) : .gray)
                    .frame(width: 6, height: 6).padding(.top, 5)
                VStack(alignment: .leading, spacing: 5) {
                    Text(status.job.profile).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(status.job.command).font(.system(size: 11, design: .monospaced)).foregroundStyle(PanelStyle.muted)
                    if status.isRunning { Text("Running…").font(.system(size: 10)).foregroundStyle(PanelStyle.accent) }
                    else if status.hasFailure { Text("Last run failed").font(.system(size: 10)).foregroundStyle(.red) }
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(PanelStyle.accent).padding(.top, 4) }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? PanelStyle.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("\(status.job.title), \(status.message)")
    }
}

private struct JobDetail: View {
    @ObservedObject var status: JobStatus
    @State private var expandedRun: String?

    init(status: JobStatus, focusedRunID: String? = nil) {
        self.status = status
        _expandedRun = State(initialValue: focusedRunID)
    }

    var body: some View {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(status.job.command == "backup" ? "BACKUP" : "MAINTENANCE · \(status.job.command.uppercased())")
                                .font(.system(size: 10, weight: .semibold)).tracking(1.4).foregroundStyle(PanelStyle.muted)
                            Text(status.job.profile).font(.system(size: 29, weight: .medium, design: .rounded)).textSelection(.enabled)
                        }
                        Spacer()
                        Label(!status.statusAvailable ? "Unavailable" : status.pausePending ? "Pausing" : status.isRunning ? "Running" : status.isPaused ? "Paused" : status.isLoaded ? "Enabled" : "Not loaded",
                              systemImage: status.isPaused ? "pause.circle.fill" : "circle.fill")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(status.isPaused ? Color.orange : PanelStyle.accent)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background((status.isPaused ? Color.orange : PanelStyle.accent).opacity(0.10), in: Capsule())
                    }
                    if status.pausePending { Text("The current run will finish before the schedule pauses.").font(.system(size: 11)).foregroundStyle(.orange) }
                    if !status.statusAvailable { Label("Status unavailable", systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(.orange) }
                    if let error = status.errorMessage { Text(error).font(.system(size: 11)).foregroundStyle(.orange).textSelection(.enabled) }
                    Label(status.nextRunDescription, systemImage: "clock")
                        .font(.system(size: 11)).foregroundStyle(PanelStyle.muted)
                        .help("Calendar times use the Mac's current time zone. Missed calendar runs may run after wake. " + (status.job.timing.intervalDescription.map { "Also scheduled: \($0). Exact interval timing is managed by launchd." } ?? ""))
                }
                HStack(spacing: 10) {
                    Button { status.runNow() } label: {
                        Label(status.isRunning ? "Running…" : "Run \(status.job.command)", systemImage: "play.fill")
                            .frame(maxWidth: .infinity).padding(.vertical, 5)
                    }.buttonStyle(PanelActionStyle(primary: true))
                        .disabled(status.isRunning || status.pausePending || !status.statusAvailable)
                    Button { status.toggle() } label: {
                        Label(status.isPaused ? "Resume" : "Pause", systemImage: status.isPaused ? "play.circle" : "pause")
                            .frame(minWidth: 82).padding(.vertical, 5)
                    }.buttonStyle(PanelActionStyle(primary: false)).disabled(!status.statusAvailable)
                }.font(.system(size: 12, weight: .semibold)).controlSize(.large)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Recent activity").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if let log = status.job.logURL {
                            Button("View log ↗") { NSWorkspace.shared.open(log) }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(PanelStyle.muted)
                        }
                    }
                    if status.lastRuns.isEmpty {
                        Label("Runs will appear here once a job completes.", systemImage: "clock")
                            .font(.system(size: 12)).foregroundStyle(PanelStyle.muted).padding(.vertical, 24).frame(maxWidth: .infinity)
                    } else {
                        ScrollView {
                          VStack(spacing: 0) {
                            ForEach(status.lastRuns) { run in
                                activity(run)
                                if run.id != status.lastRuns.last?.id { Divider().overlay(.white.opacity(0.04)).padding(.leading, 38) }
                            }
                          }.background(PanelStyle.surface, in: RoundedRectangle(cornerRadius: 12))
                        }.clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }.frame(maxHeight: .infinity, alignment: .top)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Configuration").font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 10) {
                        Image(systemName: "doc.text").font(.system(size: 18)).foregroundStyle(PanelStyle.muted)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(status.job.configURL?.lastPathComponent ?? "Default config lookup").font(.system(size: 12, weight: .medium))
                            Text((status.job.configURL?.deletingLastPathComponent() ?? status.job.directory).path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                                .font(.system(size: 10, design: .monospaced)).foregroundStyle(PanelStyle.muted).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        Button {
                            if let config = status.job.configURL { NSWorkspace.shared.activateFileViewerSelecting([config]) }
                            else { NSWorkspace.shared.open(status.job.directory) }
                        } label: { Image(systemName: "folder").frame(width: 26, height: 26) }
                        .buttonStyle(.plain).help("Reveal configuration in Finder").accessibilityLabel("Reveal configuration in Finder")
                        Menu {
                            if let config = status.job.configURL { Button("Open configuration") { NSWorkspace.shared.open(config) } }
                            Button("Reveal LaunchAgent") { NSWorkspace.shared.activateFileViewerSelecting([status.job.plistURL]) }
                            Button("Open manual run log") { NSWorkspace.shared.open(status.manualLog) }
                                .disabled(!FileManager.default.fileExists(atPath: status.manualLog.path))
                        } label: { Image(systemName: "ellipsis").frame(width: 20, height: 26) }
                        .menuStyle(.borderlessButton).fixedSize().help("Configuration and logs")
                    }.padding(12).background(PanelStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                }
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: status.lastRuns.first?.id) { _, _ in expandedRun = nil }
    }

    private func activity(_ run: BackupRunRecord) -> some View {
        let expanded = expandedRun == run.id || (expandedRun == nil && run.id == status.lastRuns.first?.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expandedRun = expanded ? "" : run.id }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: run.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(run.succeeded ? PanelStyle.accent : Color(red: 0.98, green: 0.53, blue: 0.49))
                    Text(run.succeeded ? "Completed" : "Failed").fontWeight(.medium)
                    Spacer()
                    Text(run.displayDate).foregroundStyle(PanelStyle.muted)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(expanded ? 180 : 0)).foregroundStyle(PanelStyle.muted)
                }.font(.system(size: 11)).padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if !run.metrics.isEmpty {
                        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 12) {
                            ForEach(run.metrics) { metric in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(metric.label).font(.system(size: 10)).foregroundStyle(PanelStyle.muted)
                                    Text(metric.value).font(.system(size: 12, weight: .medium, design: .monospaced)).textSelection(.enabled)
                                }
                            }
                        }
                    }
                    if let error = run.errorDetail, !run.succeeded {
                        Text(error).font(.system(size: 11)).foregroundStyle(Color(red: 0.98, green: 0.63, blue: 0.59)).textSelection(.enabled).padding(.top, 4)
                    } else if run.metrics.isEmpty {
                        ForEach(Array(run.displayStats.enumerated()), id: \.offset) { _, stat in
                            Text(stat).font(.system(size: 11, design: .monospaced)).foregroundStyle(PanelStyle.muted).textSelection(.enabled)
                        }
                    }
                    if let snapshot = run.displayStats.first(where: { $0.hasPrefix("Snapshot ") }), !run.metrics.isEmpty {
                        Text(snapshot).font(.system(size: 10, design: .monospaced)).foregroundStyle(PanelStyle.muted).padding(.top, 5).textSelection(.enabled)
                    }
                }.padding(.leading, 36).padding(.trailing, 12).padding(.bottom, 14)
            }
        }
    }
}

private struct AppSettingsView: View {
    @ObservedObject var preferences: AppPreferences
    @Environment(\.scenePhase) private var scenePhase
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 12) {
                Button(action: back) { Image(systemName: "chevron.left").frame(width: 30, height: 30) }.buttonStyle(.plain).help("Back to jobs").accessibilityLabel("Back to jobs")
                Text("Settings").font(.system(size: 24, weight: .medium, design: .rounded))
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Launch at login").font(.system(size: 14, weight: .medium))
                    Spacer()
                    Toggle("Launch at login", isOn: Binding(get: { preferences.loginEnabled }, set: { preferences.setLoginEnabled($0) })).labelsHidden()
                }
                Text("Keep the menu bar controller available after you sign in. Your backup schedules run independently of this app.")
                    .font(.system(size: 12)).foregroundStyle(PanelStyle.muted)
                if preferences.loginNeedsApproval {
                    Button("Approve in Login Items…") { preferences.openLoginSettings() }
                }
            }.padding(20).background(PanelStyle.surface, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Notify when a job fails").font(.system(size: 14, weight: .medium))
                    Spacer()
                    Toggle("Notify when a job fails", isOn: Binding(get: { preferences.notificationsEnabled }, set: { value in Task { await preferences.setNotificationsEnabled(value) } }))
                        .labelsHidden().disabled(preferences.isRequestingNotifications)
                }
                Text("Get a notification for new failed runs while the app is open. Existing history won't trigger alerts. Notifications contain the job name, not log contents.")
                    .font(.system(size: 12)).foregroundStyle(PanelStyle.muted)
                HStack {
                    Text(preferences.notificationStatus).foregroundStyle(PanelStyle.muted)
                    Spacer()
                    Button("Notification settings…") { preferences.openNotificationSettings() }.buttonStyle(.plain).foregroundStyle(PanelStyle.accent)
                }.font(.system(size: 11))
            }.padding(20).background(PanelStyle.surface, in: RoundedRectangle(cornerRadius: 12))
            if let error = preferences.settingsError { Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(.orange).textSelection(.enabled) }
            Spacer()
            Text("A failed-run badge clears when that job next succeeds.").font(.system(size: 11)).foregroundStyle(PanelStyle.muted)
        }.padding(28).toggleStyle(.switch)
            .task { preferences.refreshLogin(); await preferences.refreshNotifications() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { preferences.refreshLogin(); Task { await preferences.refreshNotifications() } }
            }
    }
}

private struct PanelActionStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14).padding(.vertical, 8)
            .foregroundStyle(primary ? Color.black.opacity(0.85) : Color.white.opacity(0.85))
            .background(primary ? PanelStyle.accent : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
            .contentShape(RoundedRectangle(cornerRadius: 9))
    }
}
