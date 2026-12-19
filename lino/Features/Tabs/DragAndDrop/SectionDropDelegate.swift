import AppKit
import SwiftUI

struct SectionDropDelegate: DropDelegate {
    let items: [Tab]
    @Binding var draggedItem: UUID?
    let targetSection: TabSection
    let tabManager: TabManager
    var dragCoordinator: TabDragCoordinator?

    private static let reorderAnimation: Animation = .interactiveSpring(
        response: 0.24,
        dampingFraction: 0.84
    )

    func dropEntered(info: DropInfo) {
        if let uuid = draggedItem {
            applySectionDrop(draggedUUID: uuid)
            return
        }

        guard let provider = info.itemProviders(for: [.text]).first else { return }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard
                let string = object as? String,
                let uuid = UUID(uuidString: string)
            else { return }

            DispatchQueue.main.async {
                self.applySectionDrop(draggedUUID: uuid)
            }
        }
    }

    private func applySectionDrop(draggedUUID uuid: UUID) {
        guard let container = items.first?.container ?? tabManager.activeContainer,
              let from = container.tabs.first(where: { $0.id == uuid })
        else { return }

        let newType = tabType(for: targetSection)
        if items.isEmpty || from.type != newType {
            performHapticFeedback(pattern: .alignment)
            withAnimation(Self.reorderAnimation) {
                container.moveTabToEndOfSection(from, section: targetSection)
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedItem = nil
        dragCoordinator?.reset()
        try? tabManager.modelContext.save()
        return true
    }
}
