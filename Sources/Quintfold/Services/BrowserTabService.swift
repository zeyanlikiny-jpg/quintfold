import AppKit
import ApplicationServices
import CoreServices
import Foundation

// MARK: - Browser Tab Service

/// Reads the tabs of every browser window (incl. windows on other desktops / displays) and switches
/// to / closes individual tabs.
///
/// - Safari and the Chromium family (Chrome, Comet, Edge, Brave...) are queried with raw Apple Events:
///   one round trip returns titles + URLs + active tab of every window, and they can be switched / closed
///   precisely. Needs the user's one-time "Automation" consent per browser.
/// - Browsers without a usable scripting dictionary (ChatGPT Atlas, Arc, Firefox...), or a scriptable
///   browser whose Automation consent was refused, fall back to the accessibility tree (titles only).
@MainActor
final class BrowserTabService {
    static let shared = BrowserTabService()

    enum Source: Sendable {
        case scripting(BrowserScriptKind)
        case accessibility
    }

    static let scriptableBrowsers: [String: BrowserScriptKind] = [
        "com.apple.Safari": .safari,
        "com.apple.SafariTechnologyPreview": .safari,
        "com.google.Chrome": .chromium,
        "com.google.Chrome.beta": .chromium,
        "com.google.Chrome.dev": .chromium,
        "com.google.Chrome.canary": .chromium,
        "org.chromium.Chromium": .chromium,
        "ai.perplexity.comet": .chromium,
        "com.microsoft.edgemac": .chromium,
        "com.brave.Browser": .chromium,
        "com.vivaldi.Vivaldi": .chromium
    ]

    /// Tab-strip browsers without a usable scripting dictionary: tabs come from the accessibility tree.
    static let accessibilityBrowsers: Set<String> = [
        "com.openai.atlas",
        "company.thebrowser.Browser",
        "org.mozilla.firefox",
        "app.zen-browser.zen"
    ]

    static func source(for bundleId: String) -> Source? {
        if let kind = scriptableBrowsers[bundleId] {
            return .scripting(kind)
        }
        return accessibilityBrowsers.contains(bundleId) ? .accessibility : nil
    }

    static func isBrowser(_ bundleId: String) -> Bool {
        source(for: bundleId) != nil
    }

    // MARK: Raw fetch results

    fileprivate struct RawTab: Sendable {
        let title: String
        let url: String?
        let isActive: Bool
        let axBox: AXElementBox?
    }

    fileprivate struct ScriptedWindow: Sendable {
        let ref: ScriptWindowRef
        let bounds: CGRect?
        let name: String
        let tabs: [RawTab]
    }

    fileprivate enum FetchResult: Sendable {
        case scripted(BrowserScriptKind, [ScriptedWindow])
        case accessibility([CGWindowID: [RawTab]])
        case failed
    }

    fileprivate enum ScriptOutcome: Sendable {
        case success([ScriptedWindow])
        case denied
        case failed
    }

    private struct ScriptedState {
        let kind: BrowserScriptKind
        let windows: [ScriptedWindow]
    }

    private var scriptedByPID: [pid_t: ScriptedState] = [:]
    private var axTabsByWindow: [CGWindowID: [RawTab]] = [:]
    private var lastFetch: [pid_t: TimeInterval] = [:]
    private var inFlight: Set<pid_t> = []
    /// Forced re-reads requested while a read of that process was already running (e.g. right after
    /// closing a tab): that read may have started before the change, so run once more after it.
    private var queuedRefetch: [pid_t: (item: HubAppItem, completion: @MainActor () -> Void)] = [:]
    /// Bundles we already asked the Automation consent for in this session (ask at most once).
    private var consentAsked: Set<String> = []
    private var tokenCache: [String: String] = [:]
    private let queue = DispatchQueue(
        label: "com.kenny.quintfold.browser-tabs",
        qos: .userInitiated,
        attributes: .concurrent
    )
    /// Switch / close run one after another: each re-reads the tab strip before acting, which only
    /// helps if the previous close has already happened.
    private let actionQueue = DispatchQueue(label: "com.kenny.quintfold.browser-tab-actions", qos: .userInitiated)

