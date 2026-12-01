import AppKit

/// `Quintfold --dump-windows`: prints what the hub sees across every display and desktop, then exits.
/// Handy for checking window counts without opening the panel.
@MainActor
enum WindowDiagnostics {
    static func dumpAndExit() {
        let store = AppWorkspaceStore.shared
        // Let the background cross-desktop window discovery finish, then take a fresh snapshot
        RunLoop.main.run(until: Date().addingTimeInterval(2.0))
        store.refreshSnapshot()
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))

        let snapshot = WindowService.captureWindowServer()
        print("displays: " + snapshot.screens.map(\.name).joined(separator: ", "))
        print("accessibility: \(WindowService.isAccessibilityGranted)")

        var seen = Set<String>()
        for app in store.pinnedApps + store.runningApps where app.isRunning && seen.insert(app.bundleId).inserted {
            print("\(app.name) [\(app.bundleId)] pids=\(app.pids) windows=\(app.totalWindowCount)")
            for window in app.windows {
                let location = window.isMinimized ? L("已最小化", "minimized") : (window.placementLabel ?? "-")
                print("    #\(window.windowID)  \(window.title)  —  \(location)")
            }
        }
        fflush(stdout)
        exit(0)
    }
}
