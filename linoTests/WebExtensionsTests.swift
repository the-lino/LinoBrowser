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

    private func zipDirectory(_ sourceDir: URL, to archiveURL: URL, includeRootFolder: Bool = false) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        if includeRootFolder {
            process.currentDirectoryURL = sourceDir.deletingLastPathComponent()
            process.arguments = ["-qr", archiveURL.path, sourceDir.lastPathComponent]
        } else {
            process.currentDirectoryURL = sourceDir
            process.arguments = ["-qr", archiveURL.path, "."]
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
}
