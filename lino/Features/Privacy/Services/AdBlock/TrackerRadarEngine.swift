import CryptoKit
import Foundation
import TrackerRadarKit
@preconcurrency import WebKit

/// Compiles and manages DuckDuckGo's open-source Tracker Radar dataset (`macos-tds.json`)
/// via `TrackerRadarKit` into a compact, entity-aware Safari `WKContentRuleList` (~2–3 MB DFA).
/// Replaces 15,000+ generic EasyPrivacy / AdGuard Tracking regex rules in the default fast path.
final class TrackerRadarEngine: @unchecked Sendable {
    static let shared = TrackerRadarEngine()

    static let tdsRemoteURL = URL(string: "https://staticcdn.duckduckgo.com/trackerblocking/v6/current/macos-tds.json")!
    static let identifierPrefix = "com.linobrowser.tracker-radar.v1."

    private struct Metadata: Codable {
        var etag: String?
        var lastUpdated: Date?
        var lastAttemptedUpdate: Date?
        var rulesHash: String?
        var ruleCount: Int = 0
    }

    private let rootURL: URL
    private let ruleListStore: WKContentRuleListStore
    private let compileQueue = DispatchQueue(label: "com.linobrowser.tracker-radar.compile", qos: .utility)
    private let lock = NSLock()
    private var cachedRuleList: WKContentRuleList?
    private var cachedIdentifier: String?
    private var cachedRuleCount: Int = 0
    private var pendingCallbacks: [(WKContentRuleList?) -> Void] = []
    private var isLoading = false

    private var tdsFileURL: URL { rootURL.appendingPathComponent("macos-tds.json", isDirectory: false) }
    private var compiledJSONURL: URL { rootURL.appendingPathComponent("tracker-radar-rules.json", isDirectory: false) }
    private var metadataURL: URL { rootURL.appendingPathComponent("metadata.json", isDirectory: false) }

