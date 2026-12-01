import AppKit
import CoreGraphics
import ScreenCaptureKit

// MARK: - Window Preview Service

/// Window screenshots for the hover preview card (ScreenCaptureKit, needs "Screen Recording").
///
/// Browsers only paint the selected tab of each window, so:
/// - a window / its selected tab → live screenshot of the window (works for windows on other desktops
///   and displays, and for covered windows);
/// - a background tab → the screenshot taken the last time it was the selected tab (in-memory cache);
/// - never seen → the card shows an info card instead.
@MainActor
final class WindowPreviewService {
    static let shared = WindowPreviewService()

    struct CachedPreview {
        let image: NSImage
        let capturedAt: Date

        var age: TimeInterval { Date().timeIntervalSince(capturedAt) }
        var isFresh: Bool { age < 1.5 }
    }

    /// In-memory only (never written to disk). ~800 px wide images, ~1.6 MB each.
    private let capacity = 32
    private let maxPixelWidth: CGFloat = 820
    private var cache: [String: CachedPreview] = [:]
    private var recency: [String] = []
    private var inFlight: [CGWindowID: Task<NSImage?, Never>] = [:]
    private var shareable: SCShareableContent?
    private var shareableFetchedAt: Date = .distantPast
    private var shareableTask: Task<SCShareableContent?, Never>?

    private init() {}

    var hasPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    nonisolated static func requestPermission() {
        _ = CGRequestScreenCaptureAccess()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: Keys

    static func windowKey(_ window: AppWindowInfo) -> String {
        "w:\(window.pid):\(window.windowID)"
    }

    static func tabKey(_ tab: BrowserTabInfo) -> String {
        if let url = tab.url, !url.isEmpty {
            return "t:\(tab.pid):\(url)"
        }
        return "t:\(tab.pid):\(tab.windowID):\(tab.index):\(tab.title)"
    }

    // MARK: Lookup

    func cachedPreview(for target: PreviewTarget) -> CachedPreview? {
        if let tab = target.tab {
            if let entry = entry(Self.tabKey(tab)) {
                return entry
            }
            // The selected tab is exactly what the window shows
            return tab.isActive ? entry(Self.windowKey(target.window)) : nil
        }
        return entry(Self.windowKey(target.window))
    }

    /// A live screenshot is possible: permission granted, window not minimized and (for tabs) selected.
    func canCaptureLive(_ target: PreviewTarget) -> Bool {
        hasPermission &&
        target.window.windowID != 0 &&
        !target.window.isMinimized &&
        (target.tab?.isActive ?? true)
    }

    private func entry(_ key: String) -> CachedPreview? {
        guard let value = cache[key] else { return nil }
        touch(key)
        return value
    }

    private func store(_ image: NSImage, key: String) {
        cache[key] = CachedPreview(image: image, capturedAt: Date())
        touch(key)
        while recency.count > capacity {
            let evicted = recency.removeFirst()
            cache[evicted] = nil
        }
    }

    private func touch(_ key: String) {
        if let index = recency.firstIndex(of: key) {
            recency.remove(at: index)
        }
        recency.append(key)
    }

    // MARK: Capture

    /// Screenshot of `window` right now. Also cached as the picture of its selected tab
    /// (`selectedTab` overrides which tab that is, e.g. right after switching tabs).
    @discardableResult
    func capture(_ window: AppWindowInfo, selectedTab: BrowserTabInfo? = nil) async -> NSImage? {
        guard hasPermission, window.windowID != 0, !window.isMinimized else { return nil }

        let windowID = window.windowID
        let task: Task<NSImage?, Never>
        if let running = inFlight[windowID] {
            task = running
        } else {
            task = Task { @MainActor [weak self] () -> NSImage? in
                guard let self else { return nil }
                return await self.performCapture(windowID: windowID)
            }
            inFlight[windowID] = task
        }
        let image = await task.value
        inFlight[windowID] = nil

        if let image {
            store(image, key: Self.windowKey(window))
            if let tab = selectedTab ?? window.activeTab {
                store(image, key: Self.tabKey(tab))
            }
        }
        return image
    }

    /// Captures the given windows in the background unless a recent picture exists.
    func prewarm(_ windows: [AppWindowInfo]) {
        guard hasPermission else { return }
        for window in windows where window.windowID != 0 && !window.isMinimized {
            if let cached = cache[Self.windowKey(window)], cached.age < 3 {
                continue
            }
            Task { @MainActor [weak self] in
                await self?.capture(window)
            }
        }
    }

    /// After switching to a tab, remember what it looks like once the page is on screen.
    func captureAfterSwitch(window: AppWindowInfo, tab: BrowserTabInfo?, delay: TimeInterval = 0.8) {
        guard hasPermission else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            await self?.capture(window, selectedTab: tab)
        }
    }

    private func performCapture(windowID: CGWindowID) async -> NSImage? {
        guard let scWindow = await shareableWindow(windowID) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let rect = filter.contentRect
        guard rect.width >= 40, rect.height >= 40 else { return nil }

        let scale = max(CGFloat(filter.pointPixelScale), 1)
        let pixelWidth = min(maxPixelWidth, rect.width * scale)
        let pixelHeight = pixelWidth * rect.height / rect.width

        let config = SCStreamConfiguration()
        config.width = max(Int(pixelWidth.rounded()), 1)
        config.height = max(Int(pixelHeight.rounded()), 1)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.capturesAudio = false

        do {
            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return NSImage(cgImage: cgImage, size: NSSize(width: rect.width, height: rect.height))
        } catch {
            return nil
        }
    }

    private func shareableWindow(_ windowID: CGWindowID) async -> SCWindow? {
        if let content = shareable,
           Date().timeIntervalSince(shareableFetchedAt) < 2,
           let window = content.windows.first(where: { $0.windowID == windowID }) {
            return window
        }
        let content = await fetchShareableContent()
        return content?.windows.first(where: { $0.windowID == windowID })
    }

    private func fetchShareableContent() async -> SCShareableContent? {
        if let running = shareableTask {
            return await running.value
        }
        let task = Task { () -> SCShareableContent? in
            try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        }
        shareableTask = task
        let content = await task.value
        shareableTask = nil
        if let content {
            shareable = content
            shareableFetchedAt = Date()
        }
        return content
    }
}