    private init() {}

    // MARK: Attach cached tabs to windows

    /// Returns `item` with every window's `tabs` filled from the latest fetched data.
    func attachTabs(to item: HubAppItem, snapshot: WindowServerSnapshot?) -> HubAppItem {
        guard item.isRunning, Self.isBrowser(item.bundleId), !item.windows.isEmpty else { return item }
        var windows = item.windows
        let indicesByPID = Dictionary(grouping: windows.indices, by: { windows[$0].pid })

        for (pid, indices) in indicesByPID {
            if let state = scriptedByPID[pid] {
                let matches = match(state.windows, to: indices.map { windows[$0] }, snapshot: snapshot)
                for i in indices {
                    if let scripted = matches[windows[i].id] {
                        windows[i].tabs = makeTabs(
                            scripted.tabs,
                            window: windows[i],
                            control: { _ in .scripting(state.kind, windowRef: scripted.ref) }
                        )
                    } else {
                        windows[i].tabs = []
                    }
                }
            } else {
                for i in indices {
                    guard windows[i].windowID != 0, let raw = axTabsByWindow[windows[i].windowID] else {
                        windows[i].tabs = []
                        continue
                    }
                    windows[i].tabs = makeTabs(raw, window: windows[i], control: { tab in
                        tab.axBox.map { .accessibility($0) }
                    })
                }
            }
        }

        var copy = item
        copy.windows = windows
        return copy
    }

    private func makeTabs(
        _ raw: [RawTab],
        window: AppWindowInfo,
        control: (RawTab) -> TabControl?
    ) -> [BrowserTabInfo] {
        raw.enumerated().compactMap { offset, tab in
            guard let tabControl = control(tab) else { return nil }
            let (title, url, isNew) = Self.displayFields(title: tab.title, url: tab.url)
            return BrowserTabInfo(
                id: "\(window.id)#\(offset + 1)",
                pid: window.pid,
                windowID: window.windowID,
                index: offset + 1,
                title: title,
                url: url,
                isActive: tab.isActive,
                isNewTab: isNew,
                control: tabControl,
                searchTokens: searchTokens(title: title, url: url)
            )
        }
    }

    private func searchTokens(title: String, url: String?) -> String {
        let key = title + "\u{1}" + (url ?? "")
        if let cached = tokenCache[key] {
            return cached
        }
        var value = PinyinHelper.buildSearchTokens(name: title, bundleId: "")
        if let url {
            value += " " + url.lowercased()
        }
        if tokenCache.count > 3_000 {
            tokenCache.removeAll()
        }
        tokenCache[key] = value
        return value
    }

    /// Title / URL as shown in the hub (blank new-tab pages read "新建标签页" and carry no URL).
    nonisolated static func displayFields(title rawTitle: String, url rawURL: String?) -> (title: String, url: String?, isNew: Bool) {
        let isNew = isNewTab(title: rawTitle, url: rawURL)
        let url = isNew ? nil : rawURL.flatMap { $0.isEmpty ? nil : $0 }
        let title: String
        if isNew {
            title = L("新建标签页", "New Tab")
        } else if rawTitle.isEmpty {
            title = host(of: url) ?? L("无标题", "Untitled")
        } else {
            title = rawTitle
        }
        return (title, url, isNew)
    }

