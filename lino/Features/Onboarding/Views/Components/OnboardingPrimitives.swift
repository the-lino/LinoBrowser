import AppKit
import SwiftUI

struct OnboardingColors {
    let colorScheme: ColorScheme
    var isDark: Bool { colorScheme == .dark }
    private var theme: Theme { Theme(colorScheme: colorScheme) }

    var canvas: Color { theme.background }
    var surface: Color { isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.92) }
    var surfaceHover: Color { isDark ? Color.white.opacity(0.12) : Color.white }
    var recessed: Color { isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.055) }
    var browserShell: Color {
        isDark ? Color(hex: "#1B1A19") : Color(hex: "#F1EAE0")
    }
    var textPrimary: Color { theme.foreground }
    var textSecondary: Color { theme.mutedForeground }
    var textMuted: Color { theme.mutedForeground.opacity(0.75) }
    var hairline: Color { isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.07) }
    var hairlineStrong: Color { isDark ? Color.white.opacity(0.15) : Color.black.opacity(0.12) }
    var positive: Color { isDark ? theme.success : Color(hex: "#2E8B57") }

    static let ease = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.2)
}

struct SubtlePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Refined native Lino primary CTA button — single crisp icon/keycap (never double-icon),
/// subtle hover sheen, tactile press scale, and concentric radius matching Lino's UI.
struct OnboardingPrimaryCTA: View {
    let label: String
    var showReturnKey: Bool = true
    var isLarge: Bool = false
    var haptic: NSHapticFeedbackManager.FeedbackPattern = .alignment
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    private var height: CGFloat { isLarge ? 42 : 34 }
    private var hPadding: CGFloat { isLarge ? 22 : 16 }
    private var radius: CGFloat { isLarge ? 11 : 9 }
    private var fontSize: CGFloat { isLarge ? 14 : 13 }

    var body: some View {
        Button {
            performHapticFeedback(pattern: haptic)
            action()
        } label: {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(label))
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(.white)

                if showReturnKey {
                    Image(systemName: "return")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 18, height: 18)
                        .background(Color.white.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .padding(.horizontal, hPadding)
            .frame(height: height)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: radius, style: .continuous)
                    .fill(theme.accent)
                    .brightness(isHovered ? 0.04 : 0)
            )
            .overlay(
                ConditionallyConcentricRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.white.opacity(0.16), lineWidth: 0.75)
            )
            .shadow(
                color: Color.black.opacity(isHovered ? 0.16 : 0.10),
                radius: isHovered ? 10 : 6,
                y: isHovered ? 4 : 2
            )
            .animation(.easeOut(duration: 0.14), value: isHovered)
        }
        .buttonStyle(SubtlePressStyle())
        .onHover { isHovered = $0 }
    }
}

/// Quiet ghost text button for Previous (muted by default, crisp on hover).
struct OnboardingGhostAction: View {
    let label: String
    var leadingIcon: String?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        Button {
            performHapticFeedback(pattern: .alignment)
            action()
        } label: {
            HStack(spacing: 5) {
                if let leadingIcon {
                    Image(systemName: leadingIcon)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(LocalizedStringKey(label))
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(isHovered ? colors.textPrimary : colors.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? colors.recessed : Color.clear)
            )
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtlePressStyle())
        .onHover { isHovered = $0 }
    }
}

/// Compact accessory that matches `OnboardingSegmentControl` chrome (same height, recessed track).
struct OnboardingCompactAccessory<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var content: () -> Content

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        content()
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(colors.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                    .fill(colors.recessed)
            )
            .overlay(
                ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(colors.hairline, lineWidth: 0.75)
            )
    }
}

/// Fluid matchedGeometryEffect segmented control with clean frosted track and crisp gliding thumb.
struct OnboardingSegmentControl<Item: Hashable & Identifiable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    var icon: ((Item) -> String?)?
    var compact: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var thumbNamespace

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }
    private var innerCornerRadius: CGFloat { compact ? 6 : 7 }
    private var outerCornerRadius: CGFloat { compact ? 8.5 : 10 }
    private var trackPadding: CGFloat { compact ? 2.5 : 3 }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSelected = selection == item
                Button {
                    guard selection != item else { return }
                    performHapticFeedback(pattern: .alignment)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        selection = item
                    }
                } label: {
                    HStack(spacing: 6) {
                        if let iconName = icon?(item) {
                            Image(systemName: iconName)
                                .font(.system(size: compact ? 11 : 11.5, weight: .medium))
                        }
                        Text(LocalizedStringKey(title(item)))
                            .font(.system(size: compact ? 12 : 12.5, weight: isSelected ? .medium : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? colors.textPrimary : colors.textSecondary)
                    .padding(.horizontal, compact ? 10 : 13)
                    .frame(height: compact ? 25 : 30)
                    .background {
                        if isSelected {
                            ConditionallyConcentricRectangle(cornerRadius: innerCornerRadius, style: .continuous)
                                .fill(colors.isDark ? Color.white.opacity(0.14) : Color.white)
                                .overlay(
                                    ConditionallyConcentricRectangle(
                                        cornerRadius: innerCornerRadius,
                                        style: .continuous
                                    )
                                    .stroke(
                                        colors.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.05),
                                        lineWidth: 0.75
                                    )
                                )
                                .shadow(
                                    color: colors.isDark ? .clear : Color.black.opacity(0.07),
                                    radius: compact ? 2.5 : 4,
                                    y: 1
                                )
                                .matchedGeometryEffect(id: "segmentThumb", in: thumbNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtlePressStyle())
            }
        }
        .padding(trackPadding)
        .background(
            ConditionallyConcentricRectangle(cornerRadius: outerCornerRadius, style: .continuous)
                .fill(colors.recessed)
        )
        .overlay(
            ConditionallyConcentricRectangle(cornerRadius: outerCornerRadius, style: .continuous)
                .stroke(colors.hairline, lineWidth: 0.75)
        )
    }
}