    var ruleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cachedRuleCount
    }

    init(
        rootURL: URL? = nil,
        ruleListStore: WKContentRuleListStore = WKContentRuleListStore.default()!
    ) {
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootURL = appSupport
                .appendingPathComponent("Lino", isDirectory: true)
                .appendingPathComponent("AdBlock", isDirectory: true)
                .appendingPathComponent("tracker-radar", isDirectory: true)
        }
        self.ruleListStore = ruleListStore
        let meta = loadMetadata()
        self.cachedRuleCount = meta.ruleCount
    }

    func cachedRuleListIfReady() -> WKContentRuleList? {
        lock.lock()
        defer { lock.unlock() }
        return cachedRuleList
    }

    func prewarm() {
        ruleList { _ in }
    }

    func ruleList(completion: @escaping (WKContentRuleList?) -> Void) {
        lock.lock()
        if let cached = cachedRuleList {
            lock.unlock()
            completion(cached)
            return
        }
        pendingCallbacks.append(completion)
        if isLoading {
            lock.unlock()
            return
        }
        isLoading = true
        lock.unlock()

        compileQueue.async { [weak self] in
            guard let self else { return }
            let meta = self.loadMetadata()
            if let hash = meta.rulesHash, !hash.isEmpty {
                let id = Self.identifierPrefix + hash
                DispatchQueue.main.async {
                    self.ruleListStore.lookUpContentRuleList(forIdentifier: id) { [weak self] existing, _ in
                        guard let self else { return }
                        if let existing {
                            self.finishLoad(ruleList: existing, identifier: id, ruleCount: meta.ruleCount)
                            return
                        }
                        self.compileFromDiskOrBundle()
                    }
                }
            } else {
                self.compileFromDiskOrBundle()
            }
        }
    }

    /// Compiles raw Tracker Radar JSON (`macos-tds.json`) into Safari Content Blocker JSON using `TrackerRadarKit`.
    static func buildSafariRulesJSON(from tdsData: Data) throws -> (json: String, ruleCount: Int, hash: String) {
        let trackerData = try JSONDecoder().decode(TrackerData.self, from: tdsData)
        let rules = ContentBlockerRulesBuilder(trackerData: trackerData).buildRules()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let encoded = try encoder.encode(rules)
        guard let json = String(data: encoded, encoding: .utf8) else {
            throw NSError(domain: "TrackerRadarEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "UTF-8 encoding failed"])
        }
        let hash = AdBlockStorage.shortHash(of: json)
        return (json, rules.count, hash)
    }

    func updateIfNeeded(force: Bool) async {
        var meta = loadMetadata()
        let now = Date()
        if !force,
           let lastAttempt = meta.lastAttemptedUpdate,
           now.timeIntervalSince(lastAttempt) < 24 * 60 * 60
        {
            return
        }
        meta.lastAttemptedUpdate = now
        saveMetadata(meta)

        var request = URLRequest(url: Self.tdsRemoteURL)
        request.setValue("LinoBrowser/1.0", forHTTPHeaderField: "User-Agent")
        if let etag = meta.etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse
        else {
            return
        }

        if http.statusCode == 304 {
            meta.lastUpdated = now
            saveMetadata(meta)
            return
        }

        guard (200 ... 299).contains(http.statusCode),
              let built = try? Self.buildSafariRulesJSON(from: data)
        else {
            return
        }

        ensureDirectory()
        try? data.write(to: tdsFileURL, options: .atomic)
        try? Data(built.json.utf8).write(to: compiledJSONURL, options: .atomic)

        let newID = Self.identifierPrefix + built.hash
        meta.etag = http.value(forHTTPHeaderField: "ETag") ?? meta.etag
        meta.lastUpdated = now
        meta.rulesHash = built.hash
        meta.ruleCount = built.ruleCount
        saveMetadata(meta)

        let compiled: WKContentRuleList? = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                self.ruleListStore.compileContentRuleList(
                    forIdentifier: newID,
                    encodedContentRuleList: built.json
                ) { list, _ in
                    continuation.resume(returning: list)
                }
            }
        }
        if let compiled {
            lock.lock()
            cachedRuleList = compiled
            cachedIdentifier = newID
            cachedRuleCount = built.ruleCount
            lock.unlock()
            pruneStaleRuleLists(keepingIdentifier: newID)
        }
    }

    // MARK: - Private

    private func compileFromDiskOrBundle() {
        compileQueue.async { [weak self] in
            guard let self else { return }
            guard let tdsData = self.loadTDSData(),
                  let built = try? Self.buildSafariRulesJSON(from: tdsData)
            else {
                self.finishLoad(ruleList: nil, identifier: nil, ruleCount: 0)
                return
            }

            self.ensureDirectory()
            try? Data(built.json.utf8).write(to: self.compiledJSONURL, options: .atomic)
            var meta = self.loadMetadata()
            meta.rulesHash = built.hash
            meta.ruleCount = built.ruleCount
            if meta.lastUpdated == nil {
                meta.lastUpdated = Date()
            }
            self.saveMetadata(meta)

            let targetID = Self.identifierPrefix + built.hash
            DispatchQueue.main.async {
                self.ruleListStore.compileContentRuleList(
                    forIdentifier: targetID,
                    encodedContentRuleList: built.json
                ) { [weak self] compiled, error in
                    if let error {
                        print("Failed to compile TrackerRadar rule list: \(error.localizedDescription)")
                    }
                    self?.finishLoad(ruleList: compiled, identifier: targetID, ruleCount: built.ruleCount)
                    if compiled != nil {
                        self?.pruneStaleRuleLists(keepingIdentifier: targetID)
                    }
                }
            }
        }
    }

    private func finishLoad(ruleList: WKContentRuleList?, identifier: String?, ruleCount: Int) {
        lock.lock()
        if let ruleList {
            cachedRuleList = ruleList
            cachedIdentifier = identifier
            cachedRuleCount = ruleCount
        }
        isLoading = false
        let callbacks = pendingCallbacks
        pendingCallbacks.removeAll()
        lock.unlock()

        for cb in callbacks {
            cb(ruleList)
        }
    }

    private func loadTDSData() -> Data? {
        if let cached = try? Data(contentsOf: tdsFileURL), !cached.isEmpty {
            return cached
        }
        if let gz = AdBlockStorage.loadBundledAdBlockResource(named: "macos-tds.json", extension: "gz"),
           let decompressed = AdBlockStorage.gunzip(gz)
        {
            return decompressed
        }
        return nil
    }

    private func pruneStaleRuleLists(keepingIdentifier keepID: String) {
        DispatchQueue.main.async {
            self.ruleListStore.getAvailableContentRuleListIdentifiers { [weak self] identifiers in
                guard let self else { return }
                let stale = (identifiers ?? []).filter {
                    $0.hasPrefix(Self.identifierPrefix) && $0 != keepID
                }
                for id in stale {
                    self.ruleListStore.removeContentRuleList(forIdentifier: id) { _ in }
                }
            }
        }
    }

    private func ensureDirectory() {
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    private func loadMetadata() -> Metadata {
        guard let data = try? Data(contentsOf: metadataURL),
              let meta = try? JSONDecoder().decode(Metadata.self, from: data)
        else {
            return Metadata()
        }
        return meta
    }

    private func saveMetadata(_ metadata: Metadata) {
        ensureDirectory()
        if let data = try? JSONEncoder().encode(metadata) {
            try? data.write(to: metadataURL, options: .atomic)
        }
    }
}
