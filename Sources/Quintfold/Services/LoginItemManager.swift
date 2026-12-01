import Foundation

enum LoginItemManager {
    private static let label = "com.kenny.quintfold"

    private static var plistURL: URL { agentURL(label) }

    private static func agentURL(_ label: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// The pre-rename App集中 agent launches /Applications/App集中.app at login: swap it for ours.
    static func migrateLegacyAgent() {
        let legacyURL = agentURL(LegacyMigration.legacyBundleId)
        guard FileManager.default.fileExists(atPath: legacyURL.path) else { return }
        try? FileManager.default.removeItem(at: legacyURL)
        setEnabled(true)
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func setEnabled(_ enabled: Bool) {
        let fm = FileManager.default
        if !enabled {
            try? fm.removeItem(at: plistURL)
            return
        }

        let execPath: String
        let installedAppExec = "/Applications/Quintfold.app/Contents/MacOS/Quintfold"
        if fm.isExecutableFile(atPath: installedAppExec) {
            execPath = installedAppExec
        } else {
            execPath = Bundle.main.executablePath ?? installedAppExec
        }

        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [execPath, "--background"],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive"
        ]

        do {
            try fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } catch {
            // Ignore write errors gracefully
        }
    }
}
