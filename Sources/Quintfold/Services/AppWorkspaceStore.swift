import AppKit
import Combine
import Foundation

@MainActor
final class AppWorkspaceStore: ObservableObject {
    static let shared = AppWorkspaceStore()

    @Published var pinnedApps: [HubAppItem] = []
    @Published var runningApps: [HubAppItem] = []
    @Published var installedCatalog: [HubAppItem] = []
    @Published var searchQuery: String = ""
    @Published var isAccessibilityGranted: Bool = WindowService.isAccessibilityGranted
    /// "Screen Recording" granted: hover previews can show real window pictures.
    @Published var isScreenCaptureGranted: Bool = CGPreflightScreenCaptureAccess()
    @Published var hidePinnedFromRunningSection: Bool {
        didSet {
            UserDefaults.standard.set(hidePinnedFromRunningSection, forKey: Self.hidePinnedKey)
            refreshSnapshot()
        }
    }

    private static let pinnedKey = "com.kenny.quintfold.pinnedBundleIDs"
    /// Pinned files / folders by `file:<UUID>` id (their order lives in `pinnedKey`).
    private static let pinnedFilesKey = "com.kenny.quintfold.pinnedFiles"
    private static let hidePinnedKey = "com.kenny.quintfold.hidePinnedFromRunning"
    private static let ownBundleIds: Set<String> = [
        Bundle.main.bundleIdentifier ?? "com.kenny.quintfold",
        "com.kenny.quintfold",
        LegacyMigration.legacyBundleId, // the pre-rename App集中 build, if it is still installed
        "com.apple.apps.launcher", // Apple's Tahoe "App" Spotlight wrapper
        "com.apple.loginwindow"
    ]

    /// Preferred seed order for first-time initialization (only apps actually installed on this Mac are kept).
    private static let preferredInitialPins: [String] = [
        "com.google.antigravity",
        "com.google.Chrome",
        "com.tencent.xinWeChat",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.apple.Terminal",
        "com.apple.Safari",
        "com.google.GeminiMacOS",
        "com.openai.codex",
        "com.openai.atlas",
        "ai.perplexity.comet",
        "com.apple.dt.Xcode",
        "com.apple.finder"
    ]

    /// Pin order: app bundle ids mixed with `file:<UUID>` ids of pinned files / folders.
    private var pinnedBundleIDs: [String] = []
    private var pinnedFiles: [String: PinnedFileRecord] = [:]
    /// File icons by "path|exists" (pinned tiles are rebuilt on every refresh).
    private var fileIconCache: [String: NSImage] = [:]
    private var mruTimestamps: [String: TimeInterval] = [:]
    private var lastExternalFrontBundleId: String?
    private var catalogByBundleId: [String: InstalledAppEntry] = [:]
    private var observers: [NSObjectProtocol] = []
    private var axPollTimer: Timer?
    /// Accessibility handles of windows across all displays / desktops (incl. hidden desktops).
    private let windowDirectory = WindowDirectory()
    private var prewarmWorkItem: DispatchWorkItem?
    private let tabService = BrowserTabService.shared
    /// Window-server snapshot behind the current lists (used to re-attach tabs without re-querying).
    private var lastWindowSnapshot: WindowServerSnapshot?

    private struct InstalledAppEntry {
        let bundleId: String
        let name: String
        let searchTokens: String
        let url: URL
        let icon: NSImage
    }

    private init() {
        if UserDefaults.standard.object(forKey: Self.hidePinnedKey) == nil {
            self.hidePinnedFromRunningSection = true
        } else {
            self.hidePinnedFromRunningSection = UserDefaults.standard.bool(forKey: Self.hidePinnedKey)
        }

        seedInitialMRU()
        loadPinnedFiles()
        loadOrInitializePins()
        setupWorkspaceObservers()
        startAccessibilityMonitorIfNeeded()
        refreshSnapshot()
        indexInstalledApplicationsAsync()
    }

