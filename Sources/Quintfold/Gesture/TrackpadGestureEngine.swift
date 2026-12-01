import AppKit
import ApplicationServices
import Carbon
import CMultitouch
import Foundation
import IOKit

enum PinchGestureAction: Sendable {
    case openHub
    case closeHub
}

private enum TrackerOutcome: Equatable {
    case openHub
    case closeHub(enteredDesktop: Bool)
    case enterDesktop
    case exitDesktopByPinch
    case cancelDesktopBySwipe
}

private struct ActiveTouch: Sendable {
    let id: Int32
    let point: CGPoint
}

/// High-precision 4/5-finger trackpad pinch-in & spread-out detector.
/// Supports both Built-in MacBook Trackpad and External Bluetooth/USB Apple Magic Trackpad,
/// including automatic hot-plug / Bluetooth wake re-registration via IOKit notifications.
final class TrackpadGestureEngine {
    static let shared = TrackpadGestureEngine()

    var onAction: ((PinchGestureAction) -> Void)?
    var isGestureEnabled: Bool = true {
        didSet {
            if isGestureEnabled {
                start()
            } else {
                stop()
            }
        }
    }

    private let lock = NSLock()
    private var deviceStates: [Int32: DevicePinchTracker] = [:]
    /// Copy of the hub panel's visibility (guarded by `lock`): the multitouch callback runs on its own
    /// thread and must not read the panel controller's main-actor state.
    private var panelVisible = false
    /// Monotonic `systemUptime` deadline while macOS is in "Show Desktop" after a 4/5-finger spread-out.
    /// Consumed by the next inward pinch (which exits Show Desktop) or cleared when the user restores windows
    /// by switching apps / Spaces, double-clicking a desktop item, clicking the edge bezel, or pressing Esc/F11.
    private var desktopRevealedUntilUptime: TimeInterval = 0
    private var wakeObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var appActivateObserver: NSObjectProtocol?
    private var desktopMouseMonitor: Any?
    private var desktopKeyMonitor: Any?
    private var ioNotifyPort: IONotificationPortRef?
    private var ioAddedIterator: io_iterator_t = 0
    private var ioRemovedIterator: io_iterator_t = 0
    private var rebindWorkItem: DispatchWorkItem?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private(set) var activeDeviceCount: Int32 = 0

    private init() {}

    func start() {
        guard isGestureEnabled else { return }
        lock.lock()
        deviceStates.removeAll()
        lock.unlock()

        activeDeviceCount = CMTStartListening { deviceIndex, samplesPtr, count, timestamp in
            var touches: [ActiveTouch] = []
            if let samplesPtr, count > 0 {
                touches.reserveCapacity(Int(count))
                let buffer = UnsafeBufferPointer(start: samplesPtr, count: Int(count))
                for s in buffer {
                    touches.append(ActiveTouch(
                        id: s.identifier,
                        point: CGPoint(x: Double(s.x), y: Double(s.y))
                    ))
                }
            }
            TrackpadGestureEngine.shared.processFrame(
                deviceIndex: deviceIndex,
                touches: touches,
                timestamp: timestamp
            )
        }

        installDeviceHotplugObserversIfNeeded()
        installDesktopStateObserversIfNeeded()
    }

    func restartMultitouch() {
        CMTStopListening()
        if isGestureEnabled {
            start()
        }
    }

    func scheduleDebouncedRebind(delay: TimeInterval = 0.8) {
        rebindWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.restartMultitouch()
        }
        rebindWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func stop() {
        rebindWorkItem?.cancel()
        CMTStopListening()
        activeDeviceCount = 0
    }

    /// Called by the hub panel whenever it opens / closes: decides whether a gesture opens or closes it.
    func setPanelVisible(_ visible: Bool) {
        lock.lock()
        panelVisible = visible
        if visible {
            desktopRevealedUntilUptime = 0
        }
        lock.unlock()
    }

    var isPanelVisible: Bool {
        lock.lock()
        defer { lock.unlock() }
        return panelVisible
    }

    private func clearDesktopRevealed() {
        lock.lock()
        desktopRevealedUntilUptime = 0
        lock.unlock()
    }

