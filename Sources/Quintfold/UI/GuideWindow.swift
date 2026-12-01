import AppKit
import SwiftUI

// MARK: - Steps

/// The step-by-step guide shown on first launch (and from 「?」 / 「⋯」 / the menu bar icon).
enum GuideStep: Int, CaseIterable, Identifiable {
    case welcome
    case accessibility
    case screenRecording
    case browsers
    case summon
    case basics
    case finish

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: return L("欢迎", "Welcome")
        case .accessibility: return L("辅助功能权限", "Accessibility")
        case .screenRecording: return L("屏幕录制权限", "Screen Recording")
        case .browsers: return L("浏览器标签页", "Browser Tabs")
        case .summon: return L("呼出与收起", "Open & Close")
        case .basics: return L("基本操作", "The Basics")
        case .finish: return L("完成", "Done")
        }
    }

    var symbol: String {
        switch self {
        case .welcome: return "hand.wave.fill"
        case .accessibility: return "accessibility"
        case .screenRecording: return "record.circle"
        case .browsers: return "safari"
        case .summon: return "hand.point.up.left.fill"
        case .basics: return "cursorarrow.click.2"
        case .finish: return "checkmark.seal.fill"
        }
    }

    var eyebrow: String {
        switch self {
        case .welcome: return L("新手引导", "Getting Started")
        case .accessibility: return L("第 1 步 / 共 5 步 · 必需", "Step 1 of 5 · Required")
        case .screenRecording: return L("第 2 步 / 共 5 步 · 推荐", "Step 2 of 5 · Recommended")
        case .browsers: return L("第 3 步 / 共 5 步 · 可选", "Step 3 of 5 · Optional")
        case .summon: return L("第 4 步 / 共 5 步", "Step 4 of 5")
        case .basics: return L("第 5 步 / 共 5 步", "Step 5 of 5")
        case .finish: return L("全部完成", "All Done")
        }
    }
}

// MARK: - Model

@MainActor
final class GuideModel: ObservableObject {
    enum SummonState: Equatable {
        case waiting
        case opened
        case closed
    }

    enum SidebarMark {
        case current
        case done
        case warning
        case todo
    }

    struct BrowserConsent: Identifiable {
        let bundleId: String
        let name: String
        let icon: NSImage
        let pid: pid_t
        var status: AppleEventBridge.Permission?
        var asking = false

        var id: String { bundleId }
    }

    struct PrimaryAction {
        let title: String
        let symbol: String?
    }

    @Published private(set) var step: GuideStep
    /// Direction of the last step change (the incoming page slides in from that side).
    @Published private(set) var forward = true
    @Published var tipIndex = 0
    @Published private(set) var axGranted = WindowService.isAccessibilityGranted
    @Published private(set) var screenGranted = CGPreflightScreenCaptureAccess()
    /// Steps whose 「打开系统设置」 button was pressed (shows the "waiting for you" state).
    @Published private(set) var openedSettings: Set<GuideStep> = []
    @Published private(set) var summonState: SummonState = .waiting
    @Published private(set) var browsers: [BrowserConsent] = []
    @Published private(set) var trackpadCount = Int(TrackpadGestureEngine.shared.activeDeviceCount)
    @Published private(set) var systemPinchDisabled = SystemGestureManager.isSystemPinchDisabled
    @Published private(set) var loginItemEnabled = LoginItemManager.isEnabled

    var onBringToFront: (() -> Void)?
    /// true = open the hub after closing the guide.
    var onFinish: ((Bool) -> Void)?
    var onRelaunch: (() -> Void)?

    private var timer: Timer?
    private var panelOpenObserver: NSObjectProtocol?
    private var panelWasVisible = false
    private var pollCount = 0

    init(step: GuideStep) {
        self.step = step
    }

    func start() {
        stop()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.poll()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        panelOpenObserver = NotificationCenter.default.addObserver(
            forName: FloatingHubPanelController.didOpenNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.panelDidOpen()
            }
        }
        if step == .browsers {
            refreshBrowsers()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let panelOpenObserver {
            NotificationCenter.default.removeObserver(panelOpenObserver)
        }
        panelOpenObserver = nil
    }

    // MARK: Live status

    private func poll() {
        pollCount += 1

        let ax = WindowService.isAccessibilityGranted
        if ax != axGranted {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) {
                axGranted = ax
            }
            // Granted in System Settings: bring the guide back so the user sees the ✓
            if ax && step == .accessibility {
                onBringToFront?()
            }
        }

