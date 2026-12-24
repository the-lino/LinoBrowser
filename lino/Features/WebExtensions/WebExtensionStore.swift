import Foundation

extension Notification.Name {
    static let webExtensionsChanged = Notification.Name("WebExtensionsChanged")
}

/// Persists installed Safari / WebExtensions per Space under `Application Support/Lino/WebExtensions/<spaceID>/`.
final class WebExtensionStore: ObservableObject {
    static let shared = WebExtensionStore()

    private let fileManager = FileManager.default
    private let lock = NSLock()
    private let baseDirectory: URL
    private var recordsBySpace: [UUID: [WebExtensionRecord]] = [:]

    @Published private(set) var versionToken: Int = 0

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = AppSupportMigrator.migrateIfNeeded()
            self.baseDirectory = appSupport.appendingPathComponent("WebExtensions", isDirectory: true)
        }
        try? fileManager.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Directories

    private func spaceDirectory(for spaceID: UUID) -> URL {
        let dir = baseDirectory.appendingPathComponent(spaceID.uuidString, isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func indexFile(for spaceID: UUID) -> URL {
        spaceDirectory(for: spaceID).appendingPathComponent("extensions.json")
    }

    func resourceDirectory(for record: WebExtensionRecord) -> URL {
        spaceDirectory(for: record.spaceID).appendingPathComponent(record.folderName, isDirectory: true)
    }

    // MARK: - CRUD

    func extensions(for spaceID: UUID) -> [WebExtensionRecord] {
        lock.lock()
        defer { lock.unlock() }
        return loadRecordsLocked(for: spaceID)
    }

    func enabledExtensions(for spaceID: UUID, isPrivate: Bool = false) -> [WebExtensionRecord] {
        extensions(for: spaceID).filter { record in
            record.isEnabled && (!isPrivate || record.isAllowedInPrivateBrowsing)
        }
    }

    /// Resolves an unpacked WebExtension directory (with `manifest.json`),
    /// a Safari `.appex` bundle (`Contents/Resources/manifest.json`),
    /// or a Safari Extension container `.app` (`Contents/PlugIns/*.appex/Contents/Resources/manifest.json`).
    func resolveExtensionResourceDirectory(from selectedURL: URL) throws -> URL {
        let directManifest = selectedURL.appendingPathComponent("manifest.json")
        if fileManager.fileExists(atPath: directManifest.path) {
            return selectedURL
        }
        let appexResources = selectedURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
        if fileManager.fileExists(atPath: appexResources.appendingPathComponent("manifest.json").path) {
            return appexResources
        }
        let plugInsDir = selectedURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("PlugIns", isDirectory: true)
        if let entries = try? fileManager.contentsOfDirectory(at: plugInsDir, includingPropertiesForKeys: nil) {
            for entry in entries where entry.pathExtension.lowercased() == "appex" {
                let nestedResources = entry
                    .appendingPathComponent("Contents", isDirectory: true)
                    .appendingPathComponent("Resources", isDirectory: true)
                if fileManager.fileExists(atPath: nestedResources.appendingPathComponent("manifest.json").path) {
                    return nestedResources
                }
            }
        }
        throw WebExtensionError.manifestNotFound
    }

    func prepareInstallCandidate(from selectedURL: URL, spaceID: UUID) throws -> WebExtensionInstallCandidate {
        let accessed = selectedURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                selectedURL.stopAccessingSecurityScopedResource()
            }
        }

        let resourceDir = try resolveExtensionResourceDirectory(from: selectedURL)
        let manifestURL = resourceDir.appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: manifestURL)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WebExtensionError.invalidManifest("Root JSON must be an object.")
        }

        let rawName = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = selectedURL.deletingPathExtension().lastPathComponent
        let name = (rawName?.isEmpty == false && rawName?.hasPrefix("__MSG_") == false)
            ? rawName!
            : (fallbackName.isEmpty ? "Web Extension" : fallbackName)
        let version = (json["version"] as? String) ?? "1.0"
        let descriptionText = json["description"] as? String
        let manifestVersion: Double
        if let mv = json["manifest_version"] as? Double {
            manifestVersion = mv
        } else if let mvInt = json["manifest_version"] as? Int {
            manifestVersion = Double(mvInt)
        } else {
            manifestVersion = 3
        }

        let permissions = (json["permissions"] as? [String]) ?? []
        var hostPatterns: [String] = (json["host_permissions"] as? [String]) ?? []
        if let contentScripts = json["content_scripts"] as? [[String: Any]] {
            for entry in contentScripts {
                if let matches = entry["matches"] as? [String] {
                    for pattern in matches where !hostPatterns.contains(pattern) {
                        hostPatterns.append(pattern)
                    }
                }
            }
        }

        return WebExtensionInstallCandidate(
            spaceID: spaceID,
            sourceURL: selectedURL,
            resolvedResourceDirectory: resourceDir,
            name: name,
            version: version,
            descriptionText: descriptionText,
            manifestVersion: manifestVersion,
            permissions: permissions,
            hostPatterns: hostPatterns
        )
    }

    @discardableResult
    func commitInstall(
        candidate: WebExtensionInstallCandidate,
        allowInPrivateBrowsing: Bool = false
    ) throws -> WebExtensionRecord {
        let accessed = candidate.sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                candidate.sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let id = UUID()
        let folderName = id.uuidString
        let destination = spaceDirectory(for: candidate.spaceID).appendingPathComponent(folderName, isDirectory: true)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: candidate.resolvedResourceDirectory, to: destination)

        let now = Date()
        let record = WebExtensionRecord(
            id: id,
            spaceID: candidate.spaceID,
            name: candidate.name,
            version: candidate.version,
            descriptionText: candidate.descriptionText,
            manifestVersion: candidate.manifestVersion,
            permissions: candidate.permissions,
            hostPatterns: candidate.hostPatterns,
            sourcePath: candidate.sourceURL.path,
            folderName: folderName,
            isEnabled: false, // Disabled by default for safety
            allowInPrivateBrowsing: allowInPrivateBrowsing,
            installedAt: now,
            updatedAt: now
        )

        lock.lock()
        var list = loadRecordsLocked(for: candidate.spaceID)
        list.append(record)
        saveRecordsLocked(list, for: candidate.spaceID)
        lock.unlock()

        notifyChanged(spaceID: candidate.spaceID)
        return record
    }

    func setEnabled(_ enabled: Bool, for extensionID: UUID, in spaceID: UUID) {
        lock.lock()
        var list = loadRecordsLocked(for: spaceID)
        guard let idx = list.firstIndex(where: { $0.id == extensionID }) else {
            lock.unlock()
            return
        }
        list[idx].isEnabled = enabled
        list[idx].updatedAt = Date()
        saveRecordsLocked(list, for: spaceID)
        lock.unlock()

        notifyChanged(spaceID: spaceID)
    }

    func setAllowInPrivateBrowsing(_ allow: Bool, for extensionID: UUID, in spaceID: UUID) {
        lock.lock()
        var list = loadRecordsLocked(for: spaceID)
        guard let idx = list.firstIndex(where: { $0.id == extensionID }) else {
            lock.unlock()
            return
        }
        list[idx].allowInPrivateBrowsing = allow
        list[idx].updatedAt = Date()
        saveRecordsLocked(list, for: spaceID)
        lock.unlock()

        notifyChanged(spaceID: spaceID)
    }

    func setCommandShortcut(
        _ shortcut: WebExtensionCommandShortcut?,
        forCommandID commandID: String,
        extensionID: UUID,
        in spaceID: UUID
    ) {
        lock.lock()
        var list = loadRecordsLocked(for: spaceID)
        guard let idx = list.firstIndex(where: { $0.id == extensionID }) else {
            lock.unlock()
            return
        }
        var map = list[idx].commandShortcuts ?? [:]
        if let shortcut {
            map[commandID] = shortcut
        } else {
            map.removeValue(forKey: commandID)
        }
        list[idx].commandShortcuts = map.isEmpty ? nil : map
        list[idx].updatedAt = Date()
        saveRecordsLocked(list, for: spaceID)
        lock.unlock()

        notifyChanged(spaceID: spaceID)
    }

    func deleteExtension(_ extensionID: UUID, in spaceID: UUID) {
        lock.lock()
        var list = loadRecordsLocked(for: spaceID)
        guard let idx = list.firstIndex(where: { $0.id == extensionID }) else {
            lock.unlock()
            return
        }
        let removed = list.remove(at: idx)
        saveRecordsLocked(list, for: spaceID)
        let dir = spaceDirectory(for: spaceID).appendingPathComponent(removed.folderName, isDirectory: true)
        try? fileManager.removeItem(at: dir)
        lock.unlock()

        notifyChanged(spaceID: spaceID)
    }

    // MARK: - Persistence Helpers

    private func loadRecordsLocked(for spaceID: UUID) -> [WebExtensionRecord] {
        if let cached = recordsBySpace[spaceID] {
            return cached
        }
        let url = indexFile(for: spaceID)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([WebExtensionRecord].self, from: data)
        else {
            recordsBySpace[spaceID] = []
            return []
        }
        recordsBySpace[spaceID] = decoded
        return decoded
    }

    private func saveRecordsLocked(_ records: [WebExtensionRecord], for spaceID: UUID) {
        recordsBySpace[spaceID] = records
        let url = indexFile(for: spaceID)
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func notifyChanged(spaceID: UUID) {
        DispatchQueue.main.async { [weak self] in
            self?.versionToken += 1
            NotificationCenter.default.post(
                name: .webExtensionsChanged,
                object: nil,
                userInfo: ["spaceID": spaceID]
            )
        }
    }
}
