import AppKit
import SwiftUI

// MARK: - Appearance (浅色 / 深色 / 自动)

enum AppearanceMode: String, CaseIterable, Identifiable {
    case auto
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return L("自动（跟随系统）", "Automatic (System)")
        case .light: return L("浅色", "Light")
        case .dark: return L("深色", "Dark")
        }
    }

    var symbol: String {
        switch self {
        case .auto: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    /// nil = follow the system setting live.
    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Remembers the chosen appearance and applies it to every window of the app
/// (hub panel, window picker popover, preview card, menus).
@MainActor
final class AppearanceManager: ObservableObject {
    static let shared = AppearanceManager()
    private static let key = "com.kenny.quintfold.appearanceMode"

    @Published var mode: AppearanceMode {
        didSet {
            guard mode != oldValue else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: Self.key)
            apply()
        }
    }

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.key) ?? ""
        mode = AppearanceMode(rawValue: saved) ?? .auto
    }

    func apply() {
        NSApp.appearance = mode.nsAppearance
    }
}

// MARK: - Shared Look

enum HubTheme {
    static let cornerRadius: CGFloat = 30
    static let hairline = Color.primary.opacity(0.10)
    /// Chip / round-button face: near-white on the warm-gray light panel, faint tint in dark mode.
    static let fill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedWhite: 1.0, alpha: 0.07)
            : NSColor(calibratedWhite: 1.0, alpha: 0.82)
    })
    static let running = Color.green
    /// Near-opaque surface for floating cards that cannot sit on live glass (preview card).
    static let cardFill = Color(nsColor: .windowBackgroundColor).opacity(0.97)
    /// Text / glyph color on top of a `Color.primary` filled shape.
    static let onPrimary = Color(nsColor: .windowBackgroundColor)
}

/// Liquid Glass on macOS 26+, frosted visual effect on older systems.
struct HubGlassBackground: NSViewRepresentable {
    var cornerRadius: CGFloat = HubTheme.cornerRadius

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            // Veil keeps text readable over busy windows; light mode uses a warm gray (Spotlight-like) instead of white
            glass.tintColor = NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(calibratedWhite: 0.08, alpha: 0.42)
                    : NSColor(srgbRed: 0.918, green: 0.898, blue: 0.902, alpha: 0.78)
            }
            return glass
        }
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if #available(macOS 26.0, *), let glass = nsView as? NSGlassEffectView {
            glass.cornerRadius = cornerRadius
        }
    }
}

/// Round toolbar button face (appearance / settings).
struct GlassCircleLabel: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.primary.opacity(0.78))
            .frame(width: 34, height: 34)
            .background(Circle().fill(HubTheme.fill))
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .contentShape(Circle())
    }
}

enum HubFilter: String, CaseIterable, Hashable {
    case all
    case pinned
    case running
    case windows
    case apps

    var title: String {
        switch self {
        case .all: return L("全部", "All")
        case .pinned: return L("常用", "Pinned")
        case .running: return L("运行中", "Running")
        case .windows: return L("窗口", "Windows")
        case .apps: return L("应用", "Apps")
        }
    }

    /// Left-to-right position of the chip.
    var order: Int {
        Self.allCases.firstIndex(of: self) ?? 0
    }

    /// Chip `step` places to the right (negative = left); nil past either end (no wrap-around).
    func neighbor(_ step: Int) -> HubFilter? {
        let cases = Self.allCases
        let target = order + step
        return cases.indices.contains(target) ? cases[target] : nil
    }

    /// Posted by the panel for a two-finger horizontal swipe; userInfo["step"] is +1 (next) or -1 (previous).
    static let swipeNotification = Notification.Name("com.kenny.quintfold.filterSwipe")
}

/// Which chip the hub opens on: the default the user fixed by right-clicking a chip,
/// otherwise whichever chip they clicked last.
@MainActor
final class HubFilterPreference: ObservableObject {
    static let shared = HubFilterPreference()
    private static let lastKey = "com.kenny.quintfold.lastFilter"
    private static let fixedKey = "com.kenny.quintfold.defaultFilter"

    /// Set via right-click → 设为默认; nil = open on the last clicked chip.
    @Published private(set) var fixedDefault: HubFilter?
    private var lastSelected: HubFilter

    var openingFilter: HubFilter { fixedDefault ?? lastSelected }