        let screen = CGPreflightScreenCaptureAccess()
        if screen != screenGranted {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) {
                screenGranted = screen
            }
            if screen {
                AppWorkspaceStore.shared.isScreenCaptureGranted = true
                if step == .screenRecording {
                    onBringToFront?()
                }
            }
        }

        let pads = Int(TrackpadGestureEngine.shared.activeDeviceCount)
        if pads != trackpadCount {
            trackpadCount = pads
        }
        let pinch = SystemGestureManager.isSystemPinchDisabled
        if pinch != systemPinchDisabled {
            systemPinchDisabled = pinch
        }

        // "Try it" on the summon step: opened → closed again
        let visible = FloatingHubPanelController.shared.isVisible
        if step == .summon {
            if visible && summonState == .waiting {
                setSummon(.opened)
            } else if !visible && panelWasVisible && summonState == .opened {
                setSummon(.closed)
                onBringToFront?()
            }
        }
        panelWasVisible = visible

        if step == .browsers && pollCount % 4 == 0 {
            refreshBrowsers()
        }
    }

    private func panelDidOpen() {
        panelWasVisible = true
        if step == .summon && summonState == .waiting {
            setSummon(.opened)
        }
    }

    private func setSummon(_ state: SummonState) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
            summonState = state
        }
    }

    // MARK: Navigation

    func go(to target: GuideStep) {
        guard target != step else { return }
        forward = target.rawValue > step.rawValue
        if target == .summon {
            summonState = .waiting
            panelWasVisible = FloatingHubPanelController.shared.isVisible
        }
        if target == .browsers {
            refreshBrowsers()
        }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
            step = target
        }
    }

    func next() {
        if let target = GuideStep(rawValue: step.rawValue + 1) {
            go(to: target)
        }
    }

    func back() {
        if let target = GuideStep(rawValue: step.rawValue - 1) {
            go(to: target)
        }
    }

    private var isLastTip: Bool { tipIndex >= GuideTip.all.count - 1 }

    var primary: PrimaryAction {
        switch step {
        case .welcome:
            return PrimaryAction(title: L("开始设置", "Get Started"), symbol: "arrow.right")
        case .accessibility:
            return axGranted
                ? PrimaryAction(title: L("下一步", "Next"), symbol: "arrow.right")
                : PrimaryAction(title: L("打开系统设置", "Open System Settings"), symbol: "gearshape.fill")
        case .screenRecording:
            return screenGranted
                ? PrimaryAction(title: L("下一步", "Next"), symbol: "arrow.right")
                : PrimaryAction(title: L("打开系统设置", "Open System Settings"), symbol: "gearshape.fill")
        case .browsers, .summon:
            return PrimaryAction(title: L("下一步", "Next"), symbol: "arrow.right")
        case .basics:
            return isLastTip
                ? PrimaryAction(title: L("下一步", "Next"), symbol: "arrow.right")
                : PrimaryAction(title: L("下一条技巧", "Next Tip"), symbol: "arrow.right")
        case .finish:
            return PrimaryAction(title: L("开始使用 Quintfold", "Start Using Quintfold"), symbol: "sparkles")
        }
    }

    var secondaryTitle: String? {
        switch step {
        case .welcome: return L("跳过引导", "Skip Guide")
        case .accessibility: return axGranted ? nil : L("稍后再说", "Later")
        case .screenRecording: return screenGranted ? nil : L("稍后再说", "Later")
        case .basics: return isLastTip ? nil : L("跳过技巧", "Skip Tips")
        default: return nil
        }
    }

    func performPrimary() {
        switch step {
        case .accessibility where !axGranted:
            openAccessibilitySettings()
        case .screenRecording where !screenGranted:
            openScreenRecordingSettings()
        case .basics where !isLastTip:
            withAnimation(.easeOut(duration: 0.2)) {
                tipIndex += 1
            }
        case .finish:
            onFinish?(true)
        default:
            next()
        }
    }

    func performSecondary() {
        if step == .welcome {
            onFinish?(true)
        } else {
            next()
        }
    }

    // MARK: Sidebar

    func mark(for target: GuideStep) -> SidebarMark {
        if target == step { return .current }
        let passed = target.rawValue < step.rawValue
        switch target {
        case .accessibility:
            return axGranted ? .done : (passed ? .warning : .todo)
        case .screenRecording:
            return screenGranted ? .done : (passed ? .warning : .todo)
        default:
            return passed ? .done : .todo
        }
    }

    func badge(for target: GuideStep) -> (text: String, color: Color)? {
        switch target {
        case .accessibility:
            return axGranted ? (L("已开启", "On"), .green) : (L("未开启", "Off"), .orange)
        case .screenRecording:
            return screenGranted ? (L("已开启", "On"), .green) : (L("未开启", "Off"), .orange)
        default:
            return nil
        }
    }

    // MARK: Actions

    func openAccessibilitySettings() {
        openedSettings.insert(.accessibility)
        WindowService.requestAccessibilityPermissionPrompt()
    }

    func openScreenRecordingSettings() {
        openedSettings.insert(.screenRecording)
        WindowPreviewService.requestPermission()
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    func setSystemPinchDisabled(_ disabled: Bool) {
        SystemGestureManager.setSystemPinchDisabledByUser(disabled)
        systemPinchDisabled = disabled
    }

    func setLoginItem(_ enabled: Bool) {
        LoginItemManager.setEnabled(enabled)
        loginItemEnabled = LoginItemManager.isEnabled
    }

    func relaunch() {
        onRelaunch?()
    }

    // MARK: Browser automation consent

    /// Running browsers that are read through Apple Events (each needs a one-time 「允许」).
    func refreshBrowsers() {
        var seen = Set<String>()
        var items: [BrowserConsent] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            guard let bundleId = app.bundleIdentifier,
                  BrowserTabService.scriptableBrowsers[bundleId] != nil,
                  seen.insert(bundleId).inserted else { continue }
            let previous = browsers.first(where: { $0.bundleId == bundleId })
            items.append(BrowserConsent(
                bundleId: bundleId,
                name: app.localizedName ?? bundleId,
                icon: app.icon ?? NSImage(),
                pid: app.processIdentifier,
                status: previous?.status,
                asking: previous?.asking ?? false
            ))
        }
        browsers = items

        let targets = items.map { ($0.bundleId, $0.pid) }
        guard !targets.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let results = targets.map { target in
                (target.0, AppleEventBridge.permission(for: NSAppleEventDescriptor(processIdentifier: target.1), askIfNeeded: false))
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for (bundleId, status) in results {
                        if let index = self.browsers.firstIndex(where: { $0.bundleId == bundleId }), !self.browsers[index].asking {
                            self.browsers[index].status = status
                        }
                    }
                }
            }
        }
    }

    /// Shows the system consent prompt for one browser (blocks a background thread until answered).
    func askBrowser(_ bundleId: String) {
        guard let index = browsers.firstIndex(where: { $0.bundleId == bundleId }) else { return }
        browsers[index].asking = true
        let pid = browsers[index].pid
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let status = AppleEventBridge.permission(for: NSAppleEventDescriptor(processIdentifier: pid), askIfNeeded: true)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let index = self.browsers.firstIndex(where: { $0.bundleId == bundleId }) else { return }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
                        self.browsers[index].asking = false
                        self.browsers[index].status = status
                    }
                    self.onBringToFront?()
                }
            }
        }
    }
}