    nonisolated static func isNewTab(title: String, url: String?) -> Bool {
        let link = (url ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let newTabPrefixes = ["favorites:", "about:blank", "about:newtab", "about:home", "about:startpage", "chrome-search:"]
        if newTabPrefixes.contains(where: { link.hasPrefix($0) }) || link.contains("://newtab") {
            return true
        }
        guard link.isEmpty else { return false }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTabTitles: Set<String> = [
            "", "起始页", "新标签页", "新建标签页", "新分页", "空白页",
            "Start Page", "New Tab", "Untitled", "Favorites", "个人收藏"
        ]
        return newTabTitles.contains(name)
    }

    nonisolated static func host(of url: String?) -> String? {
        guard let url, let host = URL(string: url)?.host, !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: Matching scripting windows to window-server windows

    private func match(
        _ scripted: [ScriptedWindow],
        to windows: [AppWindowInfo],
        snapshot: WindowServerSnapshot?
    ) -> [String: ScriptedWindow] {
        var result: [String: ScriptedWindow] = [:]
        var remaining = scripted

        func frame(of window: AppWindowInfo) -> CGRect? {
            if window.windowID != 0, let bounds = snapshot?.entriesByID[window.windowID]?.bounds {
                return bounds
            }
            return Self.axFrame(window.axBox?.element)
        }

        // 1. Safari's scripting id is the window-server number; confirm with frame or title.
        var unmatched: [AppWindowInfo] = []
        for window in windows {
            if window.windowID != 0,
               let i = remaining.firstIndex(where: { candidate in
                   guard candidate.ref == .number(Int(window.windowID)) else { return false }
                   if candidate.name == window.title { return true }
                   if let a = candidate.bounds, let b = frame(of: window) { return Self.framesMatch(a, b) }
                   return false
               }) {
                result[window.id] = remaining.remove(at: i)
            } else {
                unmatched.append(window)
            }
        }

        // 2. Same frame (title breaks ties between identically sized windows)
        var stillUnmatched: [AppWindowInfo] = []
        for window in unmatched {
            guard let windowFrame = frame(of: window) else {
                stillUnmatched.append(window)
                continue
            }
            let candidates = remaining.indices.filter { idx in
                remaining[idx].bounds.map { Self.framesMatch($0, windowFrame) } ?? false
            }
            if candidates.count == 1 {
                result[window.id] = remaining.remove(at: candidates[0])
            } else if let idx = candidates.first(where: { remaining[$0].name == window.title }) {
                result[window.id] = remaining.remove(at: idx)
            } else {
                stillUnmatched.append(window)
            }
        }

        // 3. Unique title
        for window in stillUnmatched {
            let candidates = remaining.indices.filter { remaining[$0].name == window.title }
            if candidates.count == 1 {
                result[window.id] = remaining.remove(at: candidates[0])
            }
        }
        return result
    }

    nonisolated private static func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 4 && abs(a.minY - b.minY) <= 4 &&
        abs(a.width - b.width) <= 4 && abs(a.height - b.height) <= 4
    }

    nonisolated static func axFrame(_ element: AXUIElement?) -> CGRect? {
        guard let element else { return nil }
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionRef, let sizeRef,
              CFGetTypeID(positionRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionRef as! AXValue, .cgPoint, &origin)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }

    // MARK: Cache maintenance

    func prune(livePIDs: Set<pid_t>, liveWindowIDs: Set<CGWindowID>) {
        scriptedByPID = scriptedByPID.filter { livePIDs.contains($0.key) }
        lastFetch = lastFetch.filter { livePIDs.contains($0.key) }
        axTabsByWindow = axTabsByWindow.filter { liveWindowIDs.contains($0.key) }
    }

    // MARK: Background refresh

    /// Re-reads the tabs of every browser in `items` in the background; `completion` runs on the main
    /// actor once per refreshed process.
    func refresh(_ items: [HubAppItem], force: Bool, completion: @escaping @MainActor () -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        for item in items where item.isRunning {
            guard let source = Self.source(for: item.bundleId) else { continue }
            var pids = item.pids
            if pids.isEmpty, let pid = item.pid {
                pids = [pid]
            }
            for pid in pids {
                if inFlight.contains(pid) {
                    if force {
                        queuedRefetch[pid] = (item, completion)
                    }
                    continue
                }
                if !force, let last = lastFetch[pid], now - last < 1.0 { continue }
                inFlight.insert(pid)

                let bundleId = item.bundleId
                let allowConsentPrompt = !consentAsked.contains(bundleId)
                if allowConsentPrompt, case .scripting = source {
                    consentAsked.insert(bundleId)
                }
                let axWindows: [(CGWindowID, AXElementBox)] = item.windows.compactMap { window in
                    guard window.pid == pid, window.windowID != 0, let box = window.axBox else { return nil }
                    return (window.windowID, box)
                }
                let axGranted = WindowService.isAccessibilityGranted

                queue.async { [weak self] in
                    let result: FetchResult
                    switch source {
                    case let .scripting(kind):
                        switch Self.fetchScripted(pid: pid, kind: kind, allowConsentPrompt: allowConsentPrompt) {
                        case let .success(windows):
                            result = .scripted(kind, windows)
                        case .denied:
                            result = axGranted ? .accessibility(Self.fetchAccessibilityTabs(axWindows)) : .failed
                        case .failed:
                            result = .failed
                        }
                    case .accessibility:
                        result = axGranted ? .accessibility(Self.fetchAccessibilityTabs(axWindows)) : .failed
                    }
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.apply(result, pid: pid, windowIDs: axWindows.map(\.0))
                        completion()
                        if let queued = self.queuedRefetch.removeValue(forKey: pid) {
                            self.refresh([queued.item], force: true, completion: queued.completion)
                        }
                    }
                }
            }
        }
    }

