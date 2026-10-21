import AppKit

@main
@MainActor
struct NativeStatusItemTest {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ResticNativeUITest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "ResticNativeUITest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        for profile in ["backup-test", "maintenance-test"] {
            let plist: [String: Any] = ["Label": "test.restic-icon.\(profile)",
                                      "ProgramArguments": ["/not-installed/resticprofile", "run-schedule", "backup@\(profile)"]]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: directory.appendingPathComponent("\(profile).plist"))
        }
        // Fixtures are only read from disk, never installed as real LaunchAgents.
        let store = ScheduleStore(directory: directory, defaults: defaults, automaticallyRefresh: false)
        let delegate = AppDelegate(store: store)
        delegate.installStatusItem(autosaveName: nil)
        defer { delegate.removeStatusItem() }
        for job in store.jobs { job.statusAvailable = true; job.isLoaded = true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let enabled = delegate.statusItem!.button!.image!.tiffRepresentation!
        assert(delegate.statusItem!.button!.image!.isTemplate)
        // Change only the model. The subscription must update the real status button.
        store.jobs[0].isPaused = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let mixed = delegate.statusItem!.button!.image!.tiffRepresentation!
        assert(mixed != enabled, "Partial pause must replace the actual NSStatusBarButton image")
        assert(!delegate.statusItem!.button!.image!.isTemplate, "Amber artwork must retain its color")
        assert(delegate.statusItem!.button!.toolTip!.contains("Some paused"))
        capture(delegate, name: "mixed")
        store.jobs[1].isPaused = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let paused = delegate.statusItem!.button!.image!.tiffRepresentation!
        assert(paused != mixed && paused != enabled)
        assert(delegate.statusItem!.button!.toolTip!.contains("Paused"))
        capture(delegate, name: "paused")
        for job in store.jobs { job.isPaused = false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        assert(delegate.statusItem!.button!.image!.tiffRepresentation! == enabled, "Resume must restore the real status button image")
        capture(delegate, name: "enabled")
        delegate.statusItem!.button!.performClick(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        assert(delegate.popover.contentViewController?.view.window?.isVisible == true, "Clicking the real status button must open the panel")
        delegate.statusItem!.button!.performClick(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        // isShown can stay true until AppKit finishes its close animation.
        assert(delegate.popover.contentViewController?.view.window?.isVisible != true, "Clicking again must close the panel")
        let target = store.jobs[0].id
        store.preferences.receiveFailure(jobID: target, timestamp: 123)
        delegate.configure(store: store)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        assert(store.selectedJobID == target && store.focusedRunTimestamp == 123)
        let details = NSApplication.shared.windows.first { $0.title == "Restic · Run details" }
        assert(details?.isVisible == true, "A queued notification click must open the job's native details window")
        details?.performClose(nil)
        print("PASS: actual NSStatusBarButton updates automatically for enabled, partial pause, full pause, and resume. No real schedules changed.")
        print("PASS: native status button opens and closes the panel; notification routing opens the job details window.")
    }

    private static func capture(_ delegate: AppDelegate, name: String) {
        guard let button = delegate.statusItem?.button,
              let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { return }
        button.cacheDisplay(in: button.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "build/status-button-\(name).png"))
    }
}
