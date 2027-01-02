import Combine
import ContentBlockerConverter
import FilterEngine
import Foundation
@preconcurrency import WebKit

final class AdBlockEngine: ObservableObject, @unchecked Sendable {
    static let shared = AdBlockEngine()

    @Published private(set) var isUpdating = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var bucketSafariRuleCounts: [AdBlockBucket: Int] = [:]
    @Published private(set) var bucketAdvancedRuleCounts: [AdBlockBucket: Int] = [:]
    @Published private(set) var maskSafariRuleCounts: [String: Int] = [:]
    @Published private(set) var lastUpdateError: String?

    private let storage: AdBlockStorage
    private let updater: AdBlockFilterUpdater
    private let ruleListStore: WKContentRuleListStore
    private let compilationQueue = DispatchQueue(
        label: "com.linobrowser.adblock.compile",
        qos: .utility
    )
    /// FilterEngine's RegexCache is process-global and not thread-safe.
    /// All WebExtension build/lookup traffic must stay on this serial queue.
    private let filterEngineQueue = DispatchQueue(
        label: "com.linobrowser.adblock.filter-engine",
        qos: .utility
    )
    private let filterEngineLock = NSRecursiveLock()

    private let cacheLock = NSLock()
    private var cachedRuleLists: [String: WKContentRuleList] = [:]
    private var cachedRuleListsByMask: [AdBlockCategoryMask: WKContentRuleList] = [:]
    private var pendingCallbacks: [String: [(WKContentRuleList?) -> Void]] = [:]
    private var cachedWebExtensions: [AdBlockCategoryMask: WebExtension] = [:]
    private var warmingWebExtensionMasks: Set<AdBlockCategoryMask> = []
    private var warmingScriptKeys: Set<String> = []
    private var isUpdatingFilters = false
    private let advancedScriptCache: NSCache<NSString, CachedAdvancedScriptsBox> = {
        let cache = NSCache<NSString, CachedAdvancedScriptsBox>()
        cache.countLimit = 512
        return cache
    }()
    private var hasScheduledAutoUpdate = false

    private final class CachedAdvancedScriptsBox: NSObject, @unchecked Sendable {
        let scripts: [WKUserScript]
        let fingerprint: String

        init(scripts: [WKUserScript], fingerprint: String) {
            self.scripts = scripts
            self.fingerprint = fingerprint
        }
    }

    init(
        storage: AdBlockStorage = .shared,
        ruleListStore: WKContentRuleListStore = WKContentRuleListStore.default()!
    ) {
        self.storage = storage
        self.updater = AdBlockFilterUpdater(storage: storage)
        self.ruleListStore = ruleListStore

        let metadata = storage.loadMetadata()
        self.lastUpdated = metadata.lastUpdated
        self.bucketSafariRuleCounts = Self.mapCounts(metadata.bucketSafariRuleCounts)
        self.bucketAdvancedRuleCounts = Self.mapCounts(metadata.bucketAdvancedRuleCounts)
        self.maskSafariRuleCounts = metadata.maskSafariRuleCounts
    }

    private func withFilterEngine<T>(_ body: () -> T) -> T {
        filterEngineLock.lock()
        defer { filterEngineLock.unlock() }
        return body()
    }

    func prewarm(masks: [AdBlockCategoryMask]? = nil, advancedMasks: [AdBlockCategoryMask]? = nil) {
        let metadata = storage.loadMetadata()
        var targetMasks: [AdBlockCategoryMask] = masks ?? []
        if targetMasks.isEmpty {
            // Prewarm masks previously active across the user's Spaces, falling back to default.
            let storedMasks = metadata.maskHashes.keys.compactMap { key -> AdBlockCategoryMask? in
                guard key.hasPrefix("mask-"), let raw = Int(key.dropFirst(5)) else { return nil }
                let mask = AdBlockCategoryMask(rawValue: raw)
                return mask.isEmpty ? nil : mask
            }
            targetMasks = storedMasks.isEmpty ? [.default] : storedMasks
        }

        let uniqueMasks = Array(Set(targetMasks))
        let uniqueAdvancedMasks = Array(Set((advancedMasks ?? []).filter { !$0.isEmpty }))
        let group = DispatchGroup()
        for mask in uniqueMasks {
            group.enter()
            loadOrCompileMask(mask) { _ in
                group.leave()
            }
        }

        group.notify(queue: filterEngineQueue) { [weak self] in
            guard let self else { return }
            if !uniqueAdvancedMasks.isEmpty {
                AdBlockScriptletRuntime.shared.prewarm()
                self.withFilterEngine {
                    for mask in uniqueAdvancedMasks {
                        _ = self.webExtensionUnlocked(for: mask)
                    }
                }
            }
            self.pruneStaleRuleLists(keeping: self.storage.loadMetadata())
        }

        scheduleAutoUpdateIfNeeded()
    }