// MARK: - Window controller

@MainActor
final class GuideWindowController: NSObject, NSWindowDelegate {
    static let shared = GuideWindowController()

    private static let completedKey = "com.kenny.quintfold.guideCompleted.v1"
    /// Step to reopen on the next launch (system 「退出并重新打开」 after granting Screen Recording).
    private static let resumeKey = "com.kenny.quintfold.guideResumeStep"
    private static let resumeTipKey = "com.kenny.quintfold.guideResumeTip"

    private var window: NSWindow?
    private var model: GuideModel?
    private var savedMainMenu: NSMenu?

    var isVisible: Bool { window?.isVisible ?? false }

    private static var windowTitle: String { L("Quintfold · 新手引导", "Quintfold · Getting Started") }

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(languageDidChange),
            name: LanguageManager.didChangeNotification,
            object: nil
        )
    }

    /// The SwiftUI content rebuilds itself (LanguageRoot); the AppKit title and menu need a nudge.
    @objc private func languageDidChange() {
        window?.title = Self.windowTitle
        if isVisible {
            NSApp.mainMenu = makeGuideMenu()
        }
    }

    /// At launch: continue an interrupted guide, or show it once after the first install.
    /// Returns true when the guide was shown (the hub then stays closed).
    @discardableResult
    func showOnLaunchIfNeeded(isBackgroundLaunch: Bool) -> Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.resumeKey) != nil {
            let raw = defaults.integer(forKey: Self.resumeKey)
            let tip = defaults.integer(forKey: Self.resumeTipKey)
            defaults.removeObject(forKey: Self.resumeKey)
            defaults.removeObject(forKey: Self.resumeTipKey)
            show(at: GuideStep(rawValue: raw) ?? .welcome)
            model?.tipIndex = min(max(tip, 0), GuideTip.all.count - 1)
            return true
        }
        guard !isBackgroundLaunch, !defaults.bool(forKey: Self.completedKey) else { return false }
        show(at: .welcome)
        return true
    }

    func show(at step: GuideStep? = nil) {
        FloatingHubPanelController.shared.hide(animated: false)

        if window != nil, let model {
            if let step {
                if step == .basics && model.step != .basics {
                    model.tipIndex = 0
                }
                model.go(to: step)
            }
            bringToFront()
            return
        }

        let model = GuideModel(step: step ?? .welcome)
        model.onBringToFront = { [weak self] in
            self?.bringToFront()
        }
        model.onFinish = { [weak self] openHub in
            self?.finish(openHub: openHub)
        }
        model.onRelaunch = { [weak self] in
            self?.relaunch()
        }

        let size = GuideLayout.windowSize
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = Self.windowTitle
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        let hosting = NSHostingView(rootView: LanguageRoot { GuideRootView(model: model) })
        // The window size is fixed here; don't let SwiftUI add the title bar inset on top of it
        hosting.sizingOptions = []
        window.contentView = hosting
        window.setFrame(centeredFrame(for: size), display: false)

        self.window = window
        self.model = model

        // While the guide is open the app gets a Dock icon, so it is easy to come back from System Settings
        NSApp.setActivationPolicy(.regular)
        installGuideMenu()
        model.start()
        bringToFront()
    }

    func bringToFront() {
        guard let window else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func finish(openHub: Bool) {
        UserDefaults.standard.set(true, forKey: Self.completedKey)
        window?.close()
        if openHub {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                FloatingHubPanelController.shared.show()
            }
        }
    }

    /// Called from applicationWillTerminate: a guide that is still open continues on the next launch.
    func rememberStepForRelaunch() {
        guard isVisible, let model else { return }
        UserDefaults.standard.set(model.step.rawValue, forKey: Self.resumeKey)
        UserDefaults.standard.set(model.tipIndex, forKey: Self.resumeTipKey)
    }

    /// Quits and reopens Quintfold (Screen Recording only takes effect in a fresh process).
    private func relaunch() {
        rememberStepForRelaunch()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c",
            "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$0\"",
            Bundle.main.bundlePath,
            String(ProcessInfo.processInfo.processIdentifier)
        ]
        do {
            try task.run()
        } catch {
            return
        }
        NSApp.terminate(nil)
    }

    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(true, forKey: Self.completedKey)
        model?.stop()
        restoreMenu()
        NSApp.setActivationPolicy(.accessory)
        // Release after AppKit has finished closing the window
        DispatchQueue.main.async { [weak self] in
            self?.window?.delegate = nil
            self?.window = nil
            self?.model = nil
        }
    }

    private func centeredFrame(for size: CGSize) -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            return NSRect(origin: .zero, size: size)
        }
        return NSRect(
            x: (visible.midX - size.width / 2).rounded(),
            y: (visible.midY - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }

    /// Minimal menu bar while the app is a regular (Dock) app. ⌘Q is left out on purpose so the hub
    /// panel never quits Quintfold by accident; the menu is removed again when the guide closes.
    private func installGuideMenu() {
        savedMainMenu = NSApp.mainMenu
        NSApp.mainMenu = makeGuideMenu()
    }

    private func makeGuideMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Quintfold")
        appMenu.addItem(withTitle: L("关闭新手引导", "Close Getting Started"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("退出 Quintfold", "Quit Quintfold"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        appItem.submenu = appMenu
        main.addItem(appItem)
        return main
    }

    private func restoreMenu() {
        NSApp.mainMenu = savedMainMenu
        savedMainMenu = nil
    }
}

// MARK: - Layout

enum GuideLayout {
    static let windowSize = CGSize(width: 1140, height: 650)
    static let sidebarWidth: CGFloat = 212
}

struct GuideRootView: View {
    @ObservedObject var model: GuideModel

    var body: some View {
        HStack(spacing: 0) {
            GuideSidebar(model: model)
                .frame(width: GuideLayout.sidebarWidth)
                .frame(maxHeight: .infinity)
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    GuideStepPage(model: model, step: model.step)
                        .id(model.step)
                        .transition(.asymmetric(
                            insertion: .offset(x: model.forward ? 36 : -36).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                GuideNavBar(model: model)
            }
            .padding(.horizontal, 34)
            .padding(.top, 34)
            .padding(.bottom, 22)
        }
        .frame(width: GuideLayout.windowSize.width, height: GuideLayout.windowSize.height)
        .ignoresSafeArea()
    }
}

struct GuideSidebar: View {
    @ObservedObject var model: GuideModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                GuideQuintfoldIcon(size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Quintfold").font(.system(size: 14, weight: .bold))
                    Text(L("新手引导", "Getting Started")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 16)

            ForEach(GuideStep.allCases) { step in
                GuideSidebarRow(step: step, model: model)
            }

            Spacer(minLength: 10)

            GuideLanguagePicker()
                .padding(.horizontal, 6)
                .padding(.bottom, 8)

            VStack(alignment: .leading, spacing: 5) {
                Label(L("随时可以再看", "Come back anytime"), systemImage: "questionmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                (AppLocale.isEnglish
                 ? Text("The \(Image(systemName: "questionmark")) button at the panel’s top right, or right-click the \(Image(systemName: "square.grid.2x2.fill")) menu bar icon → “Getting Started”")
                 : Text("面板右上角 \(Image(systemName: "questionmark")) 按钮，或菜单栏 \(Image(systemName: "square.grid.2x2.fill")) 图标右键 →「新手引导」"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        }
        .padding(.top, 48)
        .padding(.horizontal, 12)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(FrostedGlassBackground(material: .sidebar, blendingMode: .behindWindow))
    }
}

/// Language switch in the guide sidebar, so a first-time user can pick a language before anything else.
struct GuideLanguagePicker: View {
    @ObservedObject private var language = LanguageManager.shared

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "globe")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            // Bilingual label: findable even by someone who switched to a language they cannot read
            Picker("语言 Language", selection: $language.choice) {
                ForEach(AppLanguage.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
        .help("语言 Language")
    }
}

struct GuideSidebarRow: View {
    let step: GuideStep
    @ObservedObject var model: GuideModel

    var body: some View {
        let mark = model.mark(for: step)
        let current = mark == .current
        Button {
            model.go(to: step)
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    Circle().fill(circleFill(mark))
                    Image(systemName: glyph(mark))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(glyphColor(mark))
                }
                .frame(width: 22, height: 22)
                Text(step.title)
                    .font(.system(size: 12.5, weight: current ? .semibold : .regular))
                    .foregroundStyle(Color.primary.opacity(current ? 1 : 0.8))
                Spacer(minLength: 4)
                if let badge = model.badge(for: step) {
                    Text(badge.text)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(badge.color)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(current ? Color.accentColor.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }

    private func glyph(_ mark: GuideModel.SidebarMark) -> String {
        switch mark {
        case .done: return "checkmark"
        case .warning: return "exclamationmark"
        case .current, .todo: return step.symbol
        }
    }

    private func circleFill(_ mark: GuideModel.SidebarMark) -> Color {
        switch mark {
        case .current: return Color.accentColor
        case .done: return Color.green
        case .warning: return Color.orange
        case .todo: return Color.primary.opacity(0.08)
        }
    }

    private func glyphColor(_ mark: GuideModel.SidebarMark) -> Color {
        mark == .todo ? Color.primary.opacity(0.5) : Color.white
    }
}

struct GuideNavBar: View {
    @ObservedObject var model: GuideModel

    var body: some View {
        let primary = model.primary
        ZStack {
            HStack(spacing: 6) {
                ForEach(GuideStep.allCases) { step in
                    Capsule()
                        .fill(step == model.step ? Color.accentColor : Color.primary.opacity(0.16))
                        .frame(width: step == model.step ? 18 : 6, height: 6)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: model.step)

            HStack(spacing: 14) {
                if model.step != .welcome {
                    Button {
                        model.back()
                    } label: {
                        Label(L("上一步", "Back"), systemImage: "chevron.left")
                    }
                    .buttonStyle(GuideSecondaryButtonStyle())
                }
                Spacer()
                if let secondary = model.secondaryTitle {
                    Button(secondary) {
                        model.performSecondary()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                }
                Button {
                    model.performPrimary()
                } label: {
                    HStack(spacing: 6) {
                        Text(primary.title)
                        if let symbol = primary.symbol {
                            Image(systemName: symbol)
                        }
                    }
                }
                .buttonStyle(GuidePrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(height: 40)
        .padding(.top, 10)
    }
}

struct GuidePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(Capsule().fill(Color.accentColor))
            .shadow(color: Color.accentColor.opacity(0.35), radius: 6, y: 2)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(Capsule())
    }
}

struct GuideSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Color.primary.opacity(0.8))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.14 : 0.08)))
            .contentShape(Capsule())
    }
}

// MARK: - Shared page pieces

struct GuidePageLayout<Stage: View, Side: View>: View {
    let step: GuideStep
    let title: String
    let subtitle: String
    private let stage: Stage
    private let side: Side

    init(step: GuideStep, title: String, subtitle: String, @ViewBuilder stage: () -> Stage, @ViewBuilder side: () -> Side) {
        self.step = step
        self.title = title
        self.subtitle = subtitle
        self.stage = stage()
        self.side = side()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            GuideHeader(eyebrow: step.eyebrow, title: title, subtitle: subtitle)
            HStack(alignment: .top, spacing: 24) {
                stage
                VStack(alignment: .leading, spacing: 12) {
                    side
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GuideHeader: View {
    let eyebrow: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(eyebrow)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.system(size: 24, weight: .bold))
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct GuideInstructionList: View {
    let items: [String]
    var doneCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(items.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: 9) {
                    ZStack {
                        Circle().fill(index < doneCount ? Color.green : Color.accentColor.opacity(0.15))
                        if index < doneCount {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.white)
                        } else {
                            Text("\(index + 1)")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(width: 19, height: 19)
                    Text(LocalizedStringKey(items[index]))
                        .font(.system(size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 1)
                }
            }
        }
    }
}

struct GuideStatusBadge: View {
    let granted: Bool
    let grantedText: String
    let pendingText: String
    var waiting = false

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if granted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(Color.green)
                        .transition(.scale.combined(with: .opacity))
                } else if waiting {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(Color.orange)
                }
            }
            .frame(width: 20, height: 20)
            Text(granted ? grantedText : pendingText)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(granted ? Color.green : Color.primary.opacity(0.85))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill((granted ? Color.green : Color.orange).opacity(0.12))
        )
    }
}

struct GuideTipBox: View {
    let symbol: String
    var tint: Color = .orange
    let text: Text

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            text
                .font(.system(size: 12))
                .foregroundStyle(Color.primary.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(0.11)))
    }
}

struct GuideSwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}

