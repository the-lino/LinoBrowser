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

/// Tracks the last swap timestamp to prevent ping-pong oscillation when a row
/// animates back underneath the cursor mid-spring.
final class TabDragCoordinator {
    private var lastSwapTargetID: UUID?
    private var lastSwapTime: CFTimeInterval = 0
    private let cooldown: CFTimeInterval = 0.16

    func shouldAllowSwap(targetID: UUID) -> Bool {
        let now = CACurrentMediaTime()
        if lastSwapTargetID == targetID, now - lastSwapTime < cooldown {
            return false
        }
        lastSwapTargetID = targetID
        lastSwapTime = now
        return true
    }

    func reset() {
        lastSwapTargetID = nil
        lastSwapTime = 0
    }
}

struct TabDropDelegate: DropDelegate {
    let item: Tab  // target tab
    @Binding var draggedItem: UUID?
    let targetSection: TabSection
    var dragCoordinator: TabDragCoordinator?
    var modelContext: ModelContext?

    private static let reorderAnimation: Animation = .interactiveSpring(
        response: 0.24,
        dampingFraction: 0.84
    )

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
        if let dragCoordinator, !dragCoordinator.shouldAllowSwap(targetID: item.id) {
            return
        }

        guard let from = item.container.tabs.first(where: { $0.id == uuid }) else { return }

        performHapticFeedback(pattern: .alignment)
        withAnimation(Self.reorderAnimation) {
            if isInSameSection(from: from, to: item) {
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
