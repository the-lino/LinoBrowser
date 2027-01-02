import SwiftUI

struct SettingsCard<Content: View>: View {
    var header: String?
    var description: String?
    var showDivider: Bool = true
    @ViewBuilder var content: () -> Content

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if header != nil || description != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if let header {
                        Text(verbatim: L10n.string(header))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.foreground)
                    }
                    if let description {
                        Text(verbatim: L10n.string(description))
                            .font(.system(size: 12))
                            .foregroundStyle(theme.mutedForeground)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                content()
            }

            if showDivider {
                SettingsHairline()
                    .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsHairline: View {
    var opacity: Double = 0.07
    var thickness: CGFloat = 1

    @Environment(\.theme) private var theme

    var body: some View {
        Rectangle()
            .fill(theme.foreground.opacity(opacity))
            .frame(height: thickness)
    }
}

struct SettingsListDivider: View {
    var leadingInset: CGFloat = 0

    @Environment(\.theme) private var theme

    var body: some View {
        Rectangle()
            .fill(theme.foreground.opacity(0.06))
            .frame(height: 0.5)
            .padding(.leading, leadingInset)
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    var subtitle: String?
    var isLocalized: Bool = true
    @ViewBuilder var control: () -> Control

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: isLocalized ? L10n.string(title) : title)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.foreground)

                if let subtitle {
                    Text(verbatim: isLocalized ? L10n.string(subtitle) : subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 16)

            control()
        }
        .frame(minHeight: 28)
    }
}

struct SettingsToggleRow: View {
    let title: String
    var subtitle: String?
    var isLocalized: Bool = true
    @Binding var isOn: Bool
    var isDisabled: Bool = false

    @Environment(\.theme) private var theme

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, isLocalized: isLocalized) {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)
                .disabled(isDisabled)
        }
    }
}

struct SettingsTactileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SettingsInlineIconButton: View {
    let systemName: String
    var helpText: String = ""
    var tint: Color?
    var size: CGFloat = 26
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    private var cornerRadius: CGFloat {
        size >= 28 ? 8 : 7
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(
                    tint ?? (isHovered ? theme.foreground : theme.foreground.opacity(0.82))
                )
                .frame(width: size, height: size)
                .background(
                    ConditionallyConcentricRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(
                            isDisabled
                                ? theme.disabledBackground
                                : (isHovered ? theme.mutedBackground.opacity(0.5) : theme.mutedBackground.opacity(0.8))
                        )
                )
                .clipShape(ConditionallyConcentricRectangle(cornerRadius: cornerRadius, style: .continuous))
                .contentShape(ConditionallyConcentricRectangle(cornerRadius: cornerRadius, style: .continuous))
                .opacity(isDisabled ? 0.5 : 1)
        }
        .buttonStyle(SettingsTactileButtonStyle())
        .disabled(isDisabled)
        .help(L10n.string(helpText))
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: 0.12), value: isHovered)
    }
}

struct SettingsOverflowMenuLabel: View {
    var size: CGFloat = 26

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    private var cornerRadius: CGFloat {
        size >= 28 ? 8 : 7
    }

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isHovered ? theme.foreground : theme.foreground.opacity(0.82))
            .frame(width: size, height: size)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isHovered ? theme.mutedBackground.opacity(0.5) : theme.mutedBackground.opacity(0.8))
            )
            .clipShape(ConditionallyConcentricRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { isHovered = $0 }
            .animation(.easeInOut(duration: 0.12), value: isHovered)
    }
}

struct SettingsSubRailItem: View {
    var emoji: String?
    var systemImage: String?
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let emoji {
                    Text(emoji)
                        .font(.system(size: 14))
                        .frame(width: 20, height: 20)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isSelected ? theme.foreground : theme.mutedForeground)
                        .frame(width: 20, height: 20)
                }

                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? theme.foreground : theme.mutedForeground)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 32)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? theme.invertedSolidWindowBackgroundColor.opacity(0.10)
                            : (isHovered ? theme.invertedSolidWindowBackgroundColor.opacity(0.05) : Color.clear)
                    )
            )
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}
