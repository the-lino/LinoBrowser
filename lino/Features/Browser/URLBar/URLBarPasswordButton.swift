import AppKit
import SwiftUI

/// Contextual URL bar key indicator that only appears when a newly submitted
/// credential is waiting to be saved or updated for the current tab.
struct URLBarPasswordButton: View {
    @ObservedObject var tab: Tab
    let foregroundColor: Color
    var autoDismissDelay: TimeInterval = 6.0

    @State private var builtInPasswordsEnabled = SettingsStore.shared.effectiveBuiltInPasswordsEnabled
    @State private var isHovering = false
    @State private var isPopoverPresented = false
    @State private var pendingPresentTask: Task<Void, Never>?
    @State private var autoDismissTask: Task<Void, Never>?

    private var shouldShowButton: Bool {
        builtInPasswordsEnabled && !tab.isPrivate && tab.pendingPasswordSave != nil
    }

    private var cornerRadius: CGFloat {
        if #available(macOS 26, *) {
            return 10
        } else {
            return 6
        }
    }

    var body: some View {
        Group {
            if shouldShowButton {
                Button {
                    cancelTimers()
                    isPopoverPresented.toggle()
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Color.accentColor)
                            .frame(width: 30, height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .fill(Color.accentColor.opacity(isHovering || isPopoverPresented ? 0.16 : 0.1))
                            )

                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .offset(x: -5, y: 5)
                    }
                }
                .buttonStyle(PlainButtonStyle())
                .help(L10n.string("Save or update password for this site"))
                .onHover { hovering in
                    isHovering = hovering
                    if hovering, isPopoverPresented {
                        cancelAutoDismiss()
                    }
                }
                .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                    if let pending = tab.pendingPasswordSave {
                        PendingPasswordSavePopover(
                            tab: tab,
                            pending: pending,
                            onUserInteraction: cancelAutoDismiss,
                            onClose: {
                                cancelTimers()
                                isPopoverPresented = false
                            }
                        )
                        .environment(\.locale, LocalizationManager.shared.locale)
                        .withTheme()
                    }
                }
                .onAppear {
                    // Button mounts after pendingPasswordSave + isPasswordSavePopoverPresented are both set;
                    // defer one frame so AppKit finishes laying out the anchor before showing NSPopover.
                    if tab.isPasswordSavePopoverPresented, !isPopoverPresented {
                        scheduleAutoPresent(afterAnchorLayout: true)
                    }
                }
                .onDisappear {
                    cancelTimers()
                    if isPopoverPresented {
                        isPopoverPresented = false
                    }
                }
                .onChange(of: tab.isPasswordSavePopoverPresented) { _, presented in
                    if presented, !isPopoverPresented {
                        scheduleAutoPresent(afterAnchorLayout: false)
                    } else if !presented, isPopoverPresented {
                        cancelTimers()
                        isPopoverPresented = false
                    }
                }
                .onChange(of: tab.pendingPasswordSave?.id) { _, newID in
                    guard newID != nil, tab.isPasswordSavePopoverPresented else { return }
                    if isPopoverPresented {
                        scheduleAutoDismiss()
                    } else {
                        scheduleAutoPresent(afterAnchorLayout: false)
                    }
                }
                .onChange(of: isPopoverPresented) { _, presented in
                    if !presented {
                        cancelAutoDismiss()
                    }
                    if tab.isPasswordSavePopoverPresented != presented {
                        tab.isPasswordSavePopoverPresented = presented
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .onChange(of: tab.id) { _, _ in
            cancelTimers()
            if isPopoverPresented {
                isPopoverPresented = false
            }
        }
        .onReceive(SettingsStore.shared.$passwordsEnabled.removeDuplicates()) { _ in
            builtInPasswordsEnabled = SettingsStore.shared.effectiveBuiltInPasswordsEnabled
        }
        .onReceive(SettingsStore.shared.$passwordManagerProvider.removeDuplicates()) { _ in
            builtInPasswordsEnabled = SettingsStore.shared.effectiveBuiltInPasswordsEnabled
        }
    }

    private func scheduleAutoPresent(afterAnchorLayout: Bool) {
        pendingPresentTask?.cancel()
        let expectedPendingID = tab.pendingPasswordSave?.id
        pendingPresentTask = Task { @MainActor in
            if afterAnchorLayout {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard !Task.isCancelled,
                  shouldShowButton,
                  tab.isPasswordSavePopoverPresented,
                  tab.pendingPasswordSave?.id == expectedPendingID
            else { return }
            if !isPopoverPresented {
                isPopoverPresented = true
            }
            scheduleAutoDismiss()
        }
    }

    private func scheduleAutoDismiss() {
        autoDismissTask?.cancel()
        guard autoDismissDelay > 0 else { return }
        let expectedPendingID = tab.pendingPasswordSave?.id
        let delayNs = UInt64(autoDismissDelay * 1_000_000_000)
        autoDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled,
                  isPopoverPresented,
                  tab.pendingPasswordSave?.id == expectedPendingID
            else { return }
            // Only collapse the popover; keep pendingPasswordSave so the URL bar key icon stays clickable.
            isPopoverPresented = false
        }
    }

    private func cancelAutoDismiss() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
    }

    private func cancelTimers() {
        pendingPresentTask?.cancel()
        pendingPresentTask = nil
        cancelAutoDismiss()
    }
}

