import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

/// A file / folder pinned to 常用. Its id (`file:<UUID>`) sits in the pinned order list next to app
/// bundle ids, so ordering, ⌘1–9 and drag-to-unpin work exactly like they do for apps.
struct PinnedFileRecord: Codable, Equatable {
    var path: String
    /// Follows the item when it is renamed or moved elsewhere on the same volume.
    var bookmark: Data?
    /// Name shown on the tile instead of the file name.
    var customName: String?
}

/// Pinned scripts / folders / documents: what they are, how they open, and the small dialogs around them.
@MainActor
enum PinnedFileService {
    static let idPrefix = "file:"

    /// Run in Terminal (double-clicking a .sh in Finder would open a text editor instead).
    private static let scriptExtensions: Set<String> = ["command", "tool", "sh", "bash", "zsh"]
    private static let quarantineAttribute = "com.apple.quarantine"

    static func isFileID(_ id: String) -> Bool {
        id.hasPrefix(idPrefix)
    }

    static func makeID() -> String {
        idPrefix + UUID().uuidString
    }

    // MARK: - Identity

    static func kind(of url: URL, exists: Bool) -> HubItemKind {
        if exists {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if values?.isDirectory == true {
                // Packages (.xcodeproj, .rtfd...) open like documents
                return values?.isPackage == true ? .file : .folder
            }
        } else if url.pathExtension.isEmpty {
            // Gone from disk: no extension is most likely a folder
            return .folder
        }
        return scriptExtensions.contains(url.pathExtension.lowercased()) ? .script : .file
    }

    /// File name as shown on the tile: scripts drop their extension, folders use Finder's display name.
    static func defaultName(for url: URL, kind: HubItemKind) -> String {
        switch kind {
        case .script:
            return url.deletingPathExtension().lastPathComponent
        case .folder:
            return FileManager.default.displayName(atPath: url.path)
        case .file, .app:
            return url.lastPathComponent
        }
    }

    static func icon(for url: URL, kind: HubItemKind, exists: Bool) -> NSImage {
        let image: NSImage
        if exists {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            let type: UTType = kind == .folder ? .folder : (UTType(filenameExtension: url.pathExtension) ?? .data)
            image = NSWorkspace.shared.icon(for: type)
        }
        image.size = NSSize(width: 64, height: 64)
        return image
    }

    // MARK: - Locating

    static func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    struct Resolution {
        let url: URL
        let exists: Bool
        /// Set when the item was found at a new place (moved / renamed): save it.
        let updatedRecord: PinnedFileRecord?
    }

    /// Saved path first (cheap); when that is gone, follow the bookmark to where the item went.
    static func resolve(_ record: PinnedFileRecord) -> Resolution {
        let fm = FileManager.default
        let savedURL = URL(fileURLWithPath: record.path)
        if fm.fileExists(atPath: record.path) {
            return Resolution(url: savedURL, exists: true, updatedRecord: nil)
        }
        if let data = record.bookmark {
            var stale = false
            if let moved = try? URL(
                resolvingBookmarkData: data,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), !isInTrash(moved), fm.fileExists(atPath: moved.path) {
                var updated = record
                updated.path = moved.path
                updated.bookmark = bookmark(for: moved) ?? data
                return Resolution(url: moved, exists: true, updatedRecord: updated)
            }
        }
        return Resolution(url: savedURL, exists: false, updatedRecord: nil)
    }

    /// A deleted item still resolves through its bookmark, into the Trash: treat that as gone.
    private static func isInTrash(_ url: URL) -> Bool {
        url.pathComponents.contains(".Trash") || url.path.contains("/.Trashes/")
    }

    // MARK: - Opening (click / ⌘1–9 / Return; the hub is already hidden)