struct GuideFeatureRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.gradient))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Pages

struct GuideStepPage: View {
    @ObservedObject var model: GuideModel
    let step: GuideStep

    var body: some View {
        switch step {
        case .welcome: WelcomePage()
        case .accessibility: AccessibilityPage(model: model)
        case .screenRecording: ScreenRecordingPage(model: model)
        case .browsers: BrowsersPage(model: model)
        case .summon: SummonPage(model: model)
        case .basics: BasicsPage(model: model)
        case .finish: FinishPage(model: model)
        }
    }
}

struct WelcomePage: View {
    var body: some View {
        GuidePageLayout(
            step: .welcome,
            title: L("欢迎使用 Quintfold 👋", "Welcome to Quintfold 👋"),
            subtitle: L("一个手势呼出所有应用、窗口和浏览器标签页，点一下就直达。接下来大约 1 分钟，一步一步带你设置好。",
                        "One gesture brings up every app, window and browser tab, one click away. The next minute or so walks you through the setup, step by step.")
        ) {
            WelcomeDemo()
        } side: {
            GuideFeatureRow(
                symbol: "hand.point.up.left.fill", tint: .blue,
                title: L("一个手势呼出", "One gesture away"),
                detail: L("五指在触控板上捏合，或按 ⌥ Option + Tab", "Pinch in with five fingers on the trackpad, or press ⌥ Option + Tab")
            )
            GuideFeatureRow(
                symbol: "macwindow.on.rectangle", tint: .purple,
                title: L("精准到每个窗口", "Down to every window"),
                detail: L("悬停图标，列出所有窗口和浏览器标签页，还能预览画面", "Hover an icon to list its windows and browser tabs, with live previews")
            )
            GuideFeatureRow(
                symbol: "character.cursor.ibeam", tint: .orange,
                title: L("打字就能搜", "Just type to search"),
                detail: L("支持拼音首字母，回车直达", "Any part of a name, then Return")
            )
            GuideTipBox(
                symbol: "list.number",
                tint: .blue,
                text: Text(md: "接下来：**开 2 个权限** → **学会呼出** → **看 7 个小技巧**。每一步都有动画，跟着做就行。",
                           "Next: **turn on 2 permissions** → **learn to open the panel** → **see 7 quick tips**. Every step is animated; just follow along.")
            )
            .padding(.top, 4)
        }
    }
}

