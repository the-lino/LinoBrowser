import Foundation

struct PinnedFolder: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var isExpanded: Bool
    var order: Int

    init(
        id: UUID = UUID(),
        name: String,
        isExpanded: Bool = true,
        order: Int = 0
    ) {
        self.id = id
        self.name = name
        self.isExpanded = isExpanded
        self.order = order
    }
}

private struct SpacePinnedFoldersData: Codable {
    var folders: [PinnedFolder] = []
    var tabFolderMap: [String: String] = [:]
}

/// Persists custom Pinned-tab bookmark folders per Space in `Application Support/Lino/PinnedFolders.json`
/// without altering SwiftData schemas.
@MainActor
final class PinnedFolderStore: ObservableObject {
    static let shared = PinnedFolderStore()

    private let fileURL: URL
    private let fileManager = FileManager.default
    @Published private var dataBySpace: [String: SpacePinnedFoldersData] = [:]

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = AppSupportMigrator.migrateIfNeeded()
            self.fileURL = appSupport.appendingPathComponent("PinnedFolders.json")
        }
        loadFromDisk()
    }

    // MARK: - Queries

    func folders(for spaceID: UUID) -> [PinnedFolder] {
        (dataBySpace[spaceID.uuidString]?.folders ?? [])
            .sorted { $0.order < $1.order }
    }

    func folderID(for tabID: UUID, in spaceID: UUID) -> UUID? {
        guard let spaceData = dataBySpace[spaceID.uuidString],
              let rawFolderID = spaceData.tabFolderMap[tabID.uuidString],
              let folderUUID = UUID(uuidString: rawFolderID),
              spaceData.folders.contains(where: { $0.id == folderUUID })
        else {
            return nil
        }
        return folderUUID
    }

    // MARK: - Mutations

    @discardableResult
    func createFolder(name: String, in spaceID: UUID) -> PinnedFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "New Folder" : trimmed
        let key = spaceID.uuidString
        var spaceData = dataBySpace[key] ?? SpacePinnedFoldersData()
        let nextOrder = (spaceData.folders.map(\.order).max() ?? -1) + 1
        let folder = PinnedFolder(name: finalName, isExpanded: true, order: nextOrder)
        spaceData.folders.append(folder)
        dataBySpace[key] = spaceData
        saveToDisk()
        return folder
    }

    func renameFolder(_ folderID: UUID, to newName: String, in spaceID: UUID) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = spaceID.uuidString
        guard var spaceData = dataBySpace[key],
              let idx = spaceData.folders.firstIndex(where: { $0.id == folderID })
        else { return }
        spaceData.folders[idx].name = trimmed
        dataBySpace[key] = spaceData
        saveToDisk()
    }

    func toggleExpanded(_ folderID: UUID, in spaceID: UUID) {
        let key = spaceID.uuidString
        guard var spaceData = dataBySpace[key],
              let idx = spaceData.folders.firstIndex(where: { $0.id == folderID })
        else { return }
        spaceData.folders[idx].isExpanded.toggle()
        dataBySpace[key] = spaceData
        saveToDisk()
    }

    func setExpanded(_ expanded: Bool, for folderID: UUID, in spaceID: UUID) {
        let key = spaceID.uuidString
        guard var spaceData = dataBySpace[key],
              let idx = spaceData.folders.firstIndex(where: { $0.id == folderID }),
              spaceData.folders[idx].isExpanded != expanded
        else { return }
        spaceData.folders[idx].isExpanded = expanded
        dataBySpace[key] = spaceData
        saveToDisk()
    }

    /// Deletes a folder and returns all tabs previously inside it back to root Pinned (tabs are never deleted).
    func deleteFolder(_ folderID: UUID, in spaceID: UUID) {
        let key = spaceID.uuidString
        guard var spaceData = dataBySpace[key] else { return }
        spaceData.folders.removeAll { $0.id == folderID }
        let folderStr = folderID.uuidString
        spaceData.tabFolderMap = spaceData.tabFolderMap.filter { $0.value != folderStr }
        dataBySpace[key] = spaceData
        saveToDisk()
    }

    /// Assigns a pinned tab to a folder, or `nil` to move it back to root Pinned.
    func moveTab(_ tabID: UUID, to folderID: UUID?, in spaceID: UUID) {
        let key = spaceID.uuidString
        var spaceData = dataBySpace[key] ?? SpacePinnedFoldersData()
        if let folderID {
            guard spaceData.folders.contains(where: { $0.id == folderID }) else { return }
            spaceData.tabFolderMap[tabID.uuidString] = folderID.uuidString
        } else {
            guard spaceData.tabFolderMap.removeValue(forKey: tabID.uuidString) != nil else { return }
        }
        dataBySpace[key] = spaceData
        saveToDisk()
    }

    /// Removes folder metadata for a deleted Space.
    func removeSpaceData(for spaceID: UUID) {
        guard dataBySpace.removeValue(forKey: spaceID.uuidString) != nil else { return }
        saveToDisk()
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: SpacePinnedFoldersData].self, from: data)
        else {
            dataBySpace = [:]
            return
        }
        dataBySpace = decoded
    }

    private func saveToDisk() {
        let dir = fileURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(dataBySpace) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
