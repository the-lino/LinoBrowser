import AppKit
import SwiftUI

struct ShortcutsSettingsView: View {
    @ObservedObject private var shortcutManager = CustomKeyboardShortcutManager.shared
    @State private var editingShortcut: KeyboardShortcutDefinition?

    private var sections: [(category: String, items: [KeyboardShortcutDefinition])] {
        return KeyboardShortcuts.itemsByCategory
    }

    var body: some View {
        SettingsSection {
            ForEach(sections, id: \.category) { section in
                SettingsCard(
                    header: section.category,
                    showDivider: section.category != sections.last?.category
                ) {
                    ForEach(section.items) { item in
                        ShortcutRowView(
                            item: item,
                            isOverriden: shortcutManager.hasCustomShortcut(for: item),
                            isEditing: editingShortcut == item,
                            handler: { action in
                                handleAction(for: item, action: action)
                            }
                        )
                        .overlay {
                            if editingShortcut == item {
                                KeyCaptureView(onKeyDownResult: { event in
                                    if event.keyCode == 53 {
                                        cancelEditing()
                                        return nil
                                    }
                                    handleKeyCapture(event)
                                    return nil
                                })
                                .allowsHitTesting(false)
                            }
                        }
                    }
                }
            }
        }
    }

    private func handleAction(for item: KeyboardShortcutDefinition, action: ShortcutRowView.Action) {
        switch action {
        case .resetTapped:
            shortcutManager.removeCustomShortcut(for: item)
            cancelEditing()
        case .editTapped:
            if editingShortcut == item {
                cancelEditing()
            } else {
                editingShortcut = item
            }
        }
    }

    private func handleKeyCapture(_ event: NSEvent) {
        guard let editingShortcut else { return }
        if KeyChord(fromEvent: event) != nil {
            shortcutManager.setCustomShortcut(for: editingShortcut, event: event)
            cancelEditing()
        }
    }

    private func cancelEditing() {
        editingShortcut = nil
    }
}

struct ShortcutRowView: View {
    enum Action {
        case resetTapped
        case editTapped

        typealias Handler = (Self) -> Void
    }

    let item: KeyboardShortcutDefinition
    let isOverriden: Bool
    let isEditing: Bool
    let handler: Action.Handler

    @Environment(\.theme) private var theme
    @State private var isHovered = false
    @State private var isKeycapHovered = false

    var body: some View {
        HStack(spacing: 12) {
            Text(L10n.string(item.name))
                .font(.system(size: 13))
                .foregroundStyle(theme.foreground)

            Spacer()

            if isOverriden {
                SettingsInlineIconButton(
                    systemName: "arrow.uturn.backward",
                    helpText: "Reset to Default"
                ) {
                    handler(.resetTapped)
                }
            }

            Button(action: { handler(.editTapped) }) {
                Text(item.display)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(isEditing ? theme.accent : (isKeycapHovered ? theme.foreground : theme.mutedForeground))
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isEditing ? theme.accent.opacity(0.10) : theme.foreground.opacity(isKeycapHovered ? 0.06 : 0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(
                                isEditing
                                    ? theme.accent
                                    : theme.foreground.opacity(isKeycapHovered ? 0.22 : 0.11),
                                lineWidth: isEditing ? 1.5 : 0.75
                            )
                    )
            }
            .buttonStyle(SettingsTactileButtonStyle())
            .onHover { isKeycapHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isKeycapHovered)
        }
        .frame(minHeight: 32)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? theme.foreground.opacity(0.035) : .clear)
                .padding(.horizontal, -8)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}
