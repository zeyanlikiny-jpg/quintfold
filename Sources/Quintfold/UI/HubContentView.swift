import AppKit
import SwiftUI

// MARK: - Frosted Glass NSVisualEffectView Wrapper

struct FrostedGlassBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}

// MARK: - Main Hub Content View

struct HubContentView: View {
    @ObservedObject var store: AppWorkspaceStore
    let onSelectApp: (HubAppItem) -> Void
    let onSelectWindow: (AppWindowInfo) -> Void
    let onDismiss: () -> Void

    @FocusState var isSearchFocused: Bool
    @State var activePopoverAppId: String?
    /// Icon being dragged: reorder pinned apps, drag a running app up to pin it, or a pinned one down to unpin it.
    @State var drag: HubDragSession?
    /// Slot in the pinned grid a dragged running app will land in (nil while it's outside the pinned area).
    @State var pinInsertIndex: Int?
    @State var pinnedSlotFrames: [Int: CGRect] = [:]
    @State var runningTileFrames: [String: CGRect] = [:]
    @State var pinnedSectionFrame: CGRect = .zero
    /// Same frame in SwiftUI global space (where Finder file drags report the pointer).
    @State var pinnedSectionGlobalFrame: CGRect = .zero
    /// Files / folders from Finder are hovering the panel.
    @State var fileDropActive: Bool = false
    /// Slot in the pinned grid the hovering files will land in (nil: outside the pinned area → appended).
    @State var fileDropIndex: Int?
    @State var fileDropPlaceholder: HubAppItem?
    @State var systemPinchDisabled: Bool = SystemGestureManager.isSystemPinchDisabled
    @State var loginItemEnabled: Bool = LoginItemManager.isEnabled
    @State var filter: HubFilter = HubFilterPreference.shared.openingFilter
    /// Direction of the last chip change: the incoming page slides in from the right (true) or the left.
    @State var filterSlideForward: Bool = true
    @ObservedObject var filterPreference = HubFilterPreference.shared
    @ObservedObject var appearance = AppearanceManager.shared
    @ObservedObject var language = LanguageManager.shared
    @AppStorage("com.kenny.quintfold.previewHintDismissed") var previewHintDismissed = false

    let gridColumns = [
        GridItem(.adaptive(minimum: 104, maximum: 120), spacing: 12, alignment: .top)
    ]

    // MARK: - Default Two-Section Body (Pinned + Running)

