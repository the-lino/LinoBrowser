import CoreGraphics
import Foundation

private struct SplitViewStorePayload: Codable {
    var version: Int = 1
    var groupsBySpace: [String: [SplitViewGroup]] = [:]
}

/// Persists same-Space Split View groups in `Application Support/Lino/SplitViewGroups.json`
/// without altering SwiftData schemas (mirrors `PinnedFolderStore`).
@MainActor
final class SplitViewStore: ObservableObject {
    static let shared = SplitViewStore()

    private let fileURL: URL?
    private let persistsToDisk: Bool
    private let fileManager = FileManager.default
    @Published private(set) var groupsBySpace: [String: [SplitViewGroup]] = [:]
    @Published private(set) var revision: UInt64 = 0

    static func ephemeral() -> SplitViewStore {
        SplitViewStore(fileURL: nil, persistsToDisk: false)
    }

    init(fileURL: URL? = nil, persistsToDisk: Bool = true) {
        self.persistsToDisk = persistsToDisk
        if persistsToDisk {
            if let fileURL {
                self.fileURL = fileURL
            } else {
                let appSupport = AppSupportMigrator.migrateIfNeeded()
                self.fileURL = appSupport.appendingPathComponent("SplitViewGroups.json")
            }
            loadFromDisk()
        } else {
            self.fileURL = nil
        }
    }

    // MARK: - Queries

    func groups(for spaceID: UUID) -> [SplitViewGroup] {
        groupsBySpace[spaceID.uuidString] ?? []
    }

    func group(containing tabID: UUID, in spaceID: UUID) -> SplitViewGroup? {
        groups(for: spaceID).first { $0.contains(tabID) }
    }

    func group(id: UUID, in spaceID: UUID) -> SplitViewGroup? {
        groups(for: spaceID).first { $0.id == id }
    }

    func isSplit(_ tabID: UUID, in spaceID: UUID) -> Bool {
        group(containing: tabID, in: spaceID) != nil
    }

    // MARK: - Mutations

    /// Pairs `anchorTabID` and `newTabID` into a same-Space split group.
    ///
    /// - If `anchorTabID` is already in a full 2-pane split and `newTabID` is a third tab,
    ///   the opposite pane is non-destructively unsplit and returned in `displacedTabIDs`.
    /// - If `newTabID` previously belonged to another split group in the same Space, that old
    ///   group is dissolved first so every tab belongs to at most one group.
    @discardableResult
    func createOrUpdateSplit(
        anchorTabID: UUID,
        newTabID: UUID,
        in spaceID: UUID,
        axis: SplitViewAxis = .horizontal,
        insertFirst: Bool = false,
        focusedTabID: UUID? = nil
    ) -> (group: SplitViewGroup, displacedTabIDs: [UUID])? {
        guard anchorTabID != newTabID else { return nil }

        let key = spaceID.uuidString
        var spaceGroups = groupsBySpace[key] ?? []
        var displaced: [UUID] = []

        // Case 1: Both tabs are already paired together — update axis / order cleanly.
        if let existingIdx = spaceGroups.firstIndex(where: { $0.contains(anchorTabID) && $0.contains(newTabID) }) {
            var group = spaceGroups[existingIdx]
            group.axis = axis
            let desiredOrder = insertFirst ? [newTabID, anchorTabID] : [anchorTabID, newTabID]
            if group.tabIDs != desiredOrder {
                group.tabIDs = desiredOrder
                group.ratios = SplitViewGroup.normalizeRatios(group.ratios.reversed(), paneCount: desiredOrder.count)
            }
            group.lastFocusedTabID = focusedTabID ?? newTabID
            spaceGroups[existingIdx] = group
            commit(spaceGroups, forKey: key, persist: true)
            return (group, [])
        }

        // Remove `newTabID` from any prior group (dissolving 2-pane group cleanly).
        spaceGroups = removingTab(newTabID, from: spaceGroups)

        // Case 2: Anchor already lives in a group -> replace its companion slot when at maxPanes.
        if let anchorIdx = spaceGroups.firstIndex(where: { $0.contains(anchorTabID) }) {
            var group = spaceGroups[anchorIdx]
            if group.tabIDs.count >= SplitViewGroup.maxPanes {
                for existingID in group.tabIDs where existingID != anchorTabID {
                    displaced.append(existingID)
                }
                let updatedIDs = insertFirst ? [newTabID, anchorTabID] : [anchorTabID, newTabID]
                group.tabIDs = updatedIDs
                group.axis = axis
                group.ratios = SplitViewGroup.normalizeRatios(nil, paneCount: updatedIDs.count)
            } else {
                if insertFirst {
                    group.tabIDs.insert(newTabID, at: 0)
                } else {
                    group.tabIDs.append(newTabID)
                }
                group.axis = axis
                group.ratios = SplitViewGroup.normalizeRatios(nil, paneCount: group.tabIDs.count)
            }
            group.lastFocusedTabID = focusedTabID ?? newTabID
            spaceGroups[anchorIdx] = group
            commit(spaceGroups, forKey: key, persist: true)
            return (group, displaced)
        }

        // Case 3: Fresh split group.
        let orderedIDs = insertFirst ? [newTabID, anchorTabID] : [anchorTabID, newTabID]
        let newGroup = SplitViewGroup(
            spaceID: spaceID,
            tabIDs: orderedIDs,
            axis: axis,
            ratios: nil,
            lastFocusedTabID: focusedTabID ?? newTabID
        )
        spaceGroups.append(newGroup)
        commit(spaceGroups, forKey: key, persist: true)
        return (newGroup, displaced)
    }

