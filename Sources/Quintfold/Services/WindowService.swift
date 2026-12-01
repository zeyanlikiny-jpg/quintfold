import AppKit
import ApplicationServices
import CoreGraphics
import CWindowBridge
import Foundation

// MARK: - Window Server Snapshot (every display, every desktop / Space)

/// One pass over the window server. Unlike `.optionOnScreenOnly`, this covers windows sitting on
/// desktops that are not currently shown, on any connected display.
struct WindowServerSnapshot {
    struct Entry {
        let windowID: CGWindowID
        let pid: pid_t
        let bounds: CGRect
        /// Front-to-back order reported by the window server.
        let zOrder: Int
        let isOnscreen: Bool
        let spaceIDs: [UInt64]
    }

    struct SpaceInfo {
        let displayName: String?
        let desktopIndex: Int?
        let isFullscreen: Bool
        let isCurrent: Bool
    }

    struct ScreenInfo {
        let name: String
        /// Frame in CoreGraphics global coordinates (top-left origin), same space as kCGWindowBounds.
        let cgFrame: CGRect
        let uuid: String?
    }

    /// Real document-window candidates per process (layer 0, not tiny, living on some Space).
    let entriesByPID: [pid_t: [Entry]]
    let entriesByID: [CGWindowID: Entry]
    /// Every window id the window server knows (incl. helpers / minimized), used to prune caches.
    let liveWindowIDs: Set<CGWindowID>
    let spaces: [UInt64: SpaceInfo]
    let screens: [ScreenInfo]

    /// Window-server windows of `pids` on any display / desktop.
    func candidateCount(for pids: [pid_t]) -> Int {
        pids.reduce(0) { $0 + (entriesByPID[$1]?.count ?? 0) }
    }

    /// Window-server windows of `pids` that are actually visible on some display right now.
    func onscreenCount(for pids: [pid_t]) -> Int {
        pids.reduce(0) { $0 + (entriesByPID[$1]?.filter(\.isOnscreen).count ?? 0) }
    }

    func placement(for windowID: CGWindowID) -> WindowPlacement? {
        guard windowID != 0, let entry = entriesByID[windowID] else { return nil }
        let infos = entry.spaceIDs.compactMap { spaces[$0] }
        let isSticky = entry.spaceIDs.count > 1 // "Assign to all desktops"
        let current = infos.first(where: \.isCurrent)
        let primary = current ?? infos.first
        let displayName: String? = screens.count > 1
            ? (primary?.displayName ?? screenName(containing: entry.bounds))
            : nil
        return WindowPlacement(
            displayName: displayName,
            desktopIndex: isSticky ? nil : primary?.desktopIndex,
            isFullscreenSpace: primary?.isFullscreen ?? false,
            isOnVisibleSpace: entry.isOnscreen || current != nil || isSticky
        )
    }

    private func screenName(containing rect: CGRect) -> String? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return screens.first(where: { $0.cgFrame.contains(center) })?.name
    }
}

// MARK: - Window Service

enum WindowService {
    static let minimumWindowSize = CGSize(width: 110, height: 80)

    static let allowedWindowSubroles: Set<String> = [
        kAXStandardWindowSubrole as String,
        kAXDialogSubrole as String,
        "AXFullScreenWindow"
    ]

