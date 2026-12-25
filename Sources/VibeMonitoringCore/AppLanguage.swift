import Foundation

/// Preference values are stable across translations. Never change AppleLanguages
/// or use a translated label as a persisted identifier.
public enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case english = "en"
    case russian = "ru"

    public static let key = "interfaceLanguage"

    public func resolved(preferred: [String]) -> AppLanguage {
        guard self == .system else { return self }
        for identifier in preferred {
            switch Locale(identifier: identifier).language.languageCode?.identifier {
            case "ru": return .russian
            case "en": return .english
            default: continue
            }
        }
        return .english
    }

    private func resolved() -> Self {
        self == .system ? resolved(preferred: Locale.preferredLanguages) : self
    }

    private static let russianBundle = Bundle.main.url(forResource: "ru", withExtension: "lproj").flatMap(Bundle.init(url:))

    public var locale: Locale {
        Locale(identifier: resolved() == .russian ? "ru_RU" : "en_US")
    }

    public func string(_ key: String, in bundle: Bundle = .main) -> String {
        guard resolved() == .russian else { return key }
        let language = bundle === Bundle.main ? Self.russianBundle
            : bundle.url(forResource: "ru", withExtension: "lproj").flatMap(Bundle.init(url:))
        return language?.localizedString(forKey: key, value: key, table: nil) ?? key
    }
}

public extension AppLanguage {
    /// AppKit dialogs and events emitted outside a SwiftUI view.
    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    }

    /// Only call with a fixed UI format, never with a name, command or reply.
    func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), locale: locale, arguments: arguments)
    }
}

public extension Locale {
    var interfaceLanguage: AppLanguage {
        language.languageCode?.identifier == "ru" ? .russian : .english
    }
}