    var defaultSectionsBody: some View {
        let pinned = displayedPinnedApps
        return VStack(alignment: .leading, spacing: 22) {
            // Section 1: Pinned Favorites
            if filter != .running {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(L("常用", "Pinned"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.62))
                    Text(pinnedSectionHint)
                        .font(.system(size: 11.5, weight: isPinAreaTargeted ? .semibold : .regular))
                        .foregroundStyle(isPinAreaTargeted ? HubDrag.pinAccent : Color.primary.opacity(0.40))
                    Spacer()
                }

                if pinned.isEmpty {
                    Text(L("把下方正在运行的图标拖到这里，或从访达拖入脚本 / 文件夹，即可固定在常用区。",
                           "Drag a running app here from below, or drop scripts / folders from Finder, to pin them."))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.primary.opacity(0.45))
                        .padding(.vertical, 12)
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(Array(pinned.enumerated()), id: \.element.id) { index, app in
                            Group {
                                if isPinDropPlaceholder(app) {
                                    // Landing slot of the running app being dragged in
                                    PinDropSlotView(app: app)
                                } else {
                                    AppTileView(
                                        app: app,
                                        shortcutBadge: index < 9 ? "⌘\(index + 1)" : nil,
                                        activePopoverAppId: $activePopoverAppId,
                                        store: store,
                                        onSelectApp: onSelectApp,
                                        onSelectWindow: onSelectWindow,
                                        dragHandlers: dragHandlers(for: app, source: .pinned),
                                        popoverScope: "pinned/"
                                    )
                                    // Leave a faint placeholder in the slot the dragged icon will land in
                                    .opacity(isDragSource(app, .pinned) ? 0.22 : 1.0)
                                }
                            }
                            .background(
                                GeometryReader { proxy in
                                    Color.clear.preference(
                                        key: PinnedSlotFramesKey.self,
                                        value: [index: proxy.frame(in: .named(HubDrag.coordinateSpace))]
                                    )
                                }
                            )
                        }
                    }
                }
            }
            .background(dropZoneHighlight(active: isPinAreaTargeted, tint: HubDrag.pinAccent))
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .preference(
                            key: PinnedSectionFrameKey.self,
                            value: proxy.frame(in: .named(HubDrag.coordinateSpace))
                        )
                        .preference(
                            key: PinnedSectionGlobalFrameKey.self,
                            value: proxy.frame(in: .global)
                        )
                }
            )
            }

            if filter == .all {
                Rectangle()
                    .fill(HubTheme.hairline)
                    .frame(height: 1)
            }

            // Section 2: Currently Running Apps
            if filter != .pinned {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(L("正在运行", "Running"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.62))
                    Text(runningSectionHint)
                        .font(.system(size: 11.5, weight: isUnpinTargeted ? .semibold : .regular))
                        .foregroundStyle(isUnpinTargeted ? HubDrag.unpinAccent : Color.primary.opacity(0.40))
                    Spacer()
                }

                if runningGridApps.isEmpty {
                    Text(store.hidePinnedFromRunningSection
                         ? L("当前打开的程序都已在上方「常用」中显示。", "Every open app is already shown under “Pinned” above.")
                         : L("暂无其他正在运行的桌面程序。", "No other desktop apps are running."))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.primary.opacity(0.45))
                        .padding(.vertical, 14)
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(runningGridApps) { app in
                            AppTileView(
                                app: app,
                                shortcutBadge: nil,
                                activePopoverAppId: $activePopoverAppId,
                                store: store,
                                onSelectApp: onSelectApp,
                                onSelectWindow: onSelectWindow,
                                dragHandlers: filter == .all ? dragHandlers(for: app, source: .running) : nil,
                                popoverScope: "running/"
                            )
                            .opacity(isDragSource(app, .running) ? 0.22 : 1.0)
                            .background(
                                GeometryReader { proxy in
                                    Color.clear.preference(
                                        key: RunningTileFramesKey.self,
                                        value: [app.bundleId: proxy.frame(in: .named(HubDrag.coordinateSpace))]
                                    )
                                }
                            )
                        }
                    }
                }
            }
            .background(dropZoneHighlight(active: isUnpinTargeted, tint: HubDrag.unpinAccent))
            }
        }
        .coordinateSpace(name: HubDrag.coordinateSpace)
        .onPreferenceChange(PinnedSlotFramesKey.self) { frames in
            pinnedSlotFrames = frames
        }
        .onPreferenceChange(RunningTileFramesKey.self) { frames in
            runningTileFrames = frames
        }
        .onPreferenceChange(PinnedSectionFrameKey.self) { frame in
            pinnedSectionFrame = frame
        }
        .onPreferenceChange(PinnedSectionGlobalFrameKey.self) { frame in
            pinnedSectionGlobalFrame = frame
        }
        .onReceive(FileDropCoordinator.shared.$placeholder) { placeholder in
            fileDropPlaceholder = placeholder
        }
        .onReceive(FileDropCoordinator.shared.$location) { location in
            updateFileDrop(at: location)
        }
        .overlay(alignment: .topLeading) {
            dragGhost
        }
    }

    // MARK: - Files Dropped From Finder

    /// Places the landing slot under the pointer while Finder files hover the panel (same rules as
    /// dragging a running app up: over an icon takes its slot, a gap keeps the slot, below the grid appends).
    private func updateFileDrop(at globalLocation: CGPoint?) {
        let coordinator = FileDropCoordinator.shared
        guard let globalLocation else {
            if fileDropActive || fileDropIndex != nil {
                withAnimation(.easeOut(duration: 0.14)) {
                    fileDropActive = false
                    fileDropIndex = nil
                }
            }
            return
        }
        if !fileDropActive {
            fileDropActive = true
        }

        var newIndex: Int?
        if filter != .running, pinnedSectionFrame != .zero, pinnedSectionGlobalFrame != .zero {
            // Global → the drag coordinate space the slot frames are measured in
            let point = CGPoint(
                x: globalLocation.x - pinnedSectionGlobalFrame.minX + pinnedSectionFrame.minX,
                y: globalLocation.y - pinnedSectionGlobalFrame.minY + pinnedSectionFrame.minY
            )
            if point.y < pinnedSectionFrame.maxY + HubDrag.pinDepth {
                let count = store.pinnedApps.count
                newIndex = min(pinnedSlotIndex(at: point) ?? fileDropIndex ?? count, count)
            }
        }
        if newIndex != fileDropIndex {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                fileDropIndex = newIndex
            }
        }
        let pinned = store.pinnedApps
        coordinator.insertBeforeId = newIndex.flatMap { pinned.indices.contains($0) ? pinned[$0].bundleId : nil }
    }

    // MARK: - Icon Dragging (reorder pinned · drag up to pin · drag down to unpin)

    /// Pinned grid as shown: while a running icon hovers the pinned area it is previewed in its landing slot.
    private var displayedPinnedApps: [HubAppItem] {
        if fileDropActive, let idx = fileDropIndex, let placeholder = fileDropPlaceholder {
            var apps = store.pinnedApps
            apps.insert(placeholder, at: min(max(idx, 0), apps.count))
            return apps
        }
        guard let drag, drag.source == .running, let insertIdx = pinInsertIndex else {
            return store.pinnedApps
        }
        var apps = store.pinnedApps.filter { $0.bundleId != drag.app.bundleId }
        apps.insert(drag.app, at: min(max(insertIdx, 0), apps.count))
        return apps
    }

    private var isPinDropTargeted: Bool {
        drag?.source == .running && pinInsertIndex != nil
    }

    private var isUnpinTargeted: Bool {
        drag?.source == .pinned && drag?.willUnpin == true
    }

    /// Releasing now would add something to 常用 (a running app, or files from Finder).
    private var isPinAreaTargeted: Bool {
        isPinDropTargeted || fileDropActive
    }

    private var pinnedSectionHint: String {
        if fileDropActive {
            return L("松手即放进常用（脚本点一下就运行，文件夹点一下就打开）",
                     "Drop to pin (a click runs a script or opens a folder)")
        }
        return isPinDropTargeted
            ? L("松手即置顶到这里", "Drop to pin here")
            : L("拖拽排序 · ⌘1–9 秒切 · 可从访达拖入脚本和文件夹", "Drag to reorder · ⌘1–9 to switch · drop scripts & folders from Finder")
    }

    private var runningSectionHint: String {
        if isUnpinTargeted, let name = drag?.app.name {
            return L("松手即取消置顶「\(name)」", "Drop to unpin “\(name)”")
        }
        return filter == .all
            ? L("按最近使用 · 拖到上方置顶", "Most recent first · drag up to pin")
            : L("按最近使用", "Most recent first")
    }

    private func isPinDropPlaceholder(_ app: HubAppItem) -> Bool {
        app.bundleId == FileDropCoordinator.placeholderID
            || (isPinDropTargeted && drag?.app.bundleId == app.bundleId)
    }

    private func isDragSource(_ app: HubAppItem, _ source: HubDragSource) -> Bool {
        drag?.source == source && drag?.app.bundleId == app.bundleId
    }

    private func dragHandlers(for app: HubAppItem, source: HubDragSource) -> TileDragHandlers {
        TileDragHandlers(
            isAnyDragging: drag != nil,
            onBegan: { value in beginDrag(app: app, source: source, value: value) },
            onChanged: { value in updateDrag(value: value) },
            onEnded: { endDrag() }
        )
    }

    /// Floating copy of the dragged tile that follows the pointer.
    @ViewBuilder
    private var dragGhost: some View {
        if let drag {
            HubDragGhostView(
                app: drag.app,
                badge: isPinDropTargeted ? .pin : (isUnpinTargeted ? .unpin : nil)
            )
            .frame(width: drag.tileSize.width, height: drag.tileSize.height)
            .offset(
                x: drag.location.x - drag.grabOffset.width,
                y: drag.location.y - drag.grabOffset.height
            )
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// Dashed outline around a section while releasing the dragged icon there would pin / unpin it.
    private func dropZoneHighlight(active: Bool, tint: Color) -> some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(tint.opacity(active ? 0.08 : 0))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        tint.opacity(active ? 0.55 : 0),
                        style: StrokeStyle(lineWidth: 1.2, dash: [6, 5])
                    )
            )
            .padding(-10)
            .animation(.easeOut(duration: 0.15), value: active)
            .allowsHitTesting(false)
    }

    private func beginDrag(app: HubAppItem, source: HubDragSource, value: DragGesture.Value) {
        activePopoverAppId = nil
        let frame: CGRect?
        switch source {
        case .pinned:
            frame = store.pinnedApps
                .firstIndex(where: { $0.bundleId == app.bundleId })
                .flatMap { pinnedSlotFrames[$0] }
        case .running:
            frame = runningTileFrames[app.bundleId]
        }
        let size = frame?.size ?? CGSize(width: 110, height: 104)
        let grabOffset = frame.map {
            CGSize(width: value.startLocation.x - $0.minX, height: value.startLocation.y - $0.minY)
        } ?? CGSize(width: size.width / 2, height: size.height / 2)

        pinInsertIndex = nil
        drag = HubDragSession(
            app: app,
            source: source,
            location: value.location,
            grabOffset: grabOffset,
            tileSize: size
        )
    }

    private func updateDrag(value: DragGesture.Value) {
        guard var session = drag else { return }
        session.location = value.location
        let measured = pinnedSectionFrame != .zero

        switch session.source {
        case .pinned:
            // Pulled down into the running section: releasing there removes the pin. Only in 「全部」,
            // where that section (and its "松手即取消置顶" drop zone) is on screen; in 「常用」 dragging
            // below the grid while reordering must not silently unpin (right-click still can).
            session.willUnpin = filter == .all && measured
                && value.location.y > pinnedSectionFrame.maxY + HubDrag.unpinDepth
            drag = session
            guard !session.willUnpin else { return }

            let apps = store.pinnedApps
            guard let currentIdx = apps.firstIndex(where: { $0.bundleId == session.app.bundleId }),
                  let targetIdx = pinnedSlotIndex(at: value.location),
                  targetIdx != currentIdx,
                  apps.indices.contains(targetIdx) else {
                return
            }
            let targetId = apps[targetIdx].bundleId
            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                store.movePinnedApp(fromBundleId: session.app.bundleId, toBundleId: targetId)
            }

        case .running:
            drag = session
            var newIndex: Int?
            if measured, value.location.y < pinnedSectionFrame.maxY + HubDrag.pinDepth {
                let otherCount = store.pinnedApps.filter { $0.bundleId != session.app.bundleId }.count
                // Over an icon: take its slot. In a gap / blank area: stay put, or append at the end.
                newIndex = min(pinnedSlotIndex(at: value.location) ?? pinInsertIndex ?? otherCount, otherCount)
            }
            if newIndex != pinInsertIndex {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                    pinInsertIndex = newIndex
                }
            }
        }
    }

    private func endDrag() {
        guard let session = drag else { return }
        var commit: (() -> Void)?
        switch session.source {
        case .pinned:
            if session.willUnpin {
                commit = { store.unpinApp(bundleId: session.app.bundleId) }
            }
        case .running:
            if pinInsertIndex != nil {
                // Anchor on the app shown right after the landing slot (the saved pin list may
                // also hold uninstalled apps that aren't on screen, so raw indices don't line up)
                let shown = displayedPinnedApps
                let nextId = shown.firstIndex(where: { $0.bundleId == session.app.bundleId })
                    .flatMap { shown.indices.contains($0 + 1) ? shown[$0 + 1].bundleId : nil }
                commit = { store.pinApp(bundleId: session.app.bundleId, before: nextId) }
            }
        }

        guard let commit else {
            cancelDrag()
            return
        }
        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
            commit()
            pinInsertIndex = nil
            drag = nil
        }
    }

    func cancelDrag() {
        withAnimation(.easeOut(duration: 0.14)) {
            pinInsertIndex = nil
            drag = nil
        }
    }

    /// Slot frames are keyed by grid position (not by app), so they stay valid while items are reshuffled.
    private func pinnedSlotIndex(at point: CGPoint) -> Int? {
        // Expand each slot by half the grid spacing so the gaps between icons also count.
        pinnedSlotFrames
            .first(where: { $0.value.insetBy(dx: -6, dy: -7).contains(point) })?
            .key
    }

    // MARK: - "应用" Chip: Every Installed App (A–Z)

    /// Click launches / switches to the app; right-click → 「📌 置顶到常用区」 pins it (pinned tiles show a pin mark).
    var allAppsBody: some View {
        let apps = store.allApps
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(L("所有应用", "All Apps"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.62))
                Text(L("按名称 · 右键置顶到常用", "By name · right-click to pin"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.primary.opacity(0.40))
                Spacer()
            }

            if apps.isEmpty {
                Text(L("正在读取已安装的应用…", "Reading installed apps…"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.primary.opacity(0.45))
                    .padding(.vertical, 14)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 14) {
                    ForEach(apps) { app in
                        AppTileView(
                            app: app,
                            shortcutBadge: nil,
                            activePopoverAppId: $activePopoverAppId,
                            store: store,
                            onSelectApp: onSelectApp,
                            onSelectWindow: onSelectWindow,
                            showsPinMark: true
                        )
                    }
                }
            }
        }
    }

    // MARK: - Instant Search Body (Open Windows + Running Apps + Unopened Installed Apps)

    var searchResultsBody: some View {
        VStack(alignment: .leading, spacing: 20) {
            let matchedWins = store.matchedWindows
            let matchedRunning = store.matchedActiveOrPinnedApps
            let matchedInstalled = store.matchedInstalledUnopenedApps

            if matchedWins.isEmpty && matchedRunning.isEmpty && matchedInstalled.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(Color.primary.opacity(0.35))
                    Text(L("没有找到匹配「\(store.searchQuery)」的窗口或应用", "No windows or apps match “\(store.searchQuery)”"))
                        .font(.system(size: 14))
                        .foregroundStyle(Color.primary.opacity(0.55))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
            }

            // 1. Matched Open Windows (Project Titles / Browser Windows)
            if !matchedWins.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("匹配的已打开窗口与标签页（回车直达第一个）", "Matching open windows & tabs (Return opens the first)"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.70))

                    VStack(spacing: 6) {
                        ForEach(Array(matchedWins.prefix(8).enumerated()), id: \.element.id) { idx, item in
                            SearchWindowRow(item: item, isPrimary: idx == 0) {
                                if let tab = item.tab {
                                    FloatingHubPanelController.shared.switchToTab(tab, in: item.window)
                                } else {
                                    onSelectWindow(item.window)
                                }
                            }
                        }
                    }
                }
            }

            // 2. Matched Pinned / Running Apps
            if !matchedRunning.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("匹配的常用与运行中程序", "Matching pinned & running apps"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.70))

                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(matchedRunning) { app in
                            AppTileView(
                                app: app,
                                shortcutBadge: nil,
                                activePopoverAppId: $activePopoverAppId,
                                store: store,
                                onSelectApp: onSelectApp,
                                onSelectWindow: onSelectWindow
                            )
                        }
                    }
                }
            }

            // 3. Matched Unopened Installed Apps
            if !matchedInstalled.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("未打开的已安装应用（点击立即启动）", "Installed apps not open yet (click to launch)"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.70))

                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(matchedInstalled) { app in
                            AppTileView(
                                app: app,
                                shortcutBadge: nil,
                                activePopoverAppId: $activePopoverAppId,
                                store: store,
                                onSelectApp: onSelectApp,
                                onSelectWindow: onSelectWindow
                            )
                        }
                    }
                }
            }
        }
    }

}

