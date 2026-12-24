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
        #expect(recA.isEnabled == false) // Default disabled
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
        // Space B unaffected
        #expect(store.extensions(for: spaceB).count == 1)
    }

    @Test @MainActor func webExtensionManagerLoadsUnloadsAndIsolatesControllers() async throws {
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

        let cand = try store.prepareInstallCandidate(from: extDir, spaceID: spaceA)
        let record = try store.commitInstall(candidate: cand)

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

        // Verify live content script injection on https://example.com/
        final class NavWaiter: NSObject, WKNavigationDelegate {
            var cont: CheckedContinuation<Void, Never>?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                cont?.resume()
                cont = nil
            }
        }
        let config = WKWebViewConfiguration()
        config.webExtensionController = controllerA
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        let waiter = NavWaiter()
        webView.navigationDelegate = waiter
        await withCheckedContinuation { cont in
            waiter.cont = cont
            webView.load(URLRequest(url: URL(string: "https://example.com/")!))
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        let border = try await webView.evaluateJavaScript("document.body.style.border") as? String ?? ""
        #expect(border == "4px solid red")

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
            isPrivateWindow: true
        )
        privateManager.suppressesWebViewCreation = true
        privateManager.syncPrivateSpacesFromPersistentStore(persistentContainer: persistentContainer)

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
}