    static var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibilityPermissionPrompt() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            if let sysSettings = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first {
                sysSettings.activate()
            }
        }
    }

    // MARK: Snapshot capture

    /// Captures every real app window on all displays and all desktops (works without any permission).
    @MainActor
    static func captureWindowServer() -> WindowServerSnapshot {
        let spaceAPIAvailable = CWBIsSpaceAPIAvailable()
        let screens = currentScreens()
        let spaces = spaceAPIAvailable ? missionControlSpaces(screens: screens) : [:]

        let options: CGWindowListOption = spaceAPIAvailable
            ? [.optionAll, .excludeDesktopElements]
            : [.optionOnScreenOnly, .excludeDesktopElements]
        let rawList = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []

        var byPID: [pid_t: [WindowServerSnapshot.Entry]] = [:]
        var byID: [CGWindowID: WindowServerSnapshot.Entry] = [:]
        var live = Set<CGWindowID>()

        for (order, info) in rawList.enumerated() {
            guard let windowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { continue }
            live.insert(windowID)

            guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            guard alpha > 0.05 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= minimumWindowSize.width,
                  bounds.height >= minimumWindowSize.height else {
                // Ignore menu-bar strips, tooltips and other tiny helper surfaces
                continue
            }

            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            var spaceIDs: [UInt64] = []
            if spaceAPIAvailable, let cfSpaces = CWBCopySpacesForWindow(windowID) {
                spaceIDs = ((cfSpaces as NSArray) as? [NSNumber] ?? []).map(\.uint64Value)
            }
            // A real window lives on at least one desktop (of any display). Ordered-out helper
            // surfaces (offscreen caches, hidden panels) belong to none.
            guard isOnscreen || !spaceIDs.isEmpty else { continue }

            let entry = WindowServerSnapshot.Entry(
                windowID: windowID,
                pid: pid,
                bounds: bounds,
                zOrder: order,
                isOnscreen: isOnscreen,
                spaceIDs: spaceIDs
            )
            byPID[pid, default: []].append(entry)
            byID[windowID] = entry
        }

        return WindowServerSnapshot(
            entriesByPID: byPID,
            entriesByID: byID,
            liveWindowIDs: live,
            spaces: spaces,
            screens: screens
        )
    }

    @MainActor
    private static func currentScreens() -> [WindowServerSnapshot.ScreenInfo] {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return [] }
        return screens.map { screen in
            let frame = screen.frame
            let cgFrame = CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
            var uuid: String?
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               let cfUUID = CWBCopyDisplayUUIDString(number.uint32Value) {
                uuid = cfUUID as String
            }
            return WindowServerSnapshot.ScreenInfo(name: screen.localizedName, cgFrame: cgFrame, uuid: uuid)
        }
    }

    /// Maps every Mission Control Space to its display, desktop number and visibility.
    private static func missionControlSpaces(
        screens: [WindowServerSnapshot.ScreenInfo]
    ) -> [UInt64: WindowServerSnapshot.SpaceInfo] {
        guard let cfDisplays = CWBCopyManagedDisplaySpaces(),
              let displays = (cfDisplays as NSArray) as? [[String: Any]] else {
            return [:]
        }

        var nameByUUID: [String: String] = [:]
        for screen in screens {
            if let uuid = screen.uuid {
                nameByUUID[uuid.uppercased()] = screen.name
            }
        }

        var result: [UInt64: WindowServerSnapshot.SpaceInfo] = [:]
        for display in displays {
            let identifier = (display["Display Identifier"] as? String) ?? ""
            // "Main" is reported when "Displays have separate Spaces" is turned off
            let displayName = nameByUUID[identifier.uppercased()] ?? (identifier == "Main" ? screens.first?.name : nil)
            let currentID = spaceID(display["Current Space"] as? [String: Any])

            var desktopNumber = 0
            for space in (display["Spaces"] as? [[String: Any]]) ?? [] {
                guard let id = spaceID(space) else { continue }
                let type = (space["type"] as? NSNumber)?.intValue ?? 0
                var desktopIndex: Int?
                if type == 0 {
                    desktopNumber += 1
                    desktopIndex = desktopNumber
                }
                result[id] = WindowServerSnapshot.SpaceInfo(
                    displayName: displayName,
                    desktopIndex: desktopIndex,
                    isFullscreen: type == 4,
                    isCurrent: id == currentID
                )
            }
        }
        return result
    }

    private static func spaceID(_ dict: [String: Any]?) -> UInt64? {
        guard let dict else { return nil }
        if let number = dict["ManagedSpaceID"] as? NSNumber { return number.uint64Value }
        if let number = dict["id64"] as? NSNumber { return number.uint64Value }
        return nil
    }

    // MARK: Accessibility reads

    enum WindowRead {
        case window(title: String, isMinimized: Bool)
        /// Not a document window (popover, completion list, tiny utility panel...)
        case notAWindow
        /// App busy / element temporarily unreachable: keep any cached handle and retry later
        case unavailable
    }

    static func readWindow(_ element: AXUIElement) -> WindowRead {
        var subroleRef: CFTypeRef?
        let subroleResult = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef)
        switch subroleResult {
        case .success:
            if let subrole = subroleRef as? String, !allowedWindowSubroles.contains(subrole) {
                return .notAWindow
            }
        case .invalidUIElement:
            return .notAWindow
        case .cannotComplete:
            return .unavailable
        default:
            break // attribute unsupported: keep, like before
        }

        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let axValue = sizeRef,
           CFGetTypeID(axValue) == AXValueGetTypeID() {
            var size = CGSize.zero
            if AXValueGetValue(axValue as! AXValue, .cgSize, &size),
               size.width < 100 || size.height < 70 {
                return .notAWindow
            }
        }

        var title = ""
        var titleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef) == .success,
           let string = titleRef as? String {
            title = string.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var isMinimized = false
        var minimizedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
           let flag = minimizedRef as? Bool {
            isMinimized = flag
        }
        return .window(title: title, isMinimized: isMinimized)
    }

    static func windowElements(of appElement: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else {
            return []
        }
        return windows
    }

    /// CGWindowID of the app's main (most recently used) window, even when it sits on another desktop.
    static func mainWindowID(of appElement: AXUIElement) -> CGWindowID {
        for attribute in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, attribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                let windowID = CWBWindowIDForElement(value as! AXUIElement)
                if windowID != 0 {
                    return windowID
                }
            }
        }
        return 0
    }

    /// Finds accessibility handles for windows that live on desktops which are not visible right now
    /// (kAXWindowsAttribute never lists those). Runs off the main thread; stops as soon as every
    /// requested window was found.
    static func discoverWindowsAcrossSpaces(
        pid: pid_t,
        targets: Set<CGWindowID>
    ) -> (found: [CGWindowID: AXElementBox], unresolved: Set<CGWindowID>) {
        var found: [CGWindowID: AXElementBox] = [:]
        var remaining = targets
        let deadline = Date().addingTimeInterval(1.5)
        var elementID: UInt64 = 0

        while !remaining.isEmpty && elementID < 6_000 {
            // Checked on every element: when the app is beach-balling each lookup below waits out its
            // 0.2 s timeout, so checking only every 128 elements would hold this (serial) queue ~25 s.
            if Date() > deadline {
                break
            }
            defer { elementID += 1 }

            guard let element = CWBCreateRemoteElement(pid, elementID) else { continue }
            AXUIElementSetMessagingTimeout(element, 0.2)

            var subroleRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) == .success,
                  let subrole = subroleRef as? String,
                  allowedWindowSubroles.contains(subrole) else {
                continue
            }
            let windowID = CWBWindowIDForElement(element)
            guard windowID != 0 else { continue }
            found[windowID] = AXElementBox(element)
            remaining.remove(windowID)
        }
        return (found, remaining)
    }

    // MARK: Activation

    /// Switches to an application (or launches it if not running).
    static func activateOrLaunchApp(_ item: HubAppItem) {
        if item.isRunning, let pid = item.pid,
           let runningApp = NSRunningApplication(processIdentifier: pid) {
            // Jump to the app's most recently used window, wherever it is (other display / other desktop).
            // If every window is minimized, restore the first one so the user actually sees a window.
            if let target = item.windows.first(where: { !$0.isMinimized }) ?? item.windows.first {
                activateSpecificWindow(target)
                return
            }
            // No open window: closed with the red button while the app keeps running in the background.
            reopenRunningApp(runningApp, fallbackURL: item.appURL)
            return
        }

        // Launch non-running app
        if let url = item.appURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleId) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
        }
    }

    /// Brings back a running app that has no window, exactly like clicking its Dock icon.
    /// `activate()` alone is not enough: it never asks the app to show a window again, and since
    /// macOS 14 it is usually ignored when the caller (our non-activating panel) is not frontmost.
    /// Opening the running app through LaunchServices activates it and sends the "reopen" Apple Event,
    /// which makes the app restore / create its main window.
    static func reopenRunningApp(_ runningApp: NSRunningApplication, fallbackURL: URL?) {
        if runningApp.isHidden {
            runningApp.unhide()
        }
        guard let url = runningApp.bundleURL ?? fallbackURL else {
            runningApp.activate()
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                runningApp.activate()
            }
        }
    }

    /// Precisely focuses and raises a single specific window, switching display / desktop if needed.
    static func activateSpecificWindow(_ window: AppWindowInfo) {
        guard let runningApp = NSRunningApplication(processIdentifier: window.pid) else { return }
        if runningApp.isHidden {
            runningApp.unhide()
        }

        let axWin = window.axBox?.element
        if let axWin, window.isMinimized {
            AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }

        // Window-server focus behaves like clicking the window in Mission Control: it moves to the
        // display + desktop that owns the window instead of raising it invisibly on a hidden desktop.
        if CWBFocusWindow(window.pid, window.windowID) {
            if let axWin {
                raise(axWin)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    raise(axWin)
                }
            }
            return
        }

        // Fallback when the private API is unavailable
        if let axWin {
            AXUIElementSetAttributeValue(axWin, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            raise(axWin)
        }
        runningApp.activate()

        // Re-assert raise after Space/focus transition settles
        if let axWin {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                raise(axWin)
            }
        }
    }

    private static func raise(_ axWin: AXUIElement) {
        AXUIElementSetAttributeValue(axWin, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
    }

    /// Closes a single window via its Accessibility close button.
    static func closeSpecificWindow(_ window: AppWindowInfo) -> Bool {
        guard let axWin = window.axBox?.element else { return false }
        var closeBtnRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axWin, kAXCloseButtonAttribute as CFString, &closeBtnRef) == .success,
              let closeBtn = closeBtnRef else {
            return false
        }
        return AXUIElementPerformAction(closeBtn as! AXUIElement, kAXPressAction as CFString) == .success
    }

    /// Gracefully quits (or force quits) every process backing the app tile.
    static func quitApp(_ item: HubAppItem, force: Bool = false) {
        var pids = item.pids
        if pids.isEmpty, let pid = item.pid {
            pids = [pid]
        }
        for pid in pids {
            guard let runningApp = NSRunningApplication(processIdentifier: pid) else { continue }
            if force {
                runningApp.forceTerminate()
            } else {
                runningApp.terminate()
            }
        }
    }
}

