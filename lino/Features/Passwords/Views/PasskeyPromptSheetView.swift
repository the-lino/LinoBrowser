import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

enum PasskeyPromptMode: Equatable {
    case chooseCreate
    case chooseLocalGet([StoredPasskeySummary])
    case phoneQR
}

@MainActor
final class PasskeyPromptViewModel: ObservableObject {
    let isCreate: Bool
    let rpID: String
    let accountLabel: String
    let touchIDAvailable: Bool

    @Published var mode: PasskeyPromptMode
    @Published var selectedPasskeyID: String?
    @Published var qrURI: String?
    @Published var cableStage: CableStage = .initializing
    @Published var isBusy = false
    @Published var errorMessage: String?
    @Published var bluetoothPermissionDenied = false

    let onSelectLocalTouchID: (StoredPasskeySummary?) -> Void
    let onStartPhoneQR: () -> Void
    let onCancel: () -> Void

    init(
        isCreate: Bool,
        rpID: String,
        accountLabel: String,
        touchIDAvailable: Bool,
        initialMode: PasskeyPromptMode,
        onSelectLocalTouchID: @escaping (StoredPasskeySummary?) -> Void,
        onStartPhoneQR: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.isCreate = isCreate
        self.rpID = rpID
        self.accountLabel = accountLabel
        self.touchIDAvailable = touchIDAvailable
        self.mode = initialMode
        if case let .chooseLocalGet(candidates) = initialMode {
            self.selectedPasskeyID = candidates.first?.credentialIDBase64URL
        }
        self.onSelectLocalTouchID = onSelectLocalTouchID
        self.onStartPhoneQR = onStartPhoneQR
        self.onCancel = onCancel
    }

    var stageDescription: String {
        switch cableStage {
        case .initializing:
            return L10n.string("Preparing secure QR code…")
        case .waitingForScan:
            return L10n.string("Scan with your iPhone or Android camera to use a saved passkey.")
        case .connected, .connecting:
            return L10n.string("Connecting to your phone via Bluetooth…")
        case .handshaking:
            return L10n.string("Establishing encrypted tunnel…")
        case .confirmOnPhone:
            return L10n.string("Confirm with Face ID, Touch ID, or screen lock on your phone.")
        case .processing:
            return L10n.string("Completing verification…")
        }
    }
}

struct PasskeyPromptSheetView: View {
    @ObservedObject var viewModel: PasskeyPromptViewModel

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerView

            switch viewModel.mode {
            case .chooseCreate:
                createOptionsView
            case let .chooseLocalGet(candidates):
                localGetOptionsView(candidates: candidates)
            case .phoneQR:
                phoneQRView
            }