struct AccessibilityPage: View {
    @ObservedObject var model: GuideModel

    var body: some View {
        let waiting = model.openedSettings.contains(.accessibility)
        GuidePageLayout(
            step: .accessibility,
            title: L("开启「辅助功能」权限", "Turn On Accessibility"),
            subtitle: L("用来读取每个窗口的标题，才能精准切换到某一个窗口。只在本机读取，不会上传任何内容。",
                        "Needed to read each window’s title so you can switch to exactly that window. Everything stays on this Mac; nothing is uploaded.")
        ) {
            PermissionDemo(kind: .accessibility)
        } side: {
            GuideStatusBadge(
                granted: model.axGranted,
                grantedText: L("已开启，点「下一步」继续", "On. Click “Next” to continue"),
                pendingText: waiting
                    ? L("等你打开开关…（打开后自动回来）", "Waiting for the switch… (comes back here on its own)")
                    : L("还没开启", "Not on yet"),
                waiting: waiting
            )
            GuideInstructionList(items: [
                L("点右下角 **打开系统设置**（如果弹出提示，也点「打开系统设置」）",
                  "Click **Open System Settings** at the bottom right (if macOS asks, click “Open System Settings” there too)"),
                L("在列表里找到 **Quintfold**，打开右边的开关", "Find **Quintfold** in the list and turn on its switch"),
                L("按指纹或输入 **开机密码** 确认", "Confirm with Touch ID or your **login password**"),
                L("打开后会自动回到这里，显示 ✓ 就完成了", "You’ll come back here automatically; a ✓ means it’s done")
            ], doneCount: model.axGranted ? 4 : 0)
            GuideTipBox(
                symbol: "lightbulb.fill",
                text: Text(md: "列表里没有 Quintfold？点列表下方的 **＋**，在「应用程序」里选中 **Quintfold**，再打开开关。",
                           "Quintfold not in the list? Click **+** below it, choose **Quintfold** in Applications, then turn on the switch.")
            )
        }
    }
}