    @discardableResult
    func unsplit(tabID: UUID, in spaceID: UUID) -> SplitViewGroup? {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.contains(tabID) })
        else { return nil }

        let removed = spaceGroups[idx]
        if removed.tabIDs.count <= 2 {
            spaceGroups.remove(at: idx)
        } else {
            var updated = removed
            updated.tabIDs.removeAll { $0 == tabID }
            updated.ratios = SplitViewGroup.normalizeRatios(nil, paneCount: updated.tabIDs.count)
            if updated.lastFocusedTabID == tabID {
                updated.lastFocusedTabID = updated.tabIDs.first
            }
            spaceGroups[idx] = updated
        }
        commit(spaceGroups, forKey: key, persist: true)
        return removed
    }

    @discardableResult
    func unsplitGroup(_ groupID: UUID, in spaceID: UUID) -> SplitViewGroup? {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID })
        else { return nil }
        let removed = spaceGroups.remove(at: idx)
        commit(spaceGroups, forKey: key, persist: true)
        return removed
    }

    /// Called when a tab is closed or moved out of its Space.
    @discardableResult
    func removeTab(_ tabID: UUID, in spaceID: UUID) -> SplitViewGroup? {
        unsplit(tabID: tabID, in: spaceID)
    }

    func removeTabFromAllSpaces(_ tabID: UUID) {
        var changed = false
        for (key, groups) in groupsBySpace {
            let next = removingTab(tabID, from: groups)
            if next != groups {
                if next.isEmpty {
                    groupsBySpace.removeValue(forKey: key)
                } else {
                    groupsBySpace[key] = next
                }
                changed = true
            }
        }
        if changed {
            revision &+= 1
            saveToDisk()
        }
    }

    @discardableResult
    func swapPanes(in groupID: UUID, spaceID: UUID) -> SplitViewGroup? {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID })
        else { return nil }

        var group = spaceGroups[idx]
        guard group.tabIDs.count >= 2 else { return nil }
        group.tabIDs.reverse()
        group.ratios = SplitViewGroup.normalizeRatios(Array(group.ratios.reversed()), paneCount: group.tabIDs.count)
        spaceGroups[idx] = group
        commit(spaceGroups, forKey: key, persist: true)
        return group
    }

    @discardableResult
    func toggleAxis(in groupID: UUID, spaceID: UUID) -> SplitViewGroup? {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID })
        else { return nil }

        var group = spaceGroups[idx]
        group.axis = group.axis.toggled
        spaceGroups[idx] = group
        commit(spaceGroups, forKey: key, persist: true)
        return group
    }

    /// Updates split ratios. Pass `persist: false` during live divider dragging to avoid disk I/O
    /// and unnecessary SwiftUI sidebar publishes; pass `persist: true` on drag end or double-click reset.
    func updateRatios(
        _ ratios: [CGFloat],
        for groupID: UUID,
        spaceID: UUID,
        persist: Bool
    ) {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID })
        else { return }

        let normalized = SplitViewGroup.normalizeRatios(ratios, paneCount: spaceGroups[idx].tabIDs.count)
        if spaceGroups[idx].ratios == normalized {
            if persist {
                saveToDisk()
            }
            return
        }
        spaceGroups[idx].ratios = normalized
        if persist {
            commit(spaceGroups, forKey: key, persist: true)
        } else {
            // Live drag mutates in-memory storage directly; AppKit updates frames synchronously.
            groupsBySpace[key] = spaceGroups
        }
    }

    func setLastFocusedTab(_ tabID: UUID, in groupID: UUID, spaceID: UUID) {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID }),
              spaceGroups[idx].contains(tabID),
              spaceGroups[idx].lastFocusedTabID != tabID
        else { return }
        spaceGroups[idx].lastFocusedTabID = tabID
        groupsBySpace[key] = spaceGroups
        // Keep focus preference lightweight; flushed on next structural mutation or persist.
    }

    func pruneMissingTabs(validTabIDs: Set<UUID>, in spaceID: UUID) {
        let key = spaceID.uuidString
        guard let existing = groupsBySpace[key], !existing.isEmpty else { return }

        var cleaned: [SplitViewGroup] = []
        var seenTabs = Set<UUID>()
        for var group in existing {
            let kept = group.tabIDs.filter { validTabIDs.contains($0) && seenTabs.insert($0).inserted }
            guard kept.count >= 2 else { continue }
            if kept.count != group.tabIDs.count {
                group.tabIDs = kept
                group.ratios = SplitViewGroup.normalizeRatios(nil, paneCount: kept.count)
            }
            if let focused = group.lastFocusedTabID, !kept.contains(focused) {
                group.lastFocusedTabID = kept.first
            }
            cleaned.append(group)
        }

        if cleaned != existing {
            commit(cleaned, forKey: key, persist: true)
        }
    }

    func removeSpace(_ spaceID: UUID) {
        let key = spaceID.uuidString
        guard groupsBySpace.removeValue(forKey: key) != nil else { return }
        revision &+= 1
        saveToDisk()
    }

    func flushToDisk() {
        saveToDisk()
    }

    // MARK: - Helpers

    private func removingTab(_ tabID: UUID, from groups: [SplitViewGroup]) -> [SplitViewGroup] {
        var result: [SplitViewGroup] = []
        result.reserveCapacity(groups.count)
        for var group in groups {
            if !group.contains(tabID) {
                result.append(group)
                continue
            }
            group.tabIDs.removeAll { $0 == tabID }
            if group.tabIDs.count >= 2 {
                group.ratios = SplitViewGroup.normalizeRatios(nil, paneCount: group.tabIDs.count)
                if group.lastFocusedTabID == tabID {
                    group.lastFocusedTabID = group.tabIDs.first
                }
                result.append(group)
            }
        }
        return result
    }

    private func commit(_ groups: [SplitViewGroup], forKey key: String, persist: Bool) {
        if groups.isEmpty {
            groupsBySpace.removeValue(forKey: key)
        } else {
            groupsBySpace[key] = groups
        }
        revision &+= 1
        if persist {
            saveToDisk()
        }
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard let fileURL, fileManager.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try JSONDecoder().decode(SplitViewStorePayload.self, from: data)
            groupsBySpace = decoded.groupsBySpace
        } catch {
            groupsBySpace = [:]
        }
    }

    private func saveToDisk() {
        guard persistsToDisk, let fileURL else { return }
        do {
            let dir = fileURL.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: dir.path) {
                try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let payload = SplitViewStorePayload(version: 1, groupsBySpace: groupsBySpace)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal: keep in-memory state responsive.
        }
    }
}