// MARK: - Individual App Grid Tile + Hover Multi-Window Popover

struct AppTileView: View {
    let app: HubAppItem
    let shortcutBadge: String?
    @Binding var activePopoverAppId: String?
    @ObservedObject var store: AppWorkspaceStore
    let onSelectApp: (HubAppItem) -> Void
    let onSelectWindow: (AppWindowInfo) -> Void
    /// Non-nil for tiles in the pinned / running sections: press-and-move drags the icon
    /// (reorder pinned, drag up to pin, drag down to unpin); a plain press is still a click.
    var dragHandlers: TileDragHandlers? = nil
    /// "应用" chip: mark tiles that are already pinned to 常用.
    var showsPinMark: Bool = false
    /// Tells apart tiles of the same app in different sections (a running pinned app shows up in both
    /// 常用 and 正在运行 when 「不重复显示常用应用」 is off): only the hovered one opens its picker.
    var popoverScope: String = ""

    /// This tile's value of `activePopoverAppId`.
    private var popoverKey: String {
        popoverScope + app.bundleId
    }

    @State private var isTileHovered: Bool = false
    @State private var isPopoverHovered: Bool = false
    @State private var hoverWorkItem: DispatchWorkItem?
    @State private var closeWorkItem: DispatchWorkItem?
    @State private var isReorderDragging: Bool = false
    @State private var reorderGestureStart: CGPoint?