// MARK: - Window Directory (cross-desktop window handle cache)

/// Remembers accessibility handles of windows across refreshes, including those living on desktops
/// that are not currently shown on any display (with several displays and many desktops this is
/// most of them). Lookups for unknown windows run in the background.
@MainActor
final class WindowDirectory {
    private struct KnownWindow {
        let pid: pid_t
        let box: AXElementBox
    }

    private struct ResolvedWindow {
        let pid: pid_t
        let windowID: CGWindowID
        let box: AXElementBox
        let title: String
        let isMinimized: Bool
        let isMain: Bool
        let order: Int
    }

    private var known: [CGWindowID: KnownWindow] = [:]
    /// Window-server windows that turned out not to be document windows (panels, helper surfaces).
    private var ignored: [CGWindowID: pid_t] = [:]
    private var inFlight: Set<pid_t> = []
    private let discoveryQueue = DispatchQueue(label: "com.kenny.quintfold.window-discovery", qos: .userInitiated)

    /// Drops handles of windows that no longer exist.
    func prune(keeping liveWindowIDs: Set<CGWindowID>) {
        known = known.filter { liveWindowIDs.contains($0.key) }
        ignored = ignored.filter { liveWindowIDs.contains($0.key) }
    }

    /// All windows of the given processes across every display and desktop, most recently used first.
    /// Windows whose handle is not known yet are added to `pending` for background discovery.
    func windows(
        for pids: [pid_t],
        appName: String,
        snapshot: WindowServerSnapshot,
        pending: inout [pid_t: Set<CGWindowID>]
    ) -> [AppWindowInfo] {
        var resolved: [ResolvedWindow] = []
        for pid in pids {
            resolved.append(contentsOf: resolveWindows(pid: pid, snapshot: snapshot, pending: &pending))
        }

        // Untitled standard windows are usually invisible helpers; keep them only if nothing else exists.
        if resolved.contains(where: { !$0.title.isEmpty }) {
            resolved.removeAll { $0.title.isEmpty }
        }

        resolved.sort { a, b in
            if a.isMinimized != b.isMinimized { return !a.isMinimized }
            if a.isMain != b.isMain { return a.isMain }
            return a.order < b.order
        }

        return resolved.enumerated().map { index, win in
            let title = win.title.isEmpty
                ? (resolved.count > 1
                   ? L("\(appName) 窗口 \(index + 1)", "\(appName) Window \(index + 1)")
                   : L("\(appName) 窗口", "\(appName) Window"))
                : win.title
            let id = win.windowID != 0
                ? "\(win.pid)-\(win.windowID)"
                : "\(win.pid)-ax\(index)-\(title.prefix(32))"
            return AppWindowInfo(
                id: id,
                pid: win.pid,
                windowID: win.windowID,
                title: title,
                isMinimized: win.isMinimized,
                placement: snapshot.placement(for: win.windowID),
                axBox: win.box
            )
        }
    }

