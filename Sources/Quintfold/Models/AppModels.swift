import AppKit
import ApplicationServices
import Foundation

final class AXElementBox: @unchecked Sendable {
    let element: AXUIElement
    init(_ element: AXUIElement) {
        self.element = element
    }
}

/// Where a window lives across displays and Mission Control desktops (Spaces).
struct WindowPlacement: Equatable {
    /// Display name, only filled in when more than one display is connected.
    let displayName: String?
    /// 1-based Mission Control desktop number on that display (nil for fullscreen / sticky windows).
    let desktopIndex: Int?
    let isFullscreenSpace: Bool
    /// True when the window's desktop is the one currently shown on its display.
    let isOnVisibleSpace: Bool
}

// MARK: - Browser Tabs

/// Scripting dictionary family of a browser.
enum BrowserScriptKind: Sendable {
    case safari
    case chromium
}

/// Scripting `id` of a browser window: Safari reports integers, Chromium browsers text.
enum ScriptWindowRef: Hashable, Sendable {
    case number(Int)
    case text(String)
}

/// How a tab is switched to / closed.
enum TabControl {
    /// Scriptable browser (Safari / Chromium family), addressed by scripting window id + tab index.
    case scripting(BrowserScriptKind, windowRef: ScriptWindowRef)
    /// Tab button found in the accessibility tree (browsers without a usable scripting dictionary).
    case accessibility(AXElementBox)
}

struct BrowserTabInfo: Identifiable, Equatable {
    let id: String
    let pid: pid_t
    /// Window-server id of the owning window (0 when unknown).
    let windowID: CGWindowID
    /// 1-based position inside its window, left to right.
    let index: Int
    /// Display title ("新建标签页" for blank new-tab pages).
    let title: String
    let url: String?
    let isActive: Bool
    let isNewTab: Bool
    let control: TabControl
    /// Lowercased title + pinyin + URL, precomputed for instant search.
    let searchTokens: String

    var host: String? {
        guard let url, let host = URL(string: url)?.host, !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var canClose: Bool {
        if case .scripting = control { return true }
        return false
    }

    static func == (lhs: BrowserTabInfo, rhs: BrowserTabInfo) -> Bool {
        lhs.id == rhs.id &&
        lhs.index == rhs.index &&
        lhs.title == rhs.title &&
        lhs.url == rhs.url &&
        lhs.isActive == rhs.isActive &&
        lhs.isNewTab == rhs.isNewTab
    }
}

struct AppWindowInfo: Identifiable, Equatable {
    let id: String
    let pid: pid_t
    /// Window-server id (0 when it could not be resolved).
    let windowID: CGWindowID
    let title: String
    let isMinimized: Bool
    let placement: WindowPlacement?
    let axBox: AXElementBox?
    /// Browser tabs of this window (empty for non-browser apps or when tabs could not be read).
    var tabs: [BrowserTabInfo] = []

    var activeTab: BrowserTabInfo? {
        tabs.first(where: \.isActive)
    }

    /// Title shown for the window row (a lone blank tab reads as "新建标签页").
    var displayTitle: String {
        if tabs.count == 1, let only = tabs.first, only.isNewTab {
            return only.title
        }
        return title
    }

    /// Sitting on a desktop that is not currently shown on any display.
    var isOnHiddenSpace: Bool {
        !isMinimized && placement.map { !$0.isOnVisibleSpace } == true
    }

    /// e.g. "LG UltraFine · 桌面 3", "Studio Display · 当前桌面", "全屏".
    var placementLabel: String? {
        guard !isMinimized, let placement else { return nil }
        var parts: [String] = []
        if let name = placement.displayName {
            parts.append(name)
        }
        if placement.isFullscreenSpace {
            parts.append(L("全屏", "Full Screen"))
        } else if placement.isOnVisibleSpace {
            parts.append(L("当前桌面", "Current Desktop"))
        } else if let index = placement.desktopIndex {
            parts.append(L("桌面 \(index)", "Desktop \(index)"))
        } else {
            parts.append(L("其他桌面", "Another Desktop"))
        }
        return parts.joined(separator: " · ")
    }