    func prewarm(for privacySettingsList: [SpacePrivacySettings]) {
        if privacySettingsList.contains(where: \.blockThirdPartyTrackers) {
            TrackerRadarEngine.shared.prewarm()
        }
        var masks: [AdBlockCategoryMask] = []
        var advancedMasks: [AdBlockCategoryMask] = []
        for settings in privacySettingsList {
            guard settings.adBlock.enabled else { continue }
            let mask = AdBlockCategoryMask(privacySettings: settings)
            guard !mask.isEmpty else { continue }
            masks.append(mask)
            if settings.adBlock.advancedBlocking {
                advancedMasks.append(mask)
            }
        }
        guard !masks.isEmpty else {
            scheduleAutoUpdateIfNeeded()
            return
        }
        prewarm(masks: masks, advancedMasks: advancedMasks)
    }

    func prewarm(for privacySettings: SpacePrivacySettings) {
        if privacySettings.blockThirdPartyTrackers {
            TrackerRadarEngine.shared.prewarm()
        }
        guard privacySettings.adBlock.enabled else { return }
        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        guard !mask.isEmpty else { return }
        let shouldPrewarmAdvanced = privacySettings.adBlock.advancedBlocking
        loadOrCompileMask(mask) { [weak self] _ in
            guard let self else { return }
            self.filterEngineQueue.async {
                if shouldPrewarmAdvanced {
                    AdBlockScriptletRuntime.shared.prewarm()
                    self.withFilterEngine {
                        _ = self.webExtensionUnlocked(for: mask)
                    }
                }
                self.pruneStaleRuleLists(keeping: self.storage.loadMetadata())
            }
        }
    }