    static func open(_ item: HubAppItem) {
        guard let url = item.fileURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            handleMissing(item)
            return
        }
        switch item.kind {
        case .script:
            run(url)
        case .folder, .file:
            NSWorkspace.shared.open(url)
        case .app:
            break
        }
    }

    /// Runs a script in Terminal, like double-clicking a .command file in Finder.
    static func run(_ url: URL) {
        let issues = issues(of: url)
        if !issues.isEmpty {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = L("「\(url.lastPathComponent)」直接运行会被系统拦下", "macOS will block “\(url.lastPathComponent)” if it runs as is")
            alert.informativeText = L(
                "原因：\(describe(issues))。\n\n修复 = 加上执行权限（chmod +x）并去掉下载隔离标记，只改动这一个文件；修复后以后都能直接运行。",
                "Why: \(describe(issues)).\n\nFix = make it executable (chmod +x) and remove the download quarantine flag. Only this file is changed, and it will run directly from then on."
            )
            alert.addButton(withTitle: L("修复并运行", "Fix and Run"))
            alert.addButton(withTitle: L("直接运行", "Run Anyway"))
            alert.addButton(withTitle: L("取消", "Cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                guard fix(url) else {
                    showError(L("没能修复「\(url.lastPathComponent)」", "Couldn’t fix “\(url.lastPathComponent)”"),
                              detail: L("请确认对该文件有写权限：\n\(url.path)", "Make sure you can write to this file:\n\(url.path)"))
                    return
                }
            case .alertSecondButtonReturn:
                break
            default:
                return
            }
        }
        openWithTerminal(url)
    }

    /// The app that runs `.command` files: Terminal, unless another one (e.g. iTerm) was made the default.
    private static var terminalAppURL: URL? {
        if let type = UTType("com.apple.terminal.shell-script"),
           let url = NSWorkspace.shared.urlForApplication(toOpen: type) {
            return url
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
    }

    /// Script → runs it; folder → new terminal window in that folder.
    static func openWithTerminal(_ url: URL) {
        guard let terminal = terminalAppURL else {
            NSWorkspace.shared.open(url)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: config) { _, error in
            guard let error else { return }
            Task { @MainActor in
                showError(L("无法用终端打开「\(url.lastPathComponent)」", "Couldn’t open “\(url.lastPathComponent)” in Terminal"), detail: error.localizedDescription)
            }
        }
    }

    static func openInEditor(_ url: URL) {
        let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText)
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
        guard let editor else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: config, completionHandler: nil)
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func copyPath(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.path, forType: .string)
    }

    // MARK: - Scripts macOS would refuse to run

    struct ScriptIssues: OptionSet {
        let rawValue: Int
        /// No execute bit: Terminal says "you do not have appropriate access privileges".
        static let notExecutable = ScriptIssues(rawValue: 1 << 0)
        /// Downloaded / received file: Gatekeeper blocks it as "unidentified developer".
        static let quarantined = ScriptIssues(rawValue: 1 << 1)
    }

    static func issues(of url: URL) -> ScriptIssues {
        var issues: ScriptIssues = []
        if !FileManager.default.isExecutableFile(atPath: url.path) {
            issues.insert(.notExecutable)
        }
        if getxattr(url.path, quarantineAttribute, nil, 0, 0, 0) >= 0 {
            issues.insert(.quarantined)
        }
        return issues
    }

    private static func describe(_ issues: ScriptIssues) -> String {
        var parts: [String] = []
        if issues.contains(.notExecutable) {
            parts.append(L("缺少执行权限", "it is not executable"))
        }
        if issues.contains(.quarantined) {
            parts.append(L("带有下载隔离标记（系统会提示无法验证开发者）",
                           "it carries the download quarantine flag (macOS says it can’t verify the developer)"))
        }
        return parts.joined(separator: L("、", " and "))
    }

    /// chmod +x (execute wherever read is allowed) and drop the quarantine flag. True when both worked.
    @discardableResult
    static func fix(_ url: URL) -> Bool {
        let fm = FileManager.default
        var ok = true
        if !fm.isExecutableFile(atPath: url.path) {
            if let mode = (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber {
                let current = mode.uint16Value
                let updated = current | ((current & 0o444) >> 2)
                do {
                    try fm.setAttributes([.posixPermissions: NSNumber(value: updated)], ofItemAtPath: url.path)
                } catch {
                    ok = false
                }
            } else {
                ok = false
            }
        }
        if getxattr(url.path, quarantineAttribute, nil, 0, 0, 0) >= 0,
           removexattr(url.path, quarantineAttribute, 0) != 0 {
            ok = false
        }
        return ok
    }

    private static func brokenScripts(in urls: [URL]) -> [URL] {
        urls.filter { url in
            FileManager.default.fileExists(atPath: url.path)
                && kind(of: url, exists: true) == .script
                && !issues(of: url).isEmpty
        }
    }

    /// Right after pinning: offer to fix scripts that would not run yet. Call with the hub hidden.
    static func offerFixes(for urls: [URL]) {
        let broken = brokenScripts(in: urls)
        guard !broken.isEmpty else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = broken.count == 1
            ? L("「\(broken[0].lastPathComponent)」现在还不能直接运行", "“\(broken[0].lastPathComponent)” can’t run directly yet")
            : L("有 \(broken.count) 个脚本现在还不能直接运行", "\(broken.count) scripts can’t run directly yet")
        alert.informativeText = broken
            .map { L("• \($0.lastPathComponent)：\(describe(issues(of: $0)))", "• \($0.lastPathComponent): \(describe(issues(of: $0)))") }
            .joined(separator: "\n")
            + L("\n\n修复 = 加上执行权限（chmod +x）并去掉下载隔离标记，只改动这几个文件。",
                "\n\nFix = make them executable (chmod +x) and remove the download quarantine flag. Only these files are changed.")
        alert.addButton(withTitle: L("修复", "Fix"))
        alert.addButton(withTitle: L("以后再说", "Not Now"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let failed = broken.filter { !fix($0) }
        if !failed.isEmpty {
            showError(L("部分脚本没能修复", "Some scripts couldn’t be fixed"), detail: failed.map(\.path).joined(separator: "\n"))
        }
    }

    /// Same, for files just dropped onto the visible hub: hide it while asking, then bring it back.
    static func offerFixesFromHub(for urls: [URL]) {
        guard !brokenScripts(in: urls).isEmpty else { return }
        withHubHidden {
            offerFixes(for: urls)
        }
    }

    // MARK: - Dialogs

    /// Runs `body` once the hub is hidden (actions that bring another app forward).
    static func hideHubThen(_ body: @escaping @MainActor () -> Void) {
        FloatingHubPanelController.shared.hide(animated: false) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    body()
                }
            }
        }
    }

    /// Runs a modal dialog with the hub hidden (its key monitor would swallow Return / Esc meant for the
    /// dialog), then brings the hub back so the result is visible.
    static func withHubHidden(_ body: @escaping @MainActor () -> Void) {
        hideHubThen {
            NSApp.activate()
            body()
            FloatingHubPanelController.shared.show()
        }
    }

    /// 「⋯」→「添加文件或文件夹到常用…」
    static func presentAddPanel() {
        withHubHidden {
            let panel = NSOpenPanel()
            panel.title = L("添加到常用", "Add to Pinned")
            panel.message = L("选择要放进「常用」的脚本（如 .command）、文件夹或文件，可多选",
                              "Choose scripts (such as .command), folders or files to pin. You can select several.")
            panel.prompt = L("添加到常用", "Add to Pinned")
            panel.canChooseFiles = true
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            panel.canCreateDirectories = false
            panel.resolvesAliases = true
            guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
            AppWorkspaceStore.shared.pinFiles(panel.urls, before: nil)
            offerFixes(for: panel.urls)
        }
    }

    static func rename(_ item: HubAppItem) {
        let store = AppWorkspaceStore.shared
        guard let record = store.pinnedFileRecord(id: item.bundleId) else { return }
        withHubHidden {
            let original = defaultName(for: URL(fileURLWithPath: record.path), kind: item.kind)
            let alert = NSAlert()
            alert.messageText = L("重命名「\(item.name)」", "Rename “\(item.name)”")
            alert.informativeText = L("只改常用区里显示的名字，不会改动文件本身。留空即恢复为「\(original)」。",
                                      "Only the name shown in Pinned changes; the file itself stays as it is. Leave it empty to go back to “\(original)”.")
            let field = NSTextField(string: record.customName ?? original)
            field.placeholderString = original
            field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
            alert.accessoryView = field
            alert.addButton(withTitle: L("保存", "Save"))
            alert.addButton(withTitle: L("取消", "Cancel"))
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            store.renamePinnedFile(id: item.bundleId, to: typed.isEmpty || typed == original ? nil : typed)
        }
    }

    static func relocate(_ item: HubAppItem) {
        withHubHidden {
            runRelocatePanel(for: item)
        }
    }

    private static func runRelocatePanel(for item: HubAppItem) {
        let panel = NSOpenPanel()
        panel.title = L("重新定位「\(item.name)」", "Locate “\(item.name)”")
        panel.message = L("找到它现在的位置（原位置：\(item.fileURL?.path ?? "未知")）",
                          "Find where it is now (it used to be at \(item.fileURL?.path ?? "an unknown location"))")
        panel.prompt = L("就是这个", "Choose")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        if let parent = item.fileURL?.deletingLastPathComponent(),
           FileManager.default.fileExists(atPath: parent.path) {
            panel.directoryURL = parent
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        AppWorkspaceStore.shared.relocatePinnedFile(id: item.bundleId, to: url)
        offerFixes(for: [url])
    }

    /// Clicked a pinned item that is no longer where it was.
    private static func handleMissing(_ item: HubAppItem) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = L("找不到「\(item.name)」", "Can’t find “\(item.name)”")
        alert.informativeText = L("原位置：\(item.fileURL?.path ?? "未知")\n它可能已被移动、重命名或删除。",
                                  "It used to be at: \(item.fileURL?.path ?? "unknown")\nIt may have been moved, renamed or deleted.")
        alert.addButton(withTitle: L("重新定位…", "Locate…"))
        alert.addButton(withTitle: L("从常用移除", "Remove from Pinned"))
        alert.addButton(withTitle: L("取消", "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            runRelocatePanel(for: item)
        case .alertSecondButtonReturn:
            AppWorkspaceStore.shared.unpinApp(bundleId: item.bundleId)
        default:
            break
        }
    }

    private static func showError(_ message: String, detail: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: L("好", "OK"))
        alert.runModal()
    }
}

