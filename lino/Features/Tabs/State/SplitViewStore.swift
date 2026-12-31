import CoreGraphics
import Foundation

private struct SplitViewStorePayload: Codable {
    var version: Int = 2
    var groupsBySpace: [String: [SplitViewGroup]] = [:]
}

struct SplitUnsplitResult: Equatable, Sendable {
    let previousGroup: SplitViewGroup
    let remainingGroup: SplitViewGroup?
    let nearestSiblingID: UUID?
}

/// Persists same-Space Split View groups in `Application Support/Lino/SplitViewGroups.json`
/// without altering SwiftData schemas (mirrors `PinnedFolderStore`).
@MainActor
final class SplitViewStore: ObservableObject {
    static let shared = SplitViewStore()

    private let fileURL: URL?
    private let persistsToDisk: Bool
    private let fileManager = FileManager.default
    // Intentionally non-@Published: live divider drags update branch ratios at 60–120 Hz and
    // structural listeners already observe `$revision` (bumped inside `commit`), avoiding per-frame
    // SwiftUI broadcasts during drag.
    private(set) var groupsBySpace: [String: [SplitViewGroup]] = [:]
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

    /// Pairs `anchorTabID` and `newTabID` into a same-Space split group, or adds `newTabID`
    /// by splitting `anchorTabID`'s pane when the group has fewer than `SplitViewGroup.maxPanes` panes.
    ///
    /// - If both tabs already belong to the same 2-pane group, updates its axis and pane order.
    /// - If `anchorTabID` is in a group already at `maxPanes` (4), replaces the nearest companion
    ///   pane non-destructively and returns it in `displacedTabIDs`.
    /// - If `newTabID` previously belonged to another split group in the same Space, detaches it
    ///   cleanly first so every tab belongs to at most one group.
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

        let zone: SplitDropZone = switch (axis, insertFirst) {
        case (.horizontal, true): .leading
        case (.horizontal, false): .trailing
        case (.vertical, true): .top
        case (.vertical, false): .bottom
        }

        let key = spaceID.uuidString
        var spaceGroups = groupsBySpace[key] ?? []
        var displaced: [UUID] = []

        // Case 1: Both tabs are already in the same group.
        if let existingIdx = spaceGroups.firstIndex(where: { $0.contains(anchorTabID) && $0.contains(newTabID) }) {
            var group = spaceGroups[existingIdx]
            if group.paneCount == 2 {
                let desiredOrder = insertFirst ? [newTabID, anchorTabID] : [anchorTabID, newTabID]
                let ratio: CGFloat = (group.tabIDs != desiredOrder)
                    ? (1.0 - group.primaryRatio)
                    : group.primaryRatio
                group.root = .branch(
                    id: UUID(),
                    axis: axis,
                    ratio: SplitNode.clampRatio(ratio, isTwoLeafBranch: true),
                    first: .leaf(tabID: desiredOrder[0]),
                    second: .leaf(tabID: desiredOrder[1])
                )
            } else if let withoutNew = group.root.removing(newTabID),
                      let reinserted = withoutNew.splitting(targetTabID: anchorTabID, with: newTabID, zone: zone)
            {
                group.root = reinserted
            }
            group.lastFocusedTabID = focusedTabID ?? newTabID
            spaceGroups[existingIdx] = group
            commit(spaceGroups, forKey: key, persist: true)
            return (group, [])
        }

        // Detach `newTabID` from any prior group cleanly.
        spaceGroups = removingTab(newTabID, from: spaceGroups)

        // Case 2: Anchor already lives in a group -> split anchor leaf if < maxPanes, else replace companion.
        if let anchorIdx = spaceGroups.firstIndex(where: { $0.contains(anchorTabID) }) {
            var group = spaceGroups[anchorIdx]
            if group.paneCount >= SplitViewGroup.maxPanes {
                if let victimID = group.otherTabID(from: anchorTabID),
                   let replaced = group.root.replacing(targetTabID: victimID, with: newTabID)
                {
                    displaced.append(victimID)
                    group.root = replaced
                }
            } else if let splitRoot = group.root.splitting(targetTabID: anchorTabID, with: newTabID, zone: zone) {
                group.root = splitRoot
            }
            group.lastFocusedTabID = focusedTabID ?? newTabID
            spaceGroups[anchorIdx] = group
            commit(spaceGroups, forKey: key, persist: true)
            return (group, displaced)
        }

        // Case 3: Fresh 2-pane split group.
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

