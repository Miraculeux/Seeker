import Foundation
import Observation
import Synchronization

enum AppLanguage: String, CaseIterable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    var locale: Locale {
        self == .system ? .autoupdatingCurrent : Locale(identifier: rawValue)
    }

    var label: String {
        switch self {
        case .system: localized("Follow System")
        case .simplifiedChinese: localized("Simplified Chinese")
        case .english: localized("English")
        }
    }

    func resolved(preferences: [String] = Locale.preferredLanguages) -> AppLanguage {
        guard self == .system else { return self }
        let preferred = Bundle.preferredLocalizations(
            from: [Self.english.rawValue, Self.simplifiedChinese.rawValue],
            forPreferences: preferences
        )
        return preferred.first == Self.simplifiedChinese.rawValue ? .simplifiedChinese : .english
    }

    var bundle: Bundle {
        let code = resolved().rawValue
        guard let name = Bundle.module.localizations.first(where: { $0.lowercased() == code.lowercased() }),
              let url = Bundle.module.url(forResource: name, withExtension: "lproj"),
              let bundle = Bundle(url: url) else {
            preconditionFailure("Missing Seeker localization: \(code)")
        }
        return bundle
    }
}

// SwiftUI observes lookups in view bodies; background operations also read the same bundle.
@Observable final class Localization: Sendable {
    static let shared = Localization { .standard }
    private static let key = "appLanguage"
    private let defaults: @Sendable () -> UserDefaults
    private let state: Mutex<(language: AppLanguage, bundle: Bundle)>

    init(defaults: @escaping @Sendable () -> UserDefaults) {
        self.defaults = defaults
        let value = defaults().string(forKey: Self.key)
        let language = value.flatMap(AppLanguage.init(rawValue:)) ?? .system
        state = Mutex((language, language.bundle))
    }

    var language: AppLanguage {
        access(keyPath: \.language)
        return state.withLock { $0.language }
    }

    @MainActor func setLanguage(_ newValue: AppLanguage) {
        guard newValue != language else { return }
        let bundle = newValue.bundle
        withMutation(keyPath: \.language) {
            state.withLock { $0 = (newValue, bundle) }
            defaults().set(newValue.rawValue, forKey: Self.key)
        }
    }

    func string(_ key: String) -> String {
        access(keyPath: \.language)
        let bundle = state.withLock { $0.bundle }
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}

func localized(_ key: String, _ arguments: any CustomStringConvertible...) -> String {
    let format = Localization.shared.string(key)
    guard !arguments.isEmpty else { return format }
    return String(format: format, arguments: arguments.map(\.description))
}
