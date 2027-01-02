import AppKit
import Foundation

extension Notification.Name {
    static let webExtensionsChanged = Notification.Name("WebExtensionsChanged")
}

/// Persists installed Chrome, Firefox, and Safari WebExtensions per Space
/// under `Application Support/Lino/WebExtensions/<spaceID>/`.
final class WebExtensionStore: ObservableObject {
    static let shared = WebExtensionStore()

    private static let maxRemoteDownloadBytes = 100 * 1024 * 1024 // 100 MB
    private static let chromeCRXProdVersion = "145.0.0.0"

    enum RemoteExtensionSource: Equatable, Sendable {
        case chromeWebStore(id: String)
        case firefoxAMO(slug: String)
        case directArchive(url: URL, kind: WebExtensionSourceKind)
    }

    private let fileManager = FileManager.default
    private let lock = NSLock()
    private let baseDirectory: URL
    private var recordsBySpace: [UUID: [WebExtensionRecord]] = [:]
    private let iconCache = NSCache<NSString, NSImage>()
    private var manifestCapabilitiesCache: [String: (hasOptionsPage: Bool, hasPopup: Bool, requiresPageWebViewAttachment: Bool)] = [:]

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

    /// Loads and caches the best-resolution icon declared in the extension's `manifest.json`.
    func iconImage(for record: WebExtensionRecord) -> NSImage? {
        let cacheKey = "\(record.spaceID.uuidString):\(record.id.uuidString)" as NSString
        if let cached = iconCache.object(forKey: cacheKey) {
            return cached
        }
        let dir = resourceDirectory(for: record)
        let manifestURL = dir.appendingPathComponent("manifest.json")
        guard let data = try? Self.readJSONDataStrippingBOM(from: manifestURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        var candidates: [(size: Int, path: String)] = []
        if let icons = json["icons"] as? [String: String] {
            for (sizeStr, path) in icons {
                candidates.append((Int(sizeStr) ?? 0, path))
            }
        }
        let actionDict = (json["action"] as? [String: Any])
            ?? (json["browser_action"] as? [String: Any])
            ?? (json["page_action"] as? [String: Any])
        if let defaultIconStr = actionDict?["default_icon"] as? String {
            candidates.append((48, defaultIconStr))
        } else if let defaultIcons = actionDict?["default_icon"] as? [String: String] {
            for (sizeStr, path) in defaultIcons {
                candidates.append((Int(sizeStr) ?? 0, path))
            }
        }

        let ordered = candidates.sorted { lhs, rhs in
            let lPreferred = lhs.size >= 32
            let rPreferred = rhs.size >= 32
            if lPreferred != rPreferred { return lPreferred }
            if lPreferred {
                return abs(lhs.size - 64) < abs(rhs.size - 64)
            }
            return lhs.size > rhs.size
        }

        for candidate in ordered {
            let cleaned = candidate.path.hasPrefix("/") ? String(candidate.path.dropFirst()) : candidate.path
            let iconURL = dir.appendingPathComponent(cleaned)
            if let image = NSImage(contentsOf: iconURL) {
                iconCache.setObject(image, forKey: cacheKey)
                return image
            }
        }
        return nil
    }

    func hasOptionsPage(for record: WebExtensionRecord) -> Bool {
        manifestCapabilities(for: record).hasOptionsPage
    }

    func hasPopup(for record: WebExtensionRecord) -> Bool {
        manifestCapabilities(for: record).hasPopup
    }

    func requiresPageWebViewAttachment(for record: WebExtensionRecord) -> Bool {
        manifestCapabilities(for: record).requiresPageWebViewAttachment
    }

    private static let pageInteractingPermissions: Set<String> = [
        "tabs", "activeTab", "scripting", "webRequest", "webRequestBlocking",
        "webNavigation", "declarativeNetRequest", "declarativeNetRequestWithHostAccess",
        "declarativeNetRequestFeedback", "cookies", "contextMenus", "menus",
        "debugger", "pageCapture", "tabCapture", "history", "bookmarks",
        "downloads", "sessions", "topSites", "browsingData", "privacy", "proxy",
        "fontSettings", "contentSettings", "management", "nativeMessaging",
        "webRequestAuthProvider", "sidePanel", "userScripts", "<all_urls>"
    ]

    private func manifestCapabilities(
        for record: WebExtensionRecord
    ) -> (hasOptionsPage: Bool, hasPopup: Bool, requiresPageWebViewAttachment: Bool) {
        let key = "\(record.spaceID.uuidString):\(record.id.uuidString)"
        lock.lock()
        if let cached = manifestCapabilitiesCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let dir = resourceDirectory(for: record)
        let manifestURL = dir.appendingPathComponent("manifest.json")
        var hasOptions = false
        var hasPopup = false
        var requiresPageAttachment = true
        if let data = try? Self.readJSONDataStrippingBOM(from: manifestURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            let optionsPage = (json["options_page"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let optionsUIPage = ((json["options_ui"] as? [String: Any])?["page"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            hasOptions = (optionsPage?.isEmpty == false) || (optionsUIPage?.isEmpty == false)

            let actionDict = (json["action"] as? [String: Any])
                ?? (json["browser_action"] as? [String: Any])
                ?? (json["page_action"] as? [String: Any])
            let defaultPopup = (actionDict?["default_popup"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sidePanel = ((json["side_panel"] as? [String: Any])?["default_path"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let sidebarPanel = ((json["sidebar_action"] as? [String: Any])?["default_panel"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            hasPopup = (defaultPopup?.isEmpty == false)
                || (sidePanel?.isEmpty == false)
                || (sidebarPanel?.isEmpty == false)

            let hasContentScripts = !((json["content_scripts"] as? [Any])?.isEmpty ?? true)
            let hasBackground = json["background"] != nil
            let hasHostPerms = !((json["host_permissions"] as? [Any])?.isEmpty ?? true)
                || !((json["optional_host_permissions"] as? [Any])?.isEmpty ?? true)
            let hasCommands = !((json["commands"] as? [String: Any])?.isEmpty ?? true)
            let hasDNR = json["declarative_net_request"] != nil
            let hasWebAccessible = !((json["web_accessible_resources"] as? [Any])?.isEmpty ?? true)
            let hasExternalConnect = json["externally_connectable"] != nil
            let hasOverrides = json["chrome_url_overrides"] != nil || json["devtools_page"] != nil
                || json["omnibox"] != nil || json["user_scripts"] != nil
            let hasSidePanel = (sidePanel?.isEmpty == false) || (sidebarPanel?.isEmpty == false)
            let declaredPerms = (json["permissions"] as? [String] ?? [])
                + (json["optional_permissions"] as? [String] ?? [])
            let hasPagePerm = declaredPerms.contains { perm in
                Self.pageInteractingPermissions.contains(perm)
                    || perm.contains("://")
                    || perm == "<all_urls>"
            }
            requiresPageAttachment = hasContentScripts || hasBackground || hasHostPerms
                || hasCommands || hasDNR || hasWebAccessible || hasExternalConnect
                || hasOverrides || hasSidePanel || hasPagePerm
        }

        let result = (
            hasOptionsPage: hasOptions,
            hasPopup: hasPopup,
            requiresPageWebViewAttachment: requiresPageAttachment
        )
        lock.lock()
        manifestCapabilitiesCache[key] = result
        lock.unlock()
        return result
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

    func hasEnabledExtensions(for spaceID: UUID, isPrivate: Bool = false) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return loadRecordsLocked(for: spaceID).contains { record in
            record.isEnabled && (!isPrivate || record.isAllowedInPrivateBrowsing)
        }
    }

    /// True only when at least one enabled extension in the Space declares content scripts,
    /// background workers, host permissions, commands, or page/tab APIs that require attaching
    /// `WKWebExtensionController` to page `WKWebView`s. Pure popup-only extensions skip per-tab
    /// WebKit resource-load IPC overhead and still initialize lazily when opened from the toolbar.
    func hasPageInteractingExtensions(for spaceID: UUID, isPrivate: Bool = false) -> Bool {
        let enabled = enabledExtensions(for: spaceID, isPrivate: isPrivate)
        return enabled.contains { requiresPageWebViewAttachment(for: $0) }
    }

    // MARK: - Local Resolution & Archive Unpacking

    /// Resolves an unpacked WebExtension directory (with `manifest.json`),
    /// a Safari `.appex` bundle (`Contents/Resources/manifest.json`),
    /// a Safari Extension container `.app` (`Contents/PlugIns/*.appex/Contents/Resources/manifest.json`),
    /// or a directory containing a single extension wrapper folder.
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
        if let entries = try? fileManager.contentsOfDirectory(
            at: selectedURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            let candidateDirs = entries.filter { url in
                url.lastPathComponent != "__MACOSX"
                    && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            if candidateDirs.count == 1 {
                let nestedManifest = candidateDirs[0].appendingPathComponent("manifest.json")
                if fileManager.fileExists(atPath: nestedManifest.path) {
                    return candidateDirs[0]
                }
            }
        }
        throw WebExtensionError.manifestNotFound
    }

    /// Strips the binary CRX2 or CRX3 header and returns the embedded ZIP payload.
    static func extractZipPayload(fromCRXData data: Data) throws -> Data {
        guard data.count >= 12 else {
            throw WebExtensionError.invalidPackage("CRX file is too small.")
        }
        let magic = [data[0], data[1], data[2], data[3]]
        guard magic == [0x43, 0x72, 0x32, 0x34] else { // "Cr24"
            throw WebExtensionError.invalidPackage("Missing Cr24 magic header.")
        }

        func readUInt32LE(at offset: Int) -> UInt32 {
            UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }

        let version = readUInt32LE(at: 4)
        let zipStart: UInt64
        switch version {
        case 2:
            guard data.count >= 16 else {
                throw WebExtensionError.invalidPackage("Truncated CRX2 header.")
            }
            let pubKeyLen = UInt64(readUInt32LE(at: 8))
            let sigLen = UInt64(readUInt32LE(at: 12))
            zipStart = 16 + pubKeyLen + sigLen
        case 3:
            let headerSize = UInt64(readUInt32LE(at: 8))
            zipStart = 12 + headerSize
        default:
            throw WebExtensionError.invalidPackage("Unsupported CRX format version \(version).")
        }

        guard zipStart < UInt64(data.count) else {
            throw WebExtensionError.invalidPackage("CRX header length exceeds file size.")
        }
        let startIndex = Int(zipStart)
        guard startIndex + 4 <= data.count,
              data[startIndex] == 0x50, data[startIndex + 1] == 0x4B
        else {
            throw WebExtensionError.invalidPackage("CRX payload does not contain a valid ZIP archive.")
        }
        return data.subdata(in: startIndex..<data.count)
    }

    private func isArchiveFile(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        let ext = url.pathExtension.lowercased()
        if ["crx", "xpi", "zip"].contains(ext) {
            return true
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 4)) ?? Data()
        guard header.count >= 4 else { return false }
        let bytes = [UInt8](header)
        let isCRX = bytes == [0x43, 0x72, 0x32, 0x34]
        let isZIP = bytes[0] == 0x50 && bytes[1] == 0x4B
        return isCRX || isZIP
    }

    private func unpackArchive(at archiveURL: URL, into stageDir: URL) throws -> (resourceDir: URL, detectedKind: WebExtensionSourceKind?) {
        let extractedDir = stageDir.appendingPathComponent("extracted", isDirectory: true)
        try fileManager.createDirectory(at: extractedDir, withIntermediateDirectories: true)

        let ext = archiveURL.pathExtension.lowercased()
        let rawData = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
        guard rawData.count >= 4 else {
            throw WebExtensionError.invalidPackage("Extension package is empty or truncated.")
        }

        let isCRXMagic = rawData[0] == 0x43 && rawData[1] == 0x72 && rawData[2] == 0x32 && rawData[3] == 0x34
        let isZIPMagic = rawData[0] == 0x50 && rawData[1] == 0x4B

        let zipFileURL: URL
        let detectedKind: WebExtensionSourceKind?

        if isCRXMagic {
            let zipPayload = try Self.extractZipPayload(fromCRXData: rawData)
            zipFileURL = stageDir.appendingPathComponent("payload.zip")
            try zipPayload.write(to: zipFileURL, options: .atomic)
            detectedKind = .chrome
        } else if isZIPMagic {
            zipFileURL = archiveURL
            if ext == "xpi" {
                detectedKind = .firefox
            } else if ext == "crx" {
                detectedKind = .chrome
            } else {
                detectedKind = nil
            }
        } else {
            throw WebExtensionError.invalidPackage("Unsupported archive format (expected .crx, .xpi, or .zip).")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-qq", "-o", zipFileURL.path, "-d", extractedDir.path]
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice

        let errData: Data
        do {
            try process.run()
            // Drain stderr before waiting so >64 KB error output cannot deadlock the pipe.
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
        } catch {
            throw WebExtensionError.invalidPackage(error.localizedDescription)
        }

        // unzip exit code 0 = ok, 1 = non-fatal warning (common in third-party XPI/CRX archives)
        if process.terminationStatus > 1 {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw WebExtensionError.invalidPackage(errText?.isEmpty == false ? errText! : "unzip exited with status \(process.terminationStatus).")
        }

        try validateExtractedTreeHasNoEscapingSymlinks(root: extractedDir)
        let resourceDir = try resolveExtensionResourceDirectory(from: extractedDir)
        if resourceDir.standardizedFileURL != extractedDir.standardizedFileURL {
            try validateExtractedTreeHasNoEscapingSymlinks(root: resourceDir)
        }
        return (resourceDir, detectedKind)
    }

    private func validateExtractedTreeHasNoEscapingSymlinks(root: URL) throws {
        let canonicalRootURL = root.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalRoot = canonicalRootURL.path.hasSuffix("/") && canonicalRootURL.path != "/"
            ? String(canonicalRootURL.path.dropLast())
            : canonicalRootURL.path
        let rootPrefix = canonicalRoot == "/" ? "/" : canonicalRoot + "/"

        guard let enumerator = fileManager.enumerator(
            at: canonicalRootURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            throw WebExtensionError.invalidPackage("Unable to inspect extracted archive.")
        }

        for case let itemURL as URL in enumerator {
            let symlinkFlag = try? itemURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink
            let isSymlink = symlinkFlag ?? ((try? fileManager.destinationOfSymbolicLink(atPath: itemURL.path)) != nil)
            if isSymlink {
                try validateSymlinkStaysWithinRoot(itemURL, canonicalRoot: canonicalRoot, rootPrefix: rootPrefix)
            }
        }
    }

    /// Walks symlink targets via `destinationOfSymbolicLink` so dangling symlinks, chains,
    /// absolute targets, loops, and `../` re-entry escapes are rejected before install.
    private func validateSymlinkStaysWithinRoot(
        _ symlinkURL: URL,
        canonicalRoot: String,
        rootPrefix: String
    ) throws {
        guard let initialDest = try? fileManager.destinationOfSymbolicLink(atPath: symlinkURL.path),
              !initialDest.isEmpty,
              !initialDest.hasPrefix("/")
        else {
            throw WebExtensionError.invalidPackage("Archive contains unsafe symbolic links.")
        }

        let parentPath = symlinkURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        var relativeComponents: [String]
        if parentPath == canonicalRoot {
            relativeComponents = []
        } else if parentPath.hasPrefix(rootPrefix) {
            relativeComponents = String(parentPath.dropFirst(rootPrefix.count))
                .split(separator: "/")
                .map(String.init)
        } else {
            throw WebExtensionError.invalidPackage("Archive contains unsafe symbolic links.")
        }

        var pending = initialDest.split(separator: "/").map(String.init)
        var symlinkCount = 1
        let maxSymlinks = 40

        var idx = 0
        while idx < pending.count {
            let comp = pending[idx]
            idx += 1

            if comp.isEmpty || comp == "." {
                continue
            }
            if comp == ".." {
                guard !relativeComponents.isEmpty else {
                    throw WebExtensionError.invalidPackage("Archive contains unsafe symbolic links.")
                }
                relativeComponents.removeLast()
                continue
            }

            let candidatePath = rootPrefix + (relativeComponents + [comp]).joined(separator: "/")
            if let dest = try? fileManager.destinationOfSymbolicLink(atPath: candidatePath) {
                symlinkCount += 1
                if symlinkCount > maxSymlinks || dest.isEmpty || dest.hasPrefix("/") {
                    throw WebExtensionError.invalidPackage("Archive contains unsafe symbolic links.")
                }
                pending = dest.split(separator: "/").map(String.init) + pending[idx...]
                idx = 0
            } else {
                relativeComponents.append(comp)
            }
        }
    }

    // MARK: - Remote Store & URL Resolution

    static func isChromeExtensionID(_ value: String) -> Bool {
        guard value.count == 32 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x61 && scalar.value <= 0x70 // 'a'...'p'
        }
    }

    static func parseRemoteSource(from rawInput: String) -> RemoteExtensionSource? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lowered = trimmed.lowercased()
        if isChromeExtensionID(lowered) {
            return .chromeWebStore(id: lowered)
        }

        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host?.lowercased()
        else {
            return nil
        }

        let pathComponents = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }

        // Chrome Web Store:
        // https://chromewebstore.google.com/detail/<slug>/<32-char-id>
        // https://chrome.google.com/webstore/detail/<slug>/<32-char-id>
        if host == "chromewebstore.google.com" || host == "chrome.google.com" {
            if let matchedID = pathComponents.reversed().first(where: { isChromeExtensionID($0.lowercased()) }) {
                return .chromeWebStore(id: matchedID.lowercased())
            }
            return nil
        }

        // Firefox Add-ons (AMO):
        // https://addons.mozilla.org/<locale>/firefox/addon/<slug>/
        // https://addons.mozilla.org/firefox/downloads/file/<id>/<file>.xpi
        if host == "addons.mozilla.org" || host.hasSuffix(".addons.mozilla.org") {
            if url.pathExtension.lowercased() == "xpi" || pathComponents.contains("downloads") {
                return .directArchive(url: url, kind: .firefox)
            }
            if let addonIndex = pathComponents.firstIndex(of: "addon"),
               addonIndex + 1 < pathComponents.count
            {
                let slug = pathComponents[addonIndex + 1]
                if !slug.isEmpty {
                    return .firefoxAMO(slug: slug)
                }
            }
            return nil
        }

        // Direct .crx / .xpi / .zip URL
        switch url.pathExtension.lowercased() {
        case "crx":
            return .directArchive(url: url, kind: .chrome)
        case "xpi":
            return .directArchive(url: url, kind: .firefox)
        case "zip":
            return .directArchive(url: url, kind: .unpacked)
        default:
            return nil
        }
    }

    static func chromeCRXDownloadURL(for extensionID: String) -> URL? {
        let query = "response=redirect&os=mac&arch=arm64&os_arch=arm64&nacl_arch=arm64"
            + "&prod=chromecrx&prodchannel=stable&prodversion=\(chromeCRXProdVersion)"
            + "&acceptformat=crx2,crx3&x=id%3D\(extensionID)%26installsource%3Dondemand%26uc"
        return URL(string: "https://clients2.google.com/service/update2/crx?\(query)")
    }

    static func firefoxAMOAPIURL(for slug: String) -> URL? {
        let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        return URL(string: "https://addons.mozilla.org/api/v5/addons/addon/\(encoded)/")
    }

    func prepareInstallCandidate(
        fromRemoteInput rawInput: String,
        spaceID: UUID,
        session: URLSession? = nil
    ) async throws -> WebExtensionInstallCandidate {
        guard let source = Self.parseRemoteSource(from: rawInput) else {
            throw WebExtensionError.unsupportedURL
        }

        let urlSession: URLSession = session ?? {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 90
            return URLSession(configuration: cfg)
        }()

        let downloadURL: URL
        let fallbackFilename: String
        let expectedKind: WebExtensionSourceKind
        let sourceDisplay = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)

        switch source {
        case .chromeWebStore(let id):
            guard let crxURL = Self.chromeCRXDownloadURL(for: id) else {
                throw WebExtensionError.unsupportedURL
            }
            downloadURL = crxURL
            fallbackFilename = "\(id).crx"
            expectedKind = .chrome

        case .firefoxAMO(let slug):
            guard let apiURL = Self.firefoxAMOAPIURL(for: slug) else {
                throw WebExtensionError.unsupportedURL
            }
            let (metaData, metaResponse) = try await fetchRemoteData(from: apiURL, session: urlSession)
            guard let http = metaResponse as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let status = (metaResponse as? HTTPURLResponse)?.statusCode ?? 0
                throw WebExtensionError.downloadFailed("Firefox Add-ons lookup failed (HTTP \(status)).")
            }
            guard let json = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any],
                  let currentVersion = json["current_version"] as? [String: Any]
            else {
                throw WebExtensionError.downloadFailed("Unable to parse Firefox Add-ons metadata.")
            }
            let fileURLString = (currentVersion["file"] as? [String: Any])?["url"] as? String
                ?? ((currentVersion["files"] as? [[String: Any]])?.first?["url"] as? String)
            guard let fileURLString, let resolvedXPIURL = URL(string: fileURLString) else {
                throw WebExtensionError.downloadFailed("No downloadable .xpi file found for this Firefox add-on.")
            }
            downloadURL = resolvedXPIURL
            fallbackFilename = resolvedXPIURL.lastPathComponent.isEmpty ? "\(slug).xpi" : resolvedXPIURL.lastPathComponent
            expectedKind = .firefox

        case .directArchive(let url, let kind):
            downloadURL = url
            fallbackFilename = url.lastPathComponent.isEmpty ? "extension.zip" : url.lastPathComponent
            expectedKind = kind
        }

        let (archiveData, response) = try await fetchRemoteData(from: downloadURL, session: urlSession)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 204 {
                throw WebExtensionError.downloadFailed("Extension not found or unavailable from the store (HTTP 204).")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw WebExtensionError.downloadFailed("Server returned HTTP \(http.statusCode).")
            }
        }
        guard !archiveData.isEmpty else {
            throw WebExtensionError.downloadFailed("Downloaded archive is empty.")
        }

        let stageDir = try makeStagingDirectory()
        do {
            let localArchiveURL = stageDir.appendingPathComponent(fallbackFilename)
            try archiveData.write(to: localArchiveURL, options: .atomic)
            let (resourceDir, detectedKind) = try unpackArchive(at: localArchiveURL, into: stageDir)
            let remoteChromeID: String? = {
                if case .chromeWebStore(let id) = source { return id }
                return nil
            }()
            return try buildCandidate(
                sourceURL: localArchiveURL,
                resourceDir: resourceDir,
                spaceID: spaceID,
                sourceKindOverride: detectedKind ?? expectedKind,
                originalExtensionIDOverride: remoteChromeID,
                sourceDisplay: sourceDisplay,
                temporaryStagingDirectory: stageDir
            )
        } catch {
            try? fileManager.removeItem(at: stageDir)
            throw error
        }
    }

    private func fetchRemoteData(from url: URL, session: URLSession) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if data.count > Self.maxRemoteDownloadBytes {
            throw WebExtensionError.downloadFailed("Extension package exceeds 100 MB limit.")
        }
        return (data, response)
    }

    private func makeStagingDirectory() throws -> URL {
        let dir = fileManager.temporaryDirectory
            .appendingPathComponent("lino-webext-stage-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Candidate Preparation & Manifest Localization

    func prepareInstallCandidate(from selectedURL: URL, spaceID: UUID) throws -> WebExtensionInstallCandidate {
        let accessed = selectedURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                selectedURL.stopAccessingSecurityScopedResource()
            }
        }

        if isArchiveFile(selectedURL) {
            let stageDir = try makeStagingDirectory()
            do {
                let (resourceDir, detectedKind) = try unpackArchive(at: selectedURL, into: stageDir)
                return try buildCandidate(
                    sourceURL: selectedURL,
                    resourceDir: resourceDir,
                    spaceID: spaceID,
                    sourceKindOverride: detectedKind,
                    originalExtensionIDOverride: Self.inferOriginalExtensionID(fromURL: selectedURL),
                    sourceDisplay: selectedURL.path,
                    temporaryStagingDirectory: stageDir
                )
            } catch {
                try? fileManager.removeItem(at: stageDir)
                throw error
            }
        }

        let resourceDir = try resolveExtensionResourceDirectory(from: selectedURL)
        let ext = selectedURL.pathExtension.lowercased()
        let bundleKind: WebExtensionSourceKind? = (ext == "appex" || ext == "app") ? .safari : nil
        return try buildCandidate(
            sourceURL: selectedURL,
            resourceDir: resourceDir,
            spaceID: spaceID,
            sourceKindOverride: bundleKind,
            originalExtensionIDOverride: Self.inferOriginalExtensionID(fromURL: selectedURL),
            sourceDisplay: selectedURL.path,
            temporaryStagingDirectory: nil
        )
    }

    private func buildCandidate(
        sourceURL: URL,
        resourceDir: URL,
        spaceID: UUID,
        sourceKindOverride: WebExtensionSourceKind?,
        originalExtensionIDOverride: String?,
        sourceDisplay: String,
        temporaryStagingDirectory: URL?
    ) throws -> WebExtensionInstallCandidate {
        let manifestURL = resourceDir.appendingPathComponent("manifest.json")
        let data = try Self.readJSONDataStrippingBOM(from: manifestURL)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WebExtensionError.invalidManifest("Root JSON must be an object.")
        }

        let defaultLocale = json["default_locale"] as? String
        let rawName = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = rawName.map { Self.resolveLocalizedMessage($0, in: resourceDir, defaultLocale: defaultLocale) }
        let fallbackName = sourceURL.deletingPathExtension().lastPathComponent
        let name: String
        if let resolvedName, !resolvedName.isEmpty, !resolvedName.hasPrefix("__MSG_") {
            name = resolvedName
        } else {
            name = fallbackName.isEmpty ? "Web Extension" : fallbackName
        }

        let version = (json["version"] as? String) ?? "1.0"
        let rawDesc = (json["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDesc = rawDesc.map { Self.resolveLocalizedMessage($0, in: resourceDir, defaultLocale: defaultLocale) }
        let descriptionText = (resolvedDesc?.isEmpty == false && resolvedDesc?.hasPrefix("__MSG_") == false) ? resolvedDesc : nil

        let manifestVersion: Double
        if let mv = json["manifest_version"] as? Double {
            manifestVersion = mv
        } else if let mvInt = json["manifest_version"] as? Int {
            manifestVersion = Double(mvInt)
        } else {
            manifestVersion = 3
        }

        let rawPermissions = (json["permissions"] as? [String]) ?? []
        var permissions: [String] = []
        var hostPatterns: [String] = (json["host_permissions"] as? [String]) ?? []

        // MV2 Chrome/Firefox extensions place host match patterns inside `permissions`.
        for perm in rawPermissions {
            if Self.isHostMatchPattern(perm) {
                if !hostPatterns.contains(perm) {
                    hostPatterns.append(perm)
                }
            } else if !permissions.contains(perm) {
                permissions.append(perm)
            }
        }

        if let contentScripts = json["content_scripts"] as? [[String: Any]] {
            for entry in contentScripts {
                if let matches = entry["matches"] as? [String] {
                    for pattern in matches where !hostPatterns.contains(pattern) {
                        hostPatterns.append(pattern)
                    }
                }
            }
        }

        let sourceKind = sourceKindOverride ?? Self.inferSourceKind(from: json)
        let originalExtensionID = Self.extractOriginalExtensionID(
            from: json,
            override: originalExtensionIDOverride,
            sourceDisplay: sourceDisplay
        )

        return WebExtensionInstallCandidate(
            spaceID: spaceID,
            sourceURL: sourceURL,
            resolvedResourceDirectory: resourceDir,
            sourceKind: sourceKind,
            originalExtensionID: originalExtensionID,
            sourceDisplay: sourceDisplay,
            temporaryStagingDirectory: temporaryStagingDirectory,
            name: name,
            version: version,
            descriptionText: descriptionText,
            manifestVersion: manifestVersion,
            permissions: permissions,
            hostPatterns: hostPatterns
        )
    }

    static func extractOriginalExtensionID(
        from manifest: [String: Any],
        override: String? = nil,
        sourceDisplay: String? = nil
    ) -> String? {
        if let bss = manifest["browser_specific_settings"] as? [String: Any],
           let gecko = bss["gecko"] as? [String: Any],
           let id = (gecko["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty
        {
            return id
        }
        if let apps = manifest["applications"] as? [String: Any],
           let gecko = apps["gecko"] as? [String: Any],
           let id = (gecko["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty
        {
            return id
        }
        if let override = override?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return override
        }
        if let sourceDisplay, case .chromeWebStore(let chromeID) = parseRemoteSource(from: sourceDisplay) {
            return chromeID
        }
        return nil
    }

    static func inferOriginalExtensionID(fromURL url: URL) -> String? {
        let baseName = url.deletingPathExtension().lastPathComponent.lowercased()
        if isChromeExtensionID(baseName) {
            return baseName
        }
        // Chrome Extensions directory layout: .../Extensions/<32-char-id>/<version>/
        let parent = url.deletingLastPathComponent().lastPathComponent.lowercased()
        if isChromeExtensionID(parent) {
            return parent
        }
        return nil
    }

    func resolvedOriginalExtensionID(for record: WebExtensionRecord) -> String? {
        if let stored = record.originalExtensionID?.trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty {
            return stored
        }
        let manifestURL = resourceDirectory(for: record).appendingPathComponent("manifest.json")
        if let data = try? Self.readJSONDataStrippingBOM(from: manifestURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let extracted = Self.extractOriginalExtensionID(
               from: json,
               override: Self.inferOriginalExtensionID(fromURL: URL(fileURLWithPath: record.sourcePath)),
               sourceDisplay: record.sourcePath
           )
        {
            return extracted
        }
        if case .chromeWebStore(let chromeID) = Self.parseRemoteSource(from: record.sourcePath) {
            return chromeID
        }
        return Self.inferOriginalExtensionID(fromURL: URL(fileURLWithPath: record.sourcePath))
    }

    static func inferSourceKind(from manifest: [String: Any]) -> WebExtensionSourceKind {
        if manifest["browser_specific_settings"] != nil || manifest["applications"] != nil {
            return .firefox
        }
        if let updateURL = manifest["update_url"] as? String, updateURL.localizedCaseInsensitiveContains("google") {
            return .chrome
        }
        if manifest["minimum_chrome_version"] != nil || manifest["key"] != nil {
            return .chrome
        }
        return .unpacked
    }

    private static func isHostMatchPattern(_ permission: String) -> Bool {
        permission == "<all_urls>"
            || permission.contains("://")
            || permission.hasPrefix("*://")
    }

    static func readJSONDataStrippingBOM(from url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        return stripUTF8BOM(from: data)
    }

    static func stripUTF8BOM(from data: Data) -> Data {
        if data.count >= 3, data[0] == 0xEF, data[1] == 0xBB, data[2] == 0xBF {
            return data.subdata(in: 3..<data.count)
        }
        return data
    }

    /// Resolves WebExtension `__MSG_<key>__` placeholders from `_locales/<locale>/messages.json`.
    static func resolveLocalizedMessage(
        _ value: String,
        in resourceDir: URL,
        defaultLocale: String?,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        guard value.contains("__MSG_") else { return value }
        let localesDir = resourceDir.appendingPathComponent("_locales", isDirectory: true)
        guard FileManager.default.fileExists(atPath: localesDir.path) else { return value }

        var candidates: [String] = []
        for lang in preferredLanguages {
            let normalized = lang.replacingOccurrences(of: "-", with: "_")
            candidates.append(normalized)
            if let base = normalized.split(separator: "_").first {
                candidates.append(String(base))
            }
        }
        if let defaultLocale, !defaultLocale.isEmpty {
            let normalized = defaultLocale.replacingOccurrences(of: "-", with: "_")
            candidates.append(normalized)
            if let base = normalized.split(separator: "_").first {
                candidates.append(String(base))
            }
        }
        candidates.append(contentsOf: ["en", "en_US"])

        // Case-insensitive directory match on case-sensitive volumes
        let availableDirs = (try? FileManager.default.contentsOfDirectory(
            at: localesDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let dirByLower = Dictionary(uniqueKeysWithValues: availableDirs.map { ($0.lastPathComponent.lowercased(), $0) })

        var mergedMessages: [String: String] = [:]
        var seenLocales: Set<String> = []
        for localeCode in candidates {
            let lower = localeCode.lowercased()
            guard seenLocales.insert(lower).inserted,
                  let localeDir = dirByLower[lower]
            else { continue }
            let messagesURL = localeDir.appendingPathComponent("messages.json")
            guard let data = try? readJSONDataStrippingBOM(from: messagesURL),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
            else { continue }
            for (k, entry) in dict {
                let lowerKey = k.lowercased()
                if mergedMessages[lowerKey] == nil, let message = entry["message"] as? String {
                    mergedMessages[lowerKey] = message
                }
            }
        }

        return substituteMessagePlaceholders(in: value, messages: mergedMessages)
    }

    private static func substituteMessagePlaceholders(in text: String, messages: [String: String]) -> String {
        guard !messages.isEmpty,
              let regex = try? NSRegularExpression(pattern: "__MSG_([A-Za-z0-9_@]+)__")
        else { return text }

        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        var result = text
        for match in matches.reversed() {
            let keyRange = match.range(at: 1)
            let key = nsText.substring(with: keyRange).lowercased()
            if let replacement = messages[key], let fullRange = Range(match.range, in: result) {
                result.replaceSubrange(fullRange, with: replacement)
            }
        }
        return result
    }

    /// Cleans up any temporary staging directory owned by an uncommitted candidate.
    func discardCandidate(_ candidate: WebExtensionInstallCandidate) {
        if let stageDir = candidate.temporaryStagingDirectory {
            try? fileManager.removeItem(at: stageDir)
        }
    }

    // MARK: - Commit & Manifest Adaptation

    @discardableResult
    func commitInstall(
        candidate: WebExtensionInstallCandidate,
        allowInPrivateBrowsing: Bool = false,
        initiallyEnabled: Bool = false
    ) throws -> WebExtensionRecord {
        let accessed = candidate.sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                candidate.sourceURL.stopAccessingSecurityScopedResource()
            }
            discardCandidate(candidate)
        }

        let id = UUID()
        let folderName = id.uuidString
        let destination = spaceDirectory(for: candidate.spaceID).appendingPathComponent(folderName, isDirectory: true)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: candidate.resolvedResourceDirectory, to: destination)

        // Adapt the copied manifest.json for WebKit compatibility without modifying the user's original files.
        Self.adaptManifestForWebKitIfNeeded(at: destination)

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
            sourcePath: candidate.sourceDisplay,
            sourceKind: candidate.sourceKind,
            originalExtensionID: candidate.originalExtensionID,
            folderName: folderName,
            isEnabled: initiallyEnabled,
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

    /// Copies an installed extension into other Spaces that do not yet have the same extension,
    /// preserving per-Space storage isolation while saving users from repeated manual installs.
    @discardableResult
    func syncExtension(
        _ sourceRecord: WebExtensionRecord,
        toSpaceIDs targetSpaceIDs: [UUID],
        enableInTargets: Bool = true
    ) throws -> Int {
        let sourceDir = resourceDirectory(for: sourceRecord)
        guard fileManager.fileExists(atPath: sourceDir.path) else {
            throw WebExtensionError.manifestNotFound
        }
        let sourceOrigID = resolvedOriginalExtensionID(for: sourceRecord)?.lowercased()
        var installedCount = 0

        for targetSpaceID in targetSpaceIDs where targetSpaceID != sourceRecord.spaceID {
            let existing = extensions(for: targetSpaceID)
            let alreadyPresent = existing.contains { candidate in
                if let sourceOrigID,
                   let candOrigID = resolvedOriginalExtensionID(for: candidate)?.lowercased(),
                   candOrigID == sourceOrigID
                {
                    return true
                }
                return candidate.name.caseInsensitiveCompare(sourceRecord.name) == .orderedSame
            }
            if alreadyPresent {
                continue
            }

            let newID = UUID()
            let folderName = newID.uuidString
            let destination = spaceDirectory(for: targetSpaceID).appendingPathComponent(folderName, isDirectory: true)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: sourceDir, to: destination)

            let now = Date()
            let copyRecord = WebExtensionRecord(
                id: newID,
                spaceID: targetSpaceID,
                name: sourceRecord.name,
                version: sourceRecord.version,
                descriptionText: sourceRecord.descriptionText,
                manifestVersion: sourceRecord.manifestVersion,
                permissions: sourceRecord.permissions,
                hostPatterns: sourceRecord.hostPatterns,
                sourcePath: sourceRecord.sourcePath,
                sourceKind: sourceRecord.sourceKind,
                originalExtensionID: sourceRecord.originalExtensionID ?? resolvedOriginalExtensionID(for: sourceRecord),
                folderName: folderName,
                isEnabled: enableInTargets ? true : sourceRecord.isEnabled,
                allowInPrivateBrowsing: sourceRecord.allowInPrivateBrowsing,
                commandShortcuts: sourceRecord.commandShortcuts,
                installedAt: now,
                updatedAt: now
            )

            lock.lock()
            var list = loadRecordsLocked(for: targetSpaceID)
            list.append(copyRecord)
            saveRecordsLocked(list, for: targetSpaceID)
            lock.unlock()

            notifyChanged(spaceID: targetSpaceID)
            installedCount += 1
        }
        return installedCount
    }

    /// Applies safe, minimal compatibility adjustments to a copied `manifest.json`
    /// so Chrome and Firefox extensions load cleanly in WebKit's `WKWebExtension`.
    static func adaptManifestForWebKitIfNeeded(at extensionDirectory: URL) {
        let manifestURL = extensionDirectory.appendingPathComponent("manifest.json")
        guard let rawData = try? Data(contentsOf: manifestURL) else { return }

        let hadBOM = rawData.count >= 3 && rawData[0] == 0xEF && rawData[1] == 0xBB && rawData[2] == 0xBF
        let cleanData = hadBOM ? rawData.subdata(in: 3..<rawData.count) : rawData
        guard var json = (try? JSONSerialization.jsonObject(with: cleanData)) as? [String: Any] else {
            return
        }

        var modified = hadBOM

        // WebKit WKWebExtension does not support Chrome's "split" incognito mode; map it to "spanning".
        if let incognito = json["incognito"] as? String, incognito.lowercased() == "split" {
            json["incognito"] = "spanning"
            modified = true
        }

        // Some Chrome MV3 extensions include both `service_worker` and `scripts` for cross-browser bundles;
        // WebKit prefers a single valid background mode, while single-mode `service_worker` or `scripts` is kept intact.
        if var background = json["background"] as? [String: Any] {
            let mv = (json["manifest_version"] as? Int) ?? Int((json["manifest_version"] as? Double) ?? 3)
            if mv >= 3, background["service_worker"] != nil, background["scripts"] != nil {
                background.removeValue(forKey: "scripts")
                json["background"] = background
                modified = true
            }
            if mv >= 3, background["persistent"] != nil {
                background.removeValue(forKey: "persistent")
                json["background"] = background
                modified = true
            }
        }

        // Strip Chromium-only `offscreen` permission which WebKit WKWebExtension does not implement.
        for key in ["permissions", "optional_permissions"] {
            if var perms = json[key] as? [String], perms.contains("offscreen") {
                perms.removeAll { $0 == "offscreen" }
                json[key] = perms
                modified = true
            }
        }

        guard modified,
              let serialized = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? serialized.write(to: manifestURL, options: .atomic)
    }

    // MARK: - Installed Browser Discovery (Chrome / Firefox / Safari)

    /// Scans locally installed Chrome/Chromium, Firefox, and Safari WebExtensions on macOS
    /// so users can import them without locating source folders or archive files.
    static func discoverInstalledBrowserExtensions(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationDirectories: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
    ) -> [DiscoveredBrowserExtension] {
        let fm = FileManager.default
        var results: [DiscoveredBrowserExtension] = []
        var seenKeys: Set<String> = []

        func appendIfUnique(_ item: DiscoveredBrowserExtension) {
            let dedupeKey = "\(item.browserName)|\(item.name.lowercased())|\(item.version)"
            if seenKeys.insert(dedupeKey).inserted {
                results.append(item)
            }
        }

        // 1. Chromium-family browsers (Chrome, Chrome Canary, Brave, Edge, Arc)
        let appSupport = homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        let chromiumBrowsers: [(name: String, relativePath: String)] = [
            ("Chrome", "Google/Chrome"),
            ("Chrome Canary", "Google/Chrome Canary"),
            ("Arc", "Arc/User Data"),
            ("Brave", "BraveSoftware/Brave-Browser"),
            ("Edge", "Microsoft Edge")
        ]

        for browser in chromiumBrowsers {
            let browserRoot = appSupport.appendingPathComponent(browser.relativePath, isDirectory: true)
            guard let profiles = try? fm.contentsOfDirectory(
                at: browserRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for profileDir in profiles {
                let profileName = profileDir.lastPathComponent
                guard profileName == "Default" || profileName.hasPrefix("Profile ") else { continue }
                let extensionsDir = profileDir.appendingPathComponent("Extensions", isDirectory: true)
                guard let extIDDirs = try? fm.contentsOfDirectory(
                    at: extensionsDir,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                for extIDDir in extIDDirs {
                    guard let versions = try? fm.contentsOfDirectory(
                        at: extIDDir,
                        includingPropertiesForKeys: [.isDirectoryKey],
                        options: [.skipsHiddenFiles]
                    ) else { continue }

                    let latestVersionDir = versions
                        .filter { fm.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }
                        .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
                        .first
                    guard let versionDir = latestVersionDir else { continue }

                    if let meta = readUnpackedSummary(at: versionDir, fallbackName: extIDDir.lastPathComponent) {
                        appendIfUnique(DiscoveredBrowserExtension(
                            id: versionDir.path,
                            browserName: browser.name,
                            sourceKind: .chrome,
                            name: meta.name,
                            version: meta.version,
                            descriptionText: meta.description,
                            sourceURL: versionDir
                        ))
                    }
                }
            }
        }

        // 2. Firefox profiles (extensions/*.xpi and unpacked folders)
        let firefoxProfilesDir = appSupport.appendingPathComponent("Firefox/Profiles", isDirectory: true)
        if let profiles = try? fm.contentsOfDirectory(
            at: firefoxProfilesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for profileDir in profiles {
                let extDir = profileDir.appendingPathComponent("extensions", isDirectory: true)
                guard let entries = try? fm.contentsOfDirectory(
                    at: extDir,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                for entry in entries {
                    let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir {
                        if fm.fileExists(atPath: entry.appendingPathComponent("manifest.json").path),
                           let meta = readUnpackedSummary(at: entry, fallbackName: entry.lastPathComponent)
                        {
                            appendIfUnique(DiscoveredBrowserExtension(
                                id: entry.path,
                                browserName: "Firefox",
                                sourceKind: .firefox,
                                name: meta.name,
                                version: meta.version,
                                descriptionText: meta.description,
                                sourceURL: entry
                            ))
                        }
                    } else if entry.pathExtension.lowercased() == "xpi" {
                        if let meta = readXPISummary(at: entry) {
                            appendIfUnique(DiscoveredBrowserExtension(
                                id: entry.path,
                                browserName: "Firefox",
                                sourceKind: .firefox,
                                name: meta.name,
                                version: meta.version,
                                descriptionText: meta.description,
                                sourceURL: entry
                            ))
                        }
                    }
                }
            }
        }

        // 3. Safari / Apple Web Extensions inside /Applications/*.app and ~/Applications/*.app
        for appsDir in applicationDirectories {
            guard let apps = try? fm.contentsOfDirectory(
                at: appsDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for appURL in apps where appURL.pathExtension.lowercased() == "app" {
                let plugInsDir = appURL
                    .appendingPathComponent("Contents", isDirectory: true)
                    .appendingPathComponent("PlugIns", isDirectory: true)
                guard let plugIns = try? fm.contentsOfDirectory(at: plugInsDir, includingPropertiesForKeys: nil) else {
                    continue
                }
                for appex in plugIns where appex.pathExtension.lowercased() == "appex" {
                    let resources = appex
                        .appendingPathComponent("Contents", isDirectory: true)
                        .appendingPathComponent("Resources", isDirectory: true)
                    if fm.fileExists(atPath: resources.appendingPathComponent("manifest.json").path),
                       let meta = readUnpackedSummary(at: resources, fallbackName: appURL.deletingPathExtension().lastPathComponent)
                    {
                        appendIfUnique(DiscoveredBrowserExtension(
                            id: appex.path,
                            browserName: "Safari",
                            sourceKind: .safari,
                            name: meta.name,
                            version: meta.version,
                            descriptionText: meta.description,
                            sourceURL: appex
                        ))
                    }
                }
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.browserName != rhs.browserName {
                return lhs.browserName < rhs.browserName
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private static func readUnpackedSummary(
        at resourceDir: URL,
        fallbackName: String
    ) -> (name: String, version: String, description: String?)? {
        let manifestURL = resourceDir.appendingPathComponent("manifest.json")
        guard let data = try? readJSONDataStrippingBOM(from: manifestURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let defaultLocale = json["default_locale"] as? String
        let rawName = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = rawName.map { resolveLocalizedMessage($0, in: resourceDir, defaultLocale: defaultLocale) }
        let name = (resolvedName?.isEmpty == false && resolvedName?.hasPrefix("__MSG_") == false)
            ? resolvedName!
            : fallbackName
        let version = (json["version"] as? String) ?? "1.0"
        let rawDesc = (json["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDesc = rawDesc.map { resolveLocalizedMessage($0, in: resourceDir, defaultLocale: defaultLocale) }
        let description = (resolvedDesc?.isEmpty == false && resolvedDesc?.hasPrefix("__MSG_") == false) ? resolvedDesc : nil
        return (name, version, description)
    }

    private static func readXPISummary(at xpiURL: URL) -> (name: String, version: String, description: String?)? {
        guard let manifestData = readFileFromZip(archiveURL: xpiURL, entryPath: "manifest.json"),
              let json = try? JSONSerialization.jsonObject(with: stripUTF8BOM(from: manifestData)) as? [String: Any]
        else { return nil }

        let defaultLocale = json["default_locale"] as? String
        var rawName = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var rawDesc = (json["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        if rawName.contains("__MSG_") || (rawDesc?.contains("__MSG_") == true) {
            var localeCandidates: [String] = []
            for lang in Locale.preferredLanguages {
                let norm = lang.replacingOccurrences(of: "-", with: "_")
                localeCandidates.append(norm)
                if let base = norm.split(separator: "_").first {
                    localeCandidates.append(String(base))
                }
            }
            if let defaultLocale, !defaultLocale.isEmpty {
                localeCandidates.append(defaultLocale.replacingOccurrences(of: "-", with: "_"))
            }
            localeCandidates.append(contentsOf: ["en", "en_US"])

            var messages: [String: String] = [:]
            var seen: Set<String> = []
            for locale in localeCandidates {
                guard seen.insert(locale.lowercased()).inserted else { continue }
                if let msgData = readFileFromZip(archiveURL: xpiURL, entryPath: "_locales/\(locale)/messages.json"),
                   let dict = try? JSONSerialization.jsonObject(with: stripUTF8BOM(from: msgData)) as? [String: [String: Any]]
                {
                    for (k, entry) in dict {
                        let lower = k.lowercased()
                        if messages[lower] == nil, let message = entry["message"] as? String {
                            messages[lower] = message
                        }
                    }
                    if !messages.isEmpty { break }
                }
            }
            rawName = substituteMessagePlaceholders(in: rawName, messages: messages)
            if let d = rawDesc {
                rawDesc = substituteMessagePlaceholders(in: d, messages: messages)
            }
        }

        let fallback = xpiURL.deletingPathExtension().lastPathComponent
        let name = (!rawName.isEmpty && !rawName.hasPrefix("__MSG_")) ? rawName : fallback
        let version = (json["version"] as? String) ?? "1.0"
        let desc = (rawDesc?.isEmpty == false && rawDesc?.hasPrefix("__MSG_") == false) ? rawDesc : nil
        return (name, version, desc)
    }

    private static func readFileFromZip(archiveURL: URL, entryPath: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", archiveURL.path, entryPath]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, !data.isEmpty else { return nil }
            return data
        } catch {
            return nil
        }
    }

    // MARK: - State Updates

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
        let cacheKey = "\(spaceID.uuidString):\(removed.id.uuidString)"
        manifestCapabilitiesCache.removeValue(forKey: cacheKey)
        iconCache.removeObject(forKey: cacheKey as NSString)
        lock.unlock()

        notifyChanged(spaceID: spaceID)
    }

    /// Removes all extension metadata, caches, and unpacked files for a deleted Space.
    func purgeSpace(_ spaceID: UUID) {
        lock.lock()
        let removedRecords = recordsBySpace.removeValue(forKey: spaceID) ?? []
        let prefix = "\(spaceID.uuidString):"
        manifestCapabilitiesCache = manifestCapabilitiesCache.filter { !$0.key.hasPrefix(prefix) }
        for record in removedRecords {
            iconCache.removeObject(forKey: "\(spaceID.uuidString):\(record.id.uuidString)" as NSString)
        }
        let dir = baseDirectory.appendingPathComponent(spaceID.uuidString, isDirectory: true)
        try? fileManager.removeItem(at: dir)
        lock.unlock()

        notifyChanged(spaceID: spaceID)
    }

    // MARK: - Persistence Helpers

    private func loadRecordsLocked(for spaceID: UUID) -> [WebExtensionRecord] {
        if let cached = recordsBySpace[spaceID] {
            return cached
        }
        let url = baseDirectory
            .appendingPathComponent(spaceID.uuidString, isDirectory: true)
            .appendingPathComponent("extensions.json")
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