    static func == (lhs: AppWindowInfo, rhs: AppWindowInfo) -> Bool {
        lhs.id == rhs.id &&
        lhs.title == rhs.title &&
        lhs.isMinimized == rhs.isMinimized &&
        lhs.placement == rhs.placement &&
        lhs.tabs == rhs.tabs
    }
}

/// What a tile stands for: an app, or a file / folder pinned to 常用.
enum HubItemKind: Equatable {
    case app
    /// Shell script (.command / .sh / .tool ...): runs in Terminal.
    case script
    /// Opens in Finder.
    case folder
    /// Any other document: opens with its default app.
    case file
}

struct HubAppItem: Identifiable, Equatable {
    var id: String { bundleId }
    /// Bundle identifier for apps; `file:<UUID>` for pinned files / folders.
    let bundleId: String
    let name: String
    let searchTokens: String
    let appURL: URL?
    let icon: NSImage
    let isRunning: Bool
    let isPreviousActive: Bool
    let isHidden: Bool
    let pid: pid_t?
    var windows: [AppWindowInfo]
    let totalWindowCount: Int
    let isPinned: Bool
    let lastActivatedAt: TimeInterval
    /// Every process backing this tile (normally one; several for `open -n` style instances).
    var pids: [pid_t] = []
    var kind: HubItemKind = .app
    /// Location of a pinned file / folder (nil for apps).
    var fileURL: URL? = nil
    /// Pinned file / folder that can no longer be found (moved away or deleted).
    var isMissing: Bool = false

    /// Pinned script / folder / document rather than an app.
    var isFileEntry: Bool {
        kind != .app
    }

    var tabCount: Int {
        windows.reduce(0) { $0 + $1.tabs.count }
    }

    /// Worth opening the window / tab picker on hover.
    var hasMultipleTargets: Bool {
        windows.count >= 2 || windows.contains { $0.tabs.count >= 2 }
    }

    /// Same tile with a fresh pin state (installed-catalog entries are built once and would go stale).
    func withPinned(_ pinned: Bool) -> HubAppItem {
        guard pinned != isPinned else { return self }
        return HubAppItem(
            bundleId: bundleId,
            name: name,
            searchTokens: searchTokens,
            appURL: appURL,
            icon: icon,
            isRunning: isRunning,
            isPreviousActive: isPreviousActive,
            isHidden: isHidden,
            pid: pid,
            windows: windows,
            totalWindowCount: totalWindowCount,
            isPinned: pinned,
            lastActivatedAt: lastActivatedAt,
            pids: pids,
            kind: kind,
            fileURL: fileURL,
            isMissing: isMissing
        )
    }

    static func == (lhs: HubAppItem, rhs: HubAppItem) -> Bool {
        lhs.bundleId == rhs.bundleId &&
        lhs.name == rhs.name &&
        lhs.kind == rhs.kind &&
        lhs.fileURL == rhs.fileURL &&
        lhs.isMissing == rhs.isMissing &&
        lhs.isRunning == rhs.isRunning &&
        lhs.isPreviousActive == rhs.isPreviousActive &&
        lhs.isHidden == rhs.isHidden &&
        lhs.totalWindowCount == rhs.totalWindowCount &&
        lhs.isPinned == rhs.isPinned &&
        lhs.windows == rhs.windows
    }
}

struct MatchedWindowSearchItem: Identifiable, Equatable {
    var id: String { "\(app.bundleId)::\(window.id)::\(tab?.id ?? "-")" }
    let app: HubAppItem
    let window: AppWindowInfo
    /// Set when the match is a specific browser tab.
    var tab: BrowserTabInfo? = nil

    var title: String { tab?.title ?? window.displayTitle }
}

enum PinyinHelper {
    /// Generates lowercase searchable tokens including original name, full pinyin, and pinyin initials.
    static func buildSearchTokens(name: String, bundleId: String) -> String {
        let lowerName = name.lowercased()
        let lowerBundle = bundleId.lowercased()

        let mutable = NSMutableString(string: name) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = (mutable as String).lowercased()

        let words = latin.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let joinedFull = words.joined()
        let initials = String(words.compactMap(\.first))

        return "\(lowerName) \(lowerBundle) \(latin) \(joinedFull) \(initials)"
    }
}