struct ScreenRecordingPage: View {
    @ObservedObject var model: GuideModel

    var body: some View {
        let waiting = model.openedSettings.contains(.screenRecording)
        GuidePageLayout(
            step: .screenRecording,
            title: L("开启「屏幕录制」权限", "Turn On Screen Recording"),
            subtitle: L("用来在你悬停窗口或标签页时显示画面预览。画面只在内存里临时保存，不录像、不上传。",
                        "Needed to show a preview when you hover a window or tab. Pictures are kept briefly in memory only: nothing is recorded or uploaded.")
        ) {
            PermissionDemo(kind: .screenRecording)
        } side: {
            GuideStatusBadge(
                granted: model.screenGranted,
                grantedText: L("已开启，点「下一步」继续", "On. Click “Next” to continue"),
                pendingText: waiting ? L("等你打开开关…", "Waiting for the switch…") : L("还没开启", "Not on yet"),
                waiting: waiting
            )
            GuideInstructionList(items: [
                L("点右下角 **打开系统设置**", "Click **Open System Settings** at the bottom right"),
                L("在「屏幕与系统音频录制」里找到 **Quintfold**，打开开关", "Under “Screen & System Audio Recording”, find **Quintfold** and turn on its switch"),
                L("按指纹或输入 **开机密码** 确认", "Confirm with Touch ID or your **login password**"),
                L("弹出提示时点 **退出并重新打开**，会自动回到这一步", "When asked, click **Quit & Reopen**; you’ll land back on this step")
            ], doneCount: model.screenGranted ? 4 : 0)
            if waiting && !model.screenGranted {
                VStack(alignment: .leading, spacing: 7) {
                    Text(L("开关已经打开，这里还是没变成 ✓？", "Switch is on but still no ✓ here?"))
                        .font(.system(size: 12, weight: .semibold))
                    Text(L("macOS 要重新启动 Quintfold 才生效。点下面的按钮，会自动重启并回到这一步。",
                           "macOS applies it only after Quintfold restarts. Click the button below to restart and come back to this step."))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        model.relaunch()
                    } label: {
                        Label(L("重新启动 Quintfold", "Restart Quintfold"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(GuideSecondaryButtonStyle())
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.10)))
            }
        }
    }
}

struct BrowsersPage: View {
    @ObservedObject var model: GuideModel

