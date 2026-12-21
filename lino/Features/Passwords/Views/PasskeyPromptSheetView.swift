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

    var body: some View {
        VStack(spacing: 18) {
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
                VStack(spacing: 8) {
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    if viewModel.bluetoothPermissionDenied {
                        Button(L10n.string("Open Bluetooth Settings")) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 12, weight: .medium))
                    }
                }
                .padding(.horizontal, 8)
            }

            Divider()

            HStack {
                if viewModel.mode == .phoneQR, viewModel.touchIDAvailable, viewModel.isCreate {
                    Button(L10n.string("Use Touch ID Instead")) {
                        viewModel.errorMessage = nil
                        viewModel.bluetoothPermissionDenied = false
                        viewModel.mode = .chooseCreate
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12.5))
                }
                Spacer()
                Button(L10n.string("Cancel"), role: .cancel) {
                    viewModel.onCancel()
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
        }
        .padding(22)
        .frame(width: 390)
    }

    private var headerView: some View {
        VStack(spacing: 6) {
            Image(systemName: viewModel.mode == .phoneQR ? "qrcode" : "person.badge.key.fill")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.tint)

            Text(
                viewModel.isCreate
                    ? L10n.format("Create Passkey for %@", viewModel.rpID)
                    : L10n.format("Sign in to %@", viewModel.rpID)
            )
            .font(.system(size: 16, weight: .semibold))
            .multilineTextAlignment(.center)

            if !viewModel.accountLabel.isEmpty {
                Text(viewModel.accountLabel)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var createOptionsView: some View {
        VStack(spacing: 10) {
            if viewModel.touchIDAvailable {
                PasskeyOptionRowButton(
                    icon: "touchid",
                    title: L10n.string("Save with Touch ID (This Mac)"),
                    subtitle: L10n.string("Protected by Apple Silicon Secure Enclave in Lino"),
                    isPrimary: true,
                    isDisabled: viewModel.isBusy
                ) {
                    viewModel.onSelectLocalTouchID(nil)
                }
            }

            PasskeyOptionRowButton(
                icon: "iphone.radiowaves.left.and.right",
                title: L10n.string("Use iPhone or Android (QR Code)"),
                subtitle: L10n.string("Save to iCloud Keychain or Google Password Manager"),
                isPrimary: !viewModel.touchIDAvailable,
                isDisabled: viewModel.isBusy
            ) {
                viewModel.onStartPhoneQR()
            }
        }
    }

    private func localGetOptionsView(candidates: [StoredPasskeySummary]) -> some View {
        VStack(spacing: 12) {
            if candidates.count == 1, let single = candidates.first {
                PasskeyOptionRowButton(
                    icon: "touchid",
                    title: single.displayAccount,
                    subtitle: L10n.string("Sign in with Touch ID (Lino)"),
                    isPrimary: true,
                    isDisabled: viewModel.isBusy
                ) {
                    viewModel.onSelectLocalTouchID(single)
                }
            } else {
                VStack(spacing: 6) {
                    ForEach(candidates) { candidate in
                        let isSelected = viewModel.selectedPasskeyID == candidate.credentialIDBase64URL
                        Button {
                            viewModel.selectedPasskeyID = candidate.credentialIDBase64URL
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(candidate.displayAccount)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.primary)
                                    Text(candidate.rpID)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(isSelected ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.04))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    let chosen = candidates.first(where: { $0.credentialIDBase64URL == viewModel.selectedPasskeyID })
                        ?? candidates.first
                    viewModel.onSelectLocalTouchID(chosen)
                } label: {
                    Label(L10n.string("Sign in with Touch ID"), systemImage: "touchid")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(viewModel.isBusy)
            }

            PasskeyOptionRowButton(
                icon: "qrcode",
                title: L10n.string("Use a Phone or Tablet (QR Code)"),
                subtitle: L10n.string("Sign in with iCloud Keychain or Android passkey"),
                isPrimary: false,
                isDisabled: viewModel.isBusy
            ) {
                viewModel.onStartPhoneQR()
            }
        }
    }

    private var phoneQRView: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 210, height: 210)
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 2)

                if let qrURI = viewModel.qrURI, let qrImage = Self.generateQRCodeImage(from: qrURI) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 186, height: 186)
                } else {
                    ProgressView()
                        .controlSize(.regular)
                }
            }

            HStack(spacing: 8) {
                if viewModel.cableStage != .waitingForScan && viewModel.errorMessage == nil {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(viewModel.stageDescription)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
        }
    }

    private static func generateQRCodeImage(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 186, height: 186))
    }
}

private struct PasskeyOptionRowButton: View {
    let icon: String
    let title: String
    let subtitle: String
    let isPrimary: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isPrimary ? Color.accentColor : Color.secondary)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isPrimary ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isPrimary ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}
