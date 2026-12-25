import Foundation
@testable import Lino
import SwiftData
import Testing

@Suite(.serialized)
struct PinnedFolderStoreTests {
    @Test @MainActor func createsRenamesMovesDeletesAndPersistsFoldersPerSpace() throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-pinned-folders-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let spaceA = UUID()
        let spaceB = UUID()
        let tab1 = UUID()
        let tab2 = UUID()

        let store = PinnedFolderStore(fileURL: tempFile)
        let work = store.createFolder(name: "Work", in: spaceA)
        let docs = store.createFolder(name: "Docs", in: spaceA)
        #expect(store.folders(for: spaceA).map(\.name) == ["Work", "Docs"])
        #expect(store.folders(for: spaceB).isEmpty)

        store.renameFolder(work.id, to: "Daily Work", in: spaceA)
        #expect(store.folders(for: spaceA).first?.name == "Daily Work")

        store.moveTab(tab1, to: work.id, in: spaceA)
        store.moveTab(tab2, to: docs.id, in: spaceA)
        #expect(store.folderID(for: tab1, in: spaceA) == work.id)
        #expect(store.folderID(for: tab1, in: spaceB) == nil)

        store.toggleExpanded(work.id, in: spaceA)
        #expect(store.folders(for: spaceA).first?.isExpanded == false)

        // Reload from disk to verify persistence
        let reloaded = PinnedFolderStore(fileURL: tempFile)
        #expect(reloaded.folders(for: spaceA).map(\.name) == ["Daily Work", "Docs"])
        #expect(reloaded.folders(for: spaceA).first?.isExpanded == false)
        #expect(reloaded.folderID(for: tab1, in: spaceA) == work.id)
        #expect(reloaded.folderID(for: tab2, in: spaceA) == docs.id)

        // Delete folder returns its tabs to root (nil) without touching other folders
        reloaded.deleteFolder(work.id, in: spaceA)
        #expect(reloaded.folders(for: spaceA).map(\.name) == ["Docs"])
        #expect(reloaded.folderID(for: tab1, in: spaceA) == nil)
        #expect(reloaded.folderID(for: tab2, in: spaceA) == docs.id)
    }

    @Test func parsesNetscapeBookmarksHTMLFolders() {
        let html = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p>
            <DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bookmarks Bar</H3>
            <DL><p>
                <DT><H3>Tools</H3>
                <DL><p>
                    <DT><A HREF="https://github.com/apple/swift">Swift</A>
                    <DT><A HREF="https://github.com/apple/swift-testing">Swift Testing</A>
                </DL><p>
                <DT><H3>Project</H3>
                <DL><p>
                    <DT><A HREF="https://example.com/docs">Docs</A>
                </DL><p>
                <DT><A HREF="https://x.com/home">Twitter</A>
            </DL><p>
        </DL><p>
        """
        let folders = PinnedBookmarksHTMLImporter.parseFolders(from: html)
        #expect(folders.map(\.name) == ["Tools", "Project"])
        #expect(folders[0].items.map(\.title) == ["Swift", "Swift Testing"])
        #expect(folders[1].items.map(\.title) == ["Docs"])
    }

    @Test @MainActor func importPreservesDistinctPathsOnSameHost() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-import-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let htmlFile = tempDir.appendingPathComponent("bookmarks.html")
        let html = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p>
            <DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bookmarks Bar</H3>
            <DL><p>
                <DT><H3>GitHub</H3>
                <DL><p>
                    <DT><A HREF="https://github.com/org/repo-a">Repo A</A>
                    <DT><A HREF="https://github.com/org/repo-b">Repo B</A>
                </DL><p>
            </DL><p>
        </DL><p>
        """
        try html.write(to: htmlFile, atomically: true, encoding: .utf8)

        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let container = TabContainer(name: "Test", emoji: "📚")
        modelContext.insert(container)

        let folderStore = PinnedFolderStore(fileURL: tempDir.appendingPathComponent("folders.json"))
        let summary = try PinnedBookmarksHTMLImporter.importFolders(
            from: htmlFile,
            into: container,
            modelContext: modelContext,
            folderStore: folderStore
        )
        #expect(summary.foldersCreated == 1)
        #expect(summary.tabsAdded == 2)
        #expect(container.tabs.filter { $0.type == .pinned }.count == 2)
    }
}