    private func apply(_ result: FetchResult, pid: pid_t, windowIDs: [CGWindowID]) {
        inFlight.remove(pid)
        lastFetch[pid] = ProcessInfo.processInfo.systemUptime
        switch result {
        case let .scripted(kind, windows):
            scriptedByPID[pid] = ScriptedState(kind: kind, windows: windows)
        case let .accessibility(map):
            scriptedByPID[pid] = nil
            for windowID in windowIDs {
                axTabsByWindow[windowID] = map[windowID]
            }
        case .failed:
            break // keep the previous data
        }
    }

    // MARK: Switch / close

    /// Makes `tab` the selected tab of its window (background), then calls `completion` on the main actor.
    func activate(_ tab: BrowserTabInfo, completion: @escaping @MainActor () -> Void) {
        guard !tab.isActive else {
            completion()
            return
        }
        actionQueue.async {
            _ = Self.performActivate(tab)
            Task { @MainActor in completion() }
        }
    }

    func close(_ tab: BrowserTabInfo, completion: @escaping @MainActor (Bool) -> Void) {
        actionQueue.async {
            let ok = Self.performClose(tab)
            Task { @MainActor in completion(ok) }
        }
    }

    nonisolated private static func performActivate(_ tab: BrowserTabInfo) -> Bool {
        switch tab.control {
        case let .scripting(kind, ref):
            let target = NSAppleEventDescriptor(processIdentifier: tab.pid)
            let window = AppleEventBridge.element("cwin", id: ref, of: AppleEventBridge.null())
            // The strip may have changed since it was read; the old position is still the best guess
            let index = currentIndex(of: tab, kind: kind, window: window, target: target) ?? tab.index
            switch kind {
            case .safari:
                let tabSpec = AppleEventBridge.element(kind.tabClass, index: index, of: window)
                return AppleEventBridge.set(AppleEventBridge.property("cTab", of: window), to: tabSpec, target: target)
            case .chromium:
                let value = NSAppleEventDescriptor(int32: Int32(index))
                return AppleEventBridge.set(AppleEventBridge.property("acTI", of: window), to: value, target: target)
            }
        case let .accessibility(box):
            AXUIElementSetMessagingTimeout(box.element, 0.5)
            return AXUIElementPerformAction(box.element, kAXPressAction as CFString) == .success
        }
    }

    nonisolated private static func performClose(_ tab: BrowserTabInfo) -> Bool {
        guard case let .scripting(kind, ref) = tab.control else { return false }
        let target = NSAppleEventDescriptor(processIdentifier: tab.pid)
        let window = AppleEventBridge.element("cwin", id: ref, of: AppleEventBridge.null())
        // Tabs are addressed by position: never close whatever sits at the old position now
        // (closing B then C quickly would otherwise close D, which moved into C's place).
        guard let index = currentIndex(of: tab, kind: kind, window: window, target: target) else { return false }
        let tabSpec = AppleEventBridge.element(kind.tabClass, index: index, of: window)
        return AppleEventBridge.send("core", "clos", to: target, direct: tabSpec).succeeded
    }

