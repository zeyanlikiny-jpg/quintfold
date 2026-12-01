import AppKit
import SwiftUI

final class KeyableNonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Root view of the hub panel. Also the drop target for files / folders dragged in from Finder: they
/// are pinned to 常用 at the slot under the pointer (or at the end when dropped elsewhere on the panel).
final class HubHostingView: NSHostingView<HubContentView> {
    private var dragURLs: [URL] = []

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragURLs = Self.fileURLs(in: sender.draggingPasteboard)
        return updateFileDrag(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateFileDrag(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        endFileDrag()
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        endFileDrag()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !dragURLs.isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = dragURLs.isEmpty ? Self.fileURLs(in: sender.draggingPasteboard) : dragURLs
        guard !urls.isEmpty else { return false }
        let before = FileDropCoordinator.shared.insertBeforeId
        endFileDrag()
        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
            _ = AppWorkspaceStore.shared.pinFiles(urls, before: before)
        }
        // Ask about scripts macOS would refuse to run once Finder's drag session has fully finished
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                PinnedFileService.offerFixesFromHub(for: urls)
            }
        }
        return true
    }

    private func updateFileDrag(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !dragURLs.isEmpty else { return [] }
        // SwiftUI's global space is this view's top-left based space
        let local = convert(sender.draggingLocation, from: nil)
        let point = CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y)
        FileDropCoordinator.shared.update(urls: dragURLs, location: point)

        let allowed = sender.draggingSourceOperationMask
        if allowed.contains(.copy) { return .copy }
        if allowed.contains(.link) { return .link }
        return .generic
    }

    private func endFileDrag() {
        dragURLs = []
        FileDropCoordinator.shared.end()
    }

    private static func fileURLs(in pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
    }
}

@MainActor
final class FloatingHubPanelController {
    static let shared = FloatingHubPanelController()

    private var panel: KeyableNonActivatingPanel?
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var localScrollMonitor: Any?
    private var appDeactivateObserver: NSObjectProtocol?
    private(set) var isVisible: Bool = false {
        didSet {
            // Gesture engine keeps a thread-safe copy (pinch opens, spread closes)
            if isVisible != oldValue {
                TrackpadGestureEngine.shared.setPanelVisible(isVisible)
            }
        }
    }

    /// Two-finger swipe tracking: the first few points of travel lock the gesture to one axis;
    /// a horizontal one switches the filter chip once, a vertical one scrolls as usual.
    private enum SwipeAxis {
        case undecided
        case horizontal
        case vertical
    }
    private var swipeAxis: SwipeAxis = .undecided
    private var swipeTravel: CGSize = .zero
    private var swipeFired = false
    /// Travel (pt) after which the axis is decided.
    private static let swipeAxisLockDistance: CGFloat = 10
    /// Horizontal travel (pt) that switches to the neighbouring chip.
    private static let swipeTriggerDistance: CGFloat = 55

    /// The hub panel window (parent of the hover preview card).
    var hubWindow: NSWindow? { panel }

    /// Notification posted whenever the panel opens so SwiftUI can auto-focus the search field.
    static let didOpenNotification = Notification.Name("com.kenny.quintfold.panelDidOpen")

    private init() {}

    func toggle() {
        if isVisible {
            hide(animated: true)
        } else {
            show()
        }
    }

    func show() {
        let store = AppWorkspaceStore.shared
        store.searchQuery = ""
        store.refreshSnapshot()
        store.refreshTabs(force: true)
        // After the open animation: picture every browser window's selected tab for the previews
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            MainActor.assumeIsolated {
                guard FloatingHubPanelController.shared.isVisible else { return }
                AppWorkspaceStore.shared.prewarmBrowserPreviews()
            }
        }

        let panel = ensurePanel()
        let targetFrame = centeredPanelFrame()
        panel.setFrame(targetFrame, display: true)

        if !isVisible {
            isVisible = true
            installEventMonitors()

            panel.alphaValue = 0.0
            if let contentView = panel.contentView {
                contentView.wantsLayer = true
            }
            panel.makeKeyAndOrderFront(nil)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
        } else {
            panel.makeKeyAndOrderFront(nil)
        }

