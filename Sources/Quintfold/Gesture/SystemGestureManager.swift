import CoreFoundation
import CWindowBridge
import Foundation

/// Manages disabling (and optionally restoring) macOS's built-in 4/5-finger inward pinch gesture
/// that opens the native Spotlight "Apps / 聚焦搜索" drawer (or legacy Launchpad), while keeping
/// the 4/5-finger outward spread gesture ("Show Desktop / 显示桌面") fully enabled and fluid.
enum SystemGestureManager {
    private static let trackpadDomains = [
        "com.apple.AppleMultitouchTrackpad",
        "com.apple.driver.AppleBluetoothMultitouch.trackpad"
    ]

    private static let pinchKeys = [
        "TrackpadFourFingerPinchGesture",
        "TrackpadFiveFingerPinchGesture"
    ]

    private static let spotlightDomain = "com.apple.spotlight"
    private static let spotlightAppBrowseKey = "trackpadAppBrowseEnabled"
    private static let dockDomain = "com.apple.dock"
    private static let trackpadDidChangeNotification = Notification.Name("com.apple.IOTrackpadPropertyDidChangeNotification")

    /// Set when the user turned the system pinch back on themselves (menu bar / settings menu).
    /// Read by scripts/build_app.sh too, so a reinstall doesn't block it again either.
    private static let userKeepsSystemPinchKey = "com.kenny.quintfold.userKeepsSystemPinch"

    /// At launch: block only the inward system pinch (and migrate any legacy `0` driver setting back to `2`
    /// so outward five-finger spread for Show Desktop works natively), unless the user chose to keep it.
    static func applyLaunchDefault() {
        if UserDefaults.standard.bool(forKey: userKeepsSystemPinchKey) {
            // Still rescue legacy `0` driver values if an older build disabled hardware radial gestures
            if !isDriverRadialGestureEnabled {
                setSystemPinchDisabled(false)
            }
            return
        }
        guard !isSystemPinchDisabled else { return }
        setSystemPinchDisabled(true)
    }

    /// Toggle chosen by the user: applied now and remembered across launches.
    static func setSystemPinchDisabledByUser(_ disabled: Bool) {
        UserDefaults.standard.set(!disabled, forKey: userKeepsSystemPinchKey)
        setSystemPinchDisabled(disabled)
    }

    /// True when the low-level 4/5-finger radial driver gate is enabled (`2`), required for Show Desktop.
    private static var isDriverRadialGestureEnabled: Bool {
        let domain = "com.apple.AppleMultitouchTrackpad" as CFString
        let key = "TrackpadFiveFingerPinchGesture" as CFString
        CFPreferencesAppSynchronize(domain)
        if let val = CFPreferencesCopyAppValue(key, domain) as? NSNumber {
            return val.intValue != 0
        }
        return true
    }

    /// Fast, non-blocking CoreFoundation preference check (safe inside SwiftUI view updates).
    /// Returns true only when Spotlight App Browse / Launchpad pinch is off AND the radial driver gate is `2`
    /// (so older installations that set the driver gate to `0` automatically migrate on launch).
    static var isSystemPinchDisabled: Bool {
        guard isDriverRadialGestureEnabled else { return false }

        let spotlightCF = spotlightDomain as CFString
        let browseKeyCF = spotlightAppBrowseKey as CFString
        CFPreferencesAppSynchronize(spotlightCF)
        if let val = CFPreferencesCopyAppValue(browseKeyCF, spotlightCF) as? NSNumber {
            return !val.boolValue
        }
        return false
    }

    /// Mirrors macOS System Settings -> Trackpad -> More Gestures:
    /// - Always keeps `TrackpadFourFingerPinchGesture` & `TrackpadFiveFingerPinchGesture` at `2`
    ///   and `showDesktopGestureEnabled` at `true` so 4/5-finger spread ("Show Desktop") stays smooth.
    /// - Toggles only `com.apple.spotlight` -> `trackpadAppBrowseEnabled` (macOS 26+) and
    ///   `com.apple.dock` -> `showLaunchpadGestureEnabled` (macOS 14/15), then notifies the system immediately.
    static func setSystemPinchDisabled(_ disabled: Bool) {
        let driverEnabledValue = NSNumber(value: 2)
        let appBrowseEnabled = !disabled

        for domain in trackpadDomains {
            let cfDomain = domain as CFString
            for key in pinchKeys {
                let cfKey = key as CFString
                CFPreferencesSetAppValue(cfKey, driverEnabledValue, cfDomain)
                CFPreferencesSetValue(cfKey, driverEnabledValue, cfDomain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            }
            CFPreferencesAppSynchronize(cfDomain)
            CFPreferencesSynchronize(cfDomain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        }

        for key in pinchKeys {
            CFPreferencesSetValue(key as CFString, driverEnabledValue, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        }
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)

        // Update Apple's Trackpad gesture backend so live IOHID services receive multiFingerPinch = 2
        if Thread.isMainThread {
            CWBEnableTrackpadMultiFingerPinch()
        } else {
            DispatchQueue.main.async {
                CWBEnableTrackpadMultiFingerPinch()
            }
        }

        // 1) macOS 26+ Spotlight "Apps" inward pinch toggle
        let spotlightCF = spotlightDomain as CFString
        let browseCFValue: CFBoolean = appBrowseEnabled ? kCFBooleanTrue : kCFBooleanFalse
        UserDefaults(suiteName: spotlightDomain)?.set(appBrowseEnabled, forKey: spotlightAppBrowseKey)
        CFPreferencesSetAppValue(spotlightAppBrowseKey as CFString, browseCFValue, spotlightCF)
        CFPreferencesAppSynchronize(spotlightCF)

        // 2) Keep Show Desktop spread enabled, while toggling legacy Launchpad inward pinch (macOS 14/15)
        let dockCF = dockDomain as CFString
        CFPreferencesSetAppValue("showDesktopGestureEnabled" as CFString, kCFBooleanTrue, dockCF)
        CFPreferencesSetAppValue("showLaunchpadGestureEnabled" as CFString, NSNumber(value: appBrowseEnabled ? 1 : 0), dockCF)
        CFPreferencesAppSynchronize(dockCF)

        let coreDockPrefs: [String: Bool] = [
            "showDesktopGestureEnabled": true,
            "showLaunchpadGestureEnabled": appBrowseEnabled
        ]
        _ = CWBSetCoreDockPreferences(coreDockPrefs as CFDictionary)

        // 3) Broadcast the exact distributed notification Trackpad Settings uses for instant live reload
        DistributedNotificationCenter.default().postNotificationName(
            trackpadDidChangeNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )

        // 4) Apply host/driver settings in background so we never block the main RunLoop
        Task.detached(priority: .utility) {
            let activatePath = "/System/Library/PrivateFrameworks/SystemAdministration.framework/Versions/A/Resources/activateSettings"
            guard FileManager.default.isExecutableFile(atPath: activatePath) else { return }
            let task = Process()
            task.executableURL = URL(fileURLWithPath: activatePath)
            task.arguments = ["-u"]
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try? task.run()
        }
    }
}
