import Foundation
@preconcurrency import WebKit

struct BrowserPageConfiguration {
    let userAgent: String?
    let allowsPictureInPicture: Bool
    let allowsJavaScript: Bool
    let allowsJavaScriptWindowsAutomatically: Bool
    let allowsAirPlayForMediaPlayback: Bool
    let allowsInspectableDebugging: Bool
    let allowsBackForwardNavigationGestures: Bool
    let mediaPlaybackRequiresUserAction: Bool
    let scriptMessageNames: [String]
    let userScripts: [BrowserUserScript]
    let privacySettings: SpacePrivacySettings
    let environmentSettings: SpaceEnvironmentSettings

    static func linoDefault(
        userScripts: [BrowserUserScript],
        privacySettings: SpacePrivacySettings,
        environmentSettings: SpaceEnvironmentSettings = SpaceEnvironmentSettings()
    ) -> BrowserPageConfiguration {
        let effectiveUA = environmentSettings.effectivePreset?.userAgent
            ?? MacDevicePreset.defaultSafariUA
        return BrowserPageConfiguration(
            userAgent: effectiveUA,
            allowsPictureInPicture: true,
            allowsJavaScript: true,
            allowsJavaScriptWindowsAutomatically: true,
            allowsAirPlayForMediaPlayback: true,
            allowsInspectableDebugging: SettingsStore.shared.webInspectorEnabled,
            allowsBackForwardNavigationGestures: true,
            mediaPlaybackRequiresUserAction: false,
            scriptMessageNames: ["listener", "mediaEvent", "themeColor", "networkActivity"],
            userScripts: userScripts,
            privacySettings: privacySettings,
            environmentSettings: environmentSettings
        )
    }
}

final class BrowserEngine {
    private struct ProfileKey: Hashable {
        let identifier: UUID
        let isPrivate: Bool
    }

    private struct ProcessPoolKey: Hashable {
        let isPrivate: Bool
        let timeZoneOverride: String
    }

    static let shared = BrowserEngine()
    private let profileCacheLock = NSLock()
    private var profileCache: [ProfileKey: BrowserEngineProfile] = [:]
    private let processPoolLock = NSLock()
    private var timeZoneProcessPools: [ProcessPoolKey: WKProcessPool] = [:]
    private var timeZoneProcessPoolOrder: [ProcessPoolKey] = []
    private static let maxTimeZoneProcessPools = 6
    private var hasPrewarmed = false

    /// Shared across non-private Spaces so WebKit can coalesce GPU / content processes
    /// instead of spawning a fresh helper stack per configuration.
    private let sharedProcessPool: WKProcessPool = BrowserEngine.makeConfiguredProcessPool(timeZone: nil)
    /// Isolated pool for private windows so ephemeral sessions never share workers.
    private let privateProcessPool: WKProcessPool = BrowserEngine.makeConfiguredProcessPool(timeZone: nil)

    static func normalizedTimeZoneOverride(_ timeZone: String?) -> String? {
        guard let tz = timeZone?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tz.isEmpty,
              tz != TimeZone.current.identifier
        else {
            return nil
        }
        return tz
    }

    static let supportsNativeTimeZoneOverride: Bool = {
        guard let configClass = NSClassFromString("_WKProcessPoolConfiguration") as? NSObject.Type else {
            return false
        }
        return configClass.instancesRespond(to: NSSelectorFromString("setTimeZoneOverride:"))
            && WKProcessPool.instancesRespond(to: NSSelectorFromString("_initWithConfiguration:"))
    }()

    func hasNativeTimeZoneOverride(for timeZone: String?) -> Bool {
        Self.supportsNativeTimeZoneOverride && Self.normalizedTimeZoneOverride(timeZone) != nil
    }

    func processPool(isPrivate: Bool, timeZoneOverride: String? = nil) -> WKProcessPool {
        guard let normalizedTZ = Self.normalizedTimeZoneOverride(timeZoneOverride) else {
            return isPrivate ? privateProcessPool : sharedProcessPool
        }
        let key = ProcessPoolKey(isPrivate: isPrivate, timeZoneOverride: normalizedTZ)
        processPoolLock.lock()
        defer { processPoolLock.unlock() }
        if let cached = timeZoneProcessPools[key] {
            if let idx = timeZoneProcessPoolOrder.firstIndex(of: key) {
                timeZoneProcessPoolOrder.remove(at: idx)
            }
            timeZoneProcessPoolOrder.append(key)
            return cached
        }
        if let created = Self.makeTimeZoneProcessPool(timeZone: normalizedTZ) {
            if timeZoneProcessPools.count >= Self.maxTimeZoneProcessPools,
               let evicted = timeZoneProcessPoolOrder.first
            {
                timeZoneProcessPoolOrder.removeFirst()
                timeZoneProcessPools.removeValue(forKey: evicted)
            }
            timeZoneProcessPools[key] = created
            timeZoneProcessPoolOrder.append(key)
            return created
        }
        return isPrivate ? privateProcessPool : sharedProcessPool
    }

    /// Purges cached dead WebContent processes from every active WKProcessPool under memory pressure.
    func clearWebProcessCaches() {
        let selector = NSSelectorFromString("_clearWebProcessCache")
        let clearIfSupported: (WKProcessPool) -> Void = { pool in
            if pool.responds(to: selector) {
                _ = pool.perform(selector)
            }
        }
        clearIfSupported(sharedProcessPool)
        clearIfSupported(privateProcessPool)
        processPoolLock.lock()
        let pools = Array(timeZoneProcessPools.values)
        processPoolLock.unlock()
        for pool in pools {
            clearIfSupported(pool)
        }
    }