    private var isDesktopCurrentlyRevealed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ProcessInfo.processInfo.systemUptime < desktopRevealedUntilUptime
    }

    // MARK: - Show Desktop State Observers

    private func installDesktopStateObserversIfNeeded() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        if spaceObserver == nil {
            spaceObserver = wsCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.clearDesktopRevealed()
            }
        }

        if appActivateObserver == nil {
            appActivateObserver = wsCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                // Single-clicking an icon on the desktop activates Finder while staying in Show Desktop;
                // activating any other app exits Show Desktop immediately.
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier != "com.apple.finder" {
                    self?.clearDesktopRevealed()
                }
            }
        }

        if desktopMouseMonitor == nil {
            desktopMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                guard let self, self.isDesktopCurrentlyRevealed else { return }
                // Double-clicking a desktop file/folder opens it and exits Show Desktop
                if event.clickCount >= 2 {
                    self.clearDesktopRevealed()
                    return
                }
                // Single-clicking the Show Desktop border / window slivers near screen edges (or Dock / menu bar)
                // restores windows; single-clicking icons inside the desktop interior stays in Show Desktop.
                let loc = NSEvent.mouseLocation
                if let screen = NSScreen.screens.first(where: { NSMouseInRect(loc, $0.frame, false) }) {
                    let interior = screen.visibleFrame.insetBy(dx: 38, dy: 38)
                    if !interior.contains(loc) {
                        self.clearDesktopRevealed()
                    }
                }
            }
        }

        if desktopKeyMonitor == nil {
            desktopKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isDesktopCurrentlyRevealed else { return }
                // Esc (53) or F11 Show Desktop (103) exits Show Desktop
                if event.keyCode == 53 || event.keyCode == 103 {
                    self.clearDesktopRevealed()
                }
            }
        }
    }

    /// True if Dock currently reports an active Exposé / Mission Control / Show Desktop layer via Accessibility.
    private static func isDockExposeActive() -> Bool {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return false
        }
        let axDock = AXUIElementCreateApplication(dock.processIdentifier)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axDock, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return false
        }
        for child in children {
            var subroleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(child, kAXSubroleAttribute as CFString, &subroleRef) == .success,
               let subrole = subroleRef as? String,
               subrole == "AXExposeShowDesktop" || subrole == "AXExposeShowAllWindows" || subrole == "AXExposeShowFrontWindows" {
                return true
            }
        }
        return false
    }

    // MARK: - Bluetooth / USB Magic Trackpad Hot-Plug & Wake Auto-Reconnect

    private func installDeviceHotplugObserversIfNeeded() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.scheduleDebouncedRebind(delay: 1.2)
            }
        }

        guard ioNotifyPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        ioNotifyPort = port
        if let rlSource = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), rlSource, .commonModes)
        }

        let callback: IOServiceMatchingCallback = { _, iterator in
            // Must drain iterator to keep future IOKit notifications armed
            while case let service = IOIteratorNext(iterator), service != 0 {
                IOObjectRelease(service)
            }
            DispatchQueue.main.async {
                TrackpadGestureEngine.shared.scheduleDebouncedRebind(delay: 0.7)
            }
        }

        if let matchDict1 = IOServiceMatching("AppleMultitouchDevice") {
            let kr1 = IOServiceAddMatchingNotification(
                port,
                kIOMatchedNotification,
                matchDict1,
                callback,
                nil,
                &ioAddedIterator
            )
            if kr1 == KERN_SUCCESS {
                while case let svc = IOIteratorNext(ioAddedIterator), svc != 0 {
                    IOObjectRelease(svc)
                }
            }
        }

        if let matchDict2 = IOServiceMatching("AppleMultitouchDevice") {
            let kr2 = IOServiceAddMatchingNotification(
                port,
                kIOTerminatedNotification,
                matchDict2,
                callback,
                nil,
                &ioRemovedIterator
            )
            if kr2 == KERN_SUCCESS {
                while case let svc = IOIteratorNext(ioRemovedIterator), svc != 0 {
                    IOObjectRelease(svc)
                }
            }
        }
    }

    // MARK: - Optional Global Hotkey (Option + Tab)

    func registerGlobalHotKey(enabled: Bool) {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        guard enabled else { return }

        if eventHandlerRef == nil {
            var eventSpec = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, _, _ -> OSStatus in
                    DispatchQueue.main.async {
                        let visible = TrackpadGestureEngine.shared.isPanelVisible
                        TrackpadGestureEngine.shared.onAction?(visible ? .closeHub : .openHub)
                    }
                    return noErr
                },
                1,
                &eventSpec,
                nil,
                &eventHandlerRef
            )
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x41485542), id: 1) // 'AHUB'
        RegisterEventHotKey(
            UInt32(kVK_Tab),
            UInt32(optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    // MARK: - Frame Processing

    private func processFrame(deviceIndex: Int32, touches: [ActiveTouch], timestamp: Double) {
        let uptime = ProcessInfo.processInfo.systemUptime
        let now = timestamp > 0 ? timestamp : uptime
        var actionToDispatch: PinchGestureAction?

        lock.lock()
        var tracker = deviceStates[deviceIndex] ?? DevicePinchTracker()
        let panelOpen = panelVisible
        let desktopRevealed = uptime < desktopRevealedUntilUptime
        let outcome = tracker.consume(
            touches: touches,
            time: now,
            isPanelOpen: panelOpen,
            isDesktopRevealed: desktopRevealed
        )
        deviceStates[deviceIndex] = tracker

        if let outcome {
            switch outcome {
            case .openHub:
                actionToDispatch = .openHub
            case .closeHub(let enteredDesktop):
                desktopRevealedUntilUptime = enteredDesktop ? (uptime + 45.0) : 0
                actionToDispatch = .closeHub
            case .enterDesktop:
                desktopRevealedUntilUptime = uptime + 45.0
            case .exitDesktopByPinch, .cancelDesktopBySwipe:
                desktopRevealedUntilUptime = 0
            }
        }
        lock.unlock()

        if let actionToDispatch {
            DispatchQueue.main.async { [weak self] in
                if actionToDispatch == .openHub, Self.isDockExposeActive() {
                    return
                }
                self?.onAction?(actionToDispatch)
            }
        }
    }
}

/// Per-trackpad geometric pinch/spread state machine supporting both 4-finger (thumb+3) and 5-finger gestures,
/// calibrated for both built-in MacBook trackpads and larger external Apple Magic Trackpads.
private struct DevicePinchTracker {
    private var anchorPoints: [Int32: CGPoint] = [:]
    private var anchorSettleTime: Double = 0
    private var isSettled: Bool = false
    private var waitForFingerLift: Bool = false
    private var cooldownUntil: Double = 0
    private var consecutiveHits: Int = 0
    private var pendingOutcome: TrackerOutcome?

    mutating func consume(
        touches: [ActiveTouch],
        time: Double,
        isPanelOpen: Bool,
        isDesktopRevealed: Bool
    ) -> TrackerOutcome? {
        // Release latch once user lifts most fingers
        if touches.count <= 1 {
            anchorPoints.removeAll()
            // Every new gesture gets its own settle window (not just the first one after launch)
            anchorSettleTime = 0
            isSettled = false
            waitForFingerLift = false
            consecutiveHits = 0
            pendingOutcome = nil
            return nil
        }

        if waitForFingerLift || time < cooldownUntil {
            return nil
        }

        // Require 4 or 5 active fingers on the trackpad
        guard touches.count >= 4 else {
            anchorPoints.removeAll()
            anchorSettleTime = 0
            isSettled = false
            consecutiveHits = 0
            pendingOutcome = nil
            return nil
        }

        var addedNewFinger = false
        for t in touches {
            if anchorPoints[t.id] == nil {
                anchorPoints[t.id] = t.point
                addedNewFinger = true
            }
        }

        // Prune lifted fingers from anchor dictionary
        let activeIDs = Set(touches.map(\.id))
        anchorPoints = anchorPoints.filter { activeIDs.contains($0.key) }

        if !isSettled {
            if addedNewFinger && anchorSettleTime == 0 {
                anchorSettleTime = time
                return nil
            }
            if time - anchorSettleTime < 0.016 {
                for t in touches {
                    anchorPoints[t.id] = t.point
                }
                return nil
            }
            isSettled = true
        }

        guard touches.count >= 4 else { return nil }
        let countD = Double(touches.count)

        var initSumX = 0.0, initSumY = 0.0
        var curSumX = 0.0, curSumY = 0.0

        for t in touches {
            guard let initPt = anchorPoints[t.id] else { return nil }
            initSumX += initPt.x
            initSumY += initPt.y
            curSumX += t.point.x
            curSumY += t.point.y
        }

        let initCenter = CGPoint(x: initSumX / countD, y: initSumY / countD)
        let curCenter = CGPoint(x: curSumX / countD, y: curSumY / countD)
        let centroidDrift = hypot(curCenter.x - initCenter.x, curCenter.y - initCenter.y)

        // Ignore 4-finger parallel swipes (Mission Control / Space switch), which also exit Show Desktop
        if centroidDrift > 0.22 {
            waitForFingerLift = true
            return isDesktopRevealed ? .cancelDesktopBySwipe : nil
        }

        var initRadiusSum = 0.0
        var curRadiusSum = 0.0
        var inwardFingerCount = 0
        var outwardFingerCount = 0

        for t in touches {
            guard let initPt = anchorPoints[t.id] else { continue }
            let r0 = hypot(initPt.x - initCenter.x, initPt.y - initCenter.y)
            let r1 = hypot(t.point.x - curCenter.x, t.point.y - curCenter.y)
            initRadiusSum += r0
            curRadiusSum += r1
            if r1 <= r0 * 0.93 {
                inwardFingerCount += 1
            } else if r1 >= r0 * 1.07 {
                outwardFingerCount += 1
            }
        }

        let initMeanRadius = initRadiusSum / countD
        let curMeanRadius = curRadiusSum / countD
        guard initMeanRadius > 0.022 else { return nil }

        let scaleRatio = curMeanRadius / initMeanRadius
        let radiusDelta = curMeanRadius - initMeanRadius

        // 1) Pinch-In while Hub is closed:
        //    - If macOS is currently in Show Desktop (entered via 4/5-finger spread), let this inward pinch
        //      restore the user's windows without popping the Hub open.
        //    - Otherwise open the Hub immediately.
        if !isPanelOpen,
           initMeanRadius >= 0.060,
           scaleRatio <= 0.84,
           radiusDelta <= -0.020,
           inwardFingerCount >= 3 {
            let target: TrackerOutcome = isDesktopRevealed ? .exitDesktopByPinch : .openHub
            if pendingOutcome == target {
                consecutiveHits += 1
            } else {
                pendingOutcome = target
                consecutiveHits = 1
            }
            if consecutiveHits >= 2 {
                waitForFingerLift = true
                cooldownUntil = time + (isDesktopRevealed ? 0.35 : 0.42)
                consecutiveHits = 0
                return target
            }
            return nil
        }

        // 2) Spread-Out while Hub is closed -> Native macOS "Show Desktop" activates
        if !isPanelOpen,
           scaleRatio >= 1.15,
           radiusDelta >= 0.022,
           outwardFingerCount >= 3 {
            let target: TrackerOutcome = .enterDesktop
            if pendingOutcome == target {
                consecutiveHits += 1
            } else {
                pendingOutcome = target
                consecutiveHits = 1
            }
            if consecutiveHits >= 2 {
                waitForFingerLift = true
                cooldownUntil = time + 0.35
                consecutiveHits = 0
                return target
            }
            return nil
        }

        // 3) Spread-Out (Expanding 4/5 fingers outward -> Close Hub when visible; macOS also reveals Desktop)
        if isPanelOpen,
           scaleRatio >= 1.17,
           radiusDelta >= 0.025,
           outwardFingerCount >= 3 {
            let target: TrackerOutcome = .closeHub(enteredDesktop: true)
            if pendingOutcome == target {
                consecutiveHits += 1
            } else {
                pendingOutcome = target
                consecutiveHits = 1
            }
            if consecutiveHits >= 2 {
                waitForFingerLift = true
                cooldownUntil = time + 0.38
                consecutiveHits = 0
                return target
            }
            return nil
        }

        // 4) Second deliberate Pinch-In while open -> Toggle closed (stays in normal windows)
        if isPanelOpen,
           initMeanRadius >= 0.095,
           scaleRatio <= 0.78,
           radiusDelta <= -0.030,
           inwardFingerCount >= 3 {
            let target: TrackerOutcome = .closeHub(enteredDesktop: false)
            if pendingOutcome == target {
                consecutiveHits += 1
            } else {
                pendingOutcome = target
                consecutiveHits = 1
            }
            if consecutiveHits >= 2 {
                waitForFingerLift = true
                cooldownUntil = time + 0.38
                consecutiveHits = 0
                return target
            }
            return nil
        }

        consecutiveHits = 0
        pendingOutcome = nil
        return nil
    }
}