    /// Current 1-based position of `tab` in its window, re-read from the browser: same title + URL
    /// (or, after the page retitled itself, same URL), nearest to where it was. Nil when the window
    /// or the tab is gone.
    nonisolated private static func currentIndex(
        of tab: BrowserTabInfo,
        kind: BrowserScriptKind,
        window: NSAppleEventDescriptor,
        target: NSAppleEventDescriptor
    ) -> Int? {
        let everyTab = AppleEventBridge.every(kind.tabClass, of: window)
        guard let titleReply = AppleEventBridge.get(AppleEventBridge.property("pnam", of: everyTab), target: target) else {
            return nil
        }
        let titles = titleReply.listItems ?? [titleReply]
        let urlReply = AppleEventBridge.get(AppleEventBridge.property(kind.urlProperty, of: everyTab), target: target)
        let urls = urlReply.map { $0.listItems ?? [$0] } ?? []
        let current = titles.enumerated().map { offset, titleDesc in
            displayFields(title: titleDesc.textValue ?? "", url: offset < urls.count ? urls[offset].textValue : nil)
        }

        func nearest(where matches: (Int) -> Bool) -> Int? {
            current.indices
                .filter(matches)
                .min { abs($0 + 1 - tab.index) < abs($1 + 1 - tab.index) }
                .map { $0 + 1 }
        }
        if let exact = nearest(where: { current[$0].title == tab.title && current[$0].url == tab.url }) {
            return exact
        }
        if let url = tab.url {
            return nearest(where: { current[$0].url == url })
        }
        return nil
    }

    // MARK: Scripting fetch (background)

    nonisolated private static func fetchScripted(
        pid: pid_t,
        kind: BrowserScriptKind,
        allowConsentPrompt: Bool
    ) -> ScriptOutcome {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        switch AppleEventBridge.permission(for: target, askIfNeeded: allowConsentPrompt) {
        case .granted:
            break
        case .denied, .undetermined:
            return .denied
        case .unavailable:
            return .failed
        }

        let everyWindow = AppleEventBridge.every("cwin", of: AppleEventBridge.null())
        guard let idItems = AppleEventBridge.get(AppleEventBridge.property("ID  ", of: everyWindow), target: target)?
            .listItems else {
            return .failed
        }
        let refs = idItems.map(\.scriptWindowRef)
        if refs.isEmpty {
            return .success([])
        }

        if let bulk = fetchScriptedBulk(target: target, kind: kind, refs: refs) {
            return .success(bulk)
        }
        return .success(fetchScriptedPerWindow(target: target, kind: kind, refs: refs))
    }

    /// Five Apple Events for all windows at once. Nil when a list came back malformed (e.g. a
    /// non-browser window without tabs made the whole query fail).
    nonisolated private static func fetchScriptedBulk(
        target: NSAppleEventDescriptor,
        kind: BrowserScriptKind,
        refs: [ScriptWindowRef]
    ) -> [ScriptedWindow]? {
        let everyWindow = AppleEventBridge.every("cwin", of: AppleEventBridge.null())
        let everyTab = AppleEventBridge.every(kind.tabClass, of: everyWindow)
        guard let titles = AppleEventBridge.get(AppleEventBridge.property("pnam", of: everyTab), target: target)?.listItems,
              let urls = AppleEventBridge.get(AppleEventBridge.property(kind.urlProperty, of: everyTab), target: target)?.listItems,
              let actives = AppleEventBridge.get(kind.activeIndexSpecifier(of: everyWindow), target: target)?.listItems,
              titles.count == refs.count, urls.count == refs.count, actives.count == refs.count else {
            return nil
        }
        let bounds = AppleEventBridge.get(AppleEventBridge.property("pbnd", of: everyWindow), target: target)?.listItems
        let names = AppleEventBridge.get(AppleEventBridge.property("pnam", of: everyWindow), target: target)?.listItems

        var result: [ScriptedWindow] = []
        for (i, ref) in refs.enumerated() {
            guard let tabTitles = titles[i].listItems else { return nil }
            let tabURLs = urls[i].listItems ?? []
            let activeIndex = actives[i].intValue ?? 0
            let tabs = tabTitles.enumerated().map { offset, titleDesc in
                RawTab(
                    title: titleDesc.textValue ?? "",
                    url: offset < tabURLs.count ? tabURLs[offset].textValue : nil,
                    isActive: offset + 1 == activeIndex,
                    axBox: nil
                )
            }
            result.append(ScriptedWindow(
                ref: ref,
                bounds: (bounds?.count == refs.count) ? bounds?[i].rectValue : nil,
                name: (names?.count == refs.count) ? (names?[i].textValue ?? "") : "",
                tabs: tabs
            ))
        }
        return result
    }