    private init() {
        let defaults = UserDefaults.standard
        lastSelected = HubFilter(rawValue: defaults.string(forKey: Self.lastKey) ?? "") ?? .all
        fixedDefault = HubFilter(rawValue: defaults.string(forKey: Self.fixedKey) ?? "")
    }

    /// Called only for chip clicks, so opening on the fixed default never overwrites the real last choice.
    func rememberSelection(_ filter: HubFilter) {
        guard filter != lastSelected else { return }
        lastSelected = filter
        UserDefaults.standard.set(filter.rawValue, forKey: Self.lastKey)
    }

    func setFixedDefault(_ filter: HubFilter?) {
        fixedDefault = filter
        if let filter {
            UserDefaults.standard.set(filter.rawValue, forKey: Self.fixedKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.fixedKey)
        }
    }
}

// MARK: - Hub Layout (search header · filter chips · content)

extension HubContentView {
    var body: some View {
        ZStack {
            HubGlassBackground()

            // Keyed on the language: a switch rebuilds every row with the new text (the hub's own state stays)
            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 26)
                    .padding(.top, 20)
                    .padding(.bottom, 14)

                if !store.isSearching {
                    chipsBar
                        .padding(.horizontal, 26)
                        .padding(.bottom, 14)
                }

                Rectangle()
                    .fill(HubTheme.hairline)
                    .frame(height: 1)
                    .padding(.horizontal, 26)

                permissionBanner

                ScrollView(.vertical, showsIndicators: false) {
                    // ZStack keeps the outgoing and incoming chip pages on top of each other while they cross-fade
                    ZStack(alignment: .top) {
                        Group {
                            if store.isSearching {
                                searchResultsBody
                            } else if filter == .windows {
                                allWindowsBody
                            } else if filter == .apps {
                                allAppsBody
                            } else {
                                defaultSectionsBody
                            }
                        }
                        .padding(.horizontal, 26)
                        .padding(.vertical, 18)
                        .id(filter)
                        .transition(.asymmetric(
                            insertion: .offset(x: filterSlideForward ? 34 : -34).combined(with: .opacity),
                            removal: .opacity
                        ))
                    }
                }
            }
            .id(language.isEnglish)
        }
        .clipShape(RoundedRectangle(cornerRadius: HubTheme.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HubTheme.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
        .onAppear {
            isSearchFocused = true
            systemPinchDisabled = SystemGestureManager.isSystemPinchDisabled
            loginItemEnabled = LoginItemManager.isEnabled
        }
        .onChange(of: store.searchQuery) { _, _ in
            // Result rows are rebuilt while typing: never leave a preview pointing at a stale row
            PreviewPanelController.shared.dismiss(animated: false)
            // Typing swaps the icon grids out, which kills an in-flight drag without an end event
            if drag != nil { cancelDrag() }
        }
        .onChange(of: filter) { _, _ in
            PreviewPanelController.shared.dismiss(animated: false)
            activePopoverAppId = nil
            if drag != nil { cancelDrag() }
        }
        .onReceive(NotificationCenter.default.publisher(for: HubFilter.swipeNotification)) { note in
            guard let step = note.userInfo?["step"] as? Int else { return }
            stepFilter(by: step)
        }
        .onReceive(NotificationCenter.default.publisher(for: FloatingHubPanelController.didOpenNotification)) { _ in
            activePopoverAppId = nil
            filter = filterPreference.openingFilter
            if drag != nil { cancelDrag() }
            systemPinchDisabled = SystemGestureManager.isSystemPinchDisabled
            loginItemEnabled = LoginItemManager.isEnabled
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                isSearchFocused = true
            }
        }
    }

    // MARK: Header: large borderless search + two round buttons

    var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.secondary)

            TextField(L("搜索应用、窗口、标签页", "Search apps, windows, tabs"), text: $store.searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 23, weight: .regular))
                .foregroundStyle(.primary)
                .focused($isSearchFocused)
                .help(L("支持中文、英文、全拼与拼音首字母，回车直达第一个结果",
                        "Type any part of a name (pinyin works too); Return opens the first result"))

            if !store.searchQuery.isEmpty {
                Button {
                    store.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }

            Button {
                openGuide(.basics)
            } label: {
                GlassCircleLabel(symbol: "questionmark")
            }
            .buttonStyle(.plain)
            .help(L("使用教程：每个操作都有动画演示", "Tips: every move, shown as an animation"))

            Menu {
                Picker(L("外观", "Appearance"), selection: $appearance.mode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                GlassCircleLabel(symbol: appearance.mode.symbol)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("外观：浅色 / 深色 / 自动", "Appearance: Light / Dark / Automatic"))

            settingsMenu
        }
    }

    private var settingsMenu: some View {
        Menu {
            Button(L("添加文件或文件夹到常用…", "Add File or Folder to Pinned…")) {
                PinnedFileService.presentAddPanel()
            }

            Divider()

            Toggle(L("在「正在运行」中不重复显示常用应用", "Hide Pinned Apps from “Running”"), isOn: $store.hidePinnedFromRunningSection)

            Toggle(L("屏蔽系统自带五指聚焦搜索", "Block System Five-Finger Pinch (Spotlight Apps)"), isOn: Binding(
                get: { systemPinchDisabled },
                set: { next in
                    SystemGestureManager.setSystemPinchDisabledByUser(next)
                    systemPinchDisabled = next
                }
            ))

            Toggle(L("开机自动启动", "Open at Login"), isOn: Binding(
                get: { loginItemEnabled },
                set: { next in
                    LoginItemManager.setEnabled(next)
                    loginItemEnabled = next
                }
            ))

            Button(L("重新校准触控板手势连接", "Reconnect Trackpad Gestures")) {
                TrackpadGestureEngine.shared.restartMultitouch()
            }

            // Bilingual label: findable even by someone who switched to a language they cannot read
            Picker("语言 Language", selection: $language.choice) {
                ForEach(AppLanguage.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)

            if !store.isAccessibilityGranted || !store.isScreenCaptureGranted {
                Section(L("权限", "Permissions")) {
                    if !store.isAccessibilityGranted {
                        Button(L("开启窗口标题精准切换（辅助功能）…", "Turn On Per-Window Switching (Accessibility)…")) {
                            requestAccessibility()
                        }
                    }
                    if !store.isScreenCaptureGranted {
                        Button(L("开启页面预览（屏幕录制）…", "Turn On Page Previews (Screen Recording)…")) {
                            requestScreenCapture()
                        }
                    }
                }
            }

            Section(L("帮助", "Help")) {
                Button(L("🎬 操作提示（动画演示 7 个技巧）…", "🎬 Tips (7 Animated Tricks)…")) {
                    openGuide(.basics)
                }
                Button(L("🧭 新手引导（一步步开权限、学手势）…", "🧭 Getting Started (Permissions & Gestures, Step by Step)…")) {
                    openGuide(.welcome)
                }
            }

            Section {
                Button(L("退出 Quintfold", "Quit Quintfold")) {
                    NSApplication.shared.terminate(nil)
                }
            }
        } label: {
            GlassCircleLabel(symbol: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("设置", "Settings"))
    }

    // MARK: Filter chips

    private var chipsBar: some View {
        HStack(spacing: 7) {
            chip(.all, count: nil)
            chip(.pinned, count: store.pinnedApps.count)
            chip(.running, count: store.totalRunningAppCount)
            chip(.windows, count: store.totalOpenWindowCount)
            chip(.apps, count: store.allAppsCount)
            Spacer()
            Text(L("双指左右滑切换 · ⌥Tab 呼出 · Esc 收起", "Two-finger swipe to switch · ⌥Tab open · Esc close"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
    }

    /// Moves `step` chips right (+) or left (-); stops at either end. Driven by the two-finger swipe.
    func stepFilter(by step: Int) {
        guard !store.isSearching, drag == nil, let next = filter.neighbor(step) else { return }
        filterPreference.rememberSelection(next)
        filterSlideForward = step > 0
        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
            filter = next
        }
    }

    private func chip(_ value: HubFilter, count: Int?) -> some View {
        let selected = filter == value
        let isFixedDefault = filterPreference.fixedDefault == value
        return Button {
            filterPreference.rememberSelection(value)
            filterSlideForward = value.order > filter.order
            withAnimation(.easeOut(duration: 0.15)) {
                filter = value
            }
        } label: {
            HStack(spacing: 5) {
                if isFixedDefault {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .opacity(0.7)
                }
                Text(value.title)
                if let count {
                    Text("\(count)")
                        .opacity(0.6)
                }
            }
            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? HubTheme.onPrimary : Color.primary.opacity(0.72))
            .padding(.horizontal, 13)
            .padding(.vertical, 5.5)
            .background(Capsule().fill(selected ? Color.primary.opacity(0.88) : HubTheme.fill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(isFixedDefault
              ? L("默认分类：每次打开都停在这里（右键取消）", "Default category: the panel always opens here (right-click to undo)")
              : L("右键可设为每次打开的默认分类", "Right-click to make this the category the panel opens on"))
        .contextMenu {
            if isFixedDefault {
                Button(L("取消默认（改为记住上次所选）", "Remove Default (Remember Last Choice Instead)")) {
                    filterPreference.setFixedDefault(nil)
                }
            } else {
                Button(L("📌 设为默认（每次打开显示「\(value.title)」）", "📌 Set as Default (Open on “\(value.title)”)")) {
                    filterPreference.setFixedDefault(value)
                }
            }
            Text(filterPreference.fixedDefault == nil
                 ? L("当前：自动记住上次所选分类", "Now: remembers your last category")
                 : L("当前默认：「\(filterPreference.fixedDefault?.title ?? "")」",
                     "Now: always opens on “\(filterPreference.fixedDefault?.title ?? "")”"))
        }
    }

    // MARK: Permission banner (only while a permission is missing)

    @ViewBuilder
    private var permissionBanner: some View {
        if !store.isAccessibilityGranted {
            bannerRow(
                symbol: "macwindow.on.rectangle",
                text: L("开启「辅助功能」权限后，可读取每个窗口的标题并单独切换",
                        "Allow Accessibility to see every window by its title and switch to it directly"),
                tint: .orange,
                action: requestAccessibility,
                onClose: nil
            )
        } else if !store.isScreenCaptureGranted && !previewHintDismissed {
            bannerRow(
                symbol: "photo.on.rectangle.angled",
                text: L("开启「屏幕录制」权限后，悬停窗口或标签页即可预览画面",
                        "Allow Screen Recording to preview a window or tab when you hover over it"),
                tint: .accentColor,
                action: requestScreenCapture,
                onClose: { previewHintDismissed = true }
            )
        }
    }

    private func bannerRow(
        symbol: String,
        text: String,
        tint: Color,
        action: @escaping () -> Void,
        onClose: (() -> Void)?
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Color.primary.opacity(0.78))
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(L("去开启", "Turn On"), action: action)
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("不再提示（可在设置菜单中开启）", "Don’t show again (turn it on later from the settings menu)"))
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(0.12))
        )
        .padding(.horizontal, 26)
        .padding(.top, 12)
    }

    /// Permission requests go through the guide, which shows an animated walkthrough of System Settings
    /// and ticks itself off once the switch is on.
    private func requestAccessibility() {
        openGuide(.accessibility)
    }

    private func requestScreenCapture() {
        openGuide(.screenRecording)
    }

    private func openGuide(_ step: GuideStep) {
        onDismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            GuideWindowController.shared.show(at: step)
        }
    }

    // MARK: Content helpers

    /// Apps of the running grid: the "运行中" chip always lists every running app, pinned ones included.
    var runningGridApps: [HubAppItem] {
        guard filter == .running else { return store.runningApps }
        let listed = Set(store.runningApps.map(\.bundleId))
        return store.runningApps + store.pinnedApps.filter { $0.isRunning && !listed.contains($0.bundleId) }
    }

    /// "窗口" chip: every open window of every app, one row each.
    var allWindowsBody: some View {
        var seen = Set<String>()
        let apps = (store.runningApps + store.pinnedApps).filter { seen.insert($0.bundleId).inserted }
        let items = apps.flatMap { app in
            app.windows.map { MatchedWindowSearchItem(app: app, window: $0) }
        }
        return VStack(alignment: .leading, spacing: 6) {
            if items.isEmpty {
                Text(store.isAccessibilityGranted
                     ? L("当前没有打开的窗口。", "No windows are open.")
                     : L("开启「辅助功能」权限后，这里会列出所有打开的窗口。",
                         "Allow Accessibility and every open window will be listed here."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 14)
            } else {
                ForEach(items) { item in
                    SearchWindowRow(item: item, isPrimary: false) {
                        onSelectWindow(item.window)
                    }
                }
            }
        }
    }
}
