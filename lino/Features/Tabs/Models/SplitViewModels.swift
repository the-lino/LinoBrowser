import AppKit
import CoreGraphics
import Foundation

enum SplitViewAxis: String, Codable, Equatable, Sendable {
    case horizontal // side-by-side (left | right)
    case vertical   // stacked (top / bottom)

    var toggled: SplitViewAxis {
        self == .horizontal ? .vertical : .horizontal
    }
}

enum SplitDropZone: Equatable, Sendable {
    case leading
    case trailing
    case top
    case bottom

    var axis: SplitViewAxis {
        switch self {
        case .leading, .trailing:
            return .horizontal
        case .top, .bottom:
            return .vertical
        }
    }

    var insertFirst: Bool {
        switch self {
        case .leading, .top:
            return true
        case .trailing, .bottom:
            return false
        }
    }
}

enum SplitLayoutPreset: String, Codable, Equatable, Sendable {
    case horizontal
    case vertical
    case grid
}

enum SplitDropTarget: Equatable, Sendable {
    case paneEdge(tabID: UUID, zone: SplitDropZone)
    case paneCenter(tabID: UUID)
    case rootEdge(zone: SplitDropZone)
}

/// Recursive binary split tree supporting 2–4 panes with arbitrary nested splits
/// (e.g., 1+2 mixed layouts, 2×2 grids, 3–4 columns/rows) and independent branch ratios.
indirect enum SplitNode: Codable, Equatable, Sendable {
    case leaf(tabID: UUID)
    case branch(id: UUID, axis: SplitViewAxis, ratio: CGFloat, first: SplitNode, second: SplitNode)

    static let minBranchRatio: CGFloat = 0.15
    static let maxBranchRatio: CGFloat = 0.85

    static func clampRatio(_ raw: CGFloat, isTwoLeafBranch: Bool) -> CGFloat {
        let lower = isTwoLeafBranch ? SplitViewGroup.minPrimaryRatio : minBranchRatio
        let upper = isTwoLeafBranch ? SplitViewGroup.maxPrimaryRatio : maxBranchRatio
        let safe = raw.isFinite ? raw : 0.5
        return min(max(safe, lower), upper)
    }

    var paneCount: Int {
        switch self {
        case .leaf:
            return 1
        case let .branch(_, _, _, first, second):
            return first.paneCount + second.paneCount
        }
    }

    var leafTabIDs: [UUID] {
        switch self {
        case let .leaf(tabID):
            return [tabID]
        case let .branch(_, _, _, first, second):
            return first.leafTabIDs + second.leafTabIDs
        }
    }

    var firstLeafID: UUID {
        switch self {
        case let .leaf(tabID):
            return tabID
        case let .branch(_, _, _, first, _):
            return first.firstLeafID
        }
    }

    var lastLeafID: UUID {
        switch self {
        case let .leaf(tabID):
            return tabID
        case let .branch(_, _, _, _, second):
            return second.lastLeafID
        }
    }

    var rootAxis: SplitViewAxis {
        switch self {
        case .leaf:
            return .horizontal
        case let .branch(_, axis, _, _, _):
            return axis
        }
    }

    var rootRatio: CGFloat {
        switch self {
        case .leaf:
            return 1.0
        case let .branch(_, _, ratio, _, _):
            return ratio
        }
    }

    var detectedPreset: SplitLayoutPreset {
        let axes = allBranchAxes
        if axes.count == 1, let only = axes.first {
            return only == .horizontal ? .horizontal : .vertical
        }
        return .grid
    }

    private var allBranchAxes: Set<SplitViewAxis> {
        switch self {
        case .leaf:
            return []
        case let .branch(_, axis, _, first, second):
            return Set([axis]).union(first.allBranchAxes).union(second.allBranchAxes)
        }
    }

    func contains(_ tabID: UUID) -> Bool {
        switch self {
        case let .leaf(id):
            return id == tabID
        case let .branch(_, _, _, first, second):
            return first.contains(tabID) || second.contains(tabID)
        }
    }

    func containsBranch(_ branchID: UUID) -> Bool {
        switch self {
        case .leaf:
            return false
        case let .branch(id, _, _, first, second):
            return id == branchID || first.containsBranch(branchID) || second.containsBranch(branchID)
        }
    }

    func branchRatio(for branchID: UUID) -> CGFloat? {
        switch self {
        case .leaf:
            return nil
        case let .branch(id, _, ratio, first, second):
            if id == branchID { return ratio }
            return first.branchRatio(for: branchID) ?? second.branchRatio(for: branchID)
        }
    }

    /// Counts maximum consecutive panes along `axis` inside this subtree (used for adaptive min-size clamping).
    func maxSpanCount(along axis: SplitViewAxis) -> Int {
        switch self {
        case .leaf:
            return 1
        case let .branch(_, branchAxis, _, first, second):
            if branchAxis == axis {
                return first.maxSpanCount(along: axis) + second.maxSpanCount(along: axis)
            }
            return max(first.maxSpanCount(along: axis), second.maxSpanCount(along: axis))
        }
    }

    static func buildPreset(_ preset: SplitLayoutPreset, tabIDs: [UUID]) -> SplitNode? {
        guard !tabIDs.isEmpty else { return nil }
        let leaves = tabIDs.map { SplitNode.leaf(tabID: $0) }
        if leaves.count == 1 { return leaves[0] }

        switch preset {
        case .horizontal:
            return buildBalancedChain(axis: .horizontal, nodes: leaves)
        case .vertical:
            return buildBalancedChain(axis: .vertical, nodes: leaves)
        case .grid:
            switch leaves.count {
            case 2:
                return .branch(id: UUID(), axis: .horizontal, ratio: 0.5, first: leaves[0], second: leaves[1])
            case 3:
                // 1 primary on left + 2 stacked on right (reading order: 0, 1, 2)
                let rightStack = SplitNode.branch(
                    id: UUID(),
                    axis: .vertical,
                    ratio: 0.5,
                    first: leaves[1],
                    second: leaves[2]
                )
                return .branch(id: UUID(), axis: .horizontal, ratio: 0.5, first: leaves[0], second: rightStack)
            default:
                // 2x2 grid: Top row [0 | 1], Bottom row [2 | 3] (reading order: TL, TR, BL, BR)
                let topRow = SplitNode.branch(
                    id: UUID(),
                    axis: .horizontal,
                    ratio: 0.5,
                    first: leaves[0],
                    second: leaves[1]
                )
                let bottomRow = SplitNode.branch(
                    id: UUID(),
                    axis: .horizontal,
                    ratio: 0.5,
                    first: leaves[2],
                    second: leaves[3]
                )
                return .branch(id: UUID(), axis: .vertical, ratio: 0.5, first: topRow, second: bottomRow)
            }
        }
    }

    static func buildBalancedChain(
        axis: SplitViewAxis,
        nodes: [SplitNode],
        reusingBranchIDs branchIDs: [UUID] = []
    ) -> SplitNode {
        precondition(!nodes.isEmpty)
        if nodes.count == 1 { return nodes[0] }
        let ratio = 1.0 / CGFloat(nodes.count)
        let id = branchIDs.first ?? UUID()
        let restIDs = branchIDs.isEmpty ? [] : Array(branchIDs.dropFirst())
        let second = buildBalancedChain(axis: axis, nodes: Array(nodes.dropFirst()), reusingBranchIDs: restIDs)
        return .branch(id: id, axis: axis, ratio: ratio, first: nodes[0], second: second)
    }

    private func collectSameAxisChain(axis targetAxis: SplitViewAxis) -> (nodes: [SplitNode], branchIDs: [UUID]) {
        switch self {
        case .leaf:
            return ([self], [])
        case let .branch(id, axis, _, first, second):
            guard axis == targetAxis else { return ([self], []) }
            let left = first.collectSameAxisChain(axis: targetAxis)
            let right = second.collectSameAxisChain(axis: targetAxis)
            return (left.nodes + right.nodes, [id] + left.branchIDs + right.branchIDs)
        }
    }

    /// Splits the leaf `targetTabID` along `zone` with `newTabID`.
    /// When the new split extends an immediate same-axis linear chain (e.g., adding a 3rd column),
    /// rebalances that chain to equal shares so panes stay evenly proportioned.
    func splitting(targetTabID: UUID, with newTabID: UUID, zone: SplitDropZone) -> SplitNode? {
        guard contains(targetTabID) else { return nil }
        let raw = splittingLeafRaw(targetTabID: targetTabID, with: newTabID, zone: zone)
        return raw.equalizingSameAxisChainContaining(leafID: newTabID, axis: zone.axis)
    }

    private func splittingLeafRaw(targetTabID: UUID, with newTabID: UUID, zone: SplitDropZone) -> SplitNode {
        switch self {
        case let .leaf(id):
            guard id == targetTabID else { return self }
            let existingLeaf = SplitNode.leaf(tabID: id)
            let newLeaf = SplitNode.leaf(tabID: newTabID)
            let first = zone.insertFirst ? newLeaf : existingLeaf
            let second = zone.insertFirst ? existingLeaf : newLeaf
            return .branch(id: UUID(), axis: zone.axis, ratio: 0.5, first: first, second: second)
        case let .branch(id, axis, ratio, first, second):
            if first.contains(targetTabID) {
                return .branch(
                    id: id,
                    axis: axis,
                    ratio: ratio,
                    first: first.splittingLeafRaw(targetTabID: targetTabID, with: newTabID, zone: zone),
                    second: second
                )
            }
            if second.contains(targetTabID) {
                return .branch(
                    id: id,
                    axis: axis,
                    ratio: ratio,
                    first: first,
                    second: second.splittingLeafRaw(targetTabID: targetTabID, with: newTabID, zone: zone)
                )
            }
            return self
        }
    }

    private func equalizingSameAxisChainContaining(leafID: UUID, axis targetAxis: SplitViewAxis) -> SplitNode {
        switch self {
        case .leaf:
            return self
        case let .branch(id, axis, ratio, first, second):
            guard contains(leafID) else { return self }
            if axis == targetAxis {
                let chain = collectSameAxisChain(axis: targetAxis)
                if chain.nodes.count >= 3 {
                    return Self.buildBalancedChain(axis: targetAxis, nodes: chain.nodes, reusingBranchIDs: chain.branchIDs)
                }
                return self
            }
            return .branch(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.equalizingSameAxisChainContaining(leafID: leafID, axis: targetAxis),
                second: second.equalizingSameAxisChainContaining(leafID: leafID, axis: targetAxis)
            )
        }
    }

    /// Wraps the root tree along an outer edge (`zone`). If the root is already a same-axis
    /// linear chain, rebalances the chain evenly; otherwise gives the new strip a clean 50% share.
    func splittingRoot(with newTabID: UUID, zone: SplitDropZone) -> SplitNode {
        let newLeaf = SplitNode.leaf(tabID: newTabID)
        let first = zone.insertFirst ? newLeaf : self
        let second = zone.insertFirst ? self : newLeaf
        let wrapped = SplitNode.branch(id: UUID(), axis: zone.axis, ratio: 0.5, first: first, second: second)
        let chain = wrapped.collectSameAxisChain(axis: zone.axis)
        if chain.nodes.count >= 3 {
            return Self.buildBalancedChain(axis: zone.axis, nodes: chain.nodes, reusingBranchIDs: chain.branchIDs)
        }
        return wrapped
    }

    func replacing(targetTabID: UUID, with newTabID: UUID) -> SplitNode? {
        guard contains(targetTabID) else { return nil }
        switch self {
        case let .leaf(id):
            return id == targetTabID ? .leaf(tabID: newTabID) : self
        case let .branch(id, axis, ratio, first, second):
            return .branch(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.replacing(targetTabID: targetTabID, with: newTabID) ?? first,
                second: second.replacing(targetTabID: targetTabID, with: newTabID) ?? second
            )
        }
    }

    func swapping(_ tabA: UUID, _ tabB: UUID) -> SplitNode? {
        guard tabA != tabB, contains(tabA), contains(tabB) else { return nil }
        return swappingUnchecked(tabA, tabB)
    }

    private func swappingUnchecked(_ tabA: UUID, _ tabB: UUID) -> SplitNode {
        switch self {
        case let .leaf(id):
            if id == tabA { return .leaf(tabID: tabB) }
            if id == tabB { return .leaf(tabID: tabA) }
            return self
        case let .branch(id, axis, ratio, first, second):
            return .branch(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.swappingUnchecked(tabA, tabB),
                second: second.swappingUnchecked(tabA, tabB)
            )
        }
    }

    func removing(_ tabID: UUID) -> SplitNode? {
        switch self {
        case let .leaf(id):
            return id == tabID ? nil : self
        case let .branch(id, axis, ratio, first, second):
            let nextFirst = first.contains(tabID) ? first.removing(tabID) : first
            let nextSecond = second.contains(tabID) ? second.removing(tabID) : second
            switch (nextFirst, nextSecond) {
            case (nil, nil):
                return nil
            case let (surviving?, nil):
                return surviving
            case let (nil, surviving?):
                return surviving
            case let (f?, s?):
                return .branch(id: id, axis: axis, ratio: ratio, first: f, second: s)
            }
        }
    }

    /// Finds the closest surviving leaf inside the sibling subtree of `tabID`.
    func nearestSibling(of tabID: UUID) -> UUID? {
        switch self {
        case .leaf:
            return nil
        case let .branch(_, _, _, first, second):
            if first.contains(tabID) {
                if let inner = first.nearestSibling(of: tabID) {
                    return inner
                }
                return second.firstLeafID
            }
            if second.contains(tabID) {
                if let inner = second.nearestSibling(of: tabID) {
                    return inner
                }
                return first.lastLeafID
            }
            return nil
        }
    }

    func updatingRatio(_ ratio: CGFloat, forBranchID targetBranchID: UUID) -> SplitNode {
        switch self {
        case .leaf:
            return self
        case let .branch(id, axis, currentRatio, first, second):
            if id == targetBranchID {
                let isTwoLeaf = (first.paneCount == 1 && second.paneCount == 1)
                return .branch(
                    id: id,
                    axis: axis,
                    ratio: Self.clampRatio(ratio, isTwoLeafBranch: isTwoLeaf),
                    first: first,
                    second: second
                )
            }
            return .branch(
                id: id,
                axis: axis,
                ratio: currentRatio,
                first: first.updatingRatio(ratio, forBranchID: targetBranchID),
                second: second.updatingRatio(ratio, forBranchID: targetBranchID)
            )
        }
    }

    /// Equalizes the branch `targetBranchID`. If it belongs to a contiguous same-axis chain
    /// (e.g., 3 or 4 columns), equalizes the entire chain to 1/N shares; otherwise resets to 0.5.
    func equalizingBranch(_ targetBranchID: UUID) -> SplitNode {
        switch self {
        case .leaf:
            return self
        case let .branch(id, axis, ratio, first, second):
            guard containsBranch(targetBranchID) else { return self }
            let chain = collectSameAxisChain(axis: axis)
            if chain.branchIDs.contains(targetBranchID) {
                return Self.buildBalancedChain(axis: axis, nodes: chain.nodes, reusingBranchIDs: chain.branchIDs)
            }
            return .branch(
                id: id,
                axis: axis,
                ratio: ratio,
                first: first.equalizingBranch(targetBranchID),
                second: second.equalizingBranch(targetBranchID)
            )
        }
    }

    func equalizingAllBranches() -> SplitNode {
        switch self {
        case .leaf:
            return self
        case let .branch(_, axis, _, _, _):
            let chain = collectSameAxisChain(axis: axis)
            let equalizedChildren = chain.nodes.map { $0.equalizingAllBranches() }
            return Self.buildBalancedChain(axis: axis, nodes: equalizedChildren, reusingBranchIDs: chain.branchIDs)
        }
    }

    /// For 2 panes: reverses order AND ratio (`1 - ratio`).
    /// For 3–4 panes: rotates leaves cyclically by 1 slot while preserving tree geometry & ratios.
    func swappingOrRotatingPanes() -> SplitNode {
        let ids = leafTabIDs
        guard ids.count >= 2 else { return self }
        if ids.count == 2, case let .branch(id, axis, ratio, first, second) = self {
            return .branch(
                id: id,
                axis: axis,
                ratio: Self.clampRatio(1.0 - ratio, isTwoLeafBranch: true),
                first: second,
                second: first
            )
        }
        var rotated = ids
        let last = rotated.removeLast()
        rotated.insert(last, at: 0)
        var cursor = 0
        return replacingLeavesInOrder(with: rotated, cursor: &cursor)
    }

    private func replacingLeavesInOrder(with ids: [UUID], cursor: inout Int) -> SplitNode {
        switch self {
        case .leaf:
            let replacement = cursor < ids.count ? ids[cursor] : firstLeafID
            cursor += 1
            return .leaf(tabID: replacement)
        case let .branch(id, axis, ratio, first, second):
            let nextFirst = first.replacingLeavesInOrder(with: ids, cursor: &cursor)
            let nextSecond = second.replacingLeavesInOrder(with: ids, cursor: &cursor)
            return .branch(id: id, axis: axis, ratio: ratio, first: nextFirst, second: nextSecond)
        }
    }
}