    nonisolated private static func fetchScriptedPerWindow(
        target: NSAppleEventDescriptor,
        kind: BrowserScriptKind,
        refs: [ScriptWindowRef]
    ) -> [ScriptedWindow] {
        var result: [ScriptedWindow] = []
        for ref in refs {
            let window = AppleEventBridge.element("cwin", id: ref, of: AppleEventBridge.null())
            let everyTab = AppleEventBridge.every(kind.tabClass, of: window)
            // Windows without tabs (settings, downloads...) fail here and are skipped.
            guard let titles = AppleEventBridge.get(AppleEventBridge.property("pnam", of: everyTab), target: target)?.listItems else {
                continue
            }
            let urls = AppleEventBridge.get(AppleEventBridge.property(kind.urlProperty, of: everyTab), target: target)?.listItems ?? []
            let activeIndex = AppleEventBridge.get(kind.activeIndexSpecifier(of: window), target: target)?.intValue ?? 0
            let bounds = AppleEventBridge.get(AppleEventBridge.property("pbnd", of: window), target: target)?.rectValue
            let name = AppleEventBridge.get(AppleEventBridge.property("pnam", of: window), target: target)?.textValue ?? ""
            let tabs = titles.enumerated().map { offset, titleDesc in
                RawTab(
                    title: titleDesc.textValue ?? "",
                    url: offset < urls.count ? urls[offset].textValue : nil,
                    isActive: offset + 1 == activeIndex,
                    axBox: nil
                )
            }
            result.append(ScriptedWindow(ref: ref, bounds: bounds, name: name, tabs: tabs))
        }
        return result
    }

    // MARK: Accessibility fetch (background)

    nonisolated private static func fetchAccessibilityTabs(
        _ windows: [(CGWindowID, AXElementBox)]
    ) -> [CGWindowID: [RawTab]] {
        var result: [CGWindowID: [RawTab]] = [:]
        for (windowID, box) in windows {
            if let tabs = accessibilityTabs(in: box.element) {
                result[windowID] = tabs
            }
        }
        return result
    }

    /// Breadth-first search for the window's tab strip (AXTabGroup), never descending into web content.
    nonisolated private static func accessibilityTabs(in window: AXUIElement) -> [RawTab]? {
        var queue: [(element: AXUIElement, depth: Int)] = [(window, 0)]
        var head = 0
        var visited = 0
        while head < queue.count && visited < 400 {
            let (element, depth) = queue[head]
            head += 1
            visited += 1
            AXUIElementSetMessagingTimeout(element, 0.25)

            let role = axString(element, kAXRoleAttribute)
            if role == "AXTabGroup", let tabs = tabButtons(in: element), !tabs.isEmpty {
                return tabs
            }
            if role == "AXWebArea" || depth >= 8 {
                continue
            }
            for child in axChildren(element) {
                queue.append((child, depth + 1))
            }
        }
        return nil
    }

