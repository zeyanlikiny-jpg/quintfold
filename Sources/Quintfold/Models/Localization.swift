import AppKit
import SwiftUI

// MARK: - Language (自动 / 简体中文 / English)

/// Inline bilingual text: the Chinese original next to its English version, picked by the current language.
/// Safe from any thread (services build window titles off the main thread).
func L(_ zh: String, _ en: String) -> String {
    AppLocale.isEnglish ? en : zh
}

/// English count with the right plural: `plural(1, "window")` → "1 window", `plural(3, "window")` → "3 windows".
func plural(_ n: Int, _ noun: String, plural: String? = nil) -> String {
    "\(n) \(n == 1 ? noun : (plural ?? noun + "s"))"
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case auto
    case chinese = "zh-Hans"
    case english = "en"

    var id: String { rawValue }

    /// Chinese and English name themselves, so the picker stays readable whichever language is on screen.
    var title: String {
        switch self {
        case .auto: return L("自动（跟随系统）", "Automatic (System)")
        case .chinese: return "简体中文"
        case .english: return "English"
        }
    }
}

/// The resolved language, readable from any thread without touching the main-actor manager.
enum AppLocale {
    static let choiceKey = "com.kenny.quintfold.language"

    nonisolated(unsafe) private(set) static var isEnglish: Bool = resolve(storedChoice)

    static var storedChoice: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: choiceKey) ?? "") ?? .auto
    }

    /// Automatic follows the system language list (not this app's own override): Chinese if it comes first, else English.
    static func resolve(_ choice: AppLanguage) -> Bool {
        switch choice {
        case .english: return true
        case .chinese: return false
        case .auto:
            let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
            let system = (global?["AppleLanguages"] as? [String]) ?? Locale.preferredLanguages
            return !(system.first?.lowercased().hasPrefix("zh") ?? false)
        }
    }

    fileprivate static func update(_ choice: AppLanguage) {
        isEnglish = resolve(choice)
    }
}

/// Remembers the chosen language and switches every window of the app live
/// (hub panel, guide, menus). System-drawn parts (open panels, permission prompts) follow on next launch.
@MainActor
final class LanguageManager: ObservableObject {
    static let shared = LanguageManager()
    static let didChangeNotification = Notification.Name("com.kenny.quintfold.languageDidChange")

    @Published var choice: AppLanguage {
        didSet {
            guard choice != oldValue else { return }
            UserDefaults.standard.set(choice.rawValue, forKey: AppLocale.choiceKey)
            applySystemLanguageOverride()
            AppLocale.update(choice)
            isEnglish = AppLocale.isEnglish
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    /// Changes whenever the text on screen should change; SwiftUI roots key their content on it.
    @Published private(set) var isEnglish: Bool

    private init() {
        choice = AppLocale.storedChoice
        isEnglish = AppLocale.isEnglish
    }

    /// The app's own AppleLanguages makes AppKit / system dialogs and app names match the chosen language.
    private func applySystemLanguageOverride() {
        let defaults = UserDefaults.standard
        switch choice {
        case .auto: defaults.removeObject(forKey: "AppleLanguages")
        case .chinese, .english: defaults.set([choice.rawValue], forKey: "AppleLanguages")
        }
    }
}

/// Rebuilds its content when the language changes, so every nested view picks up the new text
/// (SwiftUI would otherwise skip re-rendering children whose inputs did not change).
struct LanguageRoot<Content: View>: View {
    @ObservedObject private var language = LanguageManager.shared
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .id(language.isEnglish)
            .environment(\.locale, Locale(identifier: language.isEnglish ? "en" : "zh-Hans"))
    }
}

extension Text {
    /// Bilingual text with inline **markdown** (a plain String would otherwise lose the bold).
    init(md zh: String, _ en: String) {
        let source = L(zh, en)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        self.init((try? AttributedString(markdown: source, options: options)) ?? AttributedString(source))
    }
}