    private func startAccessibilityMonitorIfNeeded() {
        axPollTimer?.invalidate()
        guard !WindowService.isAccessibilityGranted else {
            axPollTimer = nil
            return
        }
        axPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else {
                    timer.invalidate()
                    return
                }
                if WindowService.isAccessibilityGranted {
                    self.isAccessibilityGranted = true
                    timer.invalidate()
                    self.axPollTimer = nil
                    self.refreshSnapshot()
                }
            }
        }
    }

    // MARK: - Search Computed Results

    var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var isSearching: Bool {
        !trimmedQuery.isEmpty
    }

    /// Matching individual windows (e.g. project names) and browser tabs (title / pinyin / URL)
    /// when user types in search.
    var matchedWindows: [MatchedWindowSearchItem] {
        let q = trimmedQuery
        guard !q.isEmpty else { return [] }
        let allActive = deduplicatedAllRunningApps()
        var results: [MatchedWindowSearchItem] = []
        for app in allActive {
            for win in app.windows {
                if !win.tabs.isEmpty {
                    // Browser window: match every tab, not only the one the window title shows
                    for tab in win.tabs where tab.searchTokens.contains(q) {
                        results.append(MatchedWindowSearchItem(app: app, window: win, tab: tab))
                    }
                    continue
                }
                let winTokens = PinyinHelper.buildSearchTokens(name: win.title, bundleId: "")
                if win.title.lowercased().contains(q) || winTokens.contains(q) {
                    results.append(MatchedWindowSearchItem(app: app, window: win))
                }
            }
        }
        return results
    }

    /// Matching running or pinned apps when searching.
    var matchedActiveOrPinnedApps: [HubAppItem] {
        let q = trimmedQuery
        guard !q.isEmpty else { return [] }
        var seen = Set<String>()
        var combined: [HubAppItem] = []
        for item in pinnedApps + runningApps {
            if seen.insert(item.bundleId).inserted {
                if matchesQuery(item: item, query: q) {
                    combined.append(item)
                }
            }
        }
        return combined
    }

    /// Matching non-running installed apps when searching.
    var matchedInstalledUnopenedApps: [HubAppItem] {
        let q = trimmedQuery
        guard !q.isEmpty else { return [] }
        let activeOrPinnedIDs = Set((pinnedApps + runningApps).map(\.bundleId))
        return installedCatalog
            .filter { !activeOrPinnedIDs.contains($0.bundleId) && matchesQuery(item: $0, query: q) }
            .prefix(24)
            .map { $0.withPinned(false) }
    }

    // MARK: - "应用" Chip (every installed app)

    /// Every installed app plus running / pinned apps outside the scanned folders (Finder, `open -n`
    /// copies...), sorted by name. Running apps carry their live state (dot, window badge, picker);
    /// the pin state is always current so the right-click menu reads 置顶 / 取消置顶 correctly.
    var allApps: [HubAppItem] {
        let pinnedSet = Set(pinnedBundleIDs)
        let liveItems = pinnedApps + runningApps
        var live: [String: HubAppItem] = [:]
        for item in liveItems where live[item.bundleId] == nil {
            live[item.bundleId] = item
        }

        var seen = Set<String>()
        var result: [HubAppItem] = []
        for item in installedCatalog where seen.insert(item.bundleId).inserted {
            result.append((live[item.bundleId] ?? item).withPinned(pinnedSet.contains(item.bundleId)))
        }
        for item in liveItems where !item.isFileEntry && seen.insert(item.bundleId).inserted {
            result.append(item.withPinned(pinnedSet.contains(item.bundleId)))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Number of tiles in `allApps`, without building and sorting them: the chip bar shows it and is
    /// re-rendered very often (e.g. on every pointer move while an icon is dragged).
    var allAppsCount: Int {
        var ids = Set(installedCatalog.map(\.bundleId))
        for item in pinnedApps + runningApps where !item.isFileEntry {
            ids.insert(item.bundleId)
        }
        return ids.count
    }

    private func matchesQuery(item: HubAppItem, query: String) -> Bool {
        if item.searchTokens.contains(query) {
            return true
        }
        return item.windows.contains { win in
            win.title.lowercased().contains(query) || win.tabs.contains { $0.searchTokens.contains(query) }
        }
    }

    private func deduplicatedAllRunningApps() -> [HubAppItem] {
        var seen = Set<String>()
        var list: [HubAppItem] = []
        for app in pinnedApps where app.isRunning {
            if seen.insert(app.bundleId).inserted {
                list.append(app)
            }
        }
        for app in runningApps where app.isRunning {
            if seen.insert(app.bundleId).inserted {
                list.append(app)
            }
        }
        return list
    }

    var totalRunningAppCount: Int {
        deduplicatedAllRunningApps().count
    }

    /// Rows of the 「窗口」 chip: every window that can be listed and switched to individually
    /// (apps without a window, or whose windows accessibility can't see, add no row).
    var totalOpenWindowCount: Int {
        deduplicatedAllRunningApps().reduce(0) { $0 + $1.windows.count }
    }

    // MARK: - Pin Management

    func togglePin(bundleId: String) {
        if let idx = pinnedBundleIDs.firstIndex(of: bundleId) {
            pinnedBundleIDs.remove(at: idx)
            forgetPinnedFileIfNeeded(bundleId)
        } else {
            pinnedBundleIDs.append(bundleId)
        }
        savePins()
        refreshSnapshot()
    }

    /// Pins `bundleId` right before `beforeBundleId` (or at the end when nil / not pinned).
    /// An app that is already pinned is moved there instead.
    func pinApp(bundleId: String, before beforeBundleId: String?) {
        guard !Self.ownBundleIds.contains(bundleId) else { return }
        pinnedBundleIDs.removeAll { $0 == bundleId }
        if let beforeBundleId, let idx = pinnedBundleIDs.firstIndex(of: beforeBundleId) {
            pinnedBundleIDs.insert(bundleId, at: idx)
        } else {
            pinnedBundleIDs.append(bundleId)
        }
        savePins()
        refreshSnapshot()
    }

    func unpinApp(bundleId: String) {
        guard pinnedBundleIDs.contains(bundleId) else { return }
        pinnedBundleIDs.removeAll { $0 == bundleId }
        forgetPinnedFileIfNeeded(bundleId)
        savePins()
        refreshSnapshot()
    }

    func movePinnedApp(fromBundleId sourceId: String, toBundleId targetId: String) {
        guard sourceId != targetId,
              let fromIdx = pinnedBundleIDs.firstIndex(of: sourceId),
              let toIdx = pinnedBundleIDs.firstIndex(of: targetId) else {
            return
        }
        let moved = pinnedBundleIDs.remove(at: fromIdx)
        pinnedBundleIDs.insert(moved, at: toIdx)
        savePins()

        // Reorder the already-built tiles in place (no AX / CGWindow re-query), so live drag
        // reordering stays smooth even with many running apps and windows.
        var reordered = pinnedApps
        if let src = reordered.firstIndex(where: { $0.bundleId == sourceId }),
           let dst = reordered.firstIndex(where: { $0.bundleId == targetId }) {
            let item = reordered.remove(at: src)
            reordered.insert(item, at: dst)
            pinnedApps = reordered
        } else {
            refreshSnapshot()
        }
    }

    /// Right-click 「前移 / 后移一位」: steps over the tiles on screen. The saved pin list may also hold
    /// apps that are no longer installed (not shown); swapping with one of those would look like nothing happened.
    func movePinStep(bundleId: String, offset: Int) {
        let shown = pinnedApps.map(\.bundleId)
        guard let pos = shown.firstIndex(of: bundleId) else { return }
        let newPos = max(0, min(shown.count - 1, pos + offset))
        guard newPos != pos else { return }
        movePinnedApp(fromBundleId: bundleId, toBundleId: shown[newPos])
    }

    private func loadOrInitializePins() {
        if let saved = UserDefaults.standard.stringArray(forKey: Self.pinnedKey), !saved.isEmpty {
            pinnedBundleIDs = saved.filter { id in
                guard !Self.ownBundleIds.contains(id) else { return false }
                // A file id without its record can never be shown again
                return !PinnedFileService.isFileID(id) || pinnedFiles[id] != nil
            }
            // Records whose id left the pin list (e.g. pins edited by an older build)
            let listed = Set(pinnedBundleIDs)
            let orphans = pinnedFiles.keys.filter { !listed.contains($0) }
            if !orphans.isEmpty {
                orphans.forEach { pinnedFiles.removeValue(forKey: $0) }
                savePinnedFiles()
            }
            return
        }

        // First launch: pick installed apps from preferred core list
        var seeded: [String] = []
        for bid in Self.preferredInitialPins {
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) != nil {
                seeded.append(bid)
            }
            if seeded.count >= 8 {
                break
            }
        }
        pinnedBundleIDs = seeded
        savePins()
    }

    private func savePins() {
        UserDefaults.standard.set(pinnedBundleIDs, forKey: Self.pinnedKey)
    }

    // MARK: - Pinned Files & Folders

    /// Pins files / folders right before `beforeId` (or at the end): scripts run in Terminal, folders
    /// open in Finder, other files in their default app. `.app` bundles are pinned as apps; items that
    /// are already pinned move to the new spot instead of being added twice.
    @discardableResult
    func pinFiles(_ urls: [URL], before beforeId: String?) -> [String] {
        var ids: [String] = []
        for raw in urls {
            let url = raw.standardizedFileURL
            let id: String
            if url.pathExtension.lowercased() == "app", let bid = Bundle(url: url)?.bundleIdentifier {
                guard !Self.ownBundleIds.contains(bid) else { continue }
                id = bid
            } else if let existing = pinnedFiles.first(where: { $0.value.path == url.path })?.key {
                id = existing
            } else {
                id = PinnedFileService.makeID()
                pinnedFiles[id] = PinnedFileRecord(
                    path: url.path,
                    bookmark: PinnedFileService.bookmark(for: url),
                    customName: nil
                )
            }
            if !ids.contains(id) {
                ids.append(id)
            }
        }
        guard !ids.isEmpty else { return [] }

        let moving = Set(ids)
        // Anchor on the first item at / after the target slot that isn't itself being moved
        let anchor = beforeId.flatMap { target in
            pinnedBundleIDs.firstIndex(of: target).flatMap { idx in
                pinnedBundleIDs[idx...].first { !moving.contains($0) }
            }
        }
        pinnedBundleIDs.removeAll { moving.contains($0) }
        let insertAt = anchor.flatMap { pinnedBundleIDs.firstIndex(of: $0) } ?? pinnedBundleIDs.count
        pinnedBundleIDs.insert(contentsOf: ids, at: insertAt)
        savePins()
        savePinnedFiles()
        refreshSnapshot()
        return ids
    }

    func pinnedFileRecord(id: String) -> PinnedFileRecord? {
        pinnedFiles[id]
    }

    /// Display name on the tile; nil goes back to the file name.
    func renamePinnedFile(id: String, to name: String?) {
        guard var record = pinnedFiles[id] else { return }
        record.customName = name
        pinnedFiles[id] = record
        savePinnedFiles()
        refreshSnapshot()
    }

    /// Points a pinned item (usually one that went missing) at its new location, keeping its slot and name.
    func relocatePinnedFile(id: String, to url: URL) {
        guard var record = pinnedFiles[id] else { return }
        let target = url.standardizedFileURL
        record.path = target.path
        record.bookmark = PinnedFileService.bookmark(for: target)
        pinnedFiles[id] = record
        savePinnedFiles()
        refreshSnapshot()
    }

    private func forgetPinnedFileIfNeeded(_ id: String) {
        guard PinnedFileService.isFileID(id), pinnedFiles.removeValue(forKey: id) != nil else { return }
        savePinnedFiles()
    }

    private func loadPinnedFiles() {
        guard let data = UserDefaults.standard.data(forKey: Self.pinnedFilesKey),
              let decoded = try? JSONDecoder().decode([String: PinnedFileRecord].self, from: data) else {
            return
        }
        pinnedFiles = decoded
    }

    private func savePinnedFiles() {
        guard let data = try? JSONEncoder().encode(pinnedFiles) else { return }
        UserDefaults.standard.set(data, forKey: Self.pinnedFilesKey)
    }

    /// Tile for a pinned file / folder. Moved items are followed (and their new path saved);
    /// missing ones still get a (dimmed) tile so they can be relocated or removed.
    private func makeFileHubItem(id: String, recordsChanged: inout Bool) -> HubAppItem? {
        guard var record = pinnedFiles[id] else { return nil }
        let resolution = PinnedFileService.resolve(record)
        if let updated = resolution.updatedRecord {
            record = updated
            pinnedFiles[id] = updated
            recordsChanged = true
        }
        let url = resolution.url
        let exists = resolution.exists
        let kind = PinnedFileService.kind(of: url, exists: exists)
        let fileName = PinnedFileService.defaultName(for: url, kind: kind)
        let name = record.customName ?? fileName

        let iconKey = "\(url.path)|\(exists)"
        let icon: NSImage
        if let cached = fileIconCache[iconKey] {
            icon = cached
        } else {
            icon = PinnedFileService.icon(for: url, kind: kind, exists: exists)
            fileIconCache[iconKey] = icon
        }

        // Searchable by shown name, file name and the folder it sits in (all with pinyin / initials)
        var tokens = PinyinHelper.buildSearchTokens(name: name, bundleId: url.lastPathComponent)
        if record.customName != nil {
            tokens += " " + PinyinHelper.buildSearchTokens(name: fileName, bundleId: "")
        }
        tokens += " " + PinyinHelper.buildSearchTokens(name: url.deletingLastPathComponent().lastPathComponent, bundleId: "")

        return HubAppItem(
            bundleId: id,
            name: name,
            searchTokens: tokens,
            appURL: nil,
            icon: icon,
            isRunning: false,
            isPreviousActive: false,
            isHidden: false,
            pid: nil,
            windows: [],
            totalWindowCount: 0,
            isPinned: true,
            lastActivatedAt: 0,
            kind: kind,
            fileURL: url,
            isMissing: !exists
        )
    }

    // MARK: - Snapshot Refresh

    func refreshSnapshot() {
        let axGranted = WindowService.isAccessibilityGranted
        isAccessibilityGranted = axGranted
        isScreenCaptureGranted = CGPreflightScreenCaptureAccess()

        // Every window on every display and every desktop, not just the desktops visible right now
        let snapshot = WindowService.captureWindowServer()
        windowDirectory.prune(keeping: snapshot.liveWindowIDs)

        // Group regular running apps by bundle identifier. One tile may be backed by several
        // processes (e.g. a second instance started with `open -n`); keep all of them.
        var processesByBundle: [String: [NSRunningApplication]] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular, !app.isTerminated else { continue }
            guard let bid = app.bundleIdentifier, !Self.ownBundleIds.contains(bid) else { continue }
            // Skip Parallels stub wrapper unless it actually owns windows
            if isParallelsWindowsStub(url: app.bundleURL, bundleId: bid),
               (snapshot.entriesByPID[app.processIdentifier] ?? []).isEmpty {
                continue
            }
            processesByBundle[bid, default: []].append(app)
        }

        let pinnedSet = Set(pinnedBundleIDs)
        var pendingDiscovery: [pid_t: Set<CGWindowID>] = [:]
        tabService.prune(
            livePIDs: Set(processesByBundle.values.flatMap { $0.map(\.processIdentifier) }),
            liveWindowIDs: snapshot.liveWindowIDs
        )

        // Build each running app once (window enumeration is the expensive part)
        var runningItems: [String: HubAppItem] = [:]
        for (bid, processes) in processesByBundle {
            runningItems[bid] = makeHubItem(
                bundleId: bid,
                processes: processes,
                isPinned: pinnedSet.contains(bid),
                snapshot: snapshot,
                axGranted: axGranted,
                pending: &pendingDiscovery
            )
        }
        // Browser tabs from the latest background read (refreshed right below)
        for (bid, item) in runningItems {
            runningItems[bid] = tabService.attachTabs(to: item, snapshot: snapshot)
        }
        lastWindowSnapshot = snapshot

        // 1. Pinned Apps list (preserving user's exact pin order)
        var builtPinned: [HubAppItem] = []
        var fileRecordsChanged = false
        for bid in pinnedBundleIDs {
            if PinnedFileService.isFileID(bid) {
                if let item = makeFileHubItem(id: bid, recordsChanged: &fileRecordsChanged) {
                    builtPinned.append(item)
                }
            } else if let item = runningItems[bid] {
                builtPinned.append(item)
            } else if let unrunning = makeUnrunningHubItem(bundleId: bid, isPinned: true) {
                builtPinned.append(unrunning)
            }
        }

        if fileRecordsChanged {
            savePinnedFiles()
        }

        // 2. Running Apps list (sorted by Most Recently Used)
        let builtRunning = runningItems.values
            .filter { !(hidePinnedFromRunningSection && $0.isPinned) }
            .sorted { a, b in
                let tA = mruTimestamps[a.bundleId] ?? 0
                let tB = mruTimestamps[b.bundleId] ?? 0
                if tA != tB {
                    return tA > tB
                }
                return a.name < b.name
            }

        self.pinnedApps = builtPinned
        self.runningApps = builtRunning
        refreshTabs(force: false)

        // Windows on desktops that are not shown right now need a background lookup; refresh once found.
        if axGranted && !pendingDiscovery.isEmpty {
            windowDirectory.discover(pendingDiscovery) { [weak self] foundNewWindows in
                if foundNewWindows {
                    self?.refreshSnapshot()
                }
            }
        }
    }

    // MARK: - Browser Tabs & Previews

    /// Re-reads browser tabs in the background (all browsers, or just `bundleId`), then patches them
    /// into the current lists without re-enumerating windows.
    func refreshTabs(force: Bool, bundleId: String? = nil) {
        var seen = Set<String>()
        let items = (pinnedApps + runningApps).filter { item in
            item.isRunning &&
            BrowserTabService.isBrowser(item.bundleId) &&
            (bundleId == nil || item.bundleId == bundleId) &&
            seen.insert(item.bundleId).inserted
        }
        guard !items.isEmpty else { return }
        tabService.refresh(items, force: force) { [weak self] in
            self?.reattachTabs()
        }
    }

    private func reattachTabs() {
        let snapshot = lastWindowSnapshot
        let newPinned = pinnedApps.map { tabService.attachTabs(to: $0, snapshot: snapshot) }
        let newRunning = runningApps.map { tabService.attachTabs(to: $0, snapshot: snapshot) }
        if newPinned != pinnedApps {
            pinnedApps = newPinned
        }
        if newRunning != runningApps {
            runningApps = newRunning
        }
    }

    /// Screenshots the browser windows in the background so the selected tab of each window already
    /// has a picture (background tabs reuse it later as their cached preview).
    func prewarmBrowserPreviews() {
        guard CGPreflightScreenCaptureAccess() else { return }
        let windows = deduplicatedAllRunningApps()
            .filter { BrowserTabService.isBrowser($0.bundleId) }
            .flatMap(\.windows)
        WindowPreviewService.shared.prewarm(windows)
    }

    /// Pre-resolves windows on hidden desktops in the background (after a desktop switch, display
    /// change...) so the counts are already complete when the panel opens.
    func scheduleWindowPrewarm() {
        prewarmWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.prewarmWindowDiscovery()
            }
        }
        prewarmWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func prewarmWindowDiscovery() {
        guard WindowService.isAccessibilityGranted else { return }
        let snapshot = WindowService.captureWindowServer()
        windowDirectory.prune(keeping: snapshot.liveWindowIDs)
        let pids = Set(
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular }
                .map(\.processIdentifier)
        )
        let pending = windowDirectory.undiscoveredWindows(in: snapshot, pids: pids)
        windowDirectory.discover(pending) { [weak self] foundNewWindows in
            if foundNewWindows && FloatingHubPanelController.shared.isVisible {
                self?.refreshSnapshot()
            }
        }
    }

    private func makeHubItem(
        bundleId bid: String,
        processes: [NSRunningApplication],
        isPinned: Bool,
        snapshot: WindowServerSnapshot,
        axGranted: Bool,
        pending: inout [pid_t: Set<CGWindowID>]
    ) -> HubAppItem {
        let pids = processes.map(\.processIdentifier)
        let fallbackName = processes.first?.localizedName ?? catalogByBundleId[bid]?.name ?? bid
        let windows = axGranted
            ? windowDirectory.windows(for: pids, appName: fallbackName, snapshot: snapshot, pending: &pending)
            : []

        // Primary process: owner of the most recently used window, else the active / oldest instance
        let primary = processes.first(where: { $0.processIdentifier == windows.first?.pid })
            ?? processes.first(where: \.isActive)
            ?? processes.min(by: { ($0.launchDate ?? .distantFuture) < ($1.launchDate ?? .distantFuture) })
            ?? processes[0]

        let name = primary.localizedName ?? fallbackName
        let winCount: Int
        if !windows.isEmpty {
            winCount = windows.count
        } else if axGranted {
            // Accessibility can't see this app's windows (some apps park invisible / stale windows on
            // hidden desktops): only trust what is visibly on screen, so the badge never lies.
            winCount = snapshot.onscreenCount(for: pids)
        } else {
            // No permission yet: window-server count across all displays / desktops
            winCount = snapshot.candidateCount(for: pids)
        }
        let icon = primary.icon ?? catalogByBundleId[bid]?.icon ?? NSWorkspace.shared.icon(forFile: primary.bundleURL?.path ?? "/Applications")
        icon.size = NSSize(width: 64, height: 64)

        let tokens = catalogByBundleId[bid]?.searchTokens ?? PinyinHelper.buildSearchTokens(name: name, bundleId: bid)

        return HubAppItem(
            bundleId: bid,
            name: name,
            searchTokens: tokens,
            appURL: primary.bundleURL,
            icon: icon,
            isRunning: true,
            isPreviousActive: bid == lastExternalFrontBundleId,
            isHidden: primary.isHidden,
            pid: primary.processIdentifier,
            windows: windows,
            totalWindowCount: winCount,
            isPinned: isPinned,
            lastActivatedAt: mruTimestamps[bid] ?? 0,
            pids: pids
        )
    }

    private func makeUnrunningHubItem(bundleId: String, isPinned: Bool) -> HubAppItem? {
        if let cached = catalogByBundleId[bundleId] {
            return HubAppItem(
                bundleId: bundleId,
                name: cached.name,
                searchTokens: cached.searchTokens,
                appURL: cached.url,
                icon: cached.icon,
                isRunning: false,
                isPreviousActive: false,
                isHidden: false,
                pid: nil,
                windows: [],
                totalWindowCount: 0,
                isPinned: isPinned,
                lastActivatedAt: 0
            )
        }

        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            return nil
        }
        let bundle = Bundle(url: url)
        let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 64, height: 64)
        let tokens = PinyinHelper.buildSearchTokens(name: displayName, bundleId: bundleId)

        return HubAppItem(
            bundleId: bundleId,
            name: displayName,
            searchTokens: tokens,
            appURL: url,
            icon: icon,
            isRunning: false,
            isPreviousActive: false,
            isHidden: false,
            pid: nil,
            windows: [],
            totalWindowCount: 0,
            isPinned: isPinned,
            lastActivatedAt: 0
        )
    }

    // MARK: - MRU & Workspace Notifications

    private func seedInitialMRU() {
        let now = ProcessInfo.processInfo.systemUptime
        if let front = NSWorkspace.shared.frontmostApplication,
           let bid = front.bundleIdentifier,
           !Self.ownBundleIds.contains(bid) {
            mruTimestamps[bid] = now
            lastExternalFrontBundleId = bid
        }
        for (idx, app) in NSWorkspace.shared.runningApplications.enumerated() where app.activationPolicy == .regular {
            if let bid = app.bundleIdentifier, mruTimestamps[bid] == nil {
                mruTimestamps[bid] = now - Double(idx + 1)
            }
        }
    }

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        let actObs = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bid = app.bundleIdentifier else { return }
            Task { @MainActor [weak self] in
                guard let self, !Self.ownBundleIds.contains(bid) else { return }
                self.mruTimestamps[bid] = ProcessInfo.processInfo.systemUptime
                self.lastExternalFrontBundleId = bid
                self.scheduleWindowPrewarm()
                if BrowserTabService.isBrowser(bid) {
                    self.refreshTabs(force: false, bundleId: bid)
                }
            }
        }

        // Switching desktops (on either display) reveals / hides windows: pre-resolve them
        let spaceObs = nc.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleWindowPrewarm()
            }
        }

        // Display plugged / unplugged / rearranged
        let screenObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleWindowPrewarm()
            }
        }

        let launchObs = nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let bid, !Self.ownBundleIds.contains(bid) {
                    self.mruTimestamps[bid] = ProcessInfo.processInfo.systemUptime
                }
                self.refreshSnapshot()
            }
        }

        let termObs = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // Slight delay so NSWorkspace updates process state cleanly
                try? await Task.sleep(nanoseconds: 120_000_000)
                self?.refreshSnapshot()
            }
        }

        observers = [actObs, launchObs, termObs, spaceObs, screenObs]
    }

    // MARK: - Background Installed Applications Indexer

    func indexInstalledApplicationsAsync() {
        Task.detached(priority: .utility) {
            let searchRoots: [URL] = [
                URL(fileURLWithPath: "/Applications"),
                URL(fileURLWithPath: "/System/Applications"),
                URL(fileURLWithPath: "/System/Applications/Utilities"),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
            ]

            var discoveredUrls: [URL] = []
            let fm = FileManager.default

            for root in searchRoots {
                guard let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) else { continue }

                while let url = enumerator.nextObject() as? URL {
                    // Skip Parallels Windows stub app directories completely!
                    if url.path.contains("Applications (Parallels)") {
                        enumerator.skipDescendants()
                        continue
                    }
                    if url.pathExtension.lowercased() == "app" {
                        discoveredUrls.append(url)
                    }
                }
            }

            // Build metadata off the main thread, load icons cleanly on main actor
            struct RawMeta: Sendable {
                let bundleId: String
                let name: String
                let tokens: String
                let url: URL
            }

            var metas: [RawMeta] = []
            var seenIDs = Set<String>()

            for url in discoveredUrls {
                guard let bundle = Bundle(url: url),
                      let bid = bundle.bundleIdentifier,
                      !bid.hasPrefix("com.parallels.winapp."),
                      seenIDs.insert(bid).inserted else {
                    continue
                }
                let localizedInfo = bundle.localizedInfoDictionary
                let info = bundle.infoDictionary
                let name = (localizedInfo?["CFBundleDisplayName"] as? String)
                    ?? (localizedInfo?["CFBundleName"] as? String)
                    ?? (info?["CFBundleDisplayName"] as? String)
                    ?? (info?["CFBundleName"] as? String)
                    ?? FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                let tokens = PinyinHelper.buildSearchTokens(name: name, bundleId: bid)
                metas.append(RawMeta(bundleId: bid, name: name, tokens: tokens, url: url))
            }

            let finalMetas = metas.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

            await MainActor.run {
                let store = AppWorkspaceStore.shared
                var map: [String: InstalledAppEntry] = [:]
                var catalogItems: [HubAppItem] = []

                for m in finalMetas {
                    if Self.ownBundleIds.contains(m.bundleId) { continue }
                    let icon = NSWorkspace.shared.icon(forFile: m.url.path)
                    icon.size = NSSize(width: 64, height: 64)
                    let entry = InstalledAppEntry(
                        bundleId: m.bundleId,
                        name: m.name,
                        searchTokens: m.tokens,
                        url: m.url,
                        icon: icon
                    )
                    map[m.bundleId] = entry
                    catalogItems.append(HubAppItem(
                        bundleId: m.bundleId,
                        name: m.name,
                        searchTokens: m.tokens,
                        appURL: m.url,
                        icon: icon,
                        isRunning: false,
                        isPreviousActive: false,
                        isHidden: false,
                        pid: nil,
                        windows: [],
                        totalWindowCount: 0,
                        isPinned: store.pinnedBundleIDs.contains(m.bundleId),
                        lastActivatedAt: 0
                    ))
                }
                store.catalogByBundleId = map
                store.installedCatalog = catalogItems
                store.refreshSnapshot()
            }
        }
    }

    private func isParallelsWindowsStub(url: URL?, bundleId: String) -> Bool {
        if bundleId.hasPrefix("com.parallels.winapp.") {
            return true
        }
        if let path = url?.path, path.contains("Applications (Parallels)") {
            return true
        }
        return false
    }
}
