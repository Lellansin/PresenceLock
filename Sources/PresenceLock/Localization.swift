import Foundation

/// Supported UI languages for PresenceLock.
/// Defaults to English; initialized once on first launch from the macOS system locale.
enum AppLanguage: String, CaseIterable, Codable, Identifiable {
    case en = "en"
    case zhHans = "zh-Hans"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .en: return "English"
        case .zhHans: return "简体中文"
        }
    }

    var shortLabel: String {
        switch self {
        case .en: return "EN"
        case .zhHans: return "中文"
        }
    }

    /// Detects initial language once from macOS preferred languages, defaulting to English.
    static func detectSystemDefault() -> AppLanguage {
        if let first = Locale.preferredLanguages.first?.lowercased(), first.hasPrefix("zh") {
            return .zhHans
        }
        return .en
    }

    /// Lightweight bilingual text selector.
    func text(_ en: String, _ zh: String) -> String {
        self == .zhHans ? zh : en
    }
}
