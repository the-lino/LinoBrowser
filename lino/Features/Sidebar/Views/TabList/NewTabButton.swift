import SwiftUI

struct NewTabButton: View {
    var openTabCount: Int?
    let addNewTab: () -> Void

    @State private var isHovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: addNewTab) {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .frame(width: 12, height: 12)

                Text("New Tab")
                    .font(.system(size: 13, weight: .medium))

                if let openTabCount {
                    Spacer(minLength: 8)
                    Text("\(openTabCount)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(theme.mutedForeground.opacity(isHovering ? 0.9 : 0.72))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(theme.invertedSolidWindowBackgroundColor.opacity(isHovering ? 0.08 : 0.05))
                        )
                }
            }
            .foregroundColor(.secondary)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovering ? theme.activeTabBackground.opacity(0.1) : .clear, in: .rect(cornerRadius: 10))
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: 10))
            .geometryGroup()
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