    nonisolated private static func tabButtons(in group: AXUIElement) -> [RawTab]? {
        var elements: [AXUIElement] = []
        var tabsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(group, "AXTabs" as CFString, &tabsRef) == .success,
           let tabs = tabsRef as? [AXUIElement] {
            elements = tabs
        }
        if elements.isEmpty {
            elements = axChildren(group).filter { axString($0, kAXRoleAttribute) == "AXRadioButton" }
        }
        if elements.isEmpty {
            // Some tab strips wrap each tab button in a group
            elements = axChildren(group)
                .flatMap { axChildren($0) }
                .filter { axString($0, kAXRoleAttribute) == "AXRadioButton" }
        }
        guard !elements.isEmpty else { return nil }

        return elements.map { element in
            AXUIElementSetMessagingTimeout(element, 0.25)
            var title = axString(element, kAXTitleAttribute) ?? ""
            if title.isEmpty {
                title = axString(element, kAXDescriptionAttribute) ?? ""
            }
            var isActive = false
            var valueRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success {
                if let flag = valueRef as? Bool {
                    isActive = flag
                } else if let number = valueRef as? NSNumber {
                    isActive = number.intValue == 1
                }
            }
            if !isActive {
                var selectedRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXSelectedAttribute as CFString, &selectedRef) == .success,
                   let flag = selectedRef as? Bool {
                    isActive = flag
                }
            }
            return RawTab(
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                url: nil,
                isActive: isActive,
                axBox: AXElementBox(element)
            )
        }
    }

    nonisolated private static func axString(_ element: AXUIElement, _ attribute: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? String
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

// MARK: - Scripting codes per browser family

extension BrowserScriptKind {
    /// `tab` class code ('bTab' in Safari, 'CrTb' in Chromium browsers).
    var tabClass: String {
        switch self {
        case .safari: return "bTab"
        case .chromium: return "CrTb"
        }
    }

    var urlProperty: String {
        switch self {
        case .safari: return "pURL"
        case .chromium: return "URL "
        }
    }

    /// Safari: `index of current tab of <window>`; Chromium: `active tab index of <window>`.
    func activeIndexSpecifier(of window: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        switch self {
        case .safari:
            return AppleEventBridge.property("pidx", of: AppleEventBridge.property("cTab", of: window))
        case .chromium:
            return AppleEventBridge.property("acTI", of: window)
        }
    }
}

// MARK: - Raw Apple Events

/// Minimal Apple Event builder: object specifiers + get / set / close, sent with a short timeout and
/// never blocking on user interaction. Thread-safe (no NSAppleScript / OSA component involved).
enum AppleEventBridge {
    enum Permission {
        case granted
        case denied
        case undetermined
        case unavailable
    }

    enum SendResult {
        case value(NSAppleEventDescriptor?)
        case error(OSStatus)

        var succeeded: Bool {
            if case .value = self { return true }
            return false
        }
    }

    static func code(_ string: String) -> FourCharCode {
        var result: FourCharCode = 0
        for byte in string.utf8.prefix(4) {
            result = (result << 8) | FourCharCode(byte)
        }
        return result
    }

    static func null() -> NSAppleEventDescriptor {
        NSAppleEventDescriptor.null()
    }

    static func specifier(
        want: String,
        form: String,
        data: NSAppleEventDescriptor,
        from container: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(want)), forKeyword: code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(data, forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        return record.coerce(toDescriptorType: code("obj ")) ?? record
    }

    static func every(_ elementClass: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        var all = code("all ")
        let data = NSAppleEventDescriptor(descriptorType: code("abso"), bytes: &all, length: MemoryLayout<FourCharCode>.size)
            ?? NSAppleEventDescriptor(typeCode: code("all "))
        return specifier(want: elementClass, form: "indx", data: data, from: container)
    }

    static func element(_ elementClass: String, index: Int, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier(want: elementClass, form: "indx", data: NSAppleEventDescriptor(int32: Int32(index)), from: container)
    }

    static func element(_ elementClass: String, id ref: ScriptWindowRef, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let data: NSAppleEventDescriptor
        switch ref {
        case let .number(value):
            data = NSAppleEventDescriptor(int32: Int32(truncatingIfNeeded: value))
        case let .text(value):
            data = NSAppleEventDescriptor(string: value)
        }
        return specifier(want: elementClass, form: "ID  ", data: data, from: container)
    }

    static func property(_ propertyCode: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier(want: "prop", form: "prop", data: NSAppleEventDescriptor(typeCode: code(propertyCode)), from: container)
    }

    /// Automation (TCC) consent for sending Apple Events to `target`. With `askIfNeeded` the system
    /// consent prompt is shown and this call blocks until the user answers (background threads only).
    static func permission(for target: NSAppleEventDescriptor, askIfNeeded: Bool) -> Permission {
        guard let desc = target.aeDesc else { return .unavailable }
        let wildcard = code("****")
        var status = AEDeterminePermissionToAutomateTarget(desc, wildcard, wildcard, false)
        if status == -1744 && askIfNeeded { // errAEEventWouldRequireUserConsent
            status = AEDeterminePermissionToAutomateTarget(desc, wildcard, wildcard, true)
        }
        switch status {
        case noErr: return .granted
        case -1744: return .undetermined
        case -600: return .unavailable // procNotFound
        default: return .denied // -1743 errAEEventNotPermitted and friends
        }
    }

    static func send(
        _ eventClass: String,
        _ eventID: String,
        to target: NSAppleEventDescriptor,
        direct: NSAppleEventDescriptor,
        params: [String: NSAppleEventDescriptor] = [:],
        timeout: TimeInterval = 1.0
    ) -> SendResult {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: code(eventClass),
            eventID: code(eventID),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(direct, forKeyword: code("----"))
        for (keyword, value) in params {
            event.setParam(value, forKeyword: code(keyword))
        }
        do {
            let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: timeout)
            if let errorNumber = reply.paramDescriptor(forKeyword: code("errn")), errorNumber.int32Value != 0 {
                return .error(OSStatus(errorNumber.int32Value))
            }
            return .value(reply.paramDescriptor(forKeyword: code("----")))
        } catch {
            return .error(OSStatus(truncatingIfNeeded: (error as NSError).code))
        }
    }

    static func get(_ specifier: NSAppleEventDescriptor, target: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        if case let .value(value) = send("core", "getd", to: target, direct: specifier) {
            return value
        }
        return nil
    }

    static func set(_ specifier: NSAppleEventDescriptor, to value: NSAppleEventDescriptor, target: NSAppleEventDescriptor) -> Bool {
        send("core", "setd", to: target, direct: specifier, params: ["data": value]).succeeded
    }
}

