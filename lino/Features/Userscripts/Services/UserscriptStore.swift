import AppKit
import CryptoKit
import Foundation
import os.log

private let logger = Logger(subsystem: "com.linobrowser.lino", category: "UserscriptStore")

enum UserscriptStoreError: LocalizedError {
    case invalidURL
    case unsupportedScheme
    case downloadFailed(String)
    case emptySource
    case persistenceFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return L10n.string("Invalid userscript URL.")
        case .unsupportedScheme:
            return L10n.string("Only http and https URLs are supported.")
        case .downloadFailed(let detail):
            return detail
        case .emptySource:
            return L10n.string("The userscript file is empty.")
        case .persistenceFailed(let detail):
            return detail
        }
    }
}

@MainActor
final class UserscriptStore: ObservableObject {
    static let shared = UserscriptStore()

    private static let maxScriptBytes = 10 * 1024 * 1024
    private static let maxRequireBytes = 5 * 1024 * 1024

    @Published private(set) var scripts: [UserscriptRecord] = []
    @Published private(set) var revision: UInt64 = 0

    let baseDirectory: URL
    private let fileManager: FileManager
    private let scriptsDirectory: URL
    private let requiresDirectory: URL
    private let storageDirectory: URL
    private let manifestURL: URL

    /// In-memory KV & source caches for zero-disk-I/O synchronous navigation injection.
    private var storageCache: [String: [String: UserscriptJSONValue]] = [:]
    private var storageRevisionBySpace: [UUID: UInt64] = [:]
    private var storageRevisionByKey: [String: UInt64] = [:]
    private var sourceCodeCache: [UUID: String] = [:]
    private var requireSourceCache: [String: String] = [:]
    private let storageWriteQueue = DispatchQueue(label: "com.linobrowser.userscript.storageWrite", qos: .utility)
    private var pendingStorageWrites: [String: DispatchWorkItem] = [:]
    private let immediateStorageWrites: Bool
    private static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    func storageRevision(for spaceID: UUID) -> UInt64 {
        storageRevisionBySpace[spaceID] ?? 0
    }

    func storageRevision(for spaceID: UUID, scriptID: UUID) -> UInt64 {
        storageRevisionByKey[storageCacheKey(spaceID: spaceID, scriptID: scriptID)] ?? 0
    }

    init(baseDirectory: URL? = nil, fileManager: FileManager = .default, immediateStorageWrites: Bool? = nil) {
        self.fileManager = fileManager
        self.immediateStorageWrites = immediateStorageWrites ?? Self.isRunningTests
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = AppSupportMigrator.migrateIfNeeded(fileManager: fileManager)
            self.baseDirectory = appSupport.appendingPathComponent("Userscripts", isDirectory: true)
        }
        self.scriptsDirectory = self.baseDirectory.appendingPathComponent("scripts", isDirectory: true)
        self.requiresDirectory = self.baseDirectory.appendingPathComponent("requires", isDirectory: true)
        self.storageDirectory = self.baseDirectory.appendingPathComponent("storage", isDirectory: true)
        self.manifestURL = self.baseDirectory.appendingPathComponent("manifest.json", isDirectory: false)

