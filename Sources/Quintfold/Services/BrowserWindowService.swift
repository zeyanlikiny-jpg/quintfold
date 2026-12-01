import AppKit
import ApplicationServices
import CoreGraphics
import CWindowBridge
import Foundation

// MARK: - Browser "New Window" / "New Private Window"

/// Opens a new normal or private (incognito) window in a browser from its tile's right-click menu.
///
/// - Running browser: presses the browser's own menu item ("新建窗口" ⌘N / "新建无痕窗口" ⇧⌘N, Firefox's
///   private window is ⇧⌘P) through Accessibility. This works while the browser is in the background
///   and in any UI language, opens the window in the browser's current profile, and then the new window
///   is focused on the current desktop.
/// - Chromium browsers fall back to their command-line switches (`--new-window`, `--incognito`), which
///   a running instance picks up from a relaunched helper (`open -na … --args --incognito`).
/// - Browser not running: Chromium launches straight into the requested window; other browsers are
///   launched and the menu item is pressed once their menu bar is ready.
@MainActor
enum BrowserWindowService {
    enum Kind: Sendable {
        case normal
        case privateWindow
    }

    /// Browsers outside the tab-reading lists that still have a normal / private window menu item.
    private static let extraBrowsers: Set<String> = [
        "com.operasoftware.Opera",
        "com.operasoftware.OperaGX",
        "com.kagi.kagimacOS",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "com.microsoft.edgemac.Beta",
        "com.microsoft.edgemac.Dev",
        "com.microsoft.edgemac.Canary",
        "com.brave.Browser.beta",
        "com.brave.Browser.nightly"
    ]

    nonisolated private static let queue = DispatchQueue(label: "com.kenny.quintfold.browser-window", qos: .userInitiated)

    static func supports(_ bundleId: String) -> Bool {
        BrowserTabService.isBrowser(bundleId) || extraBrowsers.contains(bundleId)
    }

    static func open(_ kind: Kind, in app: HubAppItem) {
        if app.isRunning, let pid = app.pid, NSRunningApplication(processIdentifier: pid) != nil {
            openInRunningBrowser(kind, pid: pid, app: app)
        } else {
            launchBrowser(kind, app: app)
        }
    }

    // MARK: Running browser

    private static func openInRunningBrowser(_ kind: Kind, pid: pid_t, app: HubAppItem) {
        let bundleId = app.bundleId
        let appURL = app.appURL

        guard WindowService.isAccessibilityGranted else {
            if !launchWithSwitch(kind, bundleId: bundleId, url: appURL, newInstance: true) {
                WindowService.requestAccessibilityPermissionPrompt()
            }
            return
        }

        queue.async {
            let before = windowIDs(of: pid)
            let pressed = pressMenuItem(kind, pid: pid)
            let created = pressed ? waitForNewWindow(pid: pid, excluding: before, timeout: 3.0) : nil

            Task { @MainActor in
                if let created {
                    WindowService.activateSpecificWindow(AppWindowInfo(
                        id: "\(pid)-\(created.windowID)",
                        pid: pid,
                        windowID: created.windowID,
                        title: "",
                        isMinimized: false,
                        placement: nil,
                        axBox: created.box
                    ))
                } else if pressed, let runningApp = NSRunningApplication(processIdentifier: pid) {
                    // The window showed up somewhere we could not see in time: just bring the browser forward
                    WindowService.reopenRunningApp(runningApp, fallbackURL: appURL)
                } else if !launchWithSwitch(kind, bundleId: bundleId, url: appURL, newInstance: true) {
                    NSSound.beep()
                }
            }
        }
    }

    // MARK: Browser not running