    internal func hasCachedWebExtension(for mask: AdBlockCategoryMask) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedWebExtensions[mask] != nil
    }

    func scheduleAutoUpdateIfNeeded() {
        cacheLock.lock()
        let alreadyScheduled = hasScheduledAutoUpdate
        hasScheduledAutoUpdate = true
        cacheLock.unlock()
        guard !alreadyScheduled else { return }

        Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            await self?.updateFilters(force: false)
        }
    }

    internal static func activeMasks(
        from privacySettingsList: [SpacePrivacySettings],
        fallbackMetadata: AdBlockMetadata
    ) -> [AdBlockCategoryMask] {
        if !privacySettingsList.isEmpty {
            let configured = privacySettingsList.compactMap { settings -> AdBlockCategoryMask? in
                guard settings.adBlock.enabled else { return nil }
                let mask = AdBlockCategoryMask(privacySettings: settings)
                return mask.isEmpty ? nil : mask
            }
            return Array(Set(configured))
        }
        let priorMasks: [AdBlockCategoryMask] = fallbackMetadata.maskHashes.keys.compactMap { key in
            guard key.hasPrefix("mask-"), let raw = Int(key.dropFirst(5)) else { return nil }
            let mask = AdBlockCategoryMask(rawValue: raw)
            return mask.isEmpty ? nil : mask
        }
        return Array(Set(priorMasks.isEmpty ? [.default] : priorMasks))
    }

    func updateFilters(force: Bool, privacySettingsList: [SpacePrivacySettings]? = nil) async {
        let shouldStart: Bool = await MainActor.run {
            if isUpdating { return false }
            isUpdating = true
            lastUpdateError = nil
            return true
        }
        guard shouldStart else { return }
        cacheLock.withLock { isUpdatingFilters = true }
        defer { cacheLock.withLock { isUpdatingFilters = false } }

        let priorMetadata = storage.loadMetadata()
        let resolvedPrivacySettings = privacySettingsList ?? SettingsStore.shared.configuredSpacePrivacySettings()
        let targetMasks = Self.activeMasks(from: resolvedPrivacySettings, fallbackMetadata: priorMetadata)

        let outcome = await updater.performUpdate(force: force)
        await TrackerRadarEngine.shared.updateIfNeeded(force: force)
        var latestMetadata = outcome.metadata

        if !outcome.changedBuckets.isEmpty {
            let loadedAdvancedMasks = cacheLock.withLock { Array(cachedWebExtensions.keys) }

            storage.clearFilterEngines()
            clearCachedWebExtensions()

            // Recompile only masks active across configured Spaces, keeping existing cached rule
            // lists readable while recompiling so interactive tab loads never race with a duplicate
            // main-thread WKContentRuleListStore compile.
            var rebuiltRuleLists: [String: WKContentRuleList] = [:]
            var rebuiltByMask: [AdBlockCategoryMask: WKContentRuleList] = [:]
            var fallbackBuckets: Set<AdBlockBucket> = []
            for mask in targetMasks {
                if let (json, updatedMeta) = updater.ensureCombinedMaskCompiledIfNeeded(mask) {
                    latestMetadata = updatedMeta
                    let maskID = updatedMeta.ruleListIdentifier(forMask: mask)
                    if let compiled = await compileRuleList(identifier: maskID, json: json) {
                        rebuiltRuleLists[maskID] = compiled
                        rebuiltByMask[mask] = compiled
                    }
                } else {
                    fallbackBuckets.formUnion(mask.buckets)
                }
            }
            for bucket in fallbackBuckets {
                let identifier = latestMetadata.ruleListIdentifier(for: bucket)
                if let json = storage.loadCompiledJSON(for: bucket),
                   let compiled = await compileRuleList(identifier: identifier, json: json)
                {
                    rebuiltRuleLists[identifier] = compiled
                }
            }
            cacheLock.withLock {
                cachedRuleLists = rebuiltRuleLists
                cachedRuleListsByMask = rebuiltByMask
            }
            for mask in loadedAdvancedMasks where targetMasks.contains(mask) {
                _ = webExtension(for: mask)
            }
            pruneStaleRuleLists(keeping: latestMetadata)
        }

        let finalMetadata = latestMetadata
        await MainActor.run {
            self.lastUpdated = finalMetadata.lastUpdated
            self.bucketSafariRuleCounts = Self.mapCounts(finalMetadata.bucketSafariRuleCounts)
            self.bucketAdvancedRuleCounts = Self.mapCounts(finalMetadata.bucketAdvancedRuleCounts)
            self.maskSafariRuleCounts = finalMetadata.maskSafariRuleCounts
            self.lastUpdateError = outcome.errorMessage
            self.isUpdating = false
            if !outcome.changedBuckets.isEmpty {
                NotificationCenter.default.post(name: .adBlockRulesDidUpdate, object: nil)
            }
        }
    }

    func activeRuleCount(for privacySettings: SpacePrivacySettings) -> Int {
        let trackerCount = privacySettings.blockThirdPartyTrackers ? TrackerRadarEngine.shared.ruleCount : 0
        guard privacySettings.adBlock.enabled else { return trackerCount }
        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        let buckets = mask.buckets
        let perBucketSafari = buckets.reduce(0) { $0 + (bucketSafariRuleCounts[$1] ?? 0) }
        let safariCount = maskSafariRuleCounts[mask.storageKey] ?? perBucketSafari
        let advancedCount = privacySettings.adBlock.advancedBlocking
            ? buckets.reduce(0) { $0 + (bucketAdvancedRuleCounts[$1] ?? 0) }
            : 0
        return trackerCount + safariCount + advancedCount
    }

    func cachedRuleListsIfReady(
        for privacySettings: SpacePrivacySettings,
        url: URL?,
        ignoreDomainAllowlist: Bool = false
    ) -> [WKContentRuleList]? {
        guard privacySettings.adBlock.enabled,
              ignoreDomainAllowlist || !privacySettings.adBlock.isDomainAllowed(for: url)
        else {
            return []
        }

        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        guard !mask.isEmpty else { return [] }

        let metadata = storage.loadMetadata()
        guard metadata.compilerVersion == AdBlockMetadata.currentCompilerVersion else {
            return nil
        }

        let maskID = metadata.ruleListIdentifier(forMask: mask)
        cacheLock.lock()
        if let combined = cachedRuleLists[maskID] {
            cacheLock.unlock()
            return [combined]
        }

        let buckets = mask.buckets
        var resolved: [WKContentRuleList] = []
        resolved.reserveCapacity(buckets.count)
        for bucket in buckets {
            let identifier = metadata.ruleListIdentifier(for: bucket)
            guard let list = cachedRuleLists[identifier] else {
                cacheLock.unlock()
                return nil
            }
            resolved.append(list)
        }
        cacheLock.unlock()
        return resolved
    }

    func ruleLists(
        for privacySettings: SpacePrivacySettings,
        url: URL?,
        ignoreDomainAllowlist: Bool = false,
        completion: @escaping ([WKContentRuleList]) -> Void
    ) {
        if let fast = cachedRuleListsIfReady(
            for: privacySettings,
            url: url,
            ignoreDomainAllowlist: ignoreDomainAllowlist
        ) {
            completion(fast)
            return
        }

        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        guard !mask.isEmpty else {
            completion([])
            return
        }

        // Fast path: compile and attach 1 single merged WKContentRuleList per active category mask
        // so WebKit runs 1 DFA traversal instead of up to 4 per subresource load.
        loadOrCompileMask(mask) { [weak self] combinedList in
            if let combinedList {
                completion([combinedList])
                return
            }
            guard let self else {
                completion([])
                return
            }
            let buckets = mask.buckets
            let group = DispatchGroup()
            let resultLock = NSLock()
            var orderedResults = [WKContentRuleList?](repeating: nil, count: buckets.count)

            for (idx, bucket) in buckets.enumerated() {
                group.enter()
                self.loadOrCompileBucket(bucket) { ruleList in
                    resultLock.lock()
                    orderedResults[idx] = ruleList
                    resultLock.unlock()
                    group.leave()
                }
            }

            group.notify(queue: .main) {
                completion(orderedResults.compactMap { $0 })
            }
        }
    }

    func makeAdvancedUserScript(
        for url: URL,
        privacySettings: SpacePrivacySettings
    ) -> WKUserScript? {
        makeAdvancedUserScripts(for: url, privacySettings: privacySettings)?.scripts.first
    }

    /// Non-blocking lookup of compiled advanced scripts (CSS, scriptlets, and main-frame-only extended CSS).
    /// Returns `nil` immediately if the URL has no matching advanced rules or while the FilterEngine warms up
    /// asynchronously off the main thread.
    enum AdvancedScriptsCacheLookup {
        case hit((scripts: [WKUserScript], fingerprint: String)?)
        case miss
    }

    /// Lock-free / non-blocking cache check for navigation critical path.
    func cachedAdvancedUserScriptsIfReady(
        for url: URL,
        privacySettings: SpacePrivacySettings
    ) -> AdvancedScriptsCacheLookup {
        guard privacySettings.adBlock.enabled,
              privacySettings.adBlock.advancedBlocking,
              !privacySettings.adBlock.isDomainAllowed(for: url),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty
        else {
            return .hit(nil)
        }

        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        guard !mask.isEmpty else { return .hit(nil) }

        let cacheKey = "\(mask.rawValue)|\(host)"
        if let cached = advancedScriptCache.object(forKey: cacheKey as NSString) {
            return .hit(cached.scripts.isEmpty ? nil : (cached.scripts, cached.fingerprint))
        }
        return .miss
    }

    /// Performs uncached FilterEngine lookup and scriptlet assembly off the main thread.
    func resolveAdvancedUserScriptsAsync(
        for url: URL,
        privacySettings: SpacePrivacySettings,
        completion: @escaping @MainActor ((scripts: [WKUserScript], fingerprint: String)?) -> Void
    ) {
        filterEngineQueue.async { [weak self] in
            let result = self?.makeAdvancedUserScripts(for: url, privacySettings: privacySettings)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func makeAdvancedUserScripts(
        for url: URL,
        privacySettings: SpacePrivacySettings
    ) -> (scripts: [WKUserScript], fingerprint: String)? {
        let signpost = PerformanceSignposts.signposter.beginInterval("AdBlockLookup")
        defer { PerformanceSignposts.signposter.endInterval("AdBlockLookup", signpost) }
        guard privacySettings.adBlock.enabled,
              privacySettings.adBlock.advancedBlocking,
              !privacySettings.adBlock.isDomainAllowed(for: url),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty
        else {
            return nil
        }

        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        guard !mask.isEmpty else { return nil }

        let cacheKey = "\(mask.rawValue)|\(host)"
        if let cached = advancedScriptCache.object(forKey: cacheKey as NSString) {
            return cached.scripts.isEmpty ? nil : (cached.scripts, cached.fingerprint)
        }

        guard let webExt = cachedWebExtensionIfReady(for: mask) else {
            return nil
        }
        // FilterEngine.lookup mutates a shared RegexCache — keep it serialized without stalling MainActor.
        let acquired: Bool
        if Thread.isMainThread {
            acquired = filterEngineLock.try()
        } else {
            filterEngineLock.lock()
            acquired = true
        }
        guard acquired else {
            scheduleAsyncAdvancedScriptLookup(cacheKey: cacheKey, url: url, privacySettings: privacySettings)
            return nil
        }
        let config = webExt.lookup(pageUrl: url, topUrl: nil)
        filterEngineLock.unlock()

        guard let config else {
            storeAdvancedScriptCache(
                key: cacheKey,
                value: CachedAdvancedScriptsBox(scripts: [], fingerprint: "")
            )
            return nil
        }

        let built = AdBlockScriptletRuntime.shared.buildUserScripts(for: config, pageURL: url)
        let entry = CachedAdvancedScriptsBox(
            scripts: built?.scripts ?? [],
            fingerprint: built?.fingerprint ?? ""
        )
        storeAdvancedScriptCache(key: cacheKey, value: entry)
        return entry.scripts.isEmpty ? nil : (entry.scripts, entry.fingerprint)
    }

    private func scheduleAsyncAdvancedScriptLookup(
        cacheKey: String,
        url: URL,
        privacySettings: SpacePrivacySettings
    ) {
        cacheLock.lock()
        let shouldSchedule = warmingScriptKeys.insert(cacheKey).inserted
        cacheLock.unlock()
        guard shouldSchedule else { return }

        filterEngineQueue.async { [weak self] in
            guard let self else { return }
            _ = self.makeAdvancedUserScripts(for: url, privacySettings: privacySettings)
            self.cacheLock.lock()
            self.warmingScriptKeys.remove(cacheKey)
            self.cacheLock.unlock()
        }
    }

    private func storeAdvancedScriptCache(key: String, value: CachedAdvancedScriptsBox) {
        advancedScriptCache.setObject(value, forKey: key as NSString)
    }

    // MARK: - Private Helpers

    private func loadOrCompileMask(
        _ mask: AdBlockCategoryMask,
        completion: @escaping (WKContentRuleList?) -> Void
    ) {
        let metadata = storage.loadMetadata()
        let isCurrentSchema = metadata.compilerVersion == AdBlockMetadata.currentCompilerVersion
        let identifier = metadata.ruleListIdentifier(forMask: mask)

        cacheLock.lock()
        if isCurrentSchema, let cached = cachedRuleLists[identifier] {
            cacheLock.unlock()
            completion(cached)
            return
        }
        if isUpdatingFilters, let existingMaskList = cachedRuleListsByMask[mask] {
            cacheLock.unlock()
            completion(existingMaskList)
            return
        }
        if pendingCallbacks[identifier] != nil {
            pendingCallbacks[identifier, default: []].append(completion)
            cacheLock.unlock()
            return
        }
        pendingCallbacks[identifier] = [completion]
        cacheLock.unlock()

        let compileFromSource = { [weak self] in
            guard let self else { return }
            self.compilationQueue.async {
                guard let (json, updatedMeta) = self.updater.ensureCombinedMaskCompiledIfNeeded(mask) else {
                    self.finishLoadingRuleList(identifier: identifier, mask: mask, ruleList: nil)
                    return
                }

                let targetIdentifier = updatedMeta.ruleListIdentifier(forMask: mask)
                DispatchQueue.main.async {
                    self.publishMetadataCounts(updatedMeta)
                    self.ruleListStore.compileContentRuleList(
                        forIdentifier: targetIdentifier,
                        encodedContentRuleList: json
                    ) { [weak self] compiled, error in
                        if let error {
                            print("Failed to compile combined AdBlock mask \(mask.storageKey): \(error.localizedDescription)")
                        }
                        self?.finishLoadingRuleList(
                            identifier: identifier,
                            alternateIdentifier: targetIdentifier,
                            mask: mask,
                            ruleList: compiled
                        )
                    }
                }
            }
        }

        guard isCurrentSchema, metadata.maskHashes[mask.storageKey] != nil else {
            compileFromSource()
            return
        }

        let performLookup = { [weak self] in
            guard let self else { return }
            self.ruleListStore.lookUpContentRuleList(forIdentifier: identifier) { [weak self] existingList, _ in
                guard let self else { return }
                if let existingList {
                    self.finishLoadingRuleList(identifier: identifier, mask: mask, ruleList: existingList)
                    return
                }
                compileFromSource()
            }
        }

        if Thread.isMainThread {
            performLookup()
        } else {
            DispatchQueue.main.async(execute: performLookup)
        }
    }

    private func loadOrCompileBucket(
        _ bucket: AdBlockBucket,
        completion: @escaping (WKContentRuleList?) -> Void
    ) {
        let metadata = storage.loadMetadata()
        let isCurrentSchema = metadata.compilerVersion == AdBlockMetadata.currentCompilerVersion
        let identifier = metadata.ruleListIdentifier(for: bucket)

        cacheLock.lock()
        if isCurrentSchema, let cached = cachedRuleLists[identifier] {
            cacheLock.unlock()
            completion(cached)
            return
        }
        if pendingCallbacks[identifier] != nil {
            pendingCallbacks[identifier, default: []].append(completion)
            cacheLock.unlock()
            return
        }
        pendingCallbacks[identifier] = [completion]
        cacheLock.unlock()

        let compileFromSource = { [weak self] in
            guard let self else { return }
            self.compilationQueue.async {
                guard let (json, updatedMeta) = self.updater.ensureBucketCompiledIfNeeded(bucket) else {
                    self.finishLoadingRuleList(identifier: identifier, ruleList: nil)
                    return
                }

                let targetIdentifier = updatedMeta.ruleListIdentifier(for: bucket)
                DispatchQueue.main.async {
                    self.publishMetadataCounts(updatedMeta)
                    self.ruleListStore.compileContentRuleList(
                        forIdentifier: targetIdentifier,
                        encodedContentRuleList: json
                    ) { [weak self] compiled, error in
                        if let error {
                            print("Failed to compile AdBlock bucket \(bucket.rawValue): \(error.localizedDescription)")
                        }
                        self?.finishLoadingRuleList(
                            identifier: identifier,
                            alternateIdentifier: targetIdentifier,
                            ruleList: compiled
                        )
                    }
                }
            }
        }

        guard isCurrentSchema else {
            compileFromSource()
            return
        }

        let performLookup = { [weak self] in
            guard let self else { return }
            self.ruleListStore.lookUpContentRuleList(forIdentifier: identifier) { [weak self] existingList, _ in
                guard let self else { return }
                if let existingList {
                    self.finishLoadingRuleList(identifier: identifier, ruleList: existingList)
                    return
                }
                compileFromSource()
            }
        }
        if Thread.isMainThread {
            performLookup()
        } else {
            DispatchQueue.main.async(execute: performLookup)
        }
    }

    private func finishLoadingRuleList(
        identifier: String,
        alternateIdentifier: String? = nil,
        mask: AdBlockCategoryMask? = nil,
        ruleList: WKContentRuleList?
    ) {
        cacheLock.lock()
        if let ruleList {
            cachedRuleLists[identifier] = ruleList
            if let alternateIdentifier {
                cachedRuleLists[alternateIdentifier] = ruleList
            }
            if let mask {
                cachedRuleListsByMask[mask] = ruleList
            }
        }
        let callbacks = pendingCallbacks.removeValue(forKey: identifier) ?? []
        cacheLock.unlock()

        callbacks.forEach { $0(ruleList) }
    }

    private func compileRuleList(identifier: String, json: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                self.ruleListStore.compileContentRuleList(
                    forIdentifier: identifier,
                    encodedContentRuleList: json
                ) { compiled, error in
                    if let error {
                        print("Failed to compile updated AdBlock list \(identifier): \(error.localizedDescription)")
                    }
                    continuation.resume(returning: compiled)
                }
            }
        }
    }

    private func clearCachedRuleLists() {
        cacheLock.lock()
        cachedRuleLists.removeAll()
        cachedRuleListsByMask.removeAll()
        cacheLock.unlock()
    }

    func clearAdvancedScriptCache() {
        advancedScriptCache.removeAllObjects()
    }

    private func clearCachedWebExtensions() {
        cacheLock.lock()
        cachedWebExtensions.removeAll()
        warmingScriptKeys.removeAll()
        cacheLock.unlock()
        advancedScriptCache.removeAllObjects()
    }

    private func cachedWebExtensionIfReady(for mask: AdBlockCategoryMask) -> WebExtension? {
        cacheLock.lock()
        if let cached = cachedWebExtensions[mask] {
            cacheLock.unlock()
            return cached
        }
        let shouldWarm = warmingWebExtensionMasks.insert(mask).inserted
        cacheLock.unlock()

        if shouldWarm {
            filterEngineQueue.async { [weak self] in
                guard let self else { return }
                self.withFilterEngine {
                    _ = self.webExtensionUnlocked(for: mask)
                }
                self.cacheLock.lock()
                self.warmingWebExtensionMasks.remove(mask)
                self.cacheLock.unlock()
            }
        }
        return nil
    }

    private func webExtension(for mask: AdBlockCategoryMask) -> WebExtension? {
        withFilterEngine { webExtensionUnlocked(for: mask) }
    }

    /// Caller must already be on `filterEngineQueue` (via `withFilterEngine` / async hop).
    private func webExtensionUnlocked(for mask: AdBlockCategoryMask) -> WebExtension? {
        cacheLock.lock()
        if let cached = cachedWebExtensions[mask] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let containerURL = storage.engineContainerURL(for: mask)
        guard let webExt = try? WebExtension(
            containerURL: containerURL,
            version: SafariVersion.autodetect()
        ) else {
            return nil
        }

        // If binary FilterEngine index isn't built yet, prefer saved combined mask advanced rules
        // to avoid re-running full 200k-line bucket conversion on cold start.
        let probeURL = URL(string: "https://example.com")!
        if webExt.lookup(pageUrl: probeURL, topUrl: nil) == nil {
            if let combinedMaskText = storage.loadCompiledMaskAdvancedRules(for: mask) {
                _ = try? webExt.buildFilterEngine(rules: combinedMaskText)
            } else {
                var mergedAdvanced: [String] = []
                for bucket in mask.buckets {
                    _ = updater.ensureBucketCompiledIfNeeded(bucket)
                    if let adv = storage.loadCompiledAdvancedRules(for: bucket), !adv.isEmpty {
                        mergedAdvanced.append(adv)
                    }
                }
                let combinedText = mergedAdvanced.joined(separator: "\n")
                _ = try? webExt.buildFilterEngine(rules: combinedText)
            }
        }

        cacheLock.lock()
        cachedWebExtensions[mask] = webExt
        cacheLock.unlock()
        return webExt
    }

    /// Removes abandoned WebKit `WKContentRuleListStore` `mkstemp` files (`ContentRuleListXXXXXX`)
    /// left behind when the app exited mid-compilation. Never touches active `-`-delimited lists.
    @discardableResult
    nonisolated static func cleanupOrphanedContentRuleListTempFiles(
        in directory: URL,
        minAgeSeconds: TimeInterval = 10 * 60,
        now: Date = Date()
    ) -> Int {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        let prefix = "ContentRuleList"
        var removed = 0
        for fileURL in urls {
            let name = fileURL.lastPathComponent
            guard name.hasPrefix(prefix) else { continue }
            let suffix = name.dropFirst(prefix.count)
            // WebKit temp files have an exact 6-char alphanumeric mkstemp suffix and no leading '-'.
            guard suffix.count == 6,
                  suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
            else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            if let mtime = values?.contentModificationDate,
               now.timeIntervalSince(mtime) < minAgeSeconds
            {
                continue
            }
            if (try? fm.removeItem(at: fileURL)) != nil {
                removed += 1
            }
        }
        return removed
    }

    func pruneStaleRuleLists(keeping metadata: AdBlockMetadata, completion: (() -> Void)? = nil) {
        var validIDs = Set<String>()
        var coveredBuckets = Set<AdBlockBucket>()
        for (storageKey, hash) in metadata.maskHashes {
            validIDs.insert("com.linobrowser.adblock.v\(AdBlockMetadata.currentCompilerVersion).\(storageKey).\(hash)")
            if storageKey.hasPrefix("mask-"), let raw = Int(storageKey.dropFirst(5)) {
                coveredBuckets.formUnion(AdBlockCategoryMask(rawValue: raw).buckets)
            }
        }
        // Only retain per-bucket compiled rule lists for buckets not already covered by an active merged mask.
        for bucket in AdBlockBucket.allCases where !coveredBuckets.contains(bucket) {
            validIDs.insert(metadata.ruleListIdentifier(for: bucket))
        }
        let store = ruleListStore
        let shouldSweepDefaultTempFiles = (store === WKContentRuleListStore.default())
        if shouldSweepDefaultTempFiles, let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            let dir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/WebKit", isDirectory: true)
                .appendingPathComponent(bundleID, isDirectory: true)
                .appendingPathComponent("ContentRuleLists", isDirectory: true)
            DispatchQueue.global(qos: .utility).async {
                _ = Self.cleanupOrphanedContentRuleListTempFiles(in: dir)
            }
        }
        DispatchQueue.main.async {
            store.getAvailableContentRuleListIdentifiers { identifiers in
                let stale = (identifiers ?? []).filter {
                    $0.hasPrefix("com.linobrowser.adblock.") && !validIDs.contains($0)
                }
                guard !stale.isEmpty else {
                    completion?()
                    return
                }
                let group = DispatchGroup()
                for id in stale {
                    group.enter()
                    store.removeContentRuleList(forIdentifier: id) { _ in
                        group.leave()
                    }
                }
                group.notify(queue: .main) {
                    completion?()
                }
            }
        }
    }

    private func publishMetadataCounts(_ metadata: AdBlockMetadata) {
        let safariCounts = Self.mapCounts(metadata.bucketSafariRuleCounts)
        let advCounts = Self.mapCounts(metadata.bucketAdvancedRuleCounts)
        let maskCounts = metadata.maskSafariRuleCounts
        DispatchQueue.main.async {
            if let lastUpdated = metadata.lastUpdated {
                self.lastUpdated = lastUpdated
            }
            self.bucketSafariRuleCounts = safariCounts
            self.bucketAdvancedRuleCounts = advCounts
            self.maskSafariRuleCounts = maskCounts
        }
    }

    private static func mapCounts(_ raw: [String: Int]) -> [AdBlockBucket: Int] {
        var mapped: [AdBlockBucket: Int] = [:]
        for (key, value) in raw {
            if let bucket = AdBlockBucket(rawValue: key) {
                mapped[bucket] = value
            }
        }
        return mapped
    }
}
