import AppKit
import SwiftUI

/// Contextual URL bar indicator that appears when a `.user.js` userscript is
/// auto-detected on the current tab (matching `URLBarPasswordButton`'s behavior).
struct URLBarUserscriptButton: View {
    @ObservedObject var tab: Tab
    let foregroundColor: Color
    var autoDismissDelay: TimeInterval = 8.0

    @State private var isHovering = false
    @State private var isPopoverPresented = false
    @State private var pendingPresentTask: Task<Void, Never>?
    @State private var autoDismissTask: Task<Void, Never>?

    private var shouldShowButton: Bool {
        tab.pendingUserscriptInstall != nil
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
                        Image(systemName: "puzzlepiece.extension.fill")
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
                .help(L10n.string("Install detected userscript"))
                .onHover { hovering in
                    isHovering = hovering
                    if hovering, isPopoverPresented {
                        cancelAutoDismiss()
                    }
                }
                .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                    if let pending = tab.pendingUserscriptInstall {
                        PendingUserscriptInstallPopover(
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
                    // Defer one frame so AppKit finishes laying out the anchor before showing NSPopover.
                    if tab.isUserscriptInstallPopoverPresented, !isPopoverPresented {
                        scheduleAutoPresent(afterAnchorLayout: true)
                    }
                }
                .onDisappear {
                    cancelTimers()
                    if isPopoverPresented {
                        isPopoverPresented = false
                    }
                }
                .onChange(of: tab.isUserscriptInstallPopoverPresented) { _, presented in
                    if presented, !isPopoverPresented {
                        scheduleAutoPresent(afterAnchorLayout: false)
                    } else if !presented, isPopoverPresented {
                        cancelTimers()
                        isPopoverPresented = false
                    }
                }
                .onChange(of: tab.pendingUserscriptInstall?.id) { _, newID in
                    guard newID != nil, tab.isUserscriptInstallPopoverPresented else { return }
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
                    if tab.isUserscriptInstallPopoverPresented != presented {
                        tab.isUserscriptInstallPopoverPresented = presented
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
    }

    private func scheduleAutoPresent(afterAnchorLayout: Bool) {
        pendingPresentTask?.cancel()
        let expectedPendingID = tab.pendingUserscriptInstall?.id
        pendingPresentTask = Task { @MainActor in
            if afterAnchorLayout {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard !Task.isCancelled,
                  shouldShowButton,
                  tab.isUserscriptInstallPopoverPresented,
                  tab.pendingUserscriptInstall?.id == expectedPendingID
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
        let expectedPendingID = tab.pendingUserscriptInstall?.id
        let delayNs = UInt64(autoDismissDelay * 1_000_000_000)
        autoDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled,
                  isPopoverPresented,
                  tab.pendingUserscriptInstall?.id == expectedPendingID
            else { return }
            // Only collapse the popover; keep pendingUserscriptInstall so the URL bar icon stays clickable.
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

private struct PendingUserscriptInstallPopover: View {
    @ObservedObject var tab: Tab
    let pending: PendingUserscriptInstallState
    let onUserInteraction: () -> Void
    let onClose: () -> Void

    @Environment(\.theme) private var theme
    @State private var installErrorMessage: String?

    private var metadata: UserscriptMetadata {
        pending.draft.metadata
    }

    private var nonNoneGrants: [String] {
        metadata.grants
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.lowercased() != "none" }
    }

    private var titleText: String {
        if pending.isUpdate {
            return L10n.string("Update Userscript?")
        }
        if pending.isReinstall {
            return L10n.string("Reinstall Userscript?")
        }
        return L10n.string("Install Userscript?")
    }

    private var primaryButtonTitle: String {
        if pending.isUpdate {
            return L10n.string("Update")
        }
        if pending.isReinstall {
            return L10n.string("Reinstall")
        }
        return L10n.string("Install")
    }

    private var versionLabel: String {
        if pending.isUpdate, let oldVer = pending.existingVersion {
            return "v\(oldVer) → v\(metadata.version)"
        }
        return "v\(metadata.version)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 24, height: 24)
                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(titleText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.foreground)
                    Text(pending.sourceHost)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(metadata.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.foreground)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(versionLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.mutedForeground)
                }

                if let desc = metadata.description, !desc.isEmpty {
                    Text(desc)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                        .lineLimit(2)
                }

                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.mutedForeground)
                    Text(metadata.matchDomainsSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if !nonNoneGrants.isEmpty {
                    let preview = nonNoneGrants.prefix(3).joined(separator: ", ")
                    let suffix = nonNoneGrants.count > 3 ? " +\(nonNoneGrants.count - 3)" : ""
                    HStack(spacing: 5) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.mutedForeground)
                        Text(preview + suffix)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(theme.mutedForeground)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.mutedBackground.opacity(0.55))
            )

            if !pending.draft.failedRequires.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 11))
                    Text(L10n.format("%d @require dependency failed to download.", pending.draft.failedRequires.count))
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

            if let installErrorMessage {
                Text(installErrorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.destructive)
            }

            HStack(spacing: 8) {
                PopoverActionPillButton(
                    title: L10n.string("Not Now"),
                    isPrimary: false,
                    isDisabled: false
                ) {
                    tab.pendingUserscriptInstall = nil
                    tab.isUserscriptInstallPopoverPresented = false
                    onClose()
                }

                PopoverActionPillButton(
                    title: primaryButtonTitle,
                    isPrimary: true,
                    isDisabled: false
                ) {
                    commitInstall()
                }
            }

            HStack {
                Spacer()
                Button(L10n.string("Manage Userscripts")) {
                    onClose()
                    openUserscriptsSettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(theme.mutedForeground)
                Spacer()
            }
        }
        .padding(12)
        .frame(width: 292)
        .onHover { hovering in
            if hovering {
                onUserInteraction()
            }
        }
        .onChange(of: pending.id) { _, _ in
            installErrorMessage = nil
        }
    }

    private func commitInstall() {
        do {
            let installed = try UserscriptStore.shared.commitInstallOrUpdate(
                pending.draft,
                replacing: pending.existingRecordID
            )
            installErrorMessage = nil
            let toastMessage = pending.isUpdate
                ? L10n.format("Updated %@", installed.metadata.name)
                : L10n.format("Installed %@", installed.metadata.name)
            ToastManager.shared.show(toastMessage, icon: .system("checkmark.circle.fill"))
            tab.pendingUserscriptInstall = nil
            tab.isUserscriptInstallPopoverPresented = false
            onClose()
        } catch {
            installErrorMessage = error.localizedDescription
        }
    }
}
