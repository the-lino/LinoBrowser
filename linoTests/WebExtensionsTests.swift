import Foundation
@testable import Lino
import SwiftData
import Testing
import WebKit

@Suite(.serialized)
struct WebExtensionsTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-webext-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSampleExtension(at dir: URL, borderColor: String = "red") throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifest = """
        {
          "manifest_version": 3,
          "name": "Sample Border Extension",
          "version": "1.2.0",
          "description": "Adds a colored border on example.com",
          "content_scripts": [
            {
              "matches": ["https://example.com/*"],
              "js": ["content.js"]
            }
          ]
        }
        """
        let js = "document.body.style.border = '4px solid \(borderColor)';"
        try manifest.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try js.write(to: dir.appendingPathComponent("content.js"), atomically: true, encoding: .utf8)
    }

    @Test func storeResolvesUnpackedAndAppexBundlesAndIsolatesSpaces() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        let unpackedDir = root.appendingPathComponent("unpacked-ext", isDirectory: true)
        let appexDir = root.appendingPathComponent("MySafari.appex", isDirectory: true)
        let appexResources = appexDir.appendingPathComponent("Contents/Resources", isDirectory: true)

        try writeSampleExtension(at: unpackedDir)
        try writeSampleExtension(at: appexResources, borderColor: "blue")

        let store = WebExtensionStore(baseDirectory: storeDir)
        let spaceA = UUID()
        let spaceB = UUID()

        let candA = try store.prepareInstallCandidate(from: unpackedDir, spaceID: spaceA)
        #expect(candA.name == "Sample Border Extension")
        #expect(candA.version == "1.2.0")
        #expect(candA.manifestVersion == 3)
        #expect(candA.hostPatterns == ["https://example.com/*"])

        let recA = try store.commitInstall(candidate: candA)
        #expect(recA.isEnabled == false)
        #expect(store.hasEnabledExtensions(for: spaceA) == false)
        #expect(store.extensions(for: spaceA).count == 1)
        #expect(store.extensions(for: spaceB).isEmpty)

        // Verify .appex bundle resolution
        let candB = try store.prepareInstallCandidate(from: appexDir, spaceID: spaceB)
        let recB = try store.commitInstall(candidate: candB)
        #expect(store.extensions(for: spaceB).count == 1)
        #expect(FileManager.default.fileExists(atPath: store.resourceDirectory(for: recB).appendingPathComponent("manifest.json").path))

        // Delete removes extension directory
        let recADir = store.resourceDirectory(for: recA)
        #expect(FileManager.default.fileExists(atPath: recADir.path))
        store.deleteExtension(recA.id, in: spaceA)
        #expect(store.extensions(for: spaceA).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: recADir.path))
        #expect(store.extensions(for: spaceB).count == 1)
    }

    @Test @MainActor func webExtensionManagerLoadsUnloadsAndSkipsControllerWhenIdle() async throws {
        guard #available(macOS 15.4, *) else { return }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        let extDir = root.appendingPathComponent("ext-src", isDirectory: true)
        try writeSampleExtension(at: extDir)

        let store = WebExtensionStore(baseDirectory: storeDir)
        let manager = WebExtensionManager(store: store)
        let spaceA = UUID()
        let spaceB = UUID()

        // No enabled extensions -> existingOrNeededController stays nil (zero WebKit overhead)
        #expect(manager.existingOrNeededController(for: spaceA, isPrivate: true) == nil)

        let cand = try store.prepareInstallCandidate(from: extDir, spaceID: spaceA)
        let record = try store.commitInstall(candidate: cand)
        #expect(manager.existingOrNeededController(for: spaceA, isPrivate: true) == nil)

        let controllerA = manager.controller(for: spaceA, isPrivate: true)
        let controllerB = manager.controller(for: spaceB, isPrivate: true)

        // Disabled by default -> not loaded
        await manager.syncExtensions(for: spaceA, isPrivate: true)
        await manager.syncExtensions(for: spaceB, isPrivate: true)
        #expect(controllerA.extensionContexts.isEmpty)
        #expect(controllerB.extensionContexts.isEmpty)

        // Enable in Space A, still disallowed in Private Browsing by default
        store.setEnabled(true, for: record.id, in: spaceA)
        await manager.syncExtensions(for: spaceA, isPrivate: true)
        #expect(controllerA.extensionContexts.isEmpty)

        // Allow in Private Browsing -> loaded in Space A only
        store.setAllowInPrivateBrowsing(true, for: record.id, in: spaceA)
        await manager.syncExtensions(for: spaceA, isPrivate: true)
        await manager.syncExtensions(for: spaceB, isPrivate: true)
        #expect(controllerA.extensionContexts.count == 1)
        #expect(controllerB.extensionContexts.isEmpty)

        // Disable -> unloads cleanly from controllerA
        store.setEnabled(false, for: record.id, in: spaceA)
        await manager.syncExtensions(for: spaceA, isPrivate: true)
        #expect(controllerA.extensionContexts.isEmpty)
    }

    @Test("Private mode mirrors only spaces with showInPrivateMode enabled and only their bookmarks")
    @MainActor
    func privateSpaceVisibilityMirrorsOnlyEnabledSpacesAndBookmarks() throws {
        let persistentContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let persistentContext = ModelContext(persistentContainer)

        let personal = TabContainer(name: "personal", emoji: "🏠")
        let work = TabContainer(name: "work", emoji: "💼")
        persistentContext.insert(personal)
        persistentContext.insert(work)

        let favTab = Tab(
            url: URL(string: "https://example.com/fav")!,
            title: "Fav",
            container: personal,
            type: .fav,
            order: 2,
            isPrivate: false
        )
        let pinnedTab = Tab(
            url: URL(string: "https://example.com/pinned")!,
            title: "Pinned",
            container: personal,
            type: .pinned,
            order: 1,
            isPrivate: false
        )
        let normalTab = Tab(
            url: URL(string: "https://example.com/normal")!,
            title: "Normal",
            container: personal,
            type: .normal,
            order: 0,
            isPrivate: false
        )
        persistentContext.insert(favTab)
        persistentContext.insert(pinnedTab)
        persistentContext.insert(normalTab)
        try persistentContext.save()

        let settings = SettingsStore.shared
        defer {
            settings.removeContainerSettings(for: personal.id)
            settings.removeContainerSettings(for: work.id)
        }
        settings.setShowInPrivateMode(true, for: personal.id)
        settings.setShowInPrivateMode(false, for: work.id)

        let privateContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let privateContext = ModelContext(privateContainer)
        let privateManager = TabManager(
            modelContainer: privateContainer,
            modelContext: privateContext,
            mediaController: MediaController(),
            startBackgroundMaintenance: false,
            isPrivateWindow: true,
            persistentModelContainerProvider: { persistentContainer }
        )
        privateManager.suppressesWebViewCreation = true

        let mirroredSpaces = privateManager.fetchContainers()
        #expect(mirroredSpaces.count == 1)
        #expect(mirroredSpaces.first?.id == personal.id)
        #expect(mirroredSpaces.first?.name == "personal")

        let mirroredTabs = mirroredSpaces.first?.tabs ?? []
        let mirroredIDs = Set(mirroredTabs.map(\.id))
        #expect(mirroredIDs == Set([favTab.id, pinnedTab.id]))
        #expect(!mirroredIDs.contains(normalTab.id))

        // Activating any mirrored bookmark tab in a Private window enforces isPrivate = true
        for tab in mirroredTabs {
            privateManager.activateTab(tab)
            #expect(tab.isPrivate)
        }

        // Disabling removes the mirrored space and falls back to a clean Default space
        settings.setShowInPrivateMode(false, for: personal.id)
        privateManager.syncPrivateSpacesFromPersistentStore(persistentContainer: persistentContainer)
        let afterDisable = privateManager.fetchContainers()
        #expect(afterDisable.count == 1)
        #expect(afterDisable.first?.id != personal.id)
        #expect(afterDisable.first?.tabs.isEmpty == true)
    }

    // MARK: - Cross-Browser Packaging, Localization, Store Parsing & Discovery

    private func zipDirectory(
        _ sourceDir: URL,
        to archiveURL: URL,
        includeRootFolder: Bool = false,
        preserveSymlinks: Bool = false
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        let flags = preserveSymlinks ? "-qry" : "-qr"
        if includeRootFolder {
            process.currentDirectoryURL = sourceDir.deletingLastPathComponent()
            process.arguments = [flags, archiveURL.path, sourceDir.lastPathComponent]
        } else {
            process.currentDirectoryURL = sourceDir
            process.arguments = [flags, archiveURL.path, "."]
        }
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    private func wrapZipAsCRX3(_ zipData: Data) -> Data {
        let fakeProtoHeader = Data([0x0A, 0x04, 0x01, 0x02, 0x03, 0x04])
        var out = Data([0x43, 0x72, 0x32, 0x34]) // "Cr24"
        var version: UInt32 = 3
        var headerLen = UInt32(fakeProtoHeader.count)
        withUnsafeBytes(of: &version) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &headerLen) { out.append(contentsOf: $0) }
        out.append(fakeProtoHeader)
        out.append(zipData)
        return out
    }

    private func wrapZipAsCRX2(_ zipData: Data) -> Data {
        let fakePubKey = Data([0x30, 0x81, 0x9F])
        let fakeSig = Data([0xAA, 0xBB, 0xCC, 0xDD])
        var out = Data([0x43, 0x72, 0x32, 0x34]) // "Cr24"
        var version: UInt32 = 2
        var pubLen = UInt32(fakePubKey.count)
        var sigLen = UInt32(fakeSig.count)
        withUnsafeBytes(of: &version) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &pubLen) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &sigLen) { out.append(contentsOf: $0) }
        out.append(fakePubKey)
        out.append(fakeSig)
        out.append(zipData)
        return out
    }

    @Test @MainActor func chromeCRX3AndCRX2UnpackLocalizeAdaptAndLoadInWebKit() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("chrome-src", isDirectory: true)
        let localesDir = srcDir.appendingPathComponent("_locales/en", isDirectory: true)
        try FileManager.default.createDirectory(at: localesDir, withIntermediateDirectories: true)

        // Include UTF-8 BOM, __MSG_ placeholders, Chrome-specific keys, and incognito: "split"
        let manifestBody = """
        {
          "manifest_version": 3,
          "name": "__MSG_extName__",
          "description": "__MSG_extDesc__",
          "default_locale": "en",
          "version": "2.4.1",
          "minimum_chrome_version": "116",
          "incognito": "split",
          "update_url": "https://clients2.google.com/service/update2/crx",
          "permissions": ["storage", "activeTab"],
          "host_permissions": ["https://example.com/*"],
          "background": {
            "service_worker": "bg.js",
            "scripts": ["bg.js"]
          },
          "content_scripts": [
            { "matches": ["https://example.com/*"], "js": ["content.js"] }
          ]
        }
        """
        var bomManifest = Data([0xEF, 0xBB, 0xBF])
        bomManifest.append(Data(manifestBody.utf8))
        try bomManifest.write(to: srcDir.appendingPathComponent("manifest.json"))
        try "console.log('bg');".write(to: srcDir.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try "console.log('cs');".write(to: srcDir.appendingPathComponent("content.js"), atomically: true, encoding: .utf8)

        let messagesJSON = """
        {
          "extName": { "message": "Chrome Test Helper" },
          "extDesc": { "message": "Localized Chrome extension description" }
        }
        """
        try messagesJSON.write(to: localesDir.appendingPathComponent("messages.json"), atomically: true, encoding: .utf8)

        let rawZipURL = root.appendingPathComponent("raw.zip")
        try zipDirectory(srcDir, to: rawZipURL)
        let zipData = try Data(contentsOf: rawZipURL)

        // Verify CRX2 header stripping
        let crx2Data = wrapZipAsCRX2(zipData)
        let strippedCRX2 = try WebExtensionStore.extractZipPayload(fromCRXData: crx2Data)
        #expect(strippedCRX2 == zipData)

        // Verify CRX3 full import flow
        let crx3URL = root.appendingPathComponent("sample.crx")
        try wrapZipAsCRX3(zipData).write(to: crx3URL)

        let store = WebExtensionStore(baseDirectory: root.appendingPathComponent("store", isDirectory: true))
        let spaceID = UUID()
        let candidate = try store.prepareInstallCandidate(from: crx3URL, spaceID: spaceID)
        #expect(candidate.sourceKind == .chrome)
        #expect(candidate.name == "Chrome Test Helper")
        #expect(candidate.descriptionText == "Localized Chrome extension description")
        #expect(candidate.version == "2.4.1")
        #expect(candidate.permissions == ["storage", "activeTab"])
        #expect(candidate.hostPatterns == ["https://example.com/*"])
        let stageDir = try #require(candidate.temporaryStagingDirectory)
        #expect(FileManager.default.fileExists(atPath: stageDir.path))

        let record = try store.commitInstall(candidate: candidate, allowInPrivateBrowsing: true)
        #expect(record.sourceKind == .chrome)
        // Staging directory cleaned up after commit
        #expect(!FileManager.default.fileExists(atPath: stageDir.path))

        // Verify manifest adaptation (BOM removed, incognito mapped to spanning, dual background normalized)
        let installedManifestData = try Data(contentsOf: store.resourceDirectory(for: record).appendingPathComponent("manifest.json"))
        let hasUTF8BOM = installedManifestData.starts(with: [0xEF, 0xBB, 0xBF])
        #expect(!hasUTF8BOM)
        let adaptedJSON = try #require(try JSONSerialization.jsonObject(with: installedManifestData) as? [String: Any])
        #expect(adaptedJSON["incognito"] as? String == "spanning")
        let adaptedBG = try #require(adaptedJSON["background"] as? [String: Any])
        #expect(adaptedBG["service_worker"] as? String == "bg.js")
        #expect(adaptedBG["scripts"] == nil)

        // Verify WKWebExtension actually loads the adapted Chrome extension cleanly
        if #available(macOS 15.4, *) {
            let manager = WebExtensionManager(store: store)
            store.setEnabled(true, for: record.id, in: spaceID)
            let controller = manager.controller(for: spaceID, isPrivate: true)
            await manager.syncExtensions(for: spaceID, isPrivate: true)
            #expect(controller.extensionContexts.count == 1)
            #expect(manager.loadErrorsByID[record.id] == nil)
        }
    }

    @Test @MainActor func firefoxXPIAndNestedZipInstallAndLoadInWebKit() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let ffSrc = root.appendingPathComponent("ff-src", isDirectory: true)
        try FileManager.default.createDirectory(at: ffSrc, withIntermediateDirectories: true)

        let ffManifest = """
        {
          "manifest_version": 2,
          "name": "Firefox Sample Addon",
          "version": "1.5.0",
          "description": "Sample MV2 Firefox XPI",
          "browser_specific_settings": {
            "gecko": { "id": "sample@example.org" }
          },
          "permissions": ["storage", "https://*.example.org/*"],
          "browser_action": {
            "default_popup": "popup.html"
          }
        }
        """
        try ffManifest.write(to: ffSrc.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "<html><body>Hi</body></html>".write(to: ffSrc.appendingPathComponent("popup.html"), atomically: true, encoding: .utf8)

        let xpiURL = root.appendingPathComponent("addon.xpi")
        try zipDirectory(ffSrc, to: xpiURL)

        let store = WebExtensionStore(baseDirectory: root.appendingPathComponent("store", isDirectory: true))
        let spaceID = UUID()

        let xpiCandidate = try store.prepareInstallCandidate(from: xpiURL, spaceID: spaceID)
        #expect(xpiCandidate.sourceKind == .firefox)
        #expect(xpiCandidate.name == "Firefox Sample Addon")
        #expect(xpiCandidate.manifestVersion == 2)
        // Host match pattern split out of MV2 permissions
        #expect(xpiCandidate.permissions == ["storage"])
        #expect(xpiCandidate.hostPatterns == ["https://*.example.org/*"])

        let ffRecord = try store.commitInstall(candidate: xpiCandidate, allowInPrivateBrowsing: true)
        #expect(ffRecord.sourceKind == .firefox)

        if #available(macOS 15.4, *) {
            let manager = WebExtensionManager(store: store)
            store.setEnabled(true, for: ffRecord.id, in: spaceID)
            let controller = manager.controller(for: spaceID, isPrivate: true)
            await manager.syncExtensions(for: spaceID, isPrivate: true)
            #expect(controller.extensionContexts.count == 1)
            #expect(manager.loadErrorsByID[ffRecord.id] == nil)
        }

        // Verify nested wrapper directory inside .zip + discardCandidate cleanup
        let nestedDir = root.appendingPathComponent("ext-release-main", isDirectory: true)
        try writeSampleExtension(at: nestedDir)
        let nestedZip = root.appendingPathComponent("release.zip")
        try zipDirectory(nestedDir, to: nestedZip, includeRootFolder: true)

        let zipCandidate = try store.prepareInstallCandidate(from: nestedZip, spaceID: spaceID)
        #expect(zipCandidate.name == "Sample Border Extension")
        let stageDir = try #require(zipCandidate.temporaryStagingDirectory)
        #expect(FileManager.default.fileExists(atPath: stageDir.path))
        store.discardCandidate(zipCandidate)
        #expect(!FileManager.default.fileExists(atPath: stageDir.path))
    }

    @Test func archiveUnpackingRejectsDanglingAndEscapingSymlinksAndAllowsSafeInternalSymlinks() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let fm = FileManager.default
        let store = WebExtensionStore(baseDirectory: root.appendingPathComponent("store", isDirectory: true))
        let spaceID = UUID()

        func expectRejectedArchive(
            named name: String,
            includeRootFolder: Bool = false,
            setup: (URL) throws -> Void
        ) throws {
            let srcDir = root.appendingPathComponent(name, isDirectory: true)
            try writeSampleExtension(at: srcDir)
            try setup(srcDir)
            let zipURL = root.appendingPathComponent("\(name).zip")
            try zipDirectory(srcDir, to: zipURL, includeRootFolder: includeRootFolder, preserveSymlinks: true)
            do {
                _ = try store.prepareInstallCandidate(from: zipURL, spaceID: spaceID)
                Issue.record("Expected archive '\(name)' with unsafe symlink to be rejected")
            } catch let error as WebExtensionError {
                guard case .invalidPackage = error else {
                    Issue.record("Expected WebExtensionError.invalidPackage for '\(name)', got \(error)")
                    return
                }
            }
        }

        // 1. Dangling absolute symlink pointing outside extraction root
        try expectRejectedArchive(named: "dangling-absolute") { dir in
            try fm.createSymbolicLink(
                atPath: dir.appendingPathComponent("escape").path,
                withDestinationPath: "/Users/victim/.ssh/nonexistent-\(UUID().uuidString)"
            )
        }

        // 2. Dangling relative symlink escaping extraction root
        try expectRejectedArchive(named: "dangling-relative") { dir in
            try fm.createSymbolicLink(
                atPath: dir.appendingPathComponent("escape").path,
                withDestinationPath: "../../../../../tmp/lino-nonexistent-\(UUID().uuidString)"
            )
        }

        // 3. Chained symlink leading to a dangling external target
        try expectRejectedArchive(named: "chained-dangling") { dir in
            try fm.createSymbolicLink(
                atPath: dir.appendingPathComponent("hop").path,
                withDestinationPath: "../../nonexistent-outside-dir"
            )
            try fm.createSymbolicLink(
                atPath: dir.appendingPathComponent("entry").path,
                withDestinationPath: "hop/secret"
            )
        }

        // 4. Symlink loop must be rejected cleanly
        try expectRejectedArchive(named: "symlink-loop") { dir in
            try fm.createSymbolicLink(atPath: dir.appendingPathComponent("loopA").path, withDestinationPath: "loopB")
            try fm.createSymbolicLink(atPath: dir.appendingPathComponent("loopB").path, withDestinationPath: "loopA")
        }

        // 5. Re-entry via hardcoded "../extracted/..." escapes once copied to installed UUID dir
        try expectRejectedArchive(named: "reentry-extracted") { dir in
            try fm.createSymbolicLink(
                atPath: dir.appendingPathComponent("reentry").path,
                withDestinationPath: "../extracted/manifest.json"
            )
        }

        // 6. Wrapper folder symlink escaping the unwrapped resource directory (e.g. "../extensions.json")
        try expectRejectedArchive(named: "wrapper-escape", includeRootFolder: true) { dir in
            try fm.createSymbolicLink(
                atPath: dir.appendingPathComponent("escape").path,
                withDestinationPath: "../extensions.json"
            )
        }

        // 7. Safe relative symlink staying strictly inside the extension still unpacks and installs
        let safeSrc = root.appendingPathComponent("safe-internal", isDirectory: true)
        try writeSampleExtension(at: safeSrc)
        let subDir = safeSrc.appendingPathComponent("nested", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            atPath: subDir.appendingPathComponent("content-alias.js").path,
            withDestinationPath: "../content.js"
        )
        let safeZip = root.appendingPathComponent("safe-internal.zip")
        try zipDirectory(safeSrc, to: safeZip, preserveSymlinks: true)

        let candidate = try store.prepareInstallCandidate(from: safeZip, spaceID: spaceID)
        let record = try store.commitInstall(candidate: candidate)
        let installedLink = store.resourceDirectory(for: record).appendingPathComponent("nested/content-alias.js")
        #expect(try fm.destinationOfSymbolicLink(atPath: installedLink.path) == "../content.js")
    }

    @Test func parsesChromeWebStoreFirefoxAMOAndDirectArchiveInputs() {
        let chromeID = "cjpalhdlnbpafiamejdnhcphjbkeiagm"
        #expect(WebExtensionStore.parseRemoteSource(from: chromeID) == .chromeWebStore(id: chromeID))
        #expect(
            WebExtensionStore.parseRemoteSource(
                from: "https://chromewebstore.google.com/detail/ublock-origin/\(chromeID)?hl=zh-CN"
            ) == .chromeWebStore(id: chromeID)
        )
        #expect(
            WebExtensionStore.parseRemoteSource(
                from: "https://chrome.google.com/webstore/detail/ublock-origin/\(chromeID)"
            ) == .chromeWebStore(id: chromeID)
        )
        #expect(
            WebExtensionStore.parseRemoteSource(
                from: "https://addons.mozilla.org/zh-CN/firefox/addon/ublock-origin/"
            ) == .firefoxAMO(slug: "ublock-origin")
        )
        #expect(
            WebExtensionStore.parseRemoteSource(
                from: "https://addons.mozilla.org/firefox/downloads/file/4391011/ublock_origin-1.61.2.xpi"
            ) == .directArchive(
                url: URL(string: "https://addons.mozilla.org/firefox/downloads/file/4391011/ublock_origin-1.61.2.xpi")!,
                kind: .firefox
            )
        )
        #expect(
            WebExtensionStore.parseRemoteSource(
                from: "https://example.com/releases/ext.crx"
            ) == .directArchive(
                url: URL(string: "https://example.com/releases/ext.crx")!,
                kind: .chrome
            )
        )
        #expect(WebExtensionStore.parseRemoteSource(from: "https://example.com/not-an-extension") == nil)
        #expect(WebExtensionStore.parseRemoteSource(from: "not-a-valid-id") == nil)
    }

    @Test func discoversInstalledChromeFirefoxAndSafariExtensions() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let fakeApps = root.appendingPathComponent("Applications", isDirectory: true)

        // 1. Chrome (two versions -> must pick latest 2.0.0)
        let chromeExtBase = fakeHome.appendingPathComponent("Library/Application Support/Google/Chrome/Default/Extensions/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", isDirectory: true)
        let chromeV1 = chromeExtBase.appendingPathComponent("1.0.0", isDirectory: true)
        let chromeV2 = chromeExtBase.appendingPathComponent("2.0.0", isDirectory: true)
        try FileManager.default.createDirectory(at: chromeV1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: chromeV2, withIntermediateDirectories: true)
        try #"{"manifest_version":3,"name":"Old Chrome Ext","version":"1.0.0"}"#.write(to: chromeV1.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try #"{"manifest_version":3,"name":"Latest Chrome Ext","version":"2.0.0"}"#.write(to: chromeV2.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        // 2. Firefox (.xpi inside profile extensions/)
        let ffExtDir = fakeHome.appendingPathComponent("Library/Application Support/Firefox/Profiles/test.default-release/extensions", isDirectory: true)
        try FileManager.default.createDirectory(at: ffExtDir, withIntermediateDirectories: true)
        let ffTmp = root.appendingPathComponent("ff-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: ffTmp, withIntermediateDirectories: true)
        try #"{"manifest_version":2,"name":"Installed Firefox Ext","version":"3.1.0"}"#.write(to: ffTmp.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try zipDirectory(ffTmp, to: ffExtDir.appendingPathComponent("installed@example.org.xpi"))

        // 3. Safari (.app -> Contents/PlugIns/*.appex)
        let safariResources = fakeApps.appendingPathComponent("MySafariExt.app/Contents/PlugIns/MySafariExt.appex/Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: safariResources, withIntermediateDirectories: true)
        try #"{"manifest_version":3,"name":"Installed Safari Ext","version":"4.0.0"}"#.write(to: safariResources.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        let discovered = WebExtensionStore.discoverInstalledBrowserExtensions(
            homeDirectory: fakeHome,
            applicationDirectories: [fakeApps]
        )

        #expect(discovered.count == 3)
        let hasChrome = discovered.contains { $0.sourceKind == .chrome && $0.name == "Latest Chrome Ext" && $0.version == "2.0.0" }
        let hasFirefox = discovered.contains { $0.sourceKind == .firefox && $0.name == "Installed Firefox Ext" && $0.version == "3.1.0" }
        let hasSafari = discovered.contains { $0.sourceKind == .safari && $0.name == "Installed Safari Ext" && $0.version == "4.0.0" }
        #expect(hasChrome)
        #expect(hasFirefox)
        #expect(hasSafari)
    }

    @Test @MainActor func purgeSpaceRemovesStoreFilesAndUnloadsControllers() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        let extDir = root.appendingPathComponent("ext-src", isDirectory: true)
        try writeSampleExtension(at: extDir)

        let store = WebExtensionStore(baseDirectory: storeDir)
        let spaceA = UUID()
        let spaceB = UUID()

        let candA = try store.prepareInstallCandidate(from: extDir, spaceID: spaceA)
        let recA = try store.commitInstall(candidate: candA)
        store.setEnabled(true, for: recA.id, in: spaceA)
        store.setAllowInPrivateBrowsing(true, for: recA.id, in: spaceA)

        let candB = try store.prepareInstallCandidate(from: extDir, spaceID: spaceB)
        _ = try store.commitInstall(candidate: candB)

        let spaceADir = storeDir.appendingPathComponent(spaceA.uuidString, isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: spaceADir.path))

        if #available(macOS 15.4, *) {
            let manager = WebExtensionManager(store: store)
            _ = manager.controller(for: spaceA, isPrivate: true)
            await manager.syncExtensions(for: spaceA, isPrivate: true)
            #expect(manager.loadedContext(for: recA.id, spaceID: spaceA, isPrivate: true) != nil)

            manager.releasePrivateController(for: spaceA)
            #expect(manager.loadedContext(for: recA.id, spaceID: spaceA, isPrivate: true) == nil)

            _ = manager.controller(for: spaceA, isPrivate: true)
            await manager.syncExtensions(for: spaceA, isPrivate: true)
            store.purgeSpace(spaceA)
            manager.purgeSpace(spaceA)
            #expect(manager.loadedContext(for: recA.id, spaceID: spaceA, isPrivate: true) == nil)
        } else {
            store.purgeSpace(spaceA)
        }

        #expect(store.extensions(for: spaceA).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: spaceADir.path))
        #expect(store.extensions(for: spaceB).count == 1)
    }

    @Test @MainActor func extensionContextExposesBrowserUserAgentAndReopensNativePopupCleanly() async throws {
        guard #available(macOS 15.4, *) else { return }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        let extDir = root.appendingPathComponent("ua-popup-ext", isDirectory: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        // Mirrors Bitwarden's PlatformUtilsService.getDevice() and BrowserApi.isSafariApi detection.
        let manifest = """
        {
          "manifest_version": 3,
          "name": "UA & Popup Lifecycle Extension",
          "version": "1.0.0",
          "permissions": ["storage"],
          "background": { "service_worker": "bg.js" },
          "action": { "default_popup": "popup.html" }
        }
        """
        let bgJS = """
        const ua = navigator.userAgent || "";
        const isChrome = typeof chrome !== "undefined" && ua.indexOf(" Chrome/") !== -1;
        const isSafariApi = ua.indexOf(" Safari/") !== -1 && ua.indexOf(" Chrome/") === -1 && ua.indexOf(" Chromium/") === -1;
        chrome.storage.local.set({ bgUA: ua, bgIsChrome: isChrome, bgIsSafariApi: isSafariApi });
        """
        let popupHTML = """
        <!doctype html>
        <html>
        <head><meta charset="utf-8"><style>body { width: 320px; height: 240px; margin: 0; }</style></head>
        <body>
          <div id="loading">loading</div>
          <script src="popup.js"></script>
        </body>
        </html>
        """
        let popupJS = """
        (function() {
          const ua = navigator.userAgent || "";
          const isChrome = Boolean(globalThis.chrome && ua.indexOf(" Chrome/") !== -1);
          const isSafari = ua.indexOf(" Safari/") !== -1;
          const isSafariApi = isSafari && ua.indexOf(" Chrome/") === -1 && ua.indexOf(" Chromium/") === -1;
          const device = isChrome ? 2 : (isSafari ? 13 : null);
          // Bitwarden crashes here with TypeError: null is not an object when device is null.
          const deviceType = device.toString();
          document.body.innerHTML = `<div id="ready" data-device="${deviceType}" data-safari-api="${isSafariApi}">${ua}</div>`;
        })();
        """
        try manifest.write(to: extDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try bgJS.write(to: extDir.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        try popupHTML.write(to: extDir.appendingPathComponent("popup.html"), atomically: true, encoding: .utf8)
        try popupJS.write(to: extDir.appendingPathComponent("popup.js"), atomically: true, encoding: .utf8)

        let store = WebExtensionStore(baseDirectory: storeDir)
        let manager = WebExtensionManager(store: store)
        let spaceID = UUID()

        let candidate = try store.prepareInstallCandidate(from: extDir, spaceID: spaceID)
        let record = try store.commitInstall(candidate: candidate, allowInPrivateBrowsing: true)
        store.setEnabled(true, for: record.id, in: spaceID)

        let controller = manager.controller(for: spaceID, isPrivate: true)
        defer { manager.releasePrivateController(for: spaceID) }

        let configuredAppName = controller.configuration.webViewConfiguration?.applicationNameForUserAgent ?? ""
        #expect(configuredAppName.contains("Chrome/"))
        #expect(configuredAppName.contains("Safari/"))

        await manager.syncExtensions(for: spaceID, isPrivate: true)
        let context = try #require(manager.loadedContext(for: record.id, spaceID: spaceID, isPrivate: true))

        // Host an offscreen window + anchor so openPopup uses the real native action popover path.
        let window = NSWindow(
            contentRect: NSRect(x: -2000, y: -2000, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let anchor = NSView(frame: NSRect(x: 340, y: 250, width: 30, height: 30))
        window.contentView?.addSubview(anchor)
        window.orderFront(nil)
        defer { window.close() }

        func waitForReadyPopup(action: WKWebExtension.Action) async -> String? {
            for _ in 0..<25 {
                if let wv = action.popupWebView,
                   let ready = try? await wv.evaluateJavaScript("""
                       (function() {
                           const el = document.getElementById('ready');
                           if (!el) return null;
                           return JSON.stringify({
                               device: el.dataset.device,
                               safariApi: el.dataset.safariApi,
                               ua: el.textContent
                           });
                       })()
                   """) as? String
                {
                    return ready
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return nil
        }

        // First open: popup must initialize past #loading without hitting Safari native-app mode.
        await manager.openPopup(for: record, isPrivate: true, relativeTo: anchor)
        let action = try #require(context.action(for: nil))
        let firstReady = try #require(await waitForReadyPopup(action: action))
        #expect(firstReady.contains(#""device":"2""#))
        #expect(firstReady.contains(#""safariApi":"false""#))
        #expect(firstReady.contains(" Chrome/"))

        // Close popover and wait for didCloseNotification cleanup, then reopen a second time.
        action.popupPopover?.close()
        try? await Task.sleep(nanoseconds: 250_000_000)

        await manager.openPopup(for: record, isPrivate: true, relativeTo: anchor)
        let secondReady = try #require(await waitForReadyPopup(action: action))
        #expect(secondReady.contains(#""device":"2""#))
        #expect(secondReady.contains(#""safariApi":"false""#))
    }

    @Test func unpackArchiveWithLargeStderrDoesNotDeadlock() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        let badZipURL = root.appendingPathComponent("corrupt-many.zip")

        // Build a zip with 1500 deflated files and flip each local header's CRC32 so
        // `/usr/bin/unzip -qq -o` emits >200 KB on stderr (>64 KB macOS pipe buffer).
        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let payload = Data(repeating: 0x41, count: 120)
        for i in 0..<1500 {
            let name = String(format: "file_%04d_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.txt", i)
            try payload.write(to: srcDir.appendingPathComponent(name))
        }
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = srcDir
        zipProc.arguments = ["-q", "-r", badZipURL.path, "."]
        zipProc.standardOutput = FileHandle.nullDevice
        zipProc.standardError = FileHandle.nullDevice
        try zipProc.run()
        zipProc.waitUntilExit()
        #expect(zipProc.terminationStatus == 0)

        var raw = try Data(contentsOf: badZipURL)
        let sig: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
        var idx = 0
        while idx + 18 <= raw.count {
            if raw[idx] == sig[0], raw[idx + 1] == sig[1], raw[idx + 2] == sig[2], raw[idx + 3] == sig[3] {
                raw[idx + 14] ^= 0xFF
                idx += 18
            } else {
                idx += 1
            }
        }
        try raw.write(to: badZipURL)

        let store = WebExtensionStore(baseDirectory: storeDir)
        #expect(throws: WebExtensionError.self) {
            _ = try store.prepareInstallCandidate(from: badZipURL, spaceID: UUID())
        }
    }

    @Test @MainActor func popupOnlyExtensionSkipsPageWebViewControllerAttachment() async throws {
        guard #available(macOS 15.4, *) else { return }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        let popupExtDir = root.appendingPathComponent("popup-only", isDirectory: true)
        try FileManager.default.createDirectory(at: popupExtDir, withIntermediateDirectories: true)
        try """
        {
          "manifest_version": 3,
          "name": "Popup Only Game",
          "version": "1.0.0",
          "action": { "default_popup": "index.html" },
          "permissions": ["storage", "unlimitedStorage"]
        }
        """.write(to: popupExtDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "<!doctype html><html><body>ok</body></html>"
            .write(to: popupExtDir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

        let store = WebExtensionStore(baseDirectory: storeDir)
        let manager = WebExtensionManager(store: store)
        let spaceID = UUID()

        let cand = try store.prepareInstallCandidate(from: popupExtDir, spaceID: spaceID)
        let record = try store.commitInstall(candidate: cand)
        store.setEnabled(true, for: record.id, in: spaceID)
        store.setAllowInPrivateBrowsing(true, for: record.id, in: spaceID)

        #expect(store.hasEnabledExtensions(for: spaceID, isPrivate: true) == true)
        #expect(store.requiresPageWebViewAttachment(for: record) == false)
        #expect(store.hasPageInteractingExtensions(for: spaceID, isPrivate: true) == false)
        // Page WebViews must NOT attach WKWebExtensionController for popup-only extensions (zero subresource IPC tax).
        #expect(manager.existingOrNeededController(for: spaceID, isPrivate: true) == nil)
        // Explicit controller(for:) (used by openPopup/openOptionsPage) still initializes and loads the extension.
        let explicit = manager.controller(for: spaceID, isPrivate: true)
        await manager.syncExtensions(for: spaceID, isPrivate: true)
        #expect(explicit.extensionContexts.count == 1)
        // Even after popup initialized the controller, new page WebViews still skip attachment.
        #expect(manager.existingOrNeededController(for: spaceID, isPrivate: true) == nil)
    }

    @Test func nativeMessagingWireCodecAndFrameReaderHandleSplitMultiAndOversizeFrames() throws {
        let msg1: [String: Any] = ["action": "ping", "seq": 1]
        let msg2: [String: Any] = ["action": "pong", "items": ["a", "b"]]

        let frame1 = try NativeMessagingWireCodec.encode(msg1)
        let frame2 = try NativeMessagingWireCodec.encode(msg2)

        // Feed byte-by-byte across frame boundaries to verify partial header/body buffering.
        let combined = frame1 + frame2
        let reader = NativeMessagingFrameReader(maxMessageBytes: 1024)
        var received: [[String: Any]] = []
        for idx in combined.indices {
            let chunk = combined.subdata(in: idx..<(idx + 1))
            let decoded = try reader.append(chunk)
            for item in decoded {
                received.append(try #require(item as? [String: Any]))
            }
        }
        #expect(received.count == 2)
        #expect(received[0]["action"] as? String == "ping")
        #expect(received[0]["seq"] as? Int == 1)
        #expect(received[1]["action"] as? String == "pong")

        // Oversize length prefix must fail immediately without buffering gigabytes.
        var badLength = UInt32(4096).littleEndian
        let badHeader = Data(bytes: &badLength, count: 4)
        let smallReader = NativeMessagingFrameReader(maxMessageBytes: 128)
        #expect(throws: NativeMessagingError.messageTooLarge(4096)) {
            _ = try smallReader.append(badHeader)
        }
    }

    @Test func nativeMessagingHostResolverEnforcesNameSanitizationOriginMatchingAndPriority() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(NativeMessagingHostResolver.isValidHostName("com.8bit.bitwarden") == true)
        #expect(NativeMessagingHostResolver.isValidHostName("org.keepassxc.keepassxc_browser") == true)
        #expect(NativeMessagingHostResolver.isValidHostName("../etc/passwd") == false)
        #expect(NativeMessagingHostResolver.isValidHostName("Com.Upper.Case") == false)
        #expect(NativeMessagingHostResolver.isValidHostName("a..b") == false)

        let linoDir = root.appendingPathComponent("lino-hosts", isDirectory: true)
        let mozillaDir = root.appendingPathComponent("mozilla-hosts", isDirectory: true)
        let chromeDir = root.appendingPathComponent("chrome-hosts", isDirectory: true)
        for dir in [linoDir, mozillaDir, chromeDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let helperBin = root.appendingPathComponent("dummy_host.sh")
        try "#!/bin/sh\nexit 0\n".write(to: helperBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperBin.path)

        let firefoxManifest = """
        {
          "name": "com.8bit.bitwarden",
          "description": "Bitwarden Firefox bridge",
          "path": "\(helperBin.path)",
          "type": "stdio",
          "allowed_extensions": ["{446900e4-71c2-419f-a6a7-df9c091e268b}"]
        }
        """
        try firefoxManifest.write(
            to: mozillaDir.appendingPathComponent("com.8bit.bitwarden.json"),
            atomically: true,
            encoding: .utf8
        )

        let chromeManifest = """
        {
          "name": "com.8bit.bitwarden",
          "description": "Bitwarden Chrome bridge",
          "path": "\(helperBin.path)",
          "type": "stdio",
          "allowed_origins": ["chrome-extension://nngceckbapebfimnlniiiahkandclblb/"]
        }
        """
        try chromeManifest.write(
            to: chromeDir.appendingPathComponent("com.8bit.bitwarden.json"),
            atomically: true,
            encoding: .utf8
        )

        let locations = [
            NativeMessagingSearchLocation(source: .lino, directoryURL: linoDir),
            NativeMessagingSearchLocation(source: .firefox, directoryURL: mozillaDir),
            NativeMessagingSearchLocation(source: .chrome, directoryURL: chromeDir)
        ]

        // Firefox Bitwarden resolves Mozilla manifest with Gecko ID args.
        let ffResult = NativeMessagingHostResolver.resolve(
            hostName: "com.8bit.bitwarden",
            linoExtensionID: UUID().uuidString,
            originalExtensionID: "{446900e4-71c2-419f-a6a7-df9c091e268b}",
            sourceKind: .firefox,
            searchLocations: locations
        )
        let ffResolved = try ffResult.get()
        #expect(ffResolved.source == .firefox)
        #expect(ffResolved.launchArguments.count == 2)
        #expect(ffResolved.launchArguments[1] == "{446900e4-71c2-419f-a6a7-df9c091e268b}")

        // Chrome Bitwarden skips Mozilla manifest (unauthorized) and resolves Chrome manifest cleanly.
        let chromeResult = NativeMessagingHostResolver.resolve(
            hostName: "com.8bit.bitwarden",
            linoExtensionID: UUID().uuidString,
            originalExtensionID: "nngceckbapebfimnlniiiahkandclblb",
            sourceKind: .chrome,
            searchLocations: locations
        )
        let chromeResolved = try chromeResult.get()
        #expect(chromeResolved.source == .chrome)
        #expect(chromeResolved.launchArguments == ["chrome-extension://nngceckbapebfimnlniiiahkandclblb/"])

        // Unknown extension must be rejected (prevents privilege escalation).
        let rogueResult = NativeMessagingHostResolver.resolve(
            hostName: "com.8bit.bitwarden",
            linoExtensionID: UUID().uuidString,
            originalExtensionID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            sourceKind: .chrome,
            searchLocations: locations
        )
        if case .failure(let err) = rogueResult {
            #expect(err == .extensionNotAllowed("com.8bit.bitwarden"))
        } else {
            Issue.record("Expected rogue extension to be rejected")
        }

        // Diagnostic detects ready binary.
        let diag = NativeMessagingHostResolver.diagnose(
            hostName: "com.8bit.bitwarden",
            searchLocations: locations
        )
        if case .ready(_, let binPath, let sourceLabel) = diag {
            #expect(binPath == helperBin.resolvingSymlinksInPath().path)
            #expect(sourceLabel == "Firefox")
        } else {
            Issue.record("Expected ready diagnostic, got \(diag)")
        }
    }

    @Test func nativeMessagingProcessSessionExchangesFramedJSONAndCleansUpSubprocess() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let echoScript = root.appendingPathComponent("echo_host.py")
        try """
        #!/usr/bin/env python3
        import json, struct, sys

        while True:
            raw_len = sys.stdin.buffer.read(4)
            if len(raw_len) < 4:
                break
            msg_len = struct.unpack('<I', raw_len)[0]
            payload = sys.stdin.buffer.read(msg_len)
            if len(payload) < msg_len:
                break
            obj = json.loads(payload.decode('utf-8'))
            reply = json.dumps({"echo": obj.get("ping"), "ok": True}).encode('utf-8')
            sys.stdout.buffer.write(struct.pack('<I', len(reply)) + reply)
            sys.stdout.buffer.flush()
        """.write(to: echoScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: echoScript.path)

        let manifest = NativeMessagingHostManifest(
            name: "com.lino.test_echo",
            description: "Test echo",
            path: echoScript.path,
            type: "stdio",
            allowedOrigins: ["chrome-extension://nngceckbapebfimnlniiiahkandclblb/"],
            allowedExtensions: nil
        )
        let resolution = NativeMessagingHostResolution(
            manifest: manifest,
            manifestURL: root.appendingPathComponent("com.lino.test_echo.json"),
            canonicalBinaryURL: echoScript.resolvingSymlinksInPath(),
            source: .lino,
            matchFlavor: .chromeOrigin("chrome-extension://nngceckbapebfimnlniiiahkandclblb/")
        )

        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var replies: [[String: Any]] = []
            var disconnected = false
        }
        let box = Box()

        let session = NativeMessagingProcessSession(
            resolution: resolution,
            onMessage: { payload in
                if let dict = payload as? [String: Any] {
                    box.lock.lock()
                    box.replies.append(dict)
                    box.lock.unlock()
                }
            },
            onDisconnect: { _ in
                box.lock.lock()
                box.disconnected = true
                box.lock.unlock()
            }
        )

        try session.start()
        try session.send(["ping": "hello"])
        try session.send(["ping": "world"])

        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            box.lock.lock()
            let count = box.replies.count
            box.lock.unlock()
            if count >= 2 { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        box.lock.lock()
        let replies = box.replies
        box.lock.unlock()
        #expect(replies.count == 2)
        #expect(replies[0]["echo"] as? String == "hello")
        #expect(replies[1]["echo"] as? String == "world")

        session.terminate()
        let stopDeadline = Date().addingTimeInterval(3.0)
        while Date() < stopDeadline {
            box.lock.lock()
            let done = box.disconnected
            box.lock.unlock()
            if done { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        box.lock.lock()
        let didDisconnect = box.disconnected
        box.lock.unlock()
        #expect(didDisconnect == true)
    }

    @Test func storeSyncsExtensionAcrossSpacesExtractsOriginalIDAndStripsOffscreenPermission() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        let extDir = root.appendingPathComponent("bw-ext", isDirectory: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        try """
        {
          "manifest_version": 3,
          "name": "Bitwarden Password Manager",
          "version": "2026.1.0",
          "permissions": ["storage", "tabs", "offscreen", "nativeMessaging"],
          "browser_specific_settings": {
            "gecko": { "id": "{446900e4-71c2-419f-a6a7-df9c091e268b}" }
          },
          "action": { "default_popup": "popup.html" }
        }
        """.write(to: extDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "<!doctype html><html><body>bw</body></html>"
            .write(to: extDir.appendingPathComponent("popup.html"), atomically: true, encoding: .utf8)

        let store = WebExtensionStore(baseDirectory: storeDir)
        let spaceA = UUID()
        let spaceB = UUID()
        let spaceC = UUID()

        let candidate = try store.prepareInstallCandidate(from: extDir, spaceID: spaceA)
        #expect(candidate.originalExtensionID == "{446900e4-71c2-419f-a6a7-df9c091e268b}")

        let recordA = try store.commitInstall(candidate: candidate, initiallyEnabled: true)
        #expect(recordA.isEnabled == true)
        #expect(recordA.originalExtensionID == "{446900e4-71c2-419f-a6a7-df9c091e268b}")

        // Verify Chromium-only `offscreen` permission was stripped in copied manifest.json.
        let installedManifestData = try Data(
            contentsOf: store.resourceDirectory(for: recordA).appendingPathComponent("manifest.json")
        )
        let installedJSON = try #require(
            JSONSerialization.jsonObject(with: installedManifestData) as? [String: Any]
        )
        let installedPerms = try #require(installedJSON["permissions"] as? [String])
        #expect(!installedPerms.contains("offscreen"))
        #expect(installedPerms.contains("nativeMessaging"))

        // Sync to Space B and Space C; second sync should skip duplicates.
        let copiedFirst = try store.syncExtension(recordA, toSpaceIDs: [spaceA, spaceB, spaceC], enableInTargets: true)
        #expect(copiedFirst == 2)
        #expect(store.extensions(for: spaceB).count == 1)
        #expect(store.extensions(for: spaceC).count == 1)
        #expect(store.extensions(for: spaceB).first?.isEnabled == true)
        #expect(store.extensions(for: spaceB).first?.id != recordA.id)

        let copiedSecond = try store.syncExtension(recordA, toSpaceIDs: [spaceA, spaceB, spaceC], enableInTargets: true)
        #expect(copiedSecond == 0)
    }
}
