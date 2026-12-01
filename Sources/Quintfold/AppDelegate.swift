import AppKit
import ApplicationServices
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Accessory policy keeps Quintfold out of Cmd+Tab clutter while providing a clean menu bar icon
        NSApp.setActivationPolicy(.accessory)

        // Light / dark / follow-system appearance chosen by the user
        AppearanceManager.shared.apply()

        // A beach-balling app must not freeze the hub while it enumerates windows:
        // cap every accessibility round-trip (system default is 6 s per call).
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)

        // Ensure native Spotlight/Apps 4/5-finger pinch gesture is disabled so there is no conflict
        // (unless the user switched it back on themselves)
        SystemGestureManager.applyLaunchDefault()

        // Warm up workspace store
        _ = AppWorkspaceStore.shared

        // Setup menu bar status item
        setupStatusBarItem()

        // Wire up 4/5-finger trackpad pinch-in & spread-out engine + Option+Tab shortcut
        // (the panel reports its visibility to the engine itself, see FloatingHubPanelController.isVisible)
        let engine = TrackpadGestureEngine.shared
        engine.onAction = { action in
            Task { @MainActor in
                switch action {
                case .openHub:
                    FloatingHubPanelController.shared.show()
                case .closeHub:
                    FloatingHubPanelController.shared.hide(animated: true)
                }
            }
        }
        engine.start()
        engine.registerGlobalHotKey(enabled: true)

        // First launch after install (or a relaunch in the middle of the guide): step-by-step guide.
        // Otherwise show the panel once on a manual launch (not via the LaunchAgent login background flag).
        let isBackgroundLaunch = CommandLine.arguments.contains("--background")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if GuideWindowController.shared.showOnLaunchIfNeeded(isBackgroundLaunch: isBackgroundLaunch) {
                return
            }
            if !isBackgroundLaunch {
                FloatingHubPanelController.shared.show()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // While the guide is open the app has a Dock icon: clicking it brings the guide back
        if GuideWindowController.shared.isVisible {
            GuideWindowController.shared.bringToFront()
        } else {
            FloatingHubPanelController.shared.toggle()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // System 「退出并重新打开」 after granting Screen Recording: continue the guide on relaunch
        GuideWindowController.shared.rememberStepForRelaunch()
        TrackpadGestureEngine.shared.stop()
    }

    // MARK: - Menu Bar Icon & Menu

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "square.grid.2x2.fill", accessibilityDescription: "Quintfold")
            img?.isTemplate = true
            button.image = img
            button.target = self
            button.action = #selector(handleStatusBarClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item
        updateStatusBarToolTip()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(languageDidChange),
            name: LanguageManager.didChangeNotification,
            object: nil
        )
    }

    private func updateStatusBarToolTip() {
        statusItem?.button?.toolTip = L(
            "Quintfold：五指内缩或左键点击呼出 · 右键打开设置菜单",
            "Quintfold: pinch in with five fingers or left-click to open · right-click for settings"
        )
    }

    @objc private func languageDidChange() {
        updateStatusBarToolTip()
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            FloatingHubPanelController.shared.toggle()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showStatusMenu()
        } else {
            FloatingHubPanelController.shared.toggle()
        }
    }

    private func showStatusMenu() {
        let menu = NSMenu()

        let openItem = NSMenuItem(
            title: L("打开 Quintfold 面板 (五指内缩 / ⌥Tab)", "Open Quintfold Panel (Five-Finger Pinch / ⌥Tab)"),
            action: #selector(openPanelAction),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let devCount = TrackpadGestureEngine.shared.activeDeviceCount
        let statusTitle = devCount > 0
            ? L("触控板五指/四指手势监听中（\(devCount) 台设备）",
                "Listening for 4/5-finger trackpad gestures (\(devCount) \(devCount == 1 ? "device" : "devices"))")
            : L("触控板手势未连接（点击重新连接）", "Trackpad gestures not connected (click to reconnect)")
        let gestureStatusItem = NSMenuItem(title: statusTitle, action: #selector(reconnectTrackpadAction), keyEquivalent: "")
        gestureStatusItem.target = self
        menu.addItem(gestureStatusItem)

        let sysDisabled = SystemGestureManager.isSystemPinchDisabled
        let sysItem = NSMenuItem(
            title: sysDisabled
                ? L("已屏蔽系统自带五指聚焦搜索", "System Five-Finger Pinch (Spotlight Apps) Blocked")
                : L("屏蔽系统自带五指聚焦搜索", "Block System Five-Finger Pinch (Spotlight Apps)"),
            action: #selector(toggleSystemPinchAction),
            keyEquivalent: ""
        )
        sysItem.state = sysDisabled ? .on : .off
        sysItem.target = self
        menu.addItem(sysItem)

        let axItem = NSMenuItem(
            title: WindowService.isAccessibilityGranted
                ? L("多窗口精准切换权限：已开启", "Per-Window Switching: On")
                : L("开启多窗口精准切换权限（辅助功能）…", "Turn On Per-Window Switching (Accessibility)…"),
            action: #selector(requestAXAction),
            keyEquivalent: ""
        )
        axItem.state = WindowService.isAccessibilityGranted ? .on : .off
        axItem.target = self
        menu.addItem(axItem)

        let screenGranted = CGPreflightScreenCaptureAccess()
        let screenItem = NSMenuItem(
            title: screenGranted
                ? L("页面预览权限：已开启", "Page Previews: On")
                : L("开启页面预览权限（屏幕录制）…", "Turn On Page Previews (Screen Recording)…"),
            action: #selector(requestScreenCaptureAction),
            keyEquivalent: ""
        )
        screenItem.state = screenGranted ? .on : .off
        screenItem.target = self
        menu.addItem(screenItem)

        let loginEnabled = LoginItemManager.isEnabled
        let loginItem = NSMenuItem(title: L("开机自动启动", "Open at Login"), action: #selector(toggleLoginItemAction), keyEquivalent: "")
        loginItem.state = loginEnabled ? .on : .off
        loginItem.target = self
        menu.addItem(loginItem)

        let appearanceItem = NSMenuItem(title: L("外观", "Appearance"), action: nil, keyEquivalent: "")
        let appearanceMenu = NSMenu()
        for mode in AppearanceMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(setAppearanceAction(_:)), keyEquivalent: "")
            item.representedObject = mode.rawValue
            item.state = AppearanceManager.shared.mode == mode ? .on : .off
            item.target = self
            appearanceMenu.addItem(item)
        }
        appearanceItem.submenu = appearanceMenu
        menu.addItem(appearanceItem)

        // Bilingual label: findable even by someone who switched to a language they cannot read
        let languageItem = NSMenuItem(title: "语言 Language", action: nil, keyEquivalent: "")
        let languageMenu = NSMenu()
        for language in AppLanguage.allCases {
            let item = NSMenuItem(title: language.title, action: #selector(setLanguageAction(_:)), keyEquivalent: "")
            item.representedObject = language.rawValue
            item.state = LanguageManager.shared.choice == language ? .on : .off
            item.target = self
            languageMenu.addItem(item)
        }
        languageItem.submenu = languageMenu
        menu.addItem(languageItem)

        menu.addItem(.separator())

        let guideItem = NSMenuItem(
            title: L("新手引导（权限 + 手势，带动画）…", "Getting Started (Permissions + Gestures, Animated)…"),
            action: #selector(openGuideAction),
            keyEquivalent: ""
        )
        guideItem.target = self
        menu.addItem(guideItem)

        let tipsItem = NSMenuItem(title: L("操作提示（动画演示）…", "Tips (Animated)…"), action: #selector(openTipsAction), keyEquivalent: "")
        tipsItem.target = self
        menu.addItem(tipsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L("退出 Quintfold", "Quit Quintfold"), action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func openPanelAction() {
        FloatingHubPanelController.shared.toggle()
    }

    @objc private func reconnectTrackpadAction() {
        TrackpadGestureEngine.shared.restartMultitouch()
    }

    @objc private func toggleSystemPinchAction() {
        let next = !SystemGestureManager.isSystemPinchDisabled
        SystemGestureManager.setSystemPinchDisabledByUser(next)
    }

    @objc private func requestAXAction() {
        GuideWindowController.shared.show(at: .accessibility)
    }

    @objc private func requestScreenCaptureAction() {
        GuideWindowController.shared.show(at: .screenRecording)
    }

    @objc private func openGuideAction() {
        GuideWindowController.shared.show(at: .welcome)
    }

    @objc private func openTipsAction() {
        GuideWindowController.shared.show(at: .basics)
    }

    @objc private func toggleLoginItemAction() {
        let next = !LoginItemManager.isEnabled
        LoginItemManager.setEnabled(next)
    }

    @objc private func setAppearanceAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = AppearanceMode(rawValue: raw) else { return }
        AppearanceManager.shared.mode = mode
    }

    @objc private func setLanguageAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let language = AppLanguage(rawValue: raw) else { return }
        LanguageManager.shared.choice = language
    }

    @objc private func quitAction() {
        NSApplication.shared.terminate(nil)
    }
}