    /// Pointer travel (pt) before a press on an icon turns into a drag instead of a click.
    private static let reorderDragThreshold: CGFloat = 4

    private var showPopoverBinding: Binding<Bool> {
        Binding(
            get: { activePopoverAppId == popoverKey && !app.windows.isEmpty },
            set: { newVal in
                if !newVal && activePopoverAppId == popoverKey {
                    activePopoverAppId = nil
                }
            }
        )
    }

    /// Tile visuals: icon, name and indicator inside the rounded (hover-highlighted) box.
    private var tileSurface: some View {
        VStack(spacing: 7) {
            ZStack(alignment: .topTrailing) {
                iconContent

                // Multi-window count badge (top-right)
                if app.totalWindowCount >= 2 {
                    Button {
                        if !app.windows.isEmpty {
                            activePopoverAppId = (activePopoverAppId == popoverKey) ? nil : popoverKey
                        } else if !store.isAccessibilityGranted {
                            FloatingHubPanelController.shared.hide(animated: false) {
                                GuideWindowController.shared.show(at: .accessibility)
                            }
                        } else {
                            // Permission is already granted; window titles just aren't readable for this app
                            activePopoverAppId = nil
                            onSelectApp(app)
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text("\(app.totalWindowCount)")
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            if isTileHovered && !app.windows.isEmpty {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .bold))
                            }
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.22, green: 0.56, blue: 1.0),
                                            Color(red: 0.16, green: 0.42, blue: 0.92)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .overlay(Capsule().strokeBorder(Color(white: 1.0).opacity(0.35), lineWidth: 0.7))
                        )
                        .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)
                    }
                    .buttonStyle(.plain)
                    .offset(x: 4, y: -2)
                    .help(app.windows.isEmpty
                          ? (store.isAccessibilityGranted
                             ? L("切换到 \(app.name)", "Switch to \(app.name)")
                             : L("开启辅助功能权限后可展开查看具体窗口列表", "Allow Accessibility to see this app’s window list"))
                          : L("点击展开 \(app.totalWindowCount) 个打开的窗口（含其他显示器/桌面）",
                              "Click to list \(plural(app.totalWindowCount, "open window")) (incl. other displays / desktops)"))
                }
            }
            .overlay(alignment: .topLeading) {
                if showsPinMark && app.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 17, height: 17)
                        .background(Circle().fill(HubDrag.pinAccent))
                        .overlay(Circle().strokeBorder(Color(white: 1.0).opacity(0.35), lineWidth: 0.7))
                        .shadow(color: .black.opacity(0.30), radius: 2, x: 0, y: 1)
                        .offset(x: -4, y: -2)
                        .allowsHitTesting(false)
                }
            }

            // App Name
            Text(app.name)
                .font(.system(size: 12, weight: app.isPreviousActive ? .semibold : .regular))
                .foregroundStyle(Color.primary.opacity(looksReady ? 0.94 : 0.60))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 98)

            // Running / Active Indicator Dot
            Group {
                if app.isPreviousActive {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 14, height: 4)
                } else if app.isRunning {
                    Circle()
                        .fill(HubTheme.running)
                        .frame(width: 5, height: 5)
                } else {
                    Color.clear
                        .frame(width: 5, height: 5)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    isTileHovered
                        ? Color.primary.opacity(0.13)
                        : (app.isPreviousActive ? Color.primary.opacity(0.07) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            app.isPreviousActive ? Color.primary.opacity(0.20) : Color.clear,
                            lineWidth: 0.8
                        )
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    var body: some View {
        // The whole rounded box (icon + name + indicator) is the click / drag target, not just the icon.
        tileClickTarget(tileSurface)
        .helpIfPresent(fileTooltip)
        .onHover { hovering in
            isTileHovered = hovering
            handleHoverChange()
        }
        .popover(isPresented: showPopoverBinding, arrowEdge: .bottom) {
            WindowPickerPopoverView(
                app: app,
                onSelectWindow: { win in
                    activePopoverAppId = nil
                    onSelectWindow(win)
                },
                onSelectTab: { tab, win in
                    activePopoverAppId = nil
                    FloatingHubPanelController.shared.switchToTab(tab, in: win)
                },
                onCloseWindow: { win in
                    PreviewPanelController.shared.dismiss()
                    if WindowService.closeSpecificWindow(win) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                            store.refreshSnapshot()
                        }
                    }
                },
                onCloseTab: { tab in
                    PreviewPanelController.shared.dismiss()
                    BrowserTabService.shared.close(tab) { _ in
                        store.refreshTabs(force: true, bundleId: app.bundleId)
                    }
                },
                onQuitApp: {
                    activePopoverAppId = nil
                    WindowService.quitApp(app)
                }
            )
            .onHover { hovering in
                isPopoverHovered = hovering
                handleHoverChange()
            }
        }
        .onReceive(PreviewPanelController.shared.$isCardHovered) { cardHovered in
            // Leaving the preview card closes this tile's popover like leaving the popover does
            if !cardHovered && activePopoverAppId == popoverKey {
                handleHoverChange()
            }
        }
        .contextMenu {
            if app.isFileEntry {
                fileContextMenu
            } else {
                appContextMenu
            }
        }
    }

    /// Running apps and pinned files read as "ready"; apps that aren't running and missing files are dimmed.
    private var looksReady: Bool {
        app.isFileEntry ? !app.isMissing : app.isRunning
    }

    /// Full path of a pinned file / folder on hover.
    private var fileTooltip: String? {
        guard let url = app.fileURL else { return nil }
        return app.isMissing ? L("找不到：\(url.path)", "Not found: \(url.path)") : url.path
    }

    /// Right-click menu of a pinned script / folder / document.
    @ViewBuilder
    private var fileContextMenu: some View {
        if let url = app.fileURL {
            Section {
                if app.isMissing {
                    Button(L("重新定位…", "Locate…")) {
                        PinnedFileService.relocate(app)
                    }
                } else {
                    switch app.kind {
                    case .script:
                        Button(L("▶ 运行", "▶ Run")) {
                            onSelectApp(app)
                        }
                        Button(L("用文本编辑器打开", "Open in Text Editor")) {
                            PinnedFileService.hideHubThen { PinnedFileService.openInEditor(url) }
                        }
                    case .folder:
                        Button(L("在访达中打开", "Open in Finder")) {
                            onSelectApp(app)
                        }
                        Button(L("在终端中打开", "Open in Terminal")) {
                            PinnedFileService.hideHubThen { PinnedFileService.openWithTerminal(url) }
                        }
                    case .file, .app:
                        Button(L("打开", "Open")) {
                            onSelectApp(app)
                        }
                    }
                    Button(L("在访达中显示", "Show in Finder")) {
                        PinnedFileService.hideHubThen { PinnedFileService.reveal(url) }
                    }
                }
                Button(L("复制路径", "Copy Path")) {
                    PinnedFileService.copyPath(url)
                }
            }

            Section {
                Button(L("✏️ 重命名显示名称…", "✏️ Rename Display Name…")) {
                    PinnedFileService.rename(app)
                }
                Button(L("取消常用置顶", "Remove from Pinned")) {
                    store.unpinApp(bundleId: app.bundleId)
                }
                Button(L("⬅️ 在常用区前移一位", "⬅️ Move Left in Pinned")) {
                    store.movePinStep(bundleId: app.bundleId, offset: -1)
                }
                Button(L("➡️ 在常用区后移一位", "➡️ Move Right in Pinned")) {
                    store.movePinStep(bundleId: app.bundleId, offset: 1)
                }
            }
        }
    }

    /// Right-click menu of an app tile.
    @ViewBuilder
    private var appContextMenu: some View {
        // Direct window list inside right-click menu too
        if !app.windows.isEmpty {
            Section(L("打开的窗口 (\(app.windows.count))", "Open Windows (\(app.windows.count))")) {
                ForEach(app.windows) { win in
                    Button {
                        onSelectWindow(win)
                    } label: {
                        if win.isMinimized {
                            Text(L("🪟 \(win.title)（已最小化）", "🪟 \(win.title) (Minimized)"))
                        } else if let label = win.placementLabel {
                            Text(L("🪟 \(win.title)（\(label)）", "🪟 \(win.title) (\(label))"))
                        } else {
                            Text("🪟 \(win.title)")
                        }
                    }
                }
            }
        }

        if BrowserWindowService.supports(app.bundleId) {
            Section {
                Button(L("新建窗口", "New Window")) {
                    activePopoverAppId = nil
                    FloatingHubPanelController.shared.openBrowserWindow(app, kind: .normal)
                }
                Button(L("新建无痕窗口", "New Incognito Window")) {
                    activePopoverAppId = nil
                    FloatingHubPanelController.shared.openBrowserWindow(app, kind: .privateWindow)
                }
            }
        }

        Section {
            Button {
                store.togglePin(bundleId: app.bundleId)
            } label: {
                Text(app.isPinned ? L("取消常用置顶", "Remove from Pinned") : L("📌 置顶到常用区", "📌 Add to Pinned"))
            }

            if app.isPinned {
                Button(L("⬅️ 在常用区前移一位", "⬅️ Move Left in Pinned")) {
                    store.movePinStep(bundleId: app.bundleId, offset: -1)
                }
                Button(L("➡️ 在常用区后移一位", "➡️ Move Right in Pinned")) {
                    store.movePinStep(bundleId: app.bundleId, offset: 1)
                }
            }
        }

        if app.isRunning {
            Section {
                Button(L("退出 \(app.name)", "Quit \(app.name)")) {
                    WindowService.quitApp(app, force: false)
                }
                Button(L("强制退出 \(app.name)", "Force Quit \(app.name)")) {
                    WindowService.quitApp(app, force: true)
                }
            }
        } else {
            Section {
                Button(L("启动 \(app.name)", "Open \(app.name)")) {
                    onSelectApp(app)
                }
            }
        }
    }

    private var iconContent: some View {
        ZStack(alignment: .bottomLeading) {
            Image(nsImage: app.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 60, height: 60)
                .opacity(looksReady ? 1.0 : (app.isFileEntry ? 0.40 : 0.56))
                .shadow(color: .black.opacity(looksReady ? 0.32 : 0.15), radius: 6, x: 0, y: 3)
                .overlay(alignment: .bottomTrailing) {
                    fileKindBadge
                        .offset(x: 3, y: 3)
                }
                .scaleEffect(isTileHovered ? 1.06 : 1.0)
                .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isTileHovered)

            if let shortcutBadge, isTileHovered {
                Text(shortcutBadge)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(white: 1.0).opacity(0.90))
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.black.opacity(0.68))
                    )
                    .offset(x: -4, y: 2)
            }
        }
        .frame(width: 68, height: 64)
    }

    /// ▶ on scripts (a click runs them), ! on pinned items that can no longer be found.
    @ViewBuilder
    private var fileKindBadge: some View {
        if app.isMissing {
            tileBadge(symbol: "exclamationmark", tint: .orange)
        } else if app.kind == .script {
            tileBadge(symbol: "play.fill", tint: HubTheme.running)
        }
    }

    private func tileBadge(symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 8.5, weight: .heavy))
            .foregroundStyle(Color.white)
            .frame(width: 19, height: 19)
            .background(Circle().fill(tint))
            .overlay(Circle().strokeBorder(Color(white: 1.0).opacity(0.35), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.30), radius: 2, x: 0, y: 1)
            .allowsHitTesting(false)
    }

    /// Attaches the click (and, for pinned / running tiles, drag) handling to the entire tile surface.
    /// The window-count badge is a child Button, so it still takes its own clicks first.
    @ViewBuilder
    private func tileClickTarget<Content: View>(_ content: Content) -> some View {
        if let dragHandlers {
            // On macOS a Button grabs the mouse and blocks any drag,
            // so draggable tiles use a single DragGesture that handles both click and drag.
            content.gesture(iconDragGesture(dragHandlers))
        } else {
            content.onTapGesture {
                // Control-click is reserved for the context menu
                guard !NSEvent.modifierFlags.contains(.control) else { return }
                activePopoverAppId = nil
                onSelectApp(app)
            }
        }
    }

    /// Press + release without moving = click (switch / launch app); press + move = drag the icon.
    private func iconDragGesture(_ reorder: TileDragHandlers) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(HubDrag.coordinateSpace))
            .onChanged { value in
                // A new press always starts clean, even if a previous gesture was cancelled mid-way.
                if reorderGestureStart != value.startLocation {
                    reorderGestureStart = value.startLocation
                    isReorderDragging = false
                }
                if !isReorderDragging {
                    let t = value.translation
                    let threshold = Self.reorderDragThreshold
                    guard t.width * t.width + t.height * t.height >= threshold * threshold else { return }
                    isReorderDragging = true
                    hoverWorkItem?.cancel()
                    reorder.onBegan(value)
                }
                reorder.onChanged(value)
            }
            .onEnded { _ in
                let wasDragging = isReorderDragging
                isReorderDragging = false
                reorderGestureStart = nil
                if wasDragging {
                    reorder.onEnded()
                } else if !NSEvent.modifierFlags.contains(.control) {
                    // Control-click is reserved for the context menu
                    activePopoverAppId = nil
                    onSelectApp(app)
                }
            }
    }

    private func handleHoverChange() {
        hoverWorkItem?.cancel()
        closeWorkItem?.cancel()

        if isTileHovered {
            // Auto-open window / tab picker popover when hovering an app with >= 2 windows or tabs
            // (but never while a pinned icon is being dragged around)
            guard app.hasMultipleTargets, !(dragHandlers?.isAnyDragging ?? false), !isReorderDragging else { return }
            let work = DispatchWorkItem {
                if isTileHovered && !isReorderDragging {
                    activePopoverAppId = popoverKey
                }
            }
            hoverWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
        } else if !isPopoverHovered && !PreviewPanelController.shared.isCardHovered {
            let work = DispatchWorkItem {
                MainActor.assumeIsolated {
                    if !isTileHovered && !isPopoverHovered && !PreviewPanelController.shared.isCardHovered
                        && activePopoverAppId == popoverKey {
                        activePopoverAppId = nil
                    }
                }
            }
            closeWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
        }
    }
}