            if let errorMessage = viewModel.errorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.destructive)
                        .fixedSize(horizontal: false, vertical: true)

                    if viewModel.bluetoothPermissionDenied {
                        Button(L10n.string("Open Bluetooth Settings")) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11.5, weight: .medium))
                    }
                }
            }

            footerView
        }
        .padding(20)
        .frame(width: 380)
        .background(theme.popoverBackground.ignoresSafeArea())
    }

    private var headerView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(
                viewModel.isCreate
                    ? L10n.format("Create Passkey for %@", viewModel.rpID)
                    : L10n.format("Sign in to %@", viewModel.rpID)
            )
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(theme.foreground)
            .lineLimit(2)

            if !viewModel.accountLabel.isEmpty {
                Text(viewModel.accountLabel)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.mutedForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if viewModel.mode == .phoneQR {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if viewModel.cableStage != .waitingForScan && viewModel.errorMessage == nil {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(viewModel.stageDescription)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var footerView: some View {
        HStack(spacing: 8) {
            LinoButton(label: L10n.string("Cancel"), variant: .secondary, keyboardShortcut: "esc") {
                viewModel.onCancel()
            }
            .keyboardShortcut(.escape, modifiers: [])

            Spacer()

            if viewModel.mode == .phoneQR, viewModel.touchIDAvailable, viewModel.isCreate {
                LinoButton(label: L10n.string("Use Touch ID Instead"), variant: .ghost, leadingIcon: "touchid") {
                    viewModel.errorMessage = nil
                    viewModel.bluetoothPermissionDenied = false
                    viewModel.mode = .chooseCreate
                }
            }

            if case let .chooseLocalGet(candidates) = viewModel.mode, candidates.count > 1 {
                LinoButton(
                    label: L10n.string("Sign in with Touch ID"),
                    isDisabled: viewModel.isBusy,
                    keyboardShortcut: "return",
                    leadingIcon: "touchid"
                ) {
                    let chosen = candidates.first(where: { $0.credentialIDBase64URL == viewModel.selectedPasskeyID })
                        ?? candidates.first
                    viewModel.onSelectLocalTouchID(chosen)
                }
                .keyboardShortcut(.return, modifiers: [])
            }
        }
    }

    private var createOptionsView: some View {
        VStack(spacing: 6) {
            if viewModel.touchIDAvailable {
                PasskeyOptionRow(
                    icon: "touchid",
                    title: L10n.string("Save with Touch ID (This Mac)"),
                    subtitle: L10n.string("Protected by Apple Silicon Secure Enclave in Lino"),
                    isDisabled: viewModel.isBusy
                ) {
                    viewModel.onSelectLocalTouchID(nil)
                }
            }

            PasskeyOptionRow(
                icon: "qrcode",
                title: L10n.string("Use iPhone or Android (QR Code)"),
                subtitle: L10n.string("Save to iCloud Keychain or Google Password Manager"),
                isDisabled: viewModel.isBusy
            ) {
                viewModel.onStartPhoneQR()
            }
        }
    }

    private func localGetOptionsView(candidates: [StoredPasskeySummary]) -> some View {
        VStack(spacing: 6) {
            if candidates.count == 1, let single = candidates.first {
                PasskeyOptionRow(
                    icon: "touchid",
                    title: single.displayAccount,
                    subtitle: L10n.string("Sign in with Touch ID (Lino)"),
                    isDisabled: viewModel.isBusy
                ) {
                    viewModel.onSelectLocalTouchID(single)
                }
            } else {
                ForEach(candidates) { candidate in
                    let isSelected = viewModel.selectedPasskeyID == candidate.credentialIDBase64URL
                    Button {
                        viewModel.selectedPasskeyID = candidate.credentialIDBase64URL
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "person.crop.circle")
                                .font(.system(size: 17))
                                .foregroundStyle(theme.mutedForeground)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(candidate.displayAccount)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(theme.foreground)
                                Text(candidate.rpID)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(theme.mutedForeground)
                            }
                            Spacer(minLength: 0)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.foreground.opacity(isSelected ? 0.07 : 0))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            PasskeyOptionRow(
                icon: "qrcode",
                title: L10n.string("Use a Phone or Tablet (QR Code)"),
                subtitle: L10n.string("Sign in with iCloud Keychain or Android passkey"),
                isDisabled: viewModel.isBusy
            ) {
                viewModel.onStartPhoneQR()
            }
        }
    }

    private var phoneQRView: some View {
        // Phone cameras need dark-on-light modules, so the code keeps a white quiet zone in dark mode too.
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white)

            if let qrURI = viewModel.qrURI, let qrImage = Self.generateQRCodeImage(from: qrURI) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(10)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .environment(\.colorScheme, .light)
            }
        }
        .frame(width: 192, height: 192)
        .frame(maxWidth: .infinity)
    }

    private static func generateQRCodeImage(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 172, height: 172))
    }
}

private struct PasskeyOptionRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17))
                    .foregroundStyle(theme.foreground.opacity(0.75))
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.foreground)
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedForeground)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.foreground.opacity(isHovering && !isDisabled ? 0.07 : 0.035))
            )
            .contentShape(Rectangle())
            .animation(.easeInOut(duration: 0.12), value: isHovering)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .onHover { isHovering = $0 }
    }
}
