import AppKit
import SwiftData
import SwiftUI

struct AgentSettingsView: View {
    @Environment(\.theme) private var theme
    @Query(sort: \TabContainer.lastAccessedAt, order: .reverse) private var containers: [TabContainer]
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var tracker = AgentActivityTracker.shared
    @EnvironmentObject private var toastManager: ToastManager

    @State private var copiedPrompt = false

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
        SettingsCard(header: "AI Agent") {
            SettingsToggleRow(
                title: "Allow AI Agents to control Lino",
                subtitle: "Lets local AI agents interact with pages in an isolated Space.",
                isOn: $settings.agentInterfaceEnabled
            )

            if settings.agentInterfaceEnabled {
                SettingsRow(
                    title: "Agent Workspace",
                    subtitle: "Choose which Space AI agents connect to by default."
                ) {
                    Picker("", selection: $settings.agentDefaultSpaceMode) {
                        Text("Ask Every Time (Recommended)").tag(AgentDefaultSpaceMode.ask)
                        Text("Follow Active Space").tag(AgentDefaultSpaceMode.active)
                        if !containers.isEmpty {
                            Divider()
                            ForEach(containers) { container in
                                Text("\(container.emoji) \(container.name)")
                                    .tag(AgentDefaultSpaceMode.specific(container.id))
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                SettingsToggleRow(
                    title: "Show edge glow",
                    subtitle: "Show a subtle glow around pages while an AI agent is active.",
                    isOn: $settings.agentEdgeGlowEnabled
                )

                SettingsRow(
                    title: "Connect AI Assistant",
                    subtitle: "Copy one message and send it to your AI assistant (such as Claude or Cursor) to connect automatically."
                ) {
                    LinoButton(
                        label: copiedPrompt ? "Copied" : "Copy Setup Message",
                        variant: .secondary,
                        size: .sm,
                        leadingIcon: copiedPrompt ? "checkmark" : nil
                    ) {
                        copyToPasteboard(setupPromptText, label: L10n.string("Setup Message"))
                        copiedPrompt = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            copiedPrompt = false
                        }
                    }
                }

                if !tracker.activeSessions.isEmpty {
                    if tracker.activeSessions.count >= 2 {
                        SettingsRow(
                            title: "\(tracker.activeSessions.count) active AI sessions",
                            subtitle: "Running in parallel with isolated tab leases.",
                            isLocalized: false
                        ) {
                            LinoButton(label: "Disconnect All", variant: .secondary, size: .sm) {
                                tracker.disconnectAllSessions()
                            }
                        }
                    }

                    ForEach(tracker.activeSessions) { session in
                        let tabBadge = session.ownedTabCount > 0 ? " · \(session.ownedTabCount) tab\(session.ownedTabCount == 1 ? "" : "s")" : ""
                        let shortSid = String(session.id.prefix(12))
                        SettingsRow(
                            title: "\(session.clientName) · \(session.spaceName ?? L10n.string("Unbound"))\(tabBadge)",
                            subtitle: "\(shortSid) · \(session.activeURL ?? L10n.string("Connected"))",
                            isLocalized: false
                        ) {
                            LinoButton(label: "Disconnect", variant: .secondary, size: .sm) {
                                tracker.disconnectSession(session.id)
                            }
                        }
                    }
                }
            }
        }
    }

    private func copyToPasteboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        toastManager.show(L10n.format("Copied %@", label))
    }
}
