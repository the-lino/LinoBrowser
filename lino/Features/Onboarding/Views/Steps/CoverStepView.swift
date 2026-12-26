import SwiftUI

/// Pure, uncluttered opening cover page shown before the first configuration step.
/// Features only Lino's mark, a poetic tagline, and a centered Get Started CTA directly on the native frosted shell.
struct CoverStepView: View {
    let onStart: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }
    private var isChinese: Bool { locale.language.languageCode?.identifier == "zh" }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 24) {
                Image("lino-logo-plain")
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 96, height: 96)
                    .foregroundStyle(colors.textPrimary.opacity(colors.isDark ? 0.90 : 0.84))

                VStack(spacing: 10) {
                    Text("Where every click feels light")
                        .font(.system(size: 32, weight: .medium))
                        .tracking(isChinese ? 0.5 : -0.6)
                        .foregroundStyle(colors.textPrimary.opacity(colors.isDark ? 0.94 : 0.88))

                    Text("Native speed, quiet Spaces, and focused browsing for macOS")
                        .font(.system(size: 14.5, weight: .regular))
                        .tracking(isChinese ? 0.25 : 0)
                        .foregroundStyle(colors.textSecondary)
                }
                .multilineTextAlignment(.center)

                OnboardingPrimaryCTA(
                    label: "Get Started",
                    showReturnKey: true,
                    isLarge: true,
                    haptic: .alignment,
                    action: onStart
                )
                .keyboardShortcut(.defaultAction)
                .padding(.top, 8)
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: (appeared || reduceMotion) ? 0 : 8)
            .padding(.bottom, 16)

            Spacer()
        }
        .padding(.horizontal, 48)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.34)) {
                    appeared = true
                }
            }
        }
    }
}
