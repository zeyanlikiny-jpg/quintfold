import AppKit

if CommandLine.arguments.contains("--dump-windows") {
    MainActor.assumeIsolated {
        WindowDiagnostics.dumpAndExit()
    }
}

// Before anything reads UserDefaults: bring settings over from the pre-rename App集中
LegacyMigration.runIfNeeded()

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