private struct PendingPasswordSavePopover: View {
    @ObservedObject var tab: Tab
    let pending: PendingPasswordSaveState
    let onUserInteraction: () -> Void
    let onClose: () -> Void

    @Environment(\.theme) private var theme

    @State private var draftUsername = ""
    @State private var draftPassword = ""
    @State private var revealDraftPassword = false
    @State private var saveErrorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SiteFaviconView(host: pending.normalizedHost, size: 22, cornerRadius: 6)

                VStack(alignment: .leading, spacing: 1) {
                    Text(pending.isUpdate ? L10n.string("Update Password?") : L10n.string("Save Password?"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.foreground)
                    Text(pending.normalizedHost)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()
            }

            if pending.isInsecurePage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 11))
                    Text(L10n.string("This page uses an insecure http:// connection."))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                )
            }

            PopoverCredentialFormCard(
                username: $draftUsername,
                password: $draftPassword,
                isPasswordRevealed: $revealDraftPassword
            )

            if let saveErrorMessage {
                Text(saveErrorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.destructive)
            }

            HStack(spacing: 8) {
                PopoverActionPillButton(
                    title: L10n.string("Not Now"),
                    isPrimary: false,
                    isDisabled: false
                ) {
                    tab.passwordCoordinator?.dismissPendingSave()
                    onClose()
                }

                PopoverActionPillButton(
                    title: pending.isUpdate ? L10n.string("Update") : L10n.string("Save"),
                    isPrimary: true,
                    isDisabled: draftPassword.isEmpty
                ) {
                    commitSave()
                }
            }

            HStack {
                Spacer()
                Button(L10n.string("Never on This Site")) {
                    tab.passwordCoordinator?.suppressPromptsForPendingSite()
                    onClose()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(theme.mutedForeground)
                Spacer()
            }
        }
        .padding(12)
        .frame(width: 276)
        .onHover { hovering in
            if hovering {
                onUserInteraction()
            }
        }
        .onAppear {
            syncDraft()
        }
        .onChange(of: pending.id) { _, _ in
            syncDraft()
        }
        .onChange(of: draftUsername) { _, newValue in
            if newValue != pending.username {
                onUserInteraction()
            }
        }
        .onChange(of: draftPassword) { _, newValue in
            if newValue != pending.password {
                onUserInteraction()
            }
        }
        .onChange(of: revealDraftPassword) { _, revealed in
            if revealed {
                onUserInteraction()
            }
        }
    }

    private func syncDraft() {
        draftUsername = pending.username
        draftPassword = pending.password
        revealDraftPassword = false
        saveErrorMessage = nil
    }

    private func commitSave() {
        guard let coordinator = tab.passwordCoordinator else { return }
        switch coordinator.commitPendingSave(username: draftUsername, password: draftPassword) {
        case .success:
            saveErrorMessage = nil
            onClose()
        case let .failure(error):
            saveErrorMessage = error.localizedDescription
        }
    }
}