    private static func launchBrowser(_ kind: Kind, app: HubAppItem) {
        // A freshly launched browser opens its own normal window
        guard kind == .privateWindow else {
            WindowService.activateOrLaunchApp(app)
            return
        }
        if launchWithSwitch(kind, bundleId: app.bundleId, url: app.appURL, newInstance: false) {
            return
        }
        guard let url = app.appURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleId) else {
            return
        }
        let canPressMenu = WindowService.isAccessibilityGranted
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { runningApp, _ in
            guard canPressMenu, let pid = runningApp?.processIdentifier else { return }
            queue.async {
                // The menu bar is only built a moment after launch
                let deadline = Date().addingTimeInterval(8)
                while Date() < deadline {
                    if pressMenuItem(kind, pid: pid) {
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.25)
                }
            }
        }
    }

    // MARK: Command-line fallback (Chromium family)

    private static func commandLineSwitch(for bundleId: String, kind: Kind) -> String? {
        let isEdge = bundleId.hasPrefix("com.microsoft.edgemac")
        let isChromium = BrowserTabService.scriptableBrowsers[bundleId] == .chromium
            || isEdge
            || bundleId.hasPrefix("com.brave.Browser")
        guard isChromium else { return nil }
        switch kind {
        case .normal:
            return "--new-window"
        case .privateWindow:
            return isEdge ? "--inprivate" : "--incognito"
        }
    }

    /// Launches the browser with its new-window / incognito switch. With `newInstance` a running browser
    /// receives the switch from the short-lived second process and opens the window itself.
    @discardableResult
    private static func launchWithSwitch(_ kind: Kind, bundleId: String, url: URL?, newInstance: Bool) -> Bool {
        guard let flag = commandLineSwitch(for: bundleId, kind: kind),
              let url = url ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            return false
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = newInstance
        config.arguments = [flag]
        NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
        return true
    }

    // MARK: Menu item lookup (background)

    private enum MatchStrength {
        case strong
        case weak
        case none
    }

    nonisolated private static let privateKeywords = [
        "incognito", "private", "无痕", "無痕", "隐私", "隱私", "隐身", "隱身", "私密", "私人"
    ]
    nonisolated private static let windowKeywords = ["window", "窗口", "视窗", "視窗"]
    nonisolated private static let newKeywords = ["new", "新", "開"]

    /// Presses the browser's "new window" / "new private window" menu item. Only the app menu, File and
    /// Edit are searched (the item always lives there), which keeps huge Bookmarks / History menus out.
    nonisolated private static func pressMenuItem(_ kind: Kind, pid: pid_t) -> Bool {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 1.5)
        guard let menuBar = axElement(appElement, kAXMenuBarAttribute) else { return false }

        var strongMatch: AXUIElement?
        var weakMatch: AXUIElement?
        search: for topItem in axChildren(menuBar).dropFirst().prefix(3) {
            for menu in axChildren(topItem) {
                for item in axChildren(menu) {
                    guard let title = axString(item, kAXTitleAttribute), !title.isEmpty else { continue }
                    let key = (axString(item, kAXMenuItemCmdCharAttribute) ?? "").uppercased()
                    let modifiers = axInt(item, kAXMenuItemCmdModifiersAttribute) ?? -1
                    switch match(kind, title: title, key: key, modifiers: modifiers) {
                    case .strong:
                        strongMatch = item
                        break search
                    case .weak:
                        if weakMatch == nil {
                            weakMatch = item
                        }
                    case .none:
                        break
                    }
                }
            }
        }

        guard let item = strongMatch ?? weakMatch else { return false }
        AXUIElementSetMessagingTimeout(item, 1.5)
        switch AXUIElementPerformAction(item, kAXPressAction as CFString) {
        case .success, .cannotComplete: // cannotComplete: the browser was still busy opening the window
            return true
        default:
            return false
        }
    }

    /// ⌘N / ⇧⌘N are the shortcuts of Safari, Chrome, Edge, Brave, Arc...; titles cover Firefox (⇧⌘P is its
    /// private window, while its ⇧⌘N reopens a closed window) and any other UI language.
    nonisolated private static func match(_ kind: Kind, title: String, key: String, modifiers: Int) -> MatchStrength {
        let lower = title.lowercased()
        let isPrivate = privateKeywords.contains { lower.contains($0) }
        let mentionsWindow = windowKeywords.contains { lower.contains($0) }
        switch kind {
        case .normal:
            guard !isPrivate else { return .none }
            if key == "N" && modifiers == 0 { // ⌘N
                return .strong
            }
            return mentionsWindow && newKeywords.contains { lower.contains($0) } ? .weak : .none
        case .privateWindow:
            if isPrivate && mentionsWindow {
                return .strong
            }
            return key == "N" && modifiers == 1 ? .weak : .none // ⇧⌘N
        }
    }

    // MARK: Finding the window that just opened (background)

    private struct CreatedWindow: Sendable {
        let windowID: CGWindowID
        let box: AXElementBox
    }

    /// Every window id the process owns right now, on every desktop.
    nonisolated private static func windowIDs(of pid: pid_t) -> Set<CGWindowID> {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var ids: Set<CGWindowID> = []
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let number = info[kCGWindowNumber as String] as? NSNumber else { continue }
            ids.insert(number.uint32Value)
        }
        return ids
    }

    /// New windows open on the current desktop, so they show up in kAXWindowsAttribute.
    nonisolated private static func waitForNewWindow(
        pid: pid_t,
        excluding existing: Set<CGWindowID>,
        timeout: TimeInterval
    ) -> CreatedWindow? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for element in WindowService.windowElements(of: appElement) {
                let windowID = CWBWindowIDForElement(element)
                guard windowID != 0, !existing.contains(windowID) else { continue }
                if case .window = WindowService.readWindow(element) {
                    return CreatedWindow(windowID: windowID, box: AXElementBox(element))
                }
            }
            Thread.sleep(forTimeInterval: 0.06)
        } while Date() < deadline
        return nil
    }

    // MARK: AX helpers

    nonisolated private static func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            return nil
        }
        return (ref as! AXUIElement)
    }

    nonisolated private static func axString(_ element: AXUIElement, _ attribute: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    nonisolated private static func axInt(_ element: AXUIElement, _ attribute: String) -> Int? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return (ref as? NSNumber)?.intValue
    }

    nonisolated private static func axChildren(_ element: AXUIElement) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success,
              let children = ref as? [AXUIElement] else {
            return []
        }
        return children
    }
}