struct SplitViewGroup: Codable, Identifiable, Equatable, Sendable {
    static let maxPanes = 4
    static let minPrimaryRatio: CGFloat = 0.2
    static let maxPrimaryRatio: CGFloat = 0.8

    let id: UUID
    let spaceID: UUID
    var root: SplitNode
    var createdAt: Date
    var lastFocusedTabID: UUID?

    private enum CodingKeys: String, CodingKey {
        case id
        case spaceID
        case root
        case createdAt
        case lastFocusedTabID
        // Legacy v1 keys for seamless migration
        case tabIDs
        case axis
        case ratios
    }

    init(
        id: UUID = UUID(),
        spaceID: UUID,
        root: SplitNode,
        createdAt: Date = Date(),
        lastFocusedTabID: UUID? = nil
    ) {
        self.id = id
        self.spaceID = spaceID
        self.root = root
        self.createdAt = createdAt
        self.lastFocusedTabID = lastFocusedTabID
    }

    init(
        id: UUID = UUID(),
        spaceID: UUID,
        tabIDs: [UUID],
        axis: SplitViewAxis = .horizontal,
        ratios: [CGFloat]? = nil,
        createdAt: Date = Date(),
        lastFocusedTabID: UUID? = nil
    ) {
        let clampedIDs = Array(tabIDs.prefix(Self.maxPanes))
        let builtRoot: SplitNode
        if clampedIDs.count == 2 {
            let normalized = Self.normalizeRatios(ratios, paneCount: 2)
            builtRoot = .branch(
                id: UUID(),
                axis: axis,
                ratio: normalized.first ?? 0.5,
                first: .leaf(tabID: clampedIDs[0]),
                second: .leaf(tabID: clampedIDs[1])
            )
        } else if let presetNode = SplitNode.buildPreset(axis == .horizontal ? .horizontal : .vertical, tabIDs: clampedIDs) {
            builtRoot = presetNode
        } else {
            builtRoot = .leaf(tabID: clampedIDs.first ?? UUID())
        }

        self.id = id
        self.spaceID = spaceID
        self.root = builtRoot
        self.createdAt = createdAt
        self.lastFocusedTabID = lastFocusedTabID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        spaceID = try container.decode(UUID.self, forKey: .spaceID)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastFocusedTabID = try container.decodeIfPresent(UUID.self, forKey: .lastFocusedTabID)

        if let decodedRoot = try container.decodeIfPresent(SplitNode.self, forKey: .root) {
            root = decodedRoot
        } else {
            let legacyTabIDs = try container.decode([UUID].self, forKey: .tabIDs)
            let legacyAxis = try container.decodeIfPresent(SplitViewAxis.self, forKey: .axis) ?? .horizontal
            let legacyRatios = try container.decodeIfPresent([CGFloat].self, forKey: .ratios)
            let clampedIDs = Array(legacyTabIDs.prefix(Self.maxPanes))
            if clampedIDs.count == 2 {
                let normalized = Self.normalizeRatios(legacyRatios, paneCount: 2)
                root = .branch(
                    id: UUID(),
                    axis: legacyAxis,
                    ratio: normalized.first ?? 0.5,
                    first: .leaf(tabID: clampedIDs[0]),
                    second: .leaf(tabID: clampedIDs[1])
                )
            } else if let built = SplitNode.buildPreset(legacyAxis == .horizontal ? .horizontal : .vertical, tabIDs: clampedIDs) {
                root = built
            } else {
                root = .leaf(tabID: clampedIDs.first ?? UUID())
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(spaceID, forKey: .spaceID)
        try container.encode(root, forKey: .root)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(lastFocusedTabID, forKey: .lastFocusedTabID)
    }

    var tabIDs: [UUID] {
        root.leafTabIDs
    }

    var paneCount: Int {
        root.paneCount
    }

    var axis: SplitViewAxis {
        root.rootAxis
    }

    var detectedPreset: SplitLayoutPreset {
        root.detectedPreset
    }

    var primaryRatio: CGFloat {
        root.rootRatio
    }

    var ratios: [CGFloat] {
        if paneCount == 2 {
            return [primaryRatio, 1.0 - primaryRatio]
        }
        return Self.normalizeRatios(nil, paneCount: paneCount)
    }

    func contains(_ tabID: UUID) -> Bool {
        root.contains(tabID)
    }

    func index(of tabID: UUID) -> Int? {
        tabIDs.firstIndex(of: tabID)
    }

    func otherTabID(from tabID: UUID) -> UUID? {
        root.nearestSibling(of: tabID) ?? tabIDs.first { $0 != tabID }
    }

    func adjacentTabID(from tabID: UUID) -> UUID? {
        let ids = tabIDs
        guard let idx = ids.firstIndex(of: tabID), ids.count > 1 else { return nil }
        return ids[(idx + 1) % ids.count]
    }

    static func normalizeRatios(_ raw: [CGFloat]?, paneCount: Int) -> [CGFloat] {
        guard paneCount > 0 else { return [] }
        if paneCount == 1 { return [1.0] }

        if paneCount == 2 {
            let candidate: CGFloat
            if let raw, raw.count == 2 {
                let sum = raw[0] + raw[1]
                candidate = (sum.isFinite && sum > 0) ? (raw[0] / sum) : 0.5
            } else {
                candidate = 0.5
            }
            let clamped = min(max(candidate, minPrimaryRatio), maxPrimaryRatio)
            return [clamped, 1.0 - clamped]
        }

        if let raw, raw.count == paneCount {
            let positive = raw.map { max(0.1, $0.isFinite ? $0 : (1.0 / CGFloat(paneCount))) }
            let sum = positive.reduce(0, +)
            if sum > 0 {
                return positive.map { $0 / sum }
            }
        }
        let equal = 1.0 / CGFloat(paneCount)
        return Array(repeating: equal, count: paneCount)
    }
}

/// Lightweight in-memory coordinator for active sidebar tab drags so the content-area
/// split drop overlay becomes active synchronously BEFORE AppKit starts `NSDraggingSession`
/// (zero `NSPasteboard` IPC on routine mouse movement or scrolling, and immune to premature
/// `NSItemProvider.deinit` firing while the user is still holding the mouse button).
@MainActor
final class SplitTabDragSession: ObservableObject {
    static let shared = SplitTabDragSession()
    static let dragPasteboardTypeIdentifier = "com.linobrowser.tab-drag"
    static let dragPasteboardType = NSPasteboard.PasteboardType(dragPasteboardTypeIdentifier)

    @Published private(set) var activeTabID: UUID?
    @Published private(set) var activeSpaceID: UUID?
    private(set) var sessionID: UUID?

    private var listeners: [UUID: () -> Void] = [:]
    private var localMouseUpMonitor: Any?
    private var globalMouseUpMonitor: Any?

    var isActive: Bool {
        activeTabID != nil
    }

    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        listeners[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }

    @discardableResult
    func begin(tabID: UUID, spaceID: UUID) -> UUID {
        let token = UUID()
        sessionID = token
        activeTabID = tabID
        activeSpaceID = spaceID
        installMouseUpCleanupMonitorIfNeeded()
        notifyListenersSynchronously()
        return token
    }

    /// Ends the session only if `token` still matches the active drag and the mouse button
    /// is no longer held (AppKit/SwiftUI often deallocates `NSItemProvider` mid-drag after
    /// copying its data onto the drag pasteboard).
    func endIfIdle(sessionID token: UUID) {
        guard self.sessionID == token else { return }
        guard NSEvent.pressedMouseButtons == 0 else { return }
        end()
    }

    func end() {
        removeMouseUpMonitor()
        guard activeTabID != nil || activeSpaceID != nil || sessionID != nil else { return }
        sessionID = nil
        activeTabID = nil
        activeSpaceID = nil
        notifyListenersSynchronously()
    }

    private func notifyListenersSynchronously() {
        for handler in listeners.values {
            handler()
        }
    }

    private func installMouseUpCleanupMonitorIfNeeded() {
        if localMouseUpMonitor == nil {
            localMouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyDown]) { [weak self] event in
                guard let self else { return event }
                if event.type == .keyDown, event.keyCode != 53 { // Escape only
                    return event
                }
                // Defer one tick so `performDragOperation` runs first on drop.
                DispatchQueue.main.async {
                    if NSEvent.pressedMouseButtons == 0 {
                        self.end()
                    }
                }
                return event
            }
        }
        if globalMouseUpMonitor == nil {
            globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, NSEvent.pressedMouseButtons == 0 else { return }
                    self.end()
                }
            }
        }
    }

    private func removeMouseUpMonitor() {
        if let localMouseUpMonitor {
            NSEvent.removeMonitor(localMouseUpMonitor)
            self.localMouseUpMonitor = nil
        }
        if let globalMouseUpMonitor {
            NSEvent.removeMonitor(globalMouseUpMonitor)
            self.globalMouseUpMonitor = nil
        }
    }
}

