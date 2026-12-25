import Foundation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .system:
            return L10n.string("Follow System")
        case .english:
            return "English"
        case .simplifiedChinese:
            return "简体中文"
        }
    }
}

final class LocalizationManager: ObservableObject {
    static let shared = LocalizationManager()

    private static let storageKey = "ui.app.language"
    private static let appleLanguagesKey = "AppleLanguages"

    @Published var language: AppLanguage {
        didSet {
            let resolved = Self.resolveLocale(for: language)
            locale = resolved
            UserDefaults.standard.set(language.rawValue, forKey: Self.storageKey)
            applyAppleLanguagesOverride()
            L10n.setDefaultLocale(resolved)
        }
    }

    private(set) var locale: Locale
    private var localeObserver: NSObjectProtocol?

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.storageKey)
        let resolved = saved.flatMap(AppLanguage.init(rawValue:)) ?? .system
        self.language = resolved
        let resolvedLocale = Self.resolveLocale(for: resolved)
        self.locale = resolvedLocale
        applyAppleLanguagesOverride()
        L10n.setDefaultLocale(resolvedLocale)
        localeObserver = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            if let self, self.language == .system {
                let updated = Locale.autoupdatingCurrent
                self.locale = updated
                L10n.setDefaultLocale(updated)
            } else {
                L10n.invalidateCache()
            }
        }
    }

    deinit {
        if let localeObserver {
            NotificationCenter.default.removeObserver(localeObserver)
        }
    }

    private static func resolveLocale(for language: AppLanguage) -> Locale {
        switch language {
        case .system:
            return .autoupdatingCurrent
        case .english:
            return Locale(identifier: "en")
        case .simplifiedChinese:
            return Locale(identifier: "zh-Hans")
        }
    }

    private func applyAppleLanguagesOverride() {
        switch language {
        case .system:
            UserDefaults.standard.removeObject(forKey: Self.appleLanguagesKey)
        case .english, .simplifiedChinese:
            UserDefaults.standard.set([language.rawValue], forKey: Self.appleLanguagesKey)
        }
    }
}

enum L10n {
    private static let cacheLock = NSLock()
    /// Fast path cache for the active app locale — avoids bridging `Locale.autoupdatingCurrent.identifier`
    /// and allocating composite cache-key strings on every SwiftUI render pass.
    private static var defaultLocale: Locale?
    private static var defaultLocaleCache: [String: String] = [:]
    private static var explicitLocaleCache: [String: [String: String]] = [:]
    private static let maxCacheEntries = 8_192

    static func setDefaultLocale(_ locale: Locale) {
        cacheLock.lock()
        defaultLocale = locale
        defaultLocaleCache.removeAll(keepingCapacity: true)
        cacheLock.unlock()
    }

    static func invalidateCache() {
        cacheLock.lock()
        defaultLocaleCache.removeAll(keepingCapacity: true)
        explicitLocaleCache.removeAll(keepingCapacity: true)
        cacheLock.unlock()
    }

    static func string(_ key: String) -> String {
        cacheLock.lock()
        if defaultLocale != nil, let cached = defaultLocaleCache[key] {
            cacheLock.unlock()
            return cached
        }
        let existingLocale = defaultLocale
        cacheLock.unlock()

        let targetLocale: Locale
        if let existingLocale {
            targetLocale = existingLocale
        } else {
            // Triggers `LocalizationManager.shared` init outside `cacheLock` to avoid re-entrant locking.
            targetLocale = LocalizationManager.shared.locale
            cacheLock.lock()
            if defaultLocale == nil {
                defaultLocale = targetLocale
            }
            if let cached = defaultLocaleCache[key] {
                cacheLock.unlock()
                return cached
            }
            cacheLock.unlock()
        }

        var resource = LocalizedStringResource(String.LocalizationValue(key), bundle: .main)
        resource.locale = targetLocale
        let localized = String(localized: resource)

        cacheLock.lock()
        if defaultLocaleCache.count >= maxCacheEntries {
            defaultLocaleCache.removeAll(keepingCapacity: true)
        }
        defaultLocaleCache[key] = localized
        cacheLock.unlock()
        return localized
    }

    static func string(_ key: String, locale: Locale) -> String {
        let localeID = locale.identifier
        cacheLock.lock()
        if let cached = explicitLocaleCache[localeID]?[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        var resource = LocalizedStringResource(String.LocalizationValue(key), bundle: .main)
        resource.locale = locale
        let localized = String(localized: resource)

        cacheLock.lock()
        var bucket = explicitLocaleCache[localeID] ?? [:]
        if bucket.count >= maxCacheEntries {
            bucket.removeAll(keepingCapacity: true)
        }
        bucket[key] = localized
        explicitLocaleCache[localeID] = bucket
        cacheLock.unlock()
        return localized
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        let format = string(key)
        return String(format: format, locale: LocalizationManager.shared.locale, arguments: arguments)
    }

    static func format(_ key: String, locale: Locale, _ arguments: CVarArg...) -> String {
        let format = string(key, locale: locale)
        return String(format: format, locale: locale, arguments: arguments)
    }
}
