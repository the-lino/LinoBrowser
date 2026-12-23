import AppKit
import QuartzCore
import SwiftData
import SwiftUI

extension Array where Element: Hashable {
    func unique() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

/// Tracks recent swap and section-change timestamps to prevent ping-pong oscillation
/// when rows or sections animate underneath the cursor mid-spring.
final class TabDragCoordinator {
    static let reorderAnimation: Animation = .interactiveSpring(
        response: 0.24,
        dampingFraction: 0.84
    )

    private var lastSwapTargetID: UUID?
    private var lastSwapTime: CFTimeInterval = 0
    private var lastSectionChangeTime: CFTimeInterval = 0
    private let swapCooldown: CFTimeInterval = 0.16
    private let sectionCooldown: CFTimeInterval = 0.30

    func shouldAllowSwap(targetID: UUID, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        if lastSwapTargetID == targetID, now - lastSwapTime < swapCooldown {
            return false
        }
        lastSwapTargetID = targetID
        lastSwapTime = now
        return true
    }

    func shouldAllowSectionChange(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        if now - lastSectionChangeTime < sectionCooldown {
            return false
        }
        lastSectionChangeTime = now
        return true
    }

    func reset() {
        lastSwapTargetID = nil
        lastSwapTime = 0
        lastSectionChangeTime = 0
    }
}

struct TabDropDelegate: DropDelegate {
    let item: Tab  // target tab
    @Binding var draggedItem: UUID?
    let targetSection: TabSection
    var dragCoordinator: TabDragCoordinator?
    var modelContext: ModelContext?

    func dropEntered(info: DropInfo) {
        if let uuid = draggedItem {
            applyMove(draggedUUID: uuid)
            return
        }

        guard let provider = info.itemProviders(for: [.text]).first else { return }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let string = object as? String,
                  let uuid = UUID(uuidString: string)
            else { return }
            DispatchQueue.main.async {
                self.applyMove(draggedUUID: uuid)
            }
        }
    }

    private func applyMove(draggedUUID uuid: UUID) {
        guard uuid != item.id else { return }
        guard let from = item.container.tabs.first(where: { $0.id == uuid }) else { return }

        let sameSection = isInSameSection(from: from, to: item)
        if !sameSection, let dragCoordinator, !dragCoordinator.shouldAllowSectionChange() {
            return
        }
        if let dragCoordinator, !dragCoordinator.shouldAllowSwap(targetID: item.id) {
            return
        }

        performHapticFeedback(pattern: .alignment)
        withAnimation(TabDragCoordinator.reorderAnimation) {
            if sameSection {
                item.container.reorderTabs(from: from, to: item)
            } else {
                moveTabBetweenSections(from: from, to: item)
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        .init(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedItem = nil
        dragCoordinator?.reset()
        try? modelContext?.save()
        return true
    }
}
