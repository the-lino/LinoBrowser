import Foundation

/// Thin per-Space configuration adapter that parameterizes the official vendored
/// `duckduckgo/content-scope-scripts` bundle (`ddg-content-scope-fingerprint.js`).
///
/// Native macOS WebKit C++ APIs handle storage isolation (`WKWebsiteDataStore(forIdentifier:)`),
/// proxy routing (`proxyConfigurations`), timezone (`_WKProcessPoolConfiguration.setTimeZoneOverride:`),
/// user-installed font hiding (`_setShouldAllowUserInstalledFonts:`), and WebRTC interface/ICE
/// filtering — eliminating ~1,650 lines of custom all-frame JS monkey-patching, global
/// `Function.prototype.toString` overrides, and Blob-Worker rewriting.
enum BrowserEnvironmentScriptBuilder {
    private static let cacheLock = NSLock()
    private static var scriptSourceCache: [String: String] = [:]

    static func userScripts(
        for settings: SpaceEnvironmentSettings,
        fingerprintSeed: UInt32? = nil,
        nativeTimeZoneApplied: Bool = false
    ) -> [BrowserUserScript] {
        guard settings.isIsolationEnabled else { return [] }
        let source = buildScriptSource(
            for: settings,
            fingerprintSeed: fingerprintSeed,
            nativeTimeZoneApplied: nativeTimeZoneApplied
        )
        guard !source.isEmpty else { return [] }
        return [
            BrowserUserScript(
                name: "lino-space-environment",
                source: source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        ]
    }

    static func buildScriptSource(
        for settings: SpaceEnvironmentSettings,
        fingerprintSeed: UInt32? = nil,
        nativeTimeZoneApplied: Bool = false
    ) -> String {
        guard settings.isIsolationEnabled else { return "" }

        let preset = settings.effectivePreset
        let languages = settings.effectiveLanguages
        let activeSeed: UInt32 = (fingerprintSeed ?? 0) != 0 ? (fingerprintSeed ?? 1) : 1
        let needsWebGLPatch = preset.map {
            $0.webglVendor != "Apple Inc." || $0.webglRenderer != "Apple GPU"
        } ?? false

        var profileObject: [String: Any] = [
            "normalizeSurface": false,
            "preventWebRTCLeak": settings.preventWebRTCLeak,
            "sessionKey": "lino-space-\(activeSeed)",
            "wrapWebGL": needsWebGLPatch
        ]

        if let preset {
            profileObject["hardwareConcurrency"] = preset.hardwareConcurrency
            if needsWebGLPatch {
                profileObject["webGLVendor"] = preset.webglVendor
                profileObject["webGLRenderer"] = preset.webglRenderer
            }
        }
        if let languages, !languages.isEmpty {
            profileObject["languages"] = languages
        }
        if let acceptLanguage = settings.acceptLanguageHeader {
            profileObject["acceptLanguage"] = acceptLanguage
        }
        // Timezone is handled natively by `_WKProcessPoolConfiguration.setTimeZoneOverride:` on macOS 15+.
        _ = nativeTimeZoneApplied

        guard let keyData = try? JSONSerialization.data(
            withJSONObject: profileObject,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ),
              let cacheKey = String(data: keyData, encoding: .utf8)
        else {
            return ""
        }

        cacheLock.lock()
        if let cached = scriptSourceCache[cacheKey] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let built = FingerprintingProtectionProfile.renderBundledScript(profileObject: profileObject)
        guard !built.isEmpty else { return "" }

        cacheLock.lock()
        if scriptSourceCache.count > 64 {
            scriptSourceCache.removeAll()
        }
        scriptSourceCache[cacheKey] = built
        cacheLock.unlock()
        return built
    }
}
