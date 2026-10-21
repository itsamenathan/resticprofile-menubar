import AppKit
import SwiftUI
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store: ScheduleStore
    private var detailsWindow: NSWindow?
    private(set) var statusItem: NSStatusItem?
    private(set) var popover = NSPopover()
    private var statusSubscription: AnyCancellable?
    private var renderedState: ResticMenuIcon.State?

    override init() {
        store = ScheduleStore()
        super.init()
    }

    init(store: ScheduleStore) {
        self.store = store
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installStatusItem()
        configure(store: store)
    }

    func installStatusItem(autosaveName: String? = "ResticBackupToggle") {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = autosaveName
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        statusItem = item
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 700, height: 640)
        popover.contentViewController = NSHostingController(rootView: BackupPanel(store: store))
        refreshStatusItem()
        statusSubscription = store.objectWillChange.sink { [weak self] in
            // ObservableObject publishes before its properties change.
            DispatchQueue.main.async { self?.refreshStatusItem() }
        }
    }

    @objc private func togglePanel() {
        guard let button = statusItem?.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func refreshStatusItem() {
        let state = ResticMenuIcon.State.resolve(jobCount: store.jobs.count, pausedCount: store.pauseCount,
            hasFailure: store.hasFailures, hasUnknownStatus: store.jobs.contains { !$0.statusAvailable }, isRunning: store.hasRunningJobs)
        if renderedState != state {
            statusItem?.button?.image = ResticMenuIcon.makeImage(state: state)
            renderedState = state
        }
        statusItem?.button?.toolTip = "Restic · \(state.rawValue)\n\(store.summary)"
        statusItem?.button?.setAccessibilityLabel("Restic · \(state.rawValue)")
        statusItem?.button?.setAccessibilityValue(store.summary)
    }

    func removeStatusItem() {
        popover.performClose(nil)
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        statusSubscription = nil
        renderedState = nil
    }

    func configure(store: ScheduleStore) {
        store.preferences.onOpenFailure = { [weak self, weak store] jobID, timestamp in
            guard let self, let store else { return }
            store.focusFailure(jobID: jobID, timestamp: timestamp)
            if self.detailsWindow == nil {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 640), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
                window.title = "Restic · Run details"
                window.isReleasedWhenClosed = false
                window.contentView = NSHostingView(rootView: BackupPanel(store: store))
                window.center()
                self.detailsWindow = window
            }
            NSApp.activate(ignoringOtherApps: true)
            self.popover.performClose(nil)
            self.detailsWindow?.makeKeyAndOrderFront(nil)
        }
        store.preferences.deliverPendingFailure()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard store.hasPendingPause else { return .terminateNow }
        store.terminationRequested = true
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { removeStatusItem() }
}