// MARK: - Descriptor decoding

extension NSAppleEventDescriptor {
    var listItems: [NSAppleEventDescriptor]? {
        guard descriptorType == AppleEventBridge.code("list") else { return nil }
        guard numberOfItems > 0 else { return [] }
        return (1...numberOfItems).compactMap { atIndex($0) }
    }

    var isMissingValue: Bool {
        descriptorType == AppleEventBridge.code("type") && typeCodeValue == AppleEventBridge.code("msng")
    }

    var textValue: String? {
        guard !isMissingValue else { return nil }
        return stringValue
    }

    var intValue: Int? {
        guard !isMissingValue, descriptorType != AppleEventBridge.code("list") else { return nil }
        return Int(int32Value)
    }

    var scriptWindowRef: ScriptWindowRef {
        let textTypes: Set<FourCharCode> = [
            AppleEventBridge.code("utxt"),
            AppleEventBridge.code("utf8"),
            AppleEventBridge.code("TEXT")
        ]
        if textTypes.contains(descriptorType), let value = stringValue {
            return .text(value)
        }
        return .number(Int(int32Value))
    }

    /// AppleScript `bounds` {left, top, right, bottom} in global top-left coordinates.
    var rectValue: CGRect? {
        func rect(from items: [NSAppleEventDescriptor]) -> CGRect {
            let v = items.map(\.doubleValue)
            return CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1])
        }
        if let items = listItems {
            return items.count == 4 ? rect(from: items) : nil
        }
        if descriptorType == AppleEventBridge.code("qdrt"), data.count >= 8 {
            // QuickDraw Rect: top, left, bottom, right (SInt16)
            let values: [Int16] = data.withUnsafeBytes { raw in
                (0..<4).map { raw.load(fromByteOffset: $0 * 2, as: Int16.self) }
            }
            let top = CGFloat(values[0]), left = CGFloat(values[1])
            let bottom = CGFloat(values[2]), right = CGFloat(values[3])
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
        if let items = coerce(toDescriptorType: AppleEventBridge.code("list"))?.listItems, items.count == 4 {
            return rect(from: items)
        }
        return nil
    }
}