// MARK: - Window / Tab Picker Popover View

struct WindowPickerPopoverView: View {
    let app: HubAppItem
    let onSelectWindow: (AppWindowInfo) -> Void
    let onSelectTab: (BrowserTabInfo, AppWindowInfo) -> Void
    let onCloseWindow: (AppWindowInfo) -> Void
    let onCloseTab: (BrowserTabInfo) -> Void
    let onQuitApp: () -> Void

    private var headerText: String {
        let tabs = app.tabCount
        if tabs > app.windows.count {
            return L("\(app.name) · \(app.windows.count) 个窗口 · \(tabs) 个标签页",
                     "\(app.name) · \(plural(app.windows.count, "window")) · \(plural(tabs, "tab"))")
        }
        return L("\(app.name) · \(app.windows.count) 个打开窗口", "\(app.name) · \(plural(app.windows.count, "open window"))")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(nsImage: app.icon)
                    .resizable()
                    .frame(width: 20, height: 20)
                Text(headerText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.90))
                    .lineLimit(1)
                Spacer()
                Button(L("退出应用", "Quit App")) {
                    onQuitApp()
                }
                .buttonStyle(.plain)
                .focusable(false)
                .focusEffectDisabled()
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.red.opacity(0.85))
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)

            Divider()
                .overlay(Color.primary.opacity(0.10))

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(app.windows.enumerated()), id: \.element.id) { offset, win in
                        if win.tabs.count >= 2 {
                            // Window header, then every tab of that window (incl. blank new tabs)
                            PickerRowView(
                                app: app,
                                window: win,
                                tab: nil,
                                windowNumber: offset + 1,
                                onSelect: { onSelectWindow(win) },
                                onClose: { onCloseWindow(win) }
                            )
                            ForEach(win.tabs) { tab in
                                PickerRowView(
                                    app: app,
                                    window: win,
                                    tab: tab,
                                    windowNumber: nil,
                                    onSelect: { onSelectTab(tab, win) },
                                    onClose: tab.canClose ? { onCloseTab(tab) } : nil
                                )
                            }
                        } else {
                            PickerRowView(
                                app: app,
                                window: win,
                                tab: nil,
                                windowNumber: nil,
                                onSelect: { onSelectWindow(win) },
                                onClose: { onCloseWindow(win) }
                            )
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 420)
        }
        .frame(width: 380)
        .onAppear {
            // Fresh tab list + pictures of every window while the list is open
            AppWorkspaceStore.shared.refreshTabs(force: true, bundleId: app.bundleId)
            WindowPreviewService.shared.prewarm(app.windows)
        }
        .onDisappear {
            // A click on the preview card closes this (transient) popover first: keep the card alive
            // so that click still switches to its window / tab.
            if !PreviewPanelController.shared.isCardHovered {
                PreviewPanelController.shared.dismiss()
            }
        }
    }
}

