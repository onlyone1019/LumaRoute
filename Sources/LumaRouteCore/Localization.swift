import Foundation
import os

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return L10n.t("settings.language.system")
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        }
    }

    private static let preferenceKey = "LumaRouteLanguage"

    public static func currentPreference(defaults: UserDefaults = .standard) -> AppLanguage {
        guard let raw = defaults.string(forKey: preferenceKey),
              let language = AppLanguage(rawValue: raw) else {
            return .system
        }
        return language
    }

    public static func setPreference(_ language: AppLanguage, defaults: UserDefaults = .standard) {
        defaults.set(language.rawValue, forKey: preferenceKey)
        switch language {
        case .system:
            defaults.removeObject(forKey: "AppleLanguages")
        case .zhHans:
            defaults.set(["zh-Hans"], forKey: "AppleLanguages")
        case .zhHant:
            defaults.set(["zh-Hant"], forKey: "AppleLanguages")
        case .en:
            defaults.set(["en"], forKey: "AppleLanguages")
        }
        defaults.synchronize()
    }
}

public enum L10n {
    private static let overrideLock = OSAllocatedUnfairLock<String?>(initialState: nil)

    public static var overrideLanguage: String? {
        get { overrideLock.withLock { $0 } }
        set { overrideLock.withLock { $0 = newValue } }
    }

    public static func withLanguage<T>(_ language: String?, perform: () throws -> T) rethrows -> T {
        let previous = overrideLock.withLock { state -> String? in
            let old = state
            state = language
            return old
        }
        defer { overrideLock.withLock { $0 = previous } }
        return try perform()
    }

    public static var resourceBundle: Bundle {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("LumaRoute_LumaRouteCore.bundle"),
           let appBundle = Bundle(url: url) {
            return appBundle
        }
        return Bundle.module
    }

    public static var activeLanguageCode: String {
        let base = resourceBundle
        let preferences = overrideLanguage.map { [$0] } ?? Locale.preferredLanguages
        let available = base.localizations.filter { $0 != "Base" }
        let matched = Bundle.preferredLocalizations(from: available, forPreferences: preferences).first ?? "en"
        switch matched.lowercased() {
        case "zh-hans": return "zh-Hans"
        case "zh-hant": return "zh-Hant"
        default: return matched
        }
    }

    private static var activeBundle: Bundle {
        let base = resourceBundle
        let lang = activeLanguageCode
        if let path = base.path(forResource: lang, ofType: "lproj") ?? base.path(forResource: lang.lowercased(), ofType: "lproj"),
           let localized = Bundle(path: path) {
            return localized
        }
        return base
    }

    public static var currentLocale: Locale {
        Locale(identifier: activeLanguageCode)
    }

    public static func t(_ key: String) -> String {
        activeBundle.localizedString(forKey: key, value: nil, table: "Localizable")
    }

    public static func f(_ key: String, _ args: CVarArg...) -> String {
        let format = activeBundle.localizedString(forKey: key, value: nil, table: "Localizable")
        return String(format: format, locale: currentLocale, arguments: args)
    }

    public static func plural(_ key: String, _ count: Int) -> String {
        let format = activeBundle.localizedString(forKey: key, value: nil, table: "Localizable")
        return String(format: format, locale: currentLocale, arguments: [count])
    }

    public static func displayGroupName(_ name: String) -> String {
        switch name {
        case SubscriptionComposition.mainGroup: return t("group.builtin.main")
        case SubscriptionComposition.fallbackGroup: return t("group.builtin.fallback")
        case SubscriptionComposition.automaticGroup: return t("group.builtin.automatic")
        case "默认代理": return t("group.builtin.default")
        case "自动选择": return t("menubar.auto_select")
        default:
            if name.hasPrefix("链式 · ") {
                return f("group.builtin.chain_prefix", String(name.dropFirst("链式 · ".count)))
            }
            if name.hasPrefix("链路落地 · ") {
                let rest = name.dropFirst("链路落地 · ".count)
                if let sep = rest.range(of: " · ") {
                    return String(rest[sep.upperBound...])
                }
            }
            return name
        }
    }
}