enum SidebarTabRow: Identifiable {
    case single(Tab)
    case split(SplitViewGroup, [Tab])

    var id: UUID {
        switch self {
        case let .single(tab):
            return tab.id
        case let .split(group, _):
            return group.id
        }
    }
}

enum SidebarSplitRowBuilder {
    /// Groups visible section tabs into `.single` and `.split` rows while preventing duplicate
    /// capsules when a Pinned tab and a Normal tab share a split group in the same Space.
    ///
    /// Rule:
    /// - If both tabs are in the same section (`normal` or `pinned`), render one `.split` row
    ///   in that section at the position of the first encountered member.
    /// - If a split mixes `pinned` + `normal` in the same Space, render the `.split` capsule in
    ///   the `pinned` section (preserving each tab's underlying `TabType`) and suppress the normal
    ///   member in the `normal` section.
    /// - If a split includes a `fav` tab, render the `.split` capsule in the non-fav member's
    ///   section (`pinned` or `normal`) while keeping the `fav` grid tile intact.
    static func buildRows(
        sectionTabs: [Tab],
        allSpaceTabs: [Tab],
        groups: [SplitViewGroup],
        section: TabSection
    ) -> [SidebarTabRow] {
        guard !groups.isEmpty else {
            return sectionTabs.map { .single($0) }
        }

        let tabsByID = Dictionary(uniqueKeysWithValues: allSpaceTabs.map { ($0.id, $0) })
        var groupByTabID: [UUID: SplitViewGroup] = [:]
        for group in groups where group.tabIDs.count >= 2 {
            let resolvedCount = group.tabIDs.reduce(0) { $0 + (tabsByID[$1] != nil ? 1 : 0) }
            guard resolvedCount >= 2 else { continue }
            for tabID in group.tabIDs {
                groupByTabID[tabID] = group
            }
        }

        guard !groupByTabID.isEmpty else {
            return sectionTabs.map { .single($0) }
        }

        var rows: [SidebarTabRow] = []
        rows.reserveCapacity(sectionTabs.count)
        var emittedGroupIDs = Set<UUID>()

        for tab in sectionTabs {
            guard let group = groupByTabID[tab.id] else {
                rows.append(.single(tab))
                continue
            }

            let resolvedTabs = group.tabIDs.compactMap { tabsByID[$0] }
            guard resolvedTabs.count >= 2 else {
                rows.append(.single(tab))
                continue
            }

            let ownerSection = owningSidebarSection(for: resolvedTabs)
            guard ownerSection == section else {
                // Rendered once in the higher-priority section; omit duplicate here.
                continue
            }

            if emittedGroupIDs.insert(group.id).inserted {
                rows.append(.split(group, resolvedTabs))
            }
        }

        return rows
    }

    static func owningSidebarSection(for tabs: [Tab]) -> TabSection {
        if tabs.contains(where: { $0.type == .pinned }) {
            return .pinned
        }
        if tabs.contains(where: { $0.type == .normal }) {
            return .normal
        }
        return .fav
    }
}