    var body: some View {
        GuidePageLayout(
            step: .browsers,
            title: L("允许读取浏览器标签页", "Allow Reading Browser Tabs"),
            subtitle: L("允许后，悬停浏览器图标就能看到每一个标签页并直接切换。每个浏览器只需要允许一次，不需要可以跳过。",
                        "Then hovering a browser icon shows every tab, and you can jump straight to one. Each browser asks only once; skip this if you don’t need it.")
        ) {
            AutomationDemo()
        } side: {
            if model.browsers.isEmpty {
                GuideTipBox(
                    symbol: "info.circle.fill",
                    tint: .blue,
                    text: Text(md: "现在没有打开 Safari、Chrome 等浏览器。以后第一次悬停浏览器图标时，会弹出同样的窗口，点 **允许** 就行。",
                               "No browser such as Safari or Chrome is open right now. The first time you hover a browser icon, the same prompt appears; just click **Allow**.")
                )
            } else {
                Text(L("正在运行的浏览器", "Running browsers"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(model.browsers) { browser in
                    GuideBrowserConsentRow(
                        item: browser,
                        onAllow: { model.askBrowser(browser.bundleId) },
                        onOpenSettings: { model.openAutomationSettings() }
                    )
                }
                if model.browsers.allSatisfy({ $0.status == .granted }) {
                    GuideStatusBadge(granted: true, grantedText: L("都已允许，点「下一步」继续", "All allowed. Click “Next” to continue"), pendingText: "")
                        .padding(.top, 2)
                } else {
                    GuideInstructionList(items: [
                        L("点浏览器右边的 **允许读取**", "Click **Allow Access** next to a browser"),
                        L("在弹出的系统窗口里点 **允许**", "Click **Allow** in the macOS prompt")
                    ])
                    .padding(.top, 2)
                }
            }
            Text(L("Arc、Firefox、ChatGPT Atlas 通过「辅助功能」读取标签页，不需要这一步。",
                   "Arc, Firefox and ChatGPT Atlas tabs are read through Accessibility, so they skip this step."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct GuideBrowserConsentRow: View {
    let item: GuideModel.BrowserConsent
    let onAllow: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: item.icon)
                .resizable()
                .frame(width: 22, height: 22)
            Text(item.name)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 6)
            trailing
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
    }

    @ViewBuilder
    private var trailing: some View {
        if item.asking {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L("请在弹窗里点「允许」", "Click “Allow” in the prompt")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        } else {
            switch item.status {
            case .granted?:
                Label(L("已允许", "Allowed"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.green)
            case .denied?:
                Button(L("已拒绝 · 去系统设置打开", "Denied · Turn On in System Settings"), action: onOpenSettings)
                    .buttonStyle(GuideSecondaryButtonStyle())
            default:
                Button(L("允许读取", "Allow Access"), action: onAllow)
                    .buttonStyle(GuideSecondaryButtonStyle())
            }
        }
    }
}

struct SummonPage: View {
    @ObservedObject var model: GuideModel

    var body: some View {
        GuidePageLayout(
            step: .summon,
            title: L("呼出和收起面板", "Open and Close the Panel"),
            subtitle: L("这是最常用的两个动作。看一遍动画，然后亲手试一下。", "The two moves you’ll use most. Watch the animation once, then try it yourself.")
        ) {
            SummonDemo()
        } side: {
            GuideSummonCard(state: model.summonState)
            if model.trackpadCount == 0 {
                GuideTipBox(
                    symbol: "exclamationmark.triangle.fill",
                    text: Text(md: "没检测到触控板？用 **⌥ Option + Tab** 一样可以。", "No trackpad detected? **⌥ Option + Tab** works just as well.")
                )
            }
            GuideSwitchRow(
                title: L("屏蔽系统五指捏合（推荐）", "Block the System Five-Finger Pinch (Recommended)"),
                detail: L("只屏蔽向内捏合弹出的系统「App」，保留五指张开显示桌面",
                          "Blocks macOS’s “Apps” screen on pinch-in while keeping five-finger spread for Show Desktop"),
                isOn: Binding(get: { model.systemPinchDisabled }, set: { model.setSystemPinchDisabled($0) })
            )
            GuideTipBox(
                symbol: "menubar.rectangle",
                tint: .blue,
                text: AppLocale.isEnglish
                    ? Text("You can also click the \(Image(systemName: "square.grid.2x2.fill")) icon in the menu bar: left-click to open, right-click for settings.")
                    : Text("也可以点屏幕右上角菜单栏的 \(Image(systemName: "square.grid.2x2.fill")) 图标：左键呼出，右键设置。")
            )
        }
    }
}

struct GuideSummonCard: View {
    let state: GuideModel.SummonState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tint)
                    .symbolEffect(.bounce, value: state)
                Text(title)
                    .font(.system(size: 14, weight: .bold))
            }
            Text(LocalizedStringKey(detail))
                .font(.system(size: 12.5))
                .foregroundStyle(Color.primary.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.12)))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(0.35), lineWidth: 1)
        )
    }

    private var icon: String {
        switch state {
        case .waiting: return "hand.point.up.left.fill"
        case .opened: return "checkmark.circle.fill"
        case .closed: return "sparkles"
        }
    }

    private var tint: Color {
        switch state {
        case .waiting: return Color.accentColor
        case .opened: return Color.green
        case .closed: return Color.orange
        }
    }

    private var title: String {
        switch state {
        case .waiting: return L("现在试一试 👇", "Try it now 👇")
        case .opened: return L("面板出来了！", "There’s the panel!")
        case .closed: return L("学会了 🎉", "Got it 🎉")
        }
    }

    private var detail: String {
        switch state {
        case .waiting: return L("五指放在触控板上 **向内捏合**，或者按 **⌥ Option + Tab**。",
                                "Put five fingers on the trackpad and **pinch in**, or press **⌥ Option + Tab**.")
        case .opened: return L("现在 **五指张开**、按 **Esc**，或点面板外面的空白处，把它收起来。",
                               "Now **spread five fingers**, press **Esc**, or click outside the panel to close it.")
        case .closed: return L("以后随时这样呼出和收起。点「下一步」看看基本操作。",
                               "That’s how you open and close it from now on. Click “Next” for the basics.")
        }
    }
}

struct BasicsPage: View {
    @ObservedObject var model: GuideModel

