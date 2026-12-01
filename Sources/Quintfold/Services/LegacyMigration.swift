import Foundation

/// One-time carry-over from the app's old identity, App集中 (bundle id `com.kenny.apphub`),
/// so pinned apps / files and filter preferences survive the rename to Quintfold.
enum LegacyMigration {
    static let legacyBundleId = "com.kenny.apphub"

    private static let legacyPrefix = "com.kenny.apphub."
    private static let newPrefix = "com.kenny.quintfold."
    private static let doneKey = "com.kenny.quintfold.migratedFromAppHub.v1"

    /// macOS grants Accessibility / Screen Recording / Automation per bundle id, so the new identity
    /// starts with none of them: leave the guide state behind and let the guide walk through them again.
    private static let skippedSuffixes: Set<String> = [
        "guideCompleted.v1",
        "guideResumeStep",
        "guideResumeTip"
    ]

    static func runIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }

        if let old = defaults.persistentDomain(forName: legacyBundleId) {
            for (key, value) in old where key.hasPrefix(legacyPrefix) {
                let suffix = String(key.dropFirst(legacyPrefix.count))
                guard !skippedSuffixes.contains(suffix) else { continue }
                let newKey = newPrefix + suffix
                if defaults.object(forKey: newKey) == nil {
                    defaults.set(value, forKey: newKey)
                }
            }
        }

        LoginItemManager.migrateLegacyAgent()
        defaults.set(true, forKey: doneKey)
    }
}