        NotificationCenter.default.post(name: Self.didOpenNotification, object: nil)
    }

    func hide(animated: Bool = true, completion: (@MainActor () -> Void)? = nil) {
        PreviewPanelController.shared.dismiss(animated: false)
        guard isVisible, let panel else {
            completion?()
            return
        }
        isVisible = false
        removeEventMonitors()

        if !animated {
            panel.alphaValue = 0.0
            panel.orderOut(nil)
            completion?()
            return
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.11
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
        } completionHandler: {
            Task { @MainActor in
                if !self.isVisible {
                    panel.orderOut(nil)
                }
                completion?()
            }
        }
    }

    func switchToApp(_ app: HubAppItem) {
        hide(animated: false) {
            DispatchQueue.main.async {
                if app.isFileEntry {
                    // Pinned script / folder / document: run or open it
                    MainActor.assumeIsolated {
                        PinnedFileService.open(app)
                    }
                } else {
                    WindowService.activateOrLaunchApp(app)
                }
            }
        }
    }

    func switchToWindow(_ window: AppWindowInfo) {
        hide(animated: false) {
            DispatchQueue.main.async {
                WindowService.activateSpecificWindow(window)
            }
        }
    }

    /// Opens a new normal / private (incognito) window in a browser, then focuses it.
    func openBrowserWindow(_ app: HubAppItem, kind: BrowserWindowService.Kind) {
        hide(animated: false) {
            DispatchQueue.main.async {
                BrowserWindowService.open(kind, in: app)
            }
        }
    }

    /// Selects `tab` inside its browser window, then brings that window forward (any display / desktop).
    func switchToTab(_ tab: BrowserTabInfo, in window: AppWindowInfo) {
        hide(animated: false) {
            BrowserTabService.shared.activate(tab) {
                WindowService.activateSpecificWindow(window)
                // Remember what this tab looks like for its future "cached" preview
                WindowPreviewService.shared.captureAfterSwitch(window: window, tab: tab)
            }
        }
    }

    // MARK: - Panel Construction & Positioning

    private func ensurePanel() -> KeyableNonActivatingPanel {
        if let existing = panel {
            return existing
        }

        let frame = centeredPanelFrame()
        let newPanel = KeyableNonActivatingPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        // Use .floating (level 3) instead of .popUpMenu (level 101) so system TCC permission alerts,
        // NSMenus, and child popovers always appear IN FRONT OF the panel!
        newPanel.level = .floating
        newPanel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .transient,
            .ignoresCycle
        ]
        newPanel.isMovableByWindowBackground = false
        newPanel.hidesOnDeactivate = false

        let rootView = HubContentView(
            store: AppWorkspaceStore.shared,
            onSelectApp: { [weak self] app in
                self?.switchToApp(app)
            },
            onSelectWindow: { [weak self] win in
                self?.switchToWindow(win)
            },
            onDismiss: { [weak self] in
                self?.hide(animated: true)
            }
        )

        let hosting = HubHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        // Scripts / folders dragged in from Finder get pinned to 常用
        hosting.registerForDraggedTypes([.fileURL])
        newPanel.contentView = hosting

        self.panel = newPanel
        return newPanel
    }

    private func centeredPanelFrame() -> NSRect {
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first!

        let visible = screen.visibleFrame
        let width = min(max(visible.width * 0.68, 820), 1020)
        let height = min(max(visible.height * 0.68, 540), 700)
        let originX = visible.midX - width / 2.0
        let originY = visible.midY - height / 2.0 + (visible.height * 0.02)

        return NSRect(x: originX.rounded(), y: originY.rounded(), width: width.rounded(), height: height.rounded())
    }

    // MARK: - Event Monitors (Click Outside & Keyboard Shortcuts)

    private func installEventMonitors() {
        removeEventMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, let panel = self.panel else { return }
                let mouseLoc = NSEvent.mouseLocation
                // Check if click is inside main panel or any attached child window (e.g. SwiftUI popover / menu)
                if panel.frame.contains(mouseLoc) {
                    return
                }
                if let children = panel.childWindows,
                   children.contains(where: { $0.isVisible && $0.frame.contains(mouseLoc) }) {
                    return
                }
                if NSApp.windows.contains(where: { $0 !== panel && $0.isVisible && $0.frame.contains(mouseLoc) }) {
                    return
                }
                self.hide(animated: true)
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            let store = AppWorkspaceStore.shared

            // An input method (Pinyin...) is still composing in the search field: Esc cancels and Return
            // commits the composition. This monitor runs before the input method sees the key.
            if let editor = self.panel?.firstResponder as? NSTextView, editor.hasMarkedText() {
                return event
            }

            // Escape (53): clear search first, or dismiss panel
            if event.keyCode == 53 {
                if !store.searchQuery.isEmpty {
                    store.searchQuery = ""
                } else {
                    self.hide(animated: true)
                }
                return nil
            }

            // Return / Keypad Enter (36 / 76): activate top search match or most recent running app
            if event.keyCode == 36 || event.keyCode == 76 {
                if store.isSearching {
                    if let firstWin = store.matchedWindows.first {
                        if let tab = firstWin.tab {
                            self.switchToTab(tab, in: firstWin.window)
                        } else {
                            self.switchToWindow(firstWin.window)
                        }
                        return nil
                    }
                    if let firstApp = store.matchedActiveOrPinnedApps.first ?? store.matchedInstalledUnopenedApps.first {
                        self.switchToApp(firstApp)
                        return nil
                    }
                } else if let target = store.runningApps.first ?? store.pinnedApps.first {
                    self.switchToApp(target)
                    return nil
                }
            }

            // Command + 1...9 quick switch to Pinned Favorite #1...#9
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
               let chars = event.charactersIgnoringModifiers,
               let digit = Int(chars),
               (1...9).contains(digit) {
                let idx = digit - 1
                if idx < store.pinnedApps.count {
                    self.switchToApp(store.pinnedApps[idx])
                    return nil
                }
            }

            return event
        }

        localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleSwipeScroll(event) ? nil : event
        }
    }

    /// Two-finger left / right swipe on the trackpad (or Magic Mouse) over the hub switches the filter chip:
    /// fingers to the left = next chip, to the right = previous chip; one chip per swipe, no wrap-around.
    /// Returns true when the event belongs to a horizontal swipe and must not reach the scroll view.
    private func handleSwipeScroll(_ event: NSEvent) -> Bool {
        // Only real gesture scrolls on the hub itself (not the window-picker popover / preview card),
        // and not while searching (the chips are hidden then)
        guard isVisible, let panel, event.window === panel,
              event.hasPreciseScrollingDeltas,
              !AppWorkspaceStore.shared.isSearching else {
            return false
        }

        // Inertia after the fingers lift: keep it away from the scroll view only for a horizontal swipe
        if !event.momentumPhase.isEmpty {
            return swipeAxis == .horizontal && event.momentumPhase.contains(.changed)
        }

        let phase = event.phase
        if phase.contains(.mayBegin) || phase.contains(.began) {
            swipeAxis = .undecided
            swipeTravel = .zero
            swipeFired = false
        }
        // Began / ended always pass through so the scroll view never sees a half-finished gesture
        guard phase.contains(.changed) else { return false }

        swipeTravel.width += event.scrollingDeltaX
        swipeTravel.height += event.scrollingDeltaY

        if swipeAxis == .undecided {
            let dx = abs(swipeTravel.width)
            let dy = abs(swipeTravel.height)
            if dx + dy >= Self.swipeAxisLockDistance {
                swipeAxis = dx > dy * 1.3 ? .horizontal : .vertical
            }
        }
        guard swipeAxis == .horizontal else { return false }

        if !swipeFired, abs(swipeTravel.width) >= Self.swipeTriggerDistance {
            swipeFired = true
            // With natural scrolling the deltas follow the fingers; otherwise they are reversed
            let fingerDX = event.isDirectionInvertedFromDevice ? swipeTravel.width : -swipeTravel.width
            let step = fingerDX < 0 ? 1 : -1
            NotificationCenter.default.post(name: HubFilter.swipeNotification, object: nil, userInfo: ["step": step])
        }
        return true
    }

    private func removeEventMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localScrollMonitor {
            NSEvent.removeMonitor(localScrollMonitor)
            self.localScrollMonitor = nil
        }
        swipeAxis = .undecided
        if let appDeactivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appDeactivateObserver)
            self.appDeactivateObserver = nil
        }
    }
}