    var body: some View {
        let tip = GuideTip.all[min(model.tipIndex, GuideTip.all.count - 1)]
        VStack(alignment: .leading, spacing: 14) {
            GuideHeader(
                eyebrow: GuideStep.basics.eyebrow,
                title: L("基本操作 · 7 个小技巧", "The Basics · 7 Quick Tips"),
                subtitle: L("每个技巧都有动画演示，看一遍就会。点编号切换，或者点右下角「下一条技巧」。",
                            "Each tip comes with an animation; one look is enough. Click a number to jump, or “Next Tip” at the bottom right.")
            )
            tipSelector
            HStack(alignment: .top, spacing: 24) {
                GuideTipDemo(index: tip.id)
                    .id(tip.id)
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("技巧 \(tip.id + 1) / \(GuideTip.all.count)", "Tip \(tip.id + 1) of \(GuideTip.all.count)"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(tip.title)
                        .font(.system(size: 17, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(LocalizedStringKey(tip.detail))
                        .font(.system(size: 13))
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let extra = tip.extra {
                        GuideTipBox(symbol: "lightbulb.fill", text: Text(LocalizedStringKey(extra)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(tip.id)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tipSelector: some View {
        HStack(spacing: 6) {
            ForEach(GuideTip.all) { tip in
                let selected = tip.id == model.tipIndex
                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        model.tipIndex = tip.id
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(tip.id + 1)").font(.system(size: 10.5, weight: .bold))
                        Text(tip.short).font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    }
                    .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.75))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.07)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
        }
    }
}

struct FinishPage: View {
    @ObservedObject var model: GuideModel

    var body: some View {
        GuidePageLayout(
            step: .finish,
            title: L("设置完成，开始用吧 🎉", "All set. Enjoy 🎉"),
            subtitle: L("以后随时五指捏合或按 ⌥ Option + Tab 呼出 Quintfold。左边是速查卡，忘了随时回来看。",
                        "Pinch with five fingers or press ⌥ Option + Tab to open Quintfold anytime. The cheat sheet on the left is here whenever you need it.")
        ) {
            GuideCheatSheet()
        } side: {
            Text(L("权限状态", "Permissions"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            GuideFinishStatusRow(title: L("辅助功能", "Accessibility"), detail: L("窗口精准切换", "Switch to any single window"), granted: model.axGranted) {
                model.go(to: .accessibility)
            }
            GuideFinishStatusRow(title: L("屏幕录制", "Screen Recording"), detail: L("悬停预览画面", "Previews on hover"), granted: model.screenGranted) {
                model.go(to: .screenRecording)
            }
            Text(L("常用设置", "Settings"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            GuideSwitchRow(
                title: L("开机自动启动", "Open at Login"),
                detail: L("开机后在后台待命，随时呼出", "Waits in the background, ready whenever you are"),
                isOn: Binding(get: { model.loginItemEnabled }, set: { model.setLoginItem($0) })
            )
            GuideSwitchRow(
                title: L("屏蔽系统五指捏合", "Block the System Five-Finger Pinch"),
                detail: L("只屏蔽向内捏合弹出的系统「App」，保留五指张开显示桌面",
                          "Blocks macOS’s “Apps” screen on pinch-in while keeping five-finger spread for Show Desktop"),
                isOn: Binding(get: { model.systemPinchDisabled }, set: { model.setSystemPinchDisabled($0) })
            )
        }
    }
}

struct GuideFinishStatusRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let fix: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(granted ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if granted {
                Text(L("已开启", "On"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.green)
            } else {
                Button(L("去开启", "Turn On"), action: fix)
                    .buttonStyle(GuideSecondaryButtonStyle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}

/// Quick-reference card on the last page.
struct GuideCheatSheet: View {
    /// Computed, not stored: the text follows the language switch.
    private static var items: [(symbol: String, title: String, detail: String)] { [
        ("arrow.down.right.and.arrow.up.left", L("呼出", "Open"), L("五指捏合 · ⌥Tab · 菜单栏图标", "Pinch in · ⌥Tab · menu bar icon")),
        ("arrow.up.left.and.arrow.down.right", L("收起", "Close"), L("五指张开 · Esc · 点空白处", "Spread out · Esc · click outside")),
        ("cursorarrow.click", L("切换", "Switch"), L("单击图标 → 最近的窗口", "Click icon → latest window")),
        ("macwindow.on.rectangle", L("看窗口", "Windows"), L("悬停图标 → 窗口 / 标签页", "Hover icon → windows / tabs")),
        ("character.cursor.ibeam", L("搜索", "Search"), L("直接打字 · 拼音首字母 · 回车", "Just type · Return")),
        ("pin.fill", L("置顶", "Pin"), L("拖到「常用」· 或右键置顶", "Drag to “Pinned” · or right-click")),
        ("command", L("秒开", "Quick Open"), L("⌘1 ~ ⌘9 打开常用前 9 个", "⌘1 ~ ⌘9: first 9 pinned")),
        ("hand.draw", L("分类", "Categories"), L("双指左右滑切换", "Two-finger swipe"))
    ] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.rectangle")
                    .foregroundStyle(Color.accentColor)
                Text(L("速查卡", "Cheat Sheet")).font(.system(size: 14, weight: .bold))
                Spacer()
                Text(L("截个图存着也行 😉", "Worth a screenshot 😉"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Grid(horizontalSpacing: 9, verticalSpacing: 9) {
                ForEach(0..<4, id: \.self) { row in
                    GridRow {
                        cell(Self.items[row * 2])
                        cell(Self.items[row * 2 + 1])
                    }
                }
            }
        }
        .padding(16)
        .frame(width: GuideMetrics.display.width, height: GuideMetrics.display.height, alignment: .topLeading)
        .background(GuideStageBackdrop())
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
        )
    }

    private func cell(_ item: (symbol: String, title: String, detail: String)) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 13, weight: .bold))
                Text(item.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.55))
        )
    }
}