// MARK: - Dropping files from Finder onto the hub

/// Files dragged in from Finder over the hub panel: fed by the panel's root view (`HubHostingView`),
/// read by the pinned grid to show the landing slot.
@MainActor
final class FileDropCoordinator: ObservableObject {
    static let shared = FileDropCoordinator()
    static let placeholderID = "file-drop-placeholder"

    /// Pointer position (SwiftUI global coordinates) while dragged files hover the panel; nil otherwise.
    @Published private(set) var location: CGPoint?
    /// Landing-slot tile previewing what is being dropped.
    @Published private(set) var placeholder: HubAppItem?
    /// Pinned item the drop lands right before (nil = end of the list), kept current by the pinned grid.
    var insertBeforeId: String?

    private var currentURLs: [URL] = []

    private init() {}

    func update(urls: [URL], location: CGPoint) {
        if urls != currentURLs || placeholder == nil {
            currentURLs = urls
            placeholder = Self.makePlaceholder(for: urls)
        }
        if self.location != location {
            self.location = location
        }
    }

    func end() {
        currentURLs = []
        insertBeforeId = nil
        if location != nil {
            location = nil
        }
        if placeholder != nil {
            placeholder = nil
        }
    }

    private static func makePlaceholder(for urls: [URL]) -> HubAppItem? {
        guard let first = urls.first else { return nil }
        let kind = PinnedFileService.kind(of: first, exists: true)
        var name = PinnedFileService.defaultName(for: first, kind: kind)
        if urls.count > 1 {
            name += L(" 等 \(urls.count) 项", " + \(urls.count - 1) more")
        }
        return HubAppItem(
            bundleId: placeholderID,
            name: name,
            searchTokens: "",
            appURL: nil,
            icon: PinnedFileService.icon(for: first, kind: kind, exists: true),
            isRunning: false,
            isPreviousActive: false,
            isHidden: false,
            pid: nil,
            windows: [],
            totalWindowCount: 0,
            isPinned: true,
            lastActivatedAt: 0,
            kind: kind,
            fileURL: first
        )
    }
}