/// One row of the picker: a window, a window header (its tabs follow), or a browser tab.
/// Hovering a row slides the preview card out next to the list.
private struct PickerRowView: View {
    let app: HubAppItem
    let window: AppWindowInfo
    let tab: BrowserTabInfo?
    /// Set for the header row of a window whose tabs are listed underneath.
    let windowNumber: Int?
    let onSelect: () -> Void
    let onClose: (() -> Void)?

    @State private var isHovered = false
    @State private var anchor = ScreenAnchor()

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    leadingIcon
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 12.5, weight: windowNumber != nil ? .semibold : .regular))
                            .foregroundStyle(Color.primary.opacity(isDimmed ? 0.70 : 0.95))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        // Which display / desktop the window is on (tells identical titles apart)
                        if let subtitle {
                            Text(subtitle)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.primary.opacity(0.45))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 6)

                    if let tab, tab.isActive {
                        Text(L("当前", "Current"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.green.opacity(0.16)))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tab?.url ?? title)

            if isHovered, let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Color.primary.opacity(0.78))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.primary.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .help(tab != nil ? L("关闭此标签页", "Close this tab") : L("关闭此窗口", "Close this window"))
            }
        }
        .padding(.leading, tab != nil ? 28 : 10)
        .padding(.trailing, 10)
        .padding(.vertical, tab != nil ? 5 : 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.14) : Color.clear)
        )
        .background(AnchorReader(anchor: anchor))
        .padding(.top, windowNumber != nil ? 4 : 0)
        .onHover { hovering in
            isHovered = hovering
            PreviewPanelController.shared.rowHoverChanged(
                hovering,
                target: PreviewTarget(window: window, tab: tab, app: app),
                anchor: anchor,
                style: .besideWindow
            )
        }
    }

    private var title: String {
        if let tab {
            return tab.title
        }
        if let windowNumber {
            return L("窗口 \(windowNumber)", "Window \(windowNumber)")
        }
        return window.displayTitle
    }

    private var subtitle: String? {
        guard tab == nil else { return nil }
        var parts: [String] = []
        if window.isMinimized {
            parts.append(L("已最小化", "Minimized"))
        } else if let placement = window.placementLabel {
            parts.append(placement)
        }
        if windowNumber != nil {
            parts.append(L("\(window.tabs.count) 个标签页", plural(window.tabs.count, "tab")))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var isDimmed: Bool {
        tab == nil && (window.isMinimized || window.isOnHiddenSpace)
    }

    @ViewBuilder
    private var leadingIcon: some View {
        if let tab {
            TabGlyph(tab: tab, size: 16)
        } else {
            Image(systemName: windowSymbol(for: window))
                .font(.system(size: 12))
                .foregroundStyle(Color.primary.opacity(0.65))
        }
    }
}

// MARK: - Search Result Row (window or tab) with hover preview

struct SearchWindowRow: View {
    let item: MatchedWindowSearchItem
    let isPrimary: Bool
    let onSelect: () -> Void

    @State private var isHovered = false
    @State private var anchor = ScreenAnchor()

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: item.app.icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 28, height: 28)
                    if let tab = item.tab {
                        TabGlyph(tab: tab, size: 14)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14 * 0.27, style: .continuous)
                                    .strokeBorder(Color.black.opacity(0.35), lineWidth: 0.8)
                            )
                            .offset(x: 4, y: 3)
                    }
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.primary.opacity(0.50))
                        .lineLimit(1)
                }

                Spacer()

                if item.window.isMinimized {
                    Text(L("已最小化", "Minimized"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.10)))
                }

                if isPrimary {
                    Text(L("↵ 切换", "↵ Switch"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isPrimary
                          ? Color.primary.opacity(0.14)
                          : (isHovered ? Color.primary.opacity(0.11) : Color.primary.opacity(0.07)))
            )
        }
        .buttonStyle(.plain)
        .background(AnchorReader(anchor: anchor))
        .onHover { hovering in
            isHovered = hovering
            PreviewPanelController.shared.rowHoverChanged(
                hovering,
                target: PreviewTarget(window: item.window, tab: item.tab, app: item.app),
                anchor: anchor,
                style: .besideRow
            )
        }
    }

    private var subtitle: String {
        var parts: [String] = [item.app.name]
        if let tab = item.tab {
            if let host = tab.host {
                parts.append(host)
            }
            parts.append(tab.isActive ? L("当前标签页", "Current Tab") : L("后台标签页", "Background Tab"))
        }
        if let placement = item.window.placementLabel {
            parts.append(placement)
        }
        return parts.joined(separator: " · ")
    }
}