    private func resolveWindows(
        pid: pid_t,
        snapshot: WindowServerSnapshot,
        pending: inout [pid_t: Set<CGWindowID>]
    ) -> [ResolvedWindow] {
        let appElement = AXUIElementCreateApplication(pid)
        let mainWindowID = WindowService.mainWindowID(of: appElement)
        var seen = Set<CGWindowID>()
        var result: [ResolvedWindow] = []

        func order(for windowID: CGWindowID, fallback: Int) -> Int {
            snapshot.entriesByID[windowID]?.zOrder ?? (1_000_000 + fallback)
        }

        // 1. Windows on the desktops currently shown (kAXWindowsAttribute) + minimized windows
        for (index, element) in WindowService.windowElements(of: appElement).enumerated() {
            guard case let .window(title, isMinimized) = WindowService.readWindow(element) else { continue }
            let windowID = CWBWindowIDForElement(element)
            let box = AXElementBox(element)
            if windowID != 0 {
                guard seen.insert(windowID).inserted else { continue }
                known[windowID] = KnownWindow(pid: pid, box: box)
                ignored[windowID] = nil
            }
            result.append(ResolvedWindow(
                pid: pid,
                windowID: windowID,
                box: box,
                title: title,
                isMinimized: isMinimized,
                isMain: windowID != 0 && windowID == mainWindowID,
                order: order(for: windowID, fallback: index)
            ))
        }

        // 2. Windows on desktops not shown right now (other desktops of either display)
        for entry in snapshot.entriesByPID[pid] ?? [] where !seen.contains(entry.windowID) {
            if let cached = known[entry.windowID], cached.pid == pid {
                switch WindowService.readWindow(cached.box.element) {
                case let .window(title, isMinimized):
                    seen.insert(entry.windowID)
                    result.append(ResolvedWindow(
                        pid: pid,
                        windowID: entry.windowID,
                        box: cached.box,
                        title: title,
                        isMinimized: isMinimized,
                        isMain: entry.windowID == mainWindowID,
                        order: entry.zOrder
                    ))
                case .notAWindow:
                    known[entry.windowID] = nil
                    ignored[entry.windowID] = pid
                case .unavailable:
                    break
                }
            } else if ignored[entry.windowID] == nil {
                pending[pid, default: []].insert(entry.windowID)
            }
        }
        return result
    }

