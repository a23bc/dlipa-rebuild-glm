import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    static let preferenceKey = "com.a23bc.dliparebuild.language"

    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case arabic = "ar"
    case french = "fr"
    case german = "de"
    case hindi = "hi"
    case indonesian = "id"
    case italian = "it"
    case japanese = "ja"
    case korean = "ko"
    case russian = "ru"
    case spanish = "es"
    case turkish = "tr"
    case vietnamese = "vi"

    var id: String { rawValue }

    func resolved(for preferences: [String]) -> AppLanguage {
        guard self == .system else { return self }

        let supported = Self.allCases.filter { $0 != .system }.map(\.rawValue)
        let matches = Bundle.preferredLocalizations(from: supported, forPreferences: preferences + [Self.english.rawValue])
        return matches.first.flatMap(Self.init(rawValue:)) ?? .english
    }
}

struct AppLocalization {
    let language: AppLanguage
    let locale: Locale
    private let selectedBundle: Bundle?
    private let englishBundle: Bundle?

    init(selection: AppLanguage = .system, preferences: [String] = Locale.preferredLanguages, bundle: Bundle = .main) {
        language = selection.resolved(for: preferences)
        locale = Locale(identifier: language.rawValue)
        selectedBundle = bundle.url(forResource: language.rawValue, withExtension: "lproj").flatMap(Bundle.init(url:))
        englishBundle = bundle.url(forResource: AppLanguage.english.rawValue, withExtension: "lproj")
            .flatMap(Bundle.init(url:))
    }

    static var current: AppLocalization {
        let stored = UserDefaults.standard.string(forKey: AppLanguage.preferenceKey)
        return AppLocalization(selection: stored.flatMap(AppLanguage.init(rawValue:)) ?? .system)
    }

    func text(_ key: String, fallback: String? = nil) -> String {
        let defaultValue = fallback ?? key
        let english = englishBundle?.localizedString(forKey: key, value: defaultValue, table: nil) ?? defaultValue
        return selectedBundle?.localizedString(forKey: key, value: english, table: nil) ?? english
    }

    func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: locale, arguments: arguments)
    }

    func name(for option: AppLanguage) -> String {
        if option == .system { return text("settings_language_system") }
        if option == .indonesian { return "Bahasa Indonesia" }

        let ownLocale = Locale(identifier: option.rawValue)
        return ownLocale.localizedString(forIdentifier: option.rawValue) ?? option.rawValue
    }
}