private func windowSymbol(for window: AppWindowInfo) -> String {
    if window.isMinimized {
        return "minus.rectangle"
    }
    if window.isOnHiddenSpace {
        return "rectangle.stack"
    }
    return "macwindow"
}

// MARK: - Icon Dragging (reorder pinned · drag a running app up to pin · drag a pinned app down to unpin)
//
// Uses an in-view DragGesture instead of system drag & drop (onDrag/onDrop): the system drag session
// never starts from a Button on macOS, and pasteboard type matching is unreliable inside the
// non-activating floating panel of an accessory app.

enum HubDrag {
    /// Shared by both sections so one drag can travel from the running grid into the pinned grid and back.
    static let coordinateSpace = "Quintfold.iconDragSpace"
    /// A running icon counts as "over the pinned area" above the divider (sections are 22pt apart).
    static let pinDepth: CGFloat = 22
    /// A pinned icon must be pulled past the divider into the running section before release unpins it.
    static let unpinDepth: CGFloat = 34
    static let pinAccent = Color.accentColor
    static let unpinAccent = Color.red
}

enum HubDragSource {
    case pinned
    case running
}

struct HubDragSession {
    let app: HubAppItem
    let source: HubDragSource
    var location: CGPoint
    var grabOffset: CGSize
    var tileSize: CGSize
    /// Pinned icon pulled down into the running section: release removes the pin.
    var willUnpin: Bool = false
}