    /// Window-server windows of `pids` that have no accessibility handle yet.
    func undiscoveredWindows(in snapshot: WindowServerSnapshot, pids: Set<pid_t>) -> [pid_t: Set<CGWindowID>] {
        var result: [pid_t: Set<CGWindowID>] = [:]
        for pid in pids {
            for entry in snapshot.entriesByPID[pid] ?? []
            where known[entry.windowID] == nil && ignored[entry.windowID] == nil {
                result[pid, default: []].insert(entry.windowID)
            }
        }
        return result
    }

    /// Looks up handles for `requests` in the background. `completion(true)` when new windows were found.
    func discover(
        _ requests: [pid_t: Set<CGWindowID>],
        completion: @escaping @MainActor @Sendable (_ foundNewWindows: Bool) -> Void
    ) {
        let work = requests.filter { !$0.value.isEmpty && !inFlight.contains($0.key) }
        guard !work.isEmpty, WindowService.isAccessibilityGranted else { return }
        inFlight.formUnion(work.keys)

        discoveryQueue.async { [weak self] in
            var results: [(pid: pid_t, found: [CGWindowID: AXElementBox], unresolved: Set<CGWindowID>)] = []
            for (pid, targets) in work {
                let outcome = WindowService.discoverWindowsAcrossSpaces(pid: pid, targets: targets)
                results.append((pid, outcome.found, outcome.unresolved))
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                var foundNewWindows = false
                for item in results {
                    self.inFlight.remove(item.pid)
                    for (windowID, box) in item.found where self.known[windowID] == nil {
                        self.known[windowID] = KnownWindow(pid: item.pid, box: box)
                        self.ignored[windowID] = nil
                        foundNewWindows = true
                    }
                    for windowID in item.unresolved where self.known[windowID] == nil {
                        self.ignored[windowID] = item.pid
                    }
                }
                completion(foundNewWindows)
            }
        }
    }
}