    /// Builds a `WKProcessPool` with Safari's process-swapping & aggressive memory-pressure
    /// suspension enabled, process cache disabled so evicted/swapped processes exit promptly,
    /// and an optional native timezone override.
    private static func makeConfiguredProcessPool(timeZone: String?) -> WKProcessPool {
        guard let configClass = NSClassFromString("_WKProcessPoolConfiguration") as? NSObject.Type else {
            return WKProcessPool()
        }
        let poolConfig = configClass.init()
        let setBool: (String, Bool) -> Void = { selectorName, value in
            let sel = NSSelectorFromString(selectorName)
            guard let method = class_getInstanceMethod(configClass, sel) else { return }
            typealias BoolSetter = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
            let fn = unsafeBitCast(method_getImplementation(method), to: BoolSetter.self)
            fn(poolConfig, sel, ObjCBool(value))
        }
        setBool("setSuspendsWebProcessesAggressivelyOnMemoryPressure:", true)
        setBool("setProcessSwapsOnNavigation:", true)
        setBool("setUsesWebProcessCache:", false)
        setBool("setPrewarmsProcessesAutomatically:", true)
        if let timeZone {
            let setTZSel = NSSelectorFromString("setTimeZoneOverride:")
            guard poolConfig.responds(to: setTZSel) else { return WKProcessPool() }
            _ = poolConfig.perform(setTZSel, with: timeZone as NSString)
        }
        let allocSel = NSSelectorFromString("alloc")
        let initCfgSel = NSSelectorFromString("_initWithConfiguration:")
        guard WKProcessPool.responds(to: allocSel),
              let allocated = WKProcessPool.perform(allocSel)?.takeUnretainedValue() as? NSObject,
              allocated.responds(to: initCfgSel),
              let pool = allocated.perform(initCfgSel, with: poolConfig)?.takeRetainedValue() as? WKProcessPool
        else {
            return WKProcessPool()
        }
        return pool
    }

    /// Creates a WKProcessPool with `_WKProcessPoolConfiguration.setTimeZoneOverride:` so even
    /// `ServiceWorkerGlobalScope` (which cannot run WKUserScripts) inherits the Space's timezone natively.
    private static func makeTimeZoneProcessPool(timeZone: String) -> WKProcessPool? {
        guard supportsNativeTimeZoneOverride else { return nil }
        return makeConfiguredProcessPool(timeZone: timeZone)
    }

    @MainActor
    func initializeIfNeeded() {
        // Apple WebKit initializes lazily on demand; nothing required here.
    }

    @MainActor
    func shutdown() {
        profileCacheLock.lock()
        profileCache.removeAll()
        profileCacheLock.unlock()
        processPoolLock.lock()
        timeZoneProcessPools.removeAll()
        timeZoneProcessPoolOrder.removeAll()
        processPoolLock.unlock()
        hasPrewarmed = false
    }

    func makeProfile(identifier: UUID, isPrivate: Bool) -> BrowserEngineProfile {
        let key = ProfileKey(identifier: identifier, isPrivate: isPrivate)
        profileCacheLock.lock()
        defer { profileCacheLock.unlock() }

        if let profile = profileCache[key] {
            return profile
        }

        let profile = BrowserEngineProfile(identifier: identifier, isPrivate: isPrivate)
        profileCache[key] = profile
        return profile
    }

    /// Releases a cached Space profile (persistent or private) so its `WKWebsiteDataStore`
    /// and observers do not remain pinned in memory after the Space or window closes.
    func releaseProfile(identifier: UUID, isPrivate: Bool) {
        let key = ProfileKey(identifier: identifier, isPrivate: isPrivate)
        profileCacheLock.lock()
        profileCache.removeValue(forKey: key)
        profileCacheLock.unlock()
    }

    /// Releases the cached ephemeral data store when a private window/space closes.
    func releasePrivateProfile(identifier: UUID) {
        releaseProfile(identifier: identifier, isPrivate: true)
    }

    /// Prewarms the active Space profile and agent script cache once after launch.
    @MainActor
    func prewarmIfNeeded(spaceID: UUID?) {
        guard !hasPrewarmed else { return }
        hasPrewarmed = true
        AgentRuntimeScriptStore.precompile()
        DispatchQueue.global(qos: .utility).async {
            DuckDuckGoAutofillScriptBuilder.prewarm()
        }
        LinoPasskeyAuthenticator.prewarmPlatformAuthenticatorAvailability()
        if let spaceID {
            _ = makeProfile(identifier: spaceID, isPrivate: false)
            let privacy = SettingsStore.shared.privacySettings(for: spaceID)
            if privacy.blockThirdPartyTrackers {
                TrackerRadarEngine.shared.prewarm()
            }
            AdBlockEngine.shared.prewarm(for: privacy)
        }
    }

    func makePage(
        profile: BrowserEngineProfile,
        configuration: BrowserPageConfiguration,
        delegate: BrowserPageDelegate?,
        initialURL: URL? = nil,
        initialLiteMode: Bool = false
    ) -> BrowserPage {
        BrowserPage(
            profile: profile,
            configuration: configuration,
            delegate: delegate,
            initialURL: initialURL,
            initialLiteMode: initialLiteMode
        )
    }
}