struct TileDragHandlers {
    /// True while any icon is being dragged (suppresses hover popovers on other tiles).
    let isAnyDragging: Bool
    let onBegan: (DragGesture.Value) -> Void
    let onChanged: (DragGesture.Value) -> Void
    let onEnded: () -> Void
}

/// Frame of every pinned grid slot, keyed by slot index, in the `HubDrag.coordinateSpace`.
struct PinnedSlotFramesKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]

    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Frame of every running tile, keyed by bundle id (used to grab the icon where it was pressed).
struct RunningTileFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Frame of the whole pinned section (header + grid): the boundary between "pin" and "unpin" drops.
struct PinnedSectionFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
}

/// Frame of the pinned section in SwiftUI global space (Finder file drags report the pointer there).
struct PinnedSectionGlobalFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
}

extension View {
    /// Tooltip only when there is something to say (an empty `.help` would still install one).
    @ViewBuilder
    func helpIfPresent(_ text: String?) -> some View {
        if let text {
            help(text)
        } else {
            self
        }
    }
}

enum HubDragGhostBadge {
    case pin
    case unpin
}

/// Lifted copy of the dragged tile that follows the pointer.
struct HubDragGhostView: View {
    let app: HubAppItem
    var badge: HubDragGhostBadge? = nil

    var body: some View {
        VStack(spacing: 7) {
            ZStack(alignment: .topLeading) {
                Image(nsImage: app.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 60, height: 60)
                    .opacity(app.isRunning ? 1.0 : 0.75)
                    .shadow(color: .black.opacity(0.45), radius: 10, x: 0, y: 6)
                    .frame(width: 68, height: 64)

                if let badge {
                    Image(systemName: badge == .pin ? "plus.circle.fill" : "minus.circle.fill")
                        .font(.system(size: 18, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, badge == .pin ? HubDrag.pinAccent : HubDrag.unpinAccent)
                        .shadow(color: .black.opacity(0.40), radius: 3, x: 0, y: 1)
                        .offset(x: -3, y: -3)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: badge)

            Text(app.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.95))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 98)

            // Same height as the status-dot row of AppTileView so the icon lines up with its slot
            Color.clear
                .frame(width: 5, height: 5)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.primary.opacity(0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.30), lineWidth: 0.8)
                )
        )
        .scaleEffect(1.06)
        .shadow(color: .black.opacity(0.30), radius: 14, x: 0, y: 8)
    }
}

/// Slot in the pinned grid where a running app being dragged in will land.
struct PinDropSlotView: View {
    let app: HubAppItem

    var body: some View {
        VStack(spacing: 7) {
            Image(nsImage: app.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 60, height: 60)
                .opacity(0.32)
                .frame(width: 68, height: 64)

            Text(app.name)
                .font(.system(size: 12))
                .foregroundStyle(Color.primary.opacity(0.40))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 98)

            // Same height as the status-dot row of AppTileView
            Color.clear
                .frame(width: 5, height: 5)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(HubDrag.pinAccent.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            HubDrag.pinAccent.opacity(0.70),
                            style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                        )
                )
        )
    }
}