    /// Creates a new multi-pane split group from 2–4 tabs in the same Space using `preset`.
    /// Any member previously belonging to another split group in `spaceID` is detached first.
    @discardableResult
    func createSplit(
        tabIDs: [UUID],
        in spaceID: UUID,
        preset: SplitLayoutPreset,
        focusedTabID: UUID? = nil
    ) -> SplitViewGroup? {
        var uniqueIDs: [UUID] = []
        var seen = Set<UUID>()
        for id in tabIDs where seen.insert(id).inserted {
            uniqueIDs.append(id)
            if uniqueIDs.count == SplitViewGroup.maxPanes { break }
        }
        guard uniqueIDs.count >= 2,
              let root = SplitNode.buildPreset(preset, tabIDs: uniqueIDs)
        else { return nil }

        let key = spaceID.uuidString
        var spaceGroups = groupsBySpace[key] ?? []
        for id in uniqueIDs {
            spaceGroups = removingTab(id, from: spaceGroups)
        }
        let resolvedFocus = focusedTabID.flatMap { uniqueIDs.contains($0) ? $0 : nil } ?? uniqueIDs[0]
        let group = SplitViewGroup(
            spaceID: spaceID,
            root: root,
            lastFocusedTabID: resolvedFocus
        )
        spaceGroups.append(group)
        commit(spaceGroups, forKey: key, persist: true)
        return group
    }

    /// Unified handler for all drag-and-drop targets (single-pane edges, per-pane 4 edges,
    /// per-pane center swap/replace, and outer root edges).
    @discardableResult
    func applyDrop(
        draggedTabID: UUID,
        target: SplitDropTarget,
        activeGroupID: UUID?,
        activeTabID: UUID,
        in spaceID: UUID
    ) -> (group: SplitViewGroup, displacedTabIDs: [UUID])? {
        let key = spaceID.uuidString
        var spaceGroups = groupsBySpace[key] ?? []

        // Existing active split group path
        if let activeGroupID,
           let groupIdx = spaceGroups.firstIndex(where: { $0.id == activeGroupID })
        {
            var group = spaceGroups[groupIdx]
            let isInternalDrag = group.contains(draggedTabID)

            switch target {
            case let .paneCenter(targetTabID):
                guard targetTabID != draggedTabID, group.contains(targetTabID) else { return nil }
                if isInternalDrag {
                    guard let swapped = group.root.swapping(draggedTabID, targetTabID) else { return nil }
                    group.root = swapped
                    group.lastFocusedTabID = draggedTabID
                    spaceGroups[groupIdx] = group
                    commit(spaceGroups, forKey: key, persist: true)
                    return (group, [])
                } else {
                    spaceGroups = removingTab(draggedTabID, from: spaceGroups)
                    guard let refreshedIdx = spaceGroups.firstIndex(where: { $0.id == activeGroupID }) else { return nil }
                    var refreshed = spaceGroups[refreshedIdx]
                    guard let replaced = refreshed.root.replacing(targetTabID: targetTabID, with: draggedTabID) else {
                        return nil
                    }
                    refreshed.root = replaced
                    refreshed.lastFocusedTabID = draggedTabID
                    spaceGroups[refreshedIdx] = refreshed
                    commit(spaceGroups, forKey: key, persist: true)
                    return (refreshed, [targetTabID])
                }

            case let .paneEdge(targetTabID, zone):
                guard targetTabID != draggedTabID, group.contains(targetTabID) else { return nil }
                if isInternalDrag {
                    guard let stripped = group.root.removing(draggedTabID),
                          let reinserted = stripped.splitting(targetTabID: targetTabID, with: draggedTabID, zone: zone)
                    else { return nil }
                    group.root = reinserted
                    group.lastFocusedTabID = draggedTabID
                    spaceGroups[groupIdx] = group
                    commit(spaceGroups, forKey: key, persist: true)
                    return (group, [])
                } else {
                    guard group.paneCount < SplitViewGroup.maxPanes else { return nil }
                    spaceGroups = removingTab(draggedTabID, from: spaceGroups)
                    guard let refreshedIdx = spaceGroups.firstIndex(where: { $0.id == activeGroupID }) else { return nil }
                    var refreshed = spaceGroups[refreshedIdx]
                    guard let splitRoot = refreshed.root.splitting(targetTabID: targetTabID, with: draggedTabID, zone: zone) else {
                        return nil
                    }
                    refreshed.root = splitRoot
                    refreshed.lastFocusedTabID = draggedTabID
                    spaceGroups[refreshedIdx] = refreshed
                    commit(spaceGroups, forKey: key, persist: true)
                    return (refreshed, [])
                }

            case let .rootEdge(zone):
                if isInternalDrag {
                    guard let stripped = group.root.removing(draggedTabID) else { return nil }
                    group.root = stripped.splittingRoot(with: draggedTabID, zone: zone)
                    group.lastFocusedTabID = draggedTabID
                    spaceGroups[groupIdx] = group
                    commit(spaceGroups, forKey: key, persist: true)
                    return (group, [])
                } else {
                    guard group.paneCount < SplitViewGroup.maxPanes else { return nil }
                    spaceGroups = removingTab(draggedTabID, from: spaceGroups)
                    guard let refreshedIdx = spaceGroups.firstIndex(where: { $0.id == activeGroupID }) else { return nil }
                    var refreshed = spaceGroups[refreshedIdx]
                    refreshed.root = refreshed.root.splittingRoot(with: draggedTabID, zone: zone)
                    refreshed.lastFocusedTabID = draggedTabID
                    spaceGroups[refreshedIdx] = refreshed
                    commit(spaceGroups, forKey: key, persist: true)
                    return (refreshed, [])
                }
            }
        }

        // Single-pane active tab -> fresh 2-pane split
        guard draggedTabID != activeTabID else { return nil }
        let zone: SplitDropZone
        switch target {
        case let .paneEdge(_, z), let .rootEdge(z):
            zone = z
        case .paneCenter:
            zone = .trailing
        }
        return createOrUpdateSplit(
            anchorTabID: activeTabID,
            newTabID: draggedTabID,
            in: spaceID,
            axis: zone.axis,
            insertFirst: zone.insertFirst,
            focusedTabID: draggedTabID
        )
    }

