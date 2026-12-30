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

struct SplitViewGroup: Codable, Identifiable, Equatable, Sendable {
    static let maxPanes = 2
    static let minPrimaryRatio: CGFloat = 0.2
    static let maxPrimaryRatio: CGFloat = 0.8

    let id: UUID
    let spaceID: UUID
    var tabIDs: [UUID]
    var axis: SplitViewAxis
    var ratios: [CGFloat]
    var createdAt: Date
    var lastFocusedTabID: UUID?

    init(
        id: UUID = UUID(),
        spaceID: UUID,
        tabIDs: [UUID],
        axis: SplitViewAxis = .horizontal,
        ratios: [CGFloat]? = nil,
        createdAt: Date = Date(),
        lastFocusedTabID: UUID? = nil
    ) {
        self.id = id
        self.spaceID = spaceID
        self.tabIDs = tabIDs
        self.axis = axis
        self.ratios = Self.normalizeRatios(ratios, paneCount: tabIDs.count)
        self.createdAt = createdAt
        self.lastFocusedTabID = lastFocusedTabID
    }

    var primaryRatio: CGFloat {
        let normalized = Self.normalizeRatios(ratios, paneCount: tabIDs.count)
        return normalized.first ?? 0.5
    }

    func contains(_ tabID: UUID) -> Bool {
        tabIDs.contains(tabID)
    }

    func index(of tabID: UUID) -> Int? {
        tabIDs.firstIndex(of: tabID)
    }

    func otherTabID(from tabID: UUID) -> UUID? {
        tabIDs.first { $0 != tabID }
    }

    func adjacentTabID(from tabID: UUID) -> UUID? {
        guard let idx = tabIDs.firstIndex(of: tabID), tabIDs.count > 1 else { return nil }
        return tabIDs[(idx + 1) % tabIDs.count]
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

        // Extensible fallback for future 3-4 pane layouts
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