        ensureDirectoriesExist()
        loadManifest()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // willTerminate is synchronous; an async Task can lose GM_setValue writes on quit.
            MainActor.assumeIsolated {
                self?.flushPendingStorageWrites()
            }
        }
    }

    func flushPendingStorageWrites() {
        let pending = pendingStorageWrites
        pendingStorageWrites.removeAll()
        for item in pending.values {
            item.cancel()
        }
        storageWriteQueue.sync {
            for cacheKey in pending.keys {
                let parts = cacheKey.split(separator: "|")
                guard parts.count == 2,
                      let spaceID = UUID(uuidString: String(parts[0])),
                      let scriptID = UUID(uuidString: String(parts[1])),
                      let dict = storageCache[cacheKey]
                else { continue }
                Self.writeStorageSnapshot(dict, to: storageFileURL(spaceID: spaceID, scriptID: scriptID))
            }
        }
    }

    // MARK: - Install Preparation & Commit

    func prepareInstall(fromFile fileURL: URL, fetchRequires: Bool = true) async throws -> UserscriptInstallDraft {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { fileURL.stopAccessingSecurityScopedResource() }
        }
        let data = try Data(contentsOf: fileURL)
        guard data.count <= Self.maxScriptBytes else {
            throw UserscriptStoreError.downloadFailed(L10n.string("Userscript exceeds 10 MB size limit."))
        }
        guard let source = String(data: data, encoding: .utf8),
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw UserscriptStoreError.emptySource
        }
        return await prepareInstall(
            source: source,
            sourceURL: nil,
            suggestedFileName: fileURL.lastPathComponent,
            fetchRequires: fetchRequires
        )
    }

    func prepareInstall(fromURL url: URL, fetchRequires: Bool = true) async throws -> UserscriptInstallDraft {
        guard UserscriptURLMatcher.isSupportedWebURL(url) else {
            throw UserscriptStoreError.unsupportedScheme
        }
        let source = try await downloadText(from: url, maxBytes: Self.maxScriptBytes)
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw UserscriptStoreError.emptySource
        }
        let suggested = url.lastPathComponent.isEmpty ? "script.user.js" : url.lastPathComponent
        return await prepareInstall(
            source: source,
            sourceURL: url.absoluteString,
            suggestedFileName: suggested,
            fetchRequires: fetchRequires
        )
    }

    func prepareInstall(
        source: String,
        sourceURL: String? = nil,
        suggestedFileName: String = "script.user.js",
        fetchRequires: Bool = true
    ) async -> UserscriptInstallDraft {
        let metadata = UserscriptMetadataParser.parse(source: source, fallbackName: suggestedFileName)
        var prefetched: [String: String] = [:]
        var failed: [String] = []

        if fetchRequires {
            for requireRaw in metadata.requires {
                guard let reqURL = URL(string: requireRaw),
                      UserscriptURLMatcher.isSupportedWebURL(reqURL)
                else {
                    failed.append(requireRaw)
                    continue
                }
                if let cached = cachedRequireSource(for: requireRaw) {
                    prefetched[requireRaw] = cached
                    continue
                }
                do {
                    let content = try await downloadText(from: reqURL, maxBytes: Self.maxRequireBytes)
                    prefetched[requireRaw] = content
                } catch {
                    logger.warning("Failed to download @require \(requireRaw, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    failed.append(requireRaw)
                }
            }
        }

        return UserscriptInstallDraft(
            source: source,
            sourceURL: sourceURL,
            suggestedFileName: suggestedFileName,
            metadata: metadata,
            prefetchedRequires: prefetched,
            failedRequires: failed
        )
    }

    @discardableResult
    func commitInstall(_ draft: UserscriptInstallDraft) throws -> UserscriptRecord {
        ensureDirectoriesExist()
        let id = UUID()
        let fileName = "\(id.uuidString).user.js"
        let scriptFileURL = scriptsDirectory.appendingPathComponent(fileName, isDirectory: false)
        do {
            try draft.source.write(to: scriptFileURL, atomically: true, encoding: .utf8)
        } catch {
            throw UserscriptStoreError.persistenceFailed(error.localizedDescription)
        }

        for (reqURLString, content) in draft.prefetchedRequires {
            cacheRequireSource(content, for: reqURLString)
        }

        let now = Date()
        let record = UserscriptRecord(
            id: id,
            sourceFileName: fileName,
            sourceURL: draft.sourceURL,
            installedAt: now,
            updatedAt: now,
            metadata: draft.metadata,
            disabledSpaceIDs: []
        )
        scripts.append(record)
        sourceCodeCache[id] = draft.source
        saveManifest()
        bumpRevision(spaceID: nil)
        return record
    }

    /// Finds an already-installed script matching `sourceURL` or the standard `(name, namespace)` identity.
    func findExistingRecord(matching metadata: UserscriptMetadata, sourceURL: String?) -> UserscriptRecord? {
        if let sourceURL, !sourceURL.isEmpty {
            let normalized = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let byURL = scripts.first(where: {
                $0.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized
            }) {
                return byURL
            }
        }
        let targetName = metadata.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetNamespace = metadata.namespace?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return scripts.first { record in
            let nameMatches = record.metadata.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == targetName
            guard nameMatches else { return false }
            let existingNamespace = record.metadata.namespace?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return existingNamespace == targetNamespace
        }
    }

    /// Installs a new userscript or updates an existing record in place while preserving Space enablement and KV storage.
    @discardableResult
    func commitInstallOrUpdate(_ draft: UserscriptInstallDraft, replacing existingID: UUID? = nil) throws -> UserscriptRecord {
        guard let existingID,
              let index = scripts.firstIndex(where: { $0.id == existingID })
        else {
            return try commitInstall(draft)
        }

        ensureDirectoriesExist()
        let existing = scripts[index]
        let scriptFileURL = scriptsDirectory.appendingPathComponent(existing.sourceFileName, isDirectory: false)
        do {
            try draft.source.write(to: scriptFileURL, atomically: true, encoding: .utf8)
        } catch {
            throw UserscriptStoreError.persistenceFailed(error.localizedDescription)
        }

        for (reqURLString, content) in draft.prefetchedRequires {
            cacheRequireSource(content, for: reqURLString)
        }

        var updated = existing
        updated.sourceURL = draft.sourceURL ?? existing.sourceURL
        updated.metadata = draft.metadata
        updated.updatedAt = Date()
        scripts[index] = updated
        sourceCodeCache[existing.id] = draft.source
        pruneUnreferencedRequires()
        saveManifest()
        bumpRevision(spaceID: nil)
        return updated
    }

    // MARK: - Enable / Disable / Delete / Space Purge

    /// One-time migration for v1.5.0 manifests that persisted opt-in `enabledSpaceIDs` instead of opt-out `disabledSpaceIDs`.
    func migrateLegacySpaceEnablementIfNeeded(knownSpaceIDs: Set<UUID>) {
        guard !knownSpaceIDs.isEmpty else { return }
        var changed = false
        for idx in scripts.indices {
            guard let legacyEnabled = scripts[idx].legacyEnabledSpaceIDs else { continue }
            scripts[idx].disabledSpaceIDs = knownSpaceIDs.subtracting(legacyEnabled)
            scripts[idx].legacyEnabledSpaceIDs = nil
            changed = true
        }
        if changed {
            saveManifest()
            bumpRevision(spaceID: nil)
        }
    }

    func setEnabled(_ enabled: Bool, scriptID: UUID, spaceID: UUID) {
        guard let index = scripts.firstIndex(where: { $0.id == scriptID }) else { return }
        if var legacyEnabled = scripts[index].legacyEnabledSpaceIDs {
            if enabled {
                guard legacyEnabled.insert(spaceID).inserted else { return }
            } else {
                guard legacyEnabled.remove(spaceID) != nil else { return }
            }
            scripts[index].legacyEnabledSpaceIDs = legacyEnabled
        } else if enabled {
            guard scripts[index].disabledSpaceIDs.remove(spaceID) != nil else { return }
        } else {
            guard scripts[index].disabledSpaceIDs.insert(spaceID).inserted else { return }
        }
        scripts[index].updatedAt = Date()
        saveManifest()
        bumpRevision(spaceID: spaceID)
    }

    func deleteScript(id: UUID) {
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        let removed = scripts.remove(at: index)
        sourceCodeCache.removeValue(forKey: id)
        let scriptFileURL = scriptsDirectory.appendingPathComponent(removed.sourceFileName, isDirectory: false)
        try? fileManager.removeItem(at: scriptFileURL)

        let suffix = "|\(id.uuidString)"
        cancelPendingStorageWrites { $0.hasSuffix(suffix) }
        storageCache = storageCache.filter { !$0.key.hasSuffix(suffix) }
        storageRevisionByKey = storageRevisionByKey.filter { !$0.key.hasSuffix(suffix) }
        // Drain after cache eviction so an in-flight write cannot recreate deleted files.
        storageWriteQueue.sync {}

        // Wipe per-script storage across every Space so deleted scripts leave no residue.
        if let spaceDirs = try? fileManager.contentsOfDirectory(
            at: storageDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            let fileName = "\(id.uuidString).json"
            for dir in spaceDirs {
                try? fileManager.removeItem(at: dir.appendingPathComponent(fileName, isDirectory: false))
            }
        }

        pruneUnreferencedRequires()
        saveManifest()
        bumpRevision(spaceID: nil)
    }

    func purgeSpace(_ spaceID: UUID) {
        let prefix = "\(spaceID.uuidString)|"
        cancelPendingStorageWrites { $0.hasPrefix(prefix) }
        storageCache = storageCache.filter { !$0.key.hasPrefix(prefix) }
        storageRevisionBySpace.removeValue(forKey: spaceID)
        storageRevisionByKey = storageRevisionByKey.filter { !$0.key.hasPrefix(prefix) }
        storageWriteQueue.sync {}

        let spaceDir = storageDirectory.appendingPathComponent(spaceID.uuidString, isDirectory: true)
        try? fileManager.removeItem(at: spaceDir)

        var manifestChanged = false
        for idx in scripts.indices {
            if scripts[idx].disabledSpaceIDs.remove(spaceID) != nil {
                manifestChanged = true
            }
            if scripts[idx].legacyEnabledSpaceIDs?.remove(spaceID) != nil {
                manifestChanged = true
            }
        }
        if manifestChanged {
            saveManifest()
            bumpRevision(spaceID: spaceID)
        }
    }

    // MARK: - Queries & Source / @require Access

    func enabledScripts(for spaceID: UUID) -> [UserscriptRecord] {
        scripts.filter { $0.isEnabled(in: spaceID) }
    }

    func record(for scriptID: UUID) -> UserscriptRecord? {
        scripts.first(where: { $0.id == scriptID })
    }

    func sourceCode(for scriptID: UUID) -> String? {
        if let cached = sourceCodeCache[scriptID] {
            return cached
        }
        guard let record = record(for: scriptID) else { return nil }
        let url = scriptsDirectory.appendingPathComponent(record.sourceFileName, isDirectory: false)
        guard let loaded = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        sourceCodeCache[scriptID] = loaded
        return loaded
    }

    func cachedRequireSource(for urlString: String) -> String? {
        if let cached = requireSourceCache[urlString] {
            return cached
        }
        let url = requireCacheFileURL(for: urlString)
        guard let loaded = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        requireSourceCache[urlString] = loaded
        return loaded
    }

    func cacheRequireSource(_ content: String, for urlString: String) {
        ensureDirectoriesExist()
        let url = requireCacheFileURL(for: urlString)
        try? content.write(to: url, atomically: true, encoding: .utf8)
        requireSourceCache[urlString] = content
    }

    // MARK: - Per-Space, Per-Script KV Storage

    func storageSnapshot(spaceID: UUID, scriptID: UUID) -> [String: UserscriptJSONValue] {
        let cacheKey = storageCacheKey(spaceID: spaceID, scriptID: scriptID)
        if let cached = storageCache[cacheKey] {
            return cached
        }
        let fileURL = storageFileURL(spaceID: spaceID, scriptID: scriptID)
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: UserscriptJSONValue].self, from: data)
        else {
            storageCache[cacheKey] = [:]
            return [:]
        }
        storageCache[cacheKey] = decoded
        return decoded
    }

    @discardableResult
    func setStorageValue(
        _ value: UserscriptJSONValue,
        forKey key: String,
        spaceID: UUID,
        scriptID: UUID,
        originPageID: ObjectIdentifier? = nil
    ) -> UserscriptJSONValue? {
        var dict = storageSnapshot(spaceID: spaceID, scriptID: scriptID)
        let oldValue = dict[key]
        dict[key] = value
        persistStorage(dict, spaceID: spaceID, scriptID: scriptID)
        postStorageChange(
            spaceID: spaceID,
            scriptID: scriptID,
            key: key,
            oldValue: oldValue,
            newValue: value,
            originPageID: originPageID
        )
        return oldValue
    }

    @discardableResult
    func deleteStorageValue(
        forKey key: String,
        spaceID: UUID,
        scriptID: UUID,
        originPageID: ObjectIdentifier? = nil
    ) -> UserscriptJSONValue? {
        var dict = storageSnapshot(spaceID: spaceID, scriptID: scriptID)
        let oldValue = dict.removeValue(forKey: key)
        persistStorage(dict, spaceID: spaceID, scriptID: scriptID)
        postStorageChange(
            spaceID: spaceID,
            scriptID: scriptID,
            key: key,
            oldValue: oldValue,
            newValue: nil,
            originPageID: originPageID
        )
        return oldValue
    }

    func storageFileURL(spaceID: UUID, scriptID: UUID) -> URL {
        storageDirectory
            .appendingPathComponent(spaceID.uuidString, isDirectory: true)
            .appendingPathComponent("\(scriptID.uuidString).json", isDirectory: false)
    }

    // MARK: - Private Helpers

    private func storageCacheKey(spaceID: UUID, scriptID: UUID) -> String {
        "\(spaceID.uuidString)|\(scriptID.uuidString)"
    }

    private func persistStorage(_ dict: [String: UserscriptJSONValue], spaceID: UUID, scriptID: UUID) {
        let cacheKey = storageCacheKey(spaceID: spaceID, scriptID: scriptID)
        storageCache[cacheKey] = dict
        storageRevisionBySpace[spaceID, default: 0] &+= 1
        storageRevisionByKey[cacheKey, default: 0] &+= 1
        let fileURL = storageFileURL(spaceID: spaceID, scriptID: scriptID)

        if immediateStorageWrites {
            Self.writeStorageSnapshot(dict, to: fileURL)
            return
        }

        // Coalesce disk writes off the main actor so high-frequency `GM_setValue` calls never hitch UI.
        pendingStorageWrites[cacheKey]?.cancel()
        let snapshot = dict
        let workItem = DispatchWorkItem {
            Self.writeStorageSnapshot(snapshot, to: fileURL)
        }
        pendingStorageWrites[cacheKey] = workItem
        storageWriteQueue.asyncAfter(deadline: .now() + 0.25, execute: workItem)
    }

    private func cancelPendingStorageWrites(matching: (String) -> Bool) {
        for (key, item) in pendingStorageWrites where matching(key) {
            item.cancel()
            pendingStorageWrites.removeValue(forKey: key)
        }
    }

    private static func writeStorageSnapshot(_ dict: [String: UserscriptJSONValue], to fileURL: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if let data = try? JSONEncoder().encode(dict) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func postStorageChange(
        spaceID: UUID,
        scriptID: UUID,
        key: String,
        oldValue: UserscriptJSONValue?,
        newValue: UserscriptJSONValue?,
        originPageID: ObjectIdentifier?
    ) {
        var userInfo: [String: Any] = [
            "spaceID": spaceID,
            "scriptID": scriptID,
            "key": key
        ]
        if let oldValue { userInfo["oldValue"] = oldValue }
        if let newValue { userInfo["newValue"] = newValue }
        if let originPageID { userInfo["originPageID"] = originPageID }
        NotificationCenter.default.post(name: .userscriptStorageDidChange, object: self, userInfo: userInfo)
    }

    private func requireCacheFileURL(for urlString: String) -> URL {
        let digest = SHA256.hash(data: Data(urlString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return requiresDirectory.appendingPathComponent("\(hex).js", isDirectory: false)
    }

    private func pruneUnreferencedRequires() {
        var referenced = Set<String>()
        for script in scripts {
            for req in script.metadata.requires {
                referenced.insert(requireCacheFileURL(for: req).lastPathComponent)
            }
        }
        guard let files = try? fileManager.contentsOfDirectory(
            at: requiresDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        for file in files where !referenced.contains(file.lastPathComponent) {
            try? fileManager.removeItem(at: file)
        }
        requireSourceCache = requireSourceCache.filter { key, _ in
            referenced.contains(requireCacheFileURL(for: key).lastPathComponent)
        }
    }

    private func ensureDirectoriesExist() {
        for dir in [baseDirectory, scriptsDirectory, requiresDirectory, storageDirectory] {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL) else {
            scripts = []
            return
        }
        do {
            scripts = try JSONDecoder().decode([UserscriptRecord].self, from: data)
        } catch {
            logger.error("Failed to decode userscripts manifest: \(error.localizedDescription, privacy: .public)")
            scripts = []
        }
    }

    private func saveManifest() {
        ensureDirectoriesExist()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(scripts)
            try data.write(to: manifestURL, options: .atomic)
        } catch {
            logger.error("Failed to save userscripts manifest: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func bumpRevision(spaceID: UUID?) {
        revision &+= 1
        var info: [String: Any] = ["revision": revision]
        if let spaceID { info["spaceID"] = spaceID }
        NotificationCenter.default.post(name: .userscriptsDidChange, object: self, userInfo: info)
    }

    private func downloadText(from url: URL, maxBytes: Int) async throws -> String {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UserscriptStoreError.downloadFailed("HTTP \(http.statusCode)")
        }
        guard data.count <= maxBytes else {
            throw UserscriptStoreError.downloadFailed(L10n.string("Downloaded file exceeds size limit."))
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw UserscriptStoreError.downloadFailed(L10n.string("Unable to decode text response."))
        }
        return text
    }
}