    @discardableResult
    func unsplitDetailed(tabID: UUID, in spaceID: UUID) -> SplitUnsplitResult? {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.contains(tabID) })
        else { return nil }

        let previous = spaceGroups[idx]
        let siblingID = previous.otherTabID(from: tabID)

        if previous.paneCount <= 2 {
            spaceGroups.remove(at: idx)
            commit(spaceGroups, forKey: key, persist: true)
            return SplitUnsplitResult(previousGroup: previous, remainingGroup: nil, nearestSiblingID: siblingID)
        }

        guard let nextRoot = previous.root.removing(tabID), nextRoot.paneCount >= 2 else {
            spaceGroups.remove(at: idx)
            commit(spaceGroups, forKey: key, persist: true)
            return SplitUnsplitResult(previousGroup: previous, remainingGroup: nil, nearestSiblingID: siblingID)
        }

        var updated = previous
        updated.root = nextRoot
        if updated.lastFocusedTabID == tabID {
            updated.lastFocusedTabID = siblingID ?? nextRoot.firstLeafID
        }
        spaceGroups[idx] = updated
        commit(spaceGroups, forKey: key, persist: true)
        return SplitUnsplitResult(previousGroup: previous, remainingGroup: updated, nearestSiblingID: siblingID)
    }

    @discardableResult
    func unsplit(tabID: UUID, in spaceID: UUID) -> SplitViewGroup? {
        unsplitDetailed(tabID: tabID, in: spaceID)?.previousGroup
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
        guard group.paneCount >= 2 else { return nil }
        group.root = group.root.swappingOrRotatingPanes()
        spaceGroups[idx] = group
        commit(spaceGroups, forKey: key, persist: true)
        return group
    }

    @discardableResult
    func applyPreset(_ preset: SplitLayoutPreset, in groupID: UUID, spaceID: UUID) -> SplitViewGroup? {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID })
        else { return nil }

        var group = spaceGroups[idx]
        guard let nextRoot = SplitNode.buildPreset(preset, tabIDs: group.tabIDs) else { return nil }
        group.root = nextRoot
        spaceGroups[idx] = group
        commit(spaceGroups, forKey: key, persist: true)
        return group
    }

    @discardableResult
    func toggleAxis(in groupID: UUID, spaceID: UUID) -> SplitViewGroup? {
        cycleLayoutPreset(in: groupID, spaceID: spaceID)
    }

    @discardableResult
    func cycleLayoutPreset(in groupID: UUID, spaceID: UUID) -> SplitViewGroup? {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID })
        else { return nil }

        let group = spaceGroups[idx]
        let nextPreset: SplitLayoutPreset
        if group.paneCount <= 2 {
            nextPreset = (group.axis == .horizontal) ? .vertical : .horizontal
            var updated = group
            if case let .branch(branchID, _, ratio, first, second) = updated.root {
                updated.root = .branch(
                    id: branchID,
                    axis: nextPreset == .horizontal ? .horizontal : .vertical,
                    ratio: ratio,
                    first: first,
                    second: second
                )
            }
            spaceGroups[idx] = updated
            commit(spaceGroups, forKey: key, persist: true)
            return updated
        } else if group.paneCount == 3 {
            switch group.detectedPreset {
            case .horizontal: nextPreset = .vertical
            case .vertical: nextPreset = .grid
            case .grid: nextPreset = .horizontal
            }
        } else {
            switch group.detectedPreset {
            case .grid: nextPreset = .horizontal
            case .horizontal: nextPreset = .vertical
            case .vertical: nextPreset = .grid
            }
        }
        return applyPreset(nextPreset, in: groupID, spaceID: spaceID)
    }

    func updateBranchRatio(
        _ ratio: CGFloat,
        branchID: UUID,
        for groupID: UUID,
        spaceID: UUID,
        persist: Bool
    ) {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID })
        else { return }

        let updatedRoot = spaceGroups[idx].root.updatingRatio(ratio, forBranchID: branchID)
        if spaceGroups[idx].root == updatedRoot {
            if persist { saveToDisk() }
            return
        }
        spaceGroups[idx].root = updatedRoot
        if persist {
            commit(spaceGroups, forKey: key, persist: true)
        } else {
            groupsBySpace[key] = spaceGroups
        }
    }

    @discardableResult
    func equalizeBranch(_ branchID: UUID, in groupID: UUID, spaceID: UUID) -> SplitViewGroup? {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID })
        else { return nil }

        spaceGroups[idx].root = spaceGroups[idx].root.equalizingBranch(branchID)
        commit(spaceGroups, forKey: key, persist: true)
        return spaceGroups[idx]
    }

    @discardableResult
    func equalizeAllBranches(in groupID: UUID, spaceID: UUID) -> SplitViewGroup? {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID })
        else { return nil }

        spaceGroups[idx].root = spaceGroups[idx].root.equalizingAllBranches()
        commit(spaceGroups, forKey: key, persist: true)
        return spaceGroups[idx]
    }

    /// Updates root split ratios (backward-compatible helper for 2-pane splits).
    func updateRatios(
        _ ratios: [CGFloat],
        for groupID: UUID,
        spaceID: UUID,
        persist: Bool
    ) {
        let key = spaceID.uuidString
        guard var spaceGroups = groupsBySpace[key],
              let idx = spaceGroups.firstIndex(where: { $0.id == groupID }),
              case let .branch(rootBranchID, _, _, _, _) = spaceGroups[idx].root
        else { return }

        let normalized = SplitViewGroup.normalizeRatios(ratios, paneCount: 2)
        let targetRatio = normalized.first ?? 0.5
        updateBranchRatio(targetRatio, branchID: rootBranchID, for: groupID, spaceID: spaceID, persist: persist)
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
    }

    func pruneMissingTabs(validTabIDs: Set<UUID>, in spaceID: UUID) {
        let key = spaceID.uuidString
        guard let existing = groupsBySpace[key], !existing.isEmpty else { return }

        var cleaned: [SplitViewGroup] = []
        var seenTabs = Set<UUID>()
        for var group in existing {
            var currentRoot: SplitNode? = group.root
            for leafID in group.tabIDs {
                if !validTabIDs.contains(leafID) || !seenTabs.insert(leafID).inserted {
                    currentRoot = currentRoot?.removing(leafID)
                }
            }
            guard let survivingRoot = currentRoot, survivingRoot.paneCount >= 2 else { continue }
            group.root = survivingRoot
            if let focused = group.lastFocusedTabID, !survivingRoot.contains(focused) {
                group.lastFocusedTabID = survivingRoot.firstLeafID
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
            if let nextRoot = group.root.removing(tabID), nextRoot.paneCount >= 2 {
                group.root = nextRoot
                if group.lastFocusedTabID == tabID {
                    group.lastFocusedTabID = nextRoot.firstLeafID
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
            let payload = SplitViewStorePayload(version: 2, groupsBySpace: groupsBySpace)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal: keep in-memory state responsive.
        }
    }
}
