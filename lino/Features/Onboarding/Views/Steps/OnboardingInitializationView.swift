import SwiftUI

/// Native macOS initialization screen shown after the user completes onboarding choices.
/// Uses quiet typography and optical centering with a restrained
/// 4pt hairline progress bar and edge-aligned status metadata.
struct OnboardingInitializationView: View {
    @ObservedObject var viewModel: OnboardingViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    @State private var appeared = false

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    private var statusText: String {
        if viewModel.bootstrapPhase == .importing {
            return L10n.string("Importing your selected browser data...")
        }
        if viewModel.bootstrapProgress >= 0.995 {
            return L10n.string("All set — opening Lino...")
        }
        return L10n.string("Preparing your workspace and preferences...")
    }

    var body: some View {
        let clampedProgress = min(max(viewModel.bootstrapProgress, 0), 1)
        let percent = Int((clampedProgress * 100).rounded())

        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 24) {
                Image("lino-logo-plain")
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 68, height: 68)
                    .foregroundStyle(colors.textPrimary.opacity(colors.isDark ? 0.90 : 0.78))

                Text(L10n.string("Initializing Lino"))
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.45)
                    .foregroundStyle(colors.textPrimary)

                VStack(spacing: 10) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(colors.recessed)
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(colors.hairline, lineWidth: 0.5)
                                )

                            Capsule(style: .continuous)
                                .fill(colors.isDark ? Color.white.opacity(0.86) : theme.accent)
                                .frame(width: max(4, proxy.size.width * clampedProgress))
                                .animation(.linear(duration: 0.12), value: clampedProgress)
                        }
                    }
                    .frame(width: 280, height: 4)

                    HStack(alignment: .firstTextBaseline) {
                        Text(statusText)
                            .font(.system(size: 12))
                            .foregroundStyle(colors.textSecondary)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                            .animation(.easeOut(duration: 0.2), value: statusText)

                        Spacer(minLength: 12)

                        Text("\(percent)%")
                            .font(.system(size: 11.5, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(colors.textMuted)
                    }
                    .frame(width: 280)
                }
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 6)
            .padding(.bottom, 36)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.34)) {
                appeared = true
            }
        }
    }
}
