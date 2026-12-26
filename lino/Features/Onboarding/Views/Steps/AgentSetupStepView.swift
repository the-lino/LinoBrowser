import AppKit
import SwiftUI

struct AgentSetupStepView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared
    @EnvironmentObject private var toastManager: ToastManager
    @State private var copiedPrompt = false
    @State private var isHoveringMenu = false
    @State private var isHoveringCopy = false

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    private var helperBinaryPath: String {
        AgentCLIContract.bundledHelperPath()
    }

    private var setupPromptText: String {
        L10n.format(
            "Run \"%@\" setup directly (using this exact path, not an older lino-agent in PATH) to install or update Lino Browser Agent v%@ CLI and lino-browser SKILL.md, then let me know when it's ready.",
            helperBinaryPath,
            AgentCLIContract.cliVersion
        )
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 5) {
                Text("Privacy and local AI")
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(colors.textPrimary)

                Text("Built-in content blocking and optional isolated control for local AI assistants")
                    .font(.system(size: 13))
                    .foregroundStyle(colors.textSecondary)
            }

            HStack(spacing: 12) {
                adBlockCard
                agentCard
            }
            .frame(maxWidth: 740)
        }
    }

    private var adBlockCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(settings.adBlocking ? theme.accent : colors.textSecondary)

                Text("Ad Blocking")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(colors.textPrimary)

                Spacer()

                Toggle("", isOn: Binding(
                    get: { settings.adBlocking },
                    set: { newValue in
                        performHapticFeedback(pattern: .levelChange)
                        settings.adBlocking = newValue
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)
            }

            Spacer(minLength: 10)

            Text("Native WebKit content rules run locally without extensions")
                .font(.system(size: 12))
                .lineSpacing(2)
                .foregroundStyle(colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 26, alignment: .center)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 98)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(colors.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(colors.hairline, lineWidth: 0.75)
        )
    }

    private var agentCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "terminal")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(settings.agentInterfaceEnabled ? theme.accent : colors.textSecondary)

                Text("Allow AI Agents to control Lino")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)

                Spacer()

                Toggle("", isOn: Binding(
                    get: { settings.agentInterfaceEnabled },
                    set: { newValue in
                        performHapticFeedback(pattern: .levelChange)
                        settings.agentInterfaceEnabled = newValue
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)
            }

            Spacer(minLength: 10)

            if settings.agentInterfaceEnabled {
                HStack(spacing: 8) {
                    agentModeMenu
                    Spacer(minLength: 4)
                    copySetupPromptButton
                }
            } else {
                Text("Lets local AI agents interact with pages in an isolated Space")
                    .font(.system(size: 12))
                    .lineSpacing(2)
                    .foregroundStyle(colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 26, alignment: .center)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 98)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(colors.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(colors.hairline, lineWidth: 0.75)
        )
    }

    private var agentModeMenu: some View {
        let title: String = {
            switch settings.agentDefaultSpaceMode {
            case .ask:
                return L10n.string("Ask Every Time (Recommended)")
            case .active, .specific:
                return L10n.string("Follow Active Space")
            }
        }()
        let chip = RoundedRectangle(cornerRadius: 7, style: .continuous)

        return Menu {
            Button(L10n.string("Ask Every Time (Recommended)")) {
                settings.agentDefaultSpaceMode = .ask
            }
            Button(L10n.string("Follow Active Space")) {
                settings.agentDefaultSpaceMode = .active
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(colors.textMuted)
            }
            .padding(.leading, 9)
            .padding(.trailing, 8)
            .frame(height: 26)
            .background(
                chip.fill(isHoveringMenu ? colors.hairlineStrong : colors.recessed)
            )
            .overlay(chip.stroke(colors.hairline, lineWidth: 0.5))
            .animation(.easeOut(duration: 0.12), value: isHoveringMenu)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .onHover { isHoveringMenu = $0 }
    }

    private var copySetupPromptButton: some View {
        let chip = RoundedRectangle(cornerRadius: 7, style: .continuous)

        return Button {
            performHapticFeedback(pattern: .generic)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(setupPromptText, forType: .string)
            toastManager.show(L10n.format("Copied %@", L10n.string("Setup Prompt")))
            copiedPrompt = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                copiedPrompt = false
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copiedPrompt ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .medium))
                Text(copiedPrompt ? L10n.string("Copied") : L10n.string("Copy Setup Prompt"))
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(copiedPrompt ? colors.positive : colors.textPrimary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                chip.fill(isHoveringCopy ? colors.hairlineStrong : colors.recessed)
            )
            .overlay(chip.stroke(colors.hairline, lineWidth: 0.5))
            .animation(.easeOut(duration: 0.12), value: isHoveringCopy)
        }
        .buttonStyle(SubtlePressStyle())
        .onHover { isHoveringCopy = $0 }
        .help(L10n.string("Copy Setup Prompt"))
    }
}
