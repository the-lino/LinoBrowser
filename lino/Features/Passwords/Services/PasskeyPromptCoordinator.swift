import AppKit
import Foundation
import SwiftUI

/// Coordinates WebAuthn / Passkey requests from `BrowserPage` across:
/// 1) Local Apple Silicon Secure Enclave Touch ID (`LinoPasskeyAuthenticator`)
/// 2) Hybrid / caBLE v2 Phone QR (`LinoCableHybridClient`)
/// using a non-blocking SwiftUI sheet attached to the active browser window.
@MainActor
final class PasskeyPromptCoordinator {
    static let shared = PasskeyPromptCoordinator()

    private struct ActivePrompt {
        let requestID: String
        let hostWindow: NSWindow?
        let sheetWindow: NSWindow
        var cableSession: LinoCableHybridClient.Session?
        var continuation: CheckedContinuation<[String: Any], Never>?
    }

    private var activePrompt: ActivePrompt?

    func handleRequest(
        _ payload: [String: Any],
        authoritativeOrigin: String,
        authoritativeHost: String,
        isCrossOrigin: Bool,
        spaceID: UUID,
        hostWindow: NSWindow?
    ) async -> [String: Any] {
        guard let action = payload["action"] as? String else {
            return ["error": "InvalidStateError", "message": "Missing passkey action."]
        }

        switch action {
        case "isAvailable":
            return [
                "ok": true,
                "platformAvailable": LinoPasskeyAuthenticator.shared.isTouchIDAvailable,
                "hybridAvailable": true
            ]
        case "cancel":
            if let requestID = payload["requestId"] as? String {
                cancelActivePrompt(matchingRequestID: requestID)
            }
            return ["ok": true]
        case "create":
            return await handleCreate(
                payload,
                origin: authoritativeOrigin,
                host: authoritativeHost,
                isCrossOrigin: isCrossOrigin,
                spaceID: spaceID,
                hostWindow: hostWindow
            )
        case "get":
            return await handleGet(
                payload,
                origin: authoritativeOrigin,
                host: authoritativeHost,
                isCrossOrigin: isCrossOrigin,
                spaceID: spaceID,
                hostWindow: hostWindow
            )
        default:
            return ["error": "NotSupportedError", "message": "Unsupported passkey action."]
        }
    }

    func cancelActivePrompt(matchingRequestID requestID: String? = nil) {
        guard let current = activePrompt else { return }
        if let requestID, current.requestID != requestID { return }
        finishActivePrompt(with: [
            "error": "AbortError",
            "message": "The passkey operation was aborted."
        ])
    }

    // MARK: - Create

    private func handleCreate(
        _ payload: [String: Any],
        origin: String,
        host: String,
        isCrossOrigin: Bool,
        spaceID: UUID,
        hostWindow: NSWindow?
    ) async -> [String: Any] {
        guard !isCrossOrigin else {
            return [
                "error": "NotAllowedError",
                "message": "Passkey registration is not allowed in cross-origin frames."
            ]
        }

        guard let challengeB64 = payload["challenge"] as? String, !challengeB64.isEmpty else {
            return ["error": "DataError", "message": "Missing passkey challenge."]
        }

        let rpID = ((payload["rpId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? host.lowercased()

        guard LinoPasskeyAuthenticator.isValidRPID(rpID, forPageHost: host) else {
            return ["error": "SecurityError", "message": "Invalid Relying Party ID for origin."]
        }

        let excludeIDs = Set(payload["excludeCredentialIds"] as? [String] ?? [])
        let authenticator = LinoPasskeyAuthenticator.shared
        if authenticator.hasExcludedCredential(rpID: rpID, spaceID: spaceID, excludeCredentialIDs: excludeIDs) {
            return ["error": "InvalidStateError", "message": "A matching passkey already exists on this device."]
        }

        let requestID = (payload["requestId"] as? String) ?? UUID().uuidString
        let rpName = payload["rpName"] as? String
        let userName = (payload["userName"] as? String) ?? ""
        let userDisplayName = payload["userDisplayName"] as? String
        let userIDB64 = (payload["userId"] as? String) ?? Base64URL.encode(Data(UUID().uuidString.utf8))
        let attachment = (payload["authenticatorAttachment"] as? String)?.lowercased()

        let startInPhoneQR = (attachment == "cross-platform") || !authenticator.isTouchIDAvailable
        let initialMode: PasskeyPromptMode = startInPhoneQR ? .phoneQR : .chooseCreate
        let accountLabel = (userDisplayName?.isEmpty == false ? userDisplayName! : userName)

        var cablePayload = payload
        cablePayload["origin"] = origin
        cablePayload["rpId"] = rpID
        cablePayload["crossOrigin"] = isCrossOrigin
        cablePayload["userId"] = userIDB64
        cablePayload["userName"] = userName

        return await presentPrompt(
            requestID: requestID,
            isCreate: true,
            rpID: rpID,
            accountLabel: accountLabel,
            initialMode: initialMode,
            hostWindow: hostWindow,
            onLocalTouchID: { _ in
                await authenticator.createCredentialWithTouchID(
                    rpID: rpID,
                    rpName: rpName,
                    origin: origin,
                    crossOrigin: false,
                    challengeBase64URL: challengeB64,
                    userIDBase64URL: userIDB64,
                    userName: userName,
                    userDisplayName: userDisplayName,
                    spaceID: spaceID
                )
            },
            startCable: { onEvent in
                LinoCableHybridClient.startMakeCredential(requestPayload: cablePayload, onEvent: onEvent)
            }
        )
    }

    // MARK: - Get

    private func handleGet(
        _ payload: [String: Any],
        origin: String,
        host: String,
        isCrossOrigin: Bool,
        spaceID: UUID,
        hostWindow: NSWindow?
    ) async -> [String: Any] {
        guard let challengeB64 = payload["challenge"] as? String, !challengeB64.isEmpty else {
            return ["error": "DataError", "message": "Missing passkey challenge."]
        }

        let rpID = ((payload["rpId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? host.lowercased()

        guard LinoPasskeyAuthenticator.isValidRPID(rpID, forPageHost: host) else {
            return ["error": "SecurityError", "message": "Invalid Relying Party ID for origin."]
        }

        let requestID = (payload["requestId"] as? String) ?? UUID().uuidString
        let allowIDs = Set(payload["allowCredentialIds"] as? [String] ?? [])
        let authenticator = LinoPasskeyAuthenticator.shared
        let candidates = authenticator.isTouchIDAvailable
            ? authenticator.matchingCandidates(rpID: rpID, spaceID: spaceID, allowCredentialIDs: allowIDs)
            : []

        // If no local passkey matches, open directly in Phone QR mode (e.g. Apple ID / iCloud Keychain).
        let initialMode: PasskeyPromptMode = candidates.isEmpty ? .phoneQR : .chooseLocalGet(candidates)

        var cablePayload = payload
        cablePayload["origin"] = origin
        cablePayload["rpId"] = rpID
        cablePayload["crossOrigin"] = isCrossOrigin

        return await presentPrompt(
            requestID: requestID,
            isCreate: false,
            rpID: rpID,
            accountLabel: "",
            initialMode: initialMode,
            hostWindow: hostWindow,
            onLocalTouchID: { chosen in
                guard let target = chosen ?? candidates.first else {
                    return ["error": "NotAllowedError", "message": "No local passkey selected."]
                }
                return await authenticator.signAssertionWithTouchID(
                    for: target,
                    origin: origin,
                    crossOrigin: isCrossOrigin,
                    challengeBase64URL: challengeB64
                )
            },
            startCable: { onEvent in
                LinoCableHybridClient.startGetAssertion(requestPayload: cablePayload, onEvent: onEvent)
            }
        )
    }

    // MARK: - Debug Preview

    #if DEBUG
        /// Opens the real sheet with a dummy example.com request; nothing is saved or sent to a site.
        func presentDebugPreview(_ mode: PasskeyPromptMode) {
            let rpID = "example.com"
            let isCreate = mode == .chooseCreate
            let cablePayload: [String: Any] = [
                "challenge": Base64URL.encode(Data(UUID().uuidString.utf8)),
                "origin": "https://\(rpID)",
                "rpId": rpID,
                "crossOrigin": false,
                "userId": Base64URL.encode(Data("preview".utf8)),
                "userName": "preview@example.com"
            ]
            Task {
                _ = await presentPrompt(
                    requestID: UUID().uuidString,
                    isCreate: isCreate,
                    rpID: rpID,
                    accountLabel: isCreate ? "preview@example.com" : "",
                    initialMode: mode,
                    hostWindow: nil,
                    onLocalTouchID: { _ in ["error": "NotAllowedError", "message": "Preview only."] },
                    startCable: { onEvent in
                        isCreate
                            ? LinoCableHybridClient.startMakeCredential(requestPayload: cablePayload, onEvent: onEvent)
                            : LinoCableHybridClient.startGetAssertion(requestPayload: cablePayload, onEvent: onEvent)
                    }
                )
            }
        }

        static let debugPreviewCandidates: [StoredPasskeySummary] = ["alice@example.com", "bob@example.com"].map {
            StoredPasskeySummary(
                credentialIDBase64URL: $0,
                rpID: "example.com",
                rpName: nil,
                userIDBase64URL: $0,
                userName: $0,
                userDisplayName: nil,
                signCount: 0,
                createdAt: Date(),
                lastUsedAt: nil,
                containerID: nil,
                storageKind: nil
            )
        }
    #endif

    // MARK: - Sheet Presentation Lifecycle

    private func presentPrompt(
        requestID: String,
        isCreate: Bool,
        rpID: String,
        accountLabel: String,
        initialMode: PasskeyPromptMode,
        hostWindow: NSWindow?,
        onLocalTouchID: @escaping (StoredPasskeySummary?) async -> [String: Any],
        startCable: @escaping (@escaping @MainActor (CableEvent) -> Void) -> LinoCableHybridClient.Session
    ) async -> [String: Any] {
        // Cancel any superseded prompt cleanly.
        if activePrompt != nil {
            cancelActivePrompt()
        }

        return await withCheckedContinuation { continuation in
            weak var viewModelRef: PasskeyPromptViewModel?

            let beginPhoneQR: () -> Void = { [weak self] in
                guard let self, let vm = viewModelRef else { return }
                self.activePrompt?.cableSession?.cancel()
                vm.mode = .phoneQR
                vm.qrURI = nil
                vm.cableStage = .initializing
                vm.errorMessage = nil
                vm.bluetoothPermissionDenied = false

                let session = startCable { [weak self, weak vm] event in
                    guard let self, let vm else { return }
                    guard self.activePrompt?.requestID == requestID else { return }
                    switch event {
                    case let .qr(uri):
                        vm.qrURI = uri
                        vm.cableStage = .waitingForScan
                    case let .status(stage):
                        vm.cableStage = stage
                    case let .result(resultPayload):
                        self.finishActivePrompt(with: resultPayload)
                    case let .error(name, message, bluetoothDenied):
                        if bluetoothDenied {
                            vm.errorMessage = message
                            vm.bluetoothPermissionDenied = true
                            vm.qrURI = nil
                        } else {
                            self.finishActivePrompt(with: ["error": name, "message": message])
                        }
                    }
                }
                self.activePrompt?.cableSession = session
            }

            let viewModel = PasskeyPromptViewModel(
                isCreate: isCreate,
                rpID: rpID,
                accountLabel: accountLabel,
                touchIDAvailable: LinoPasskeyAuthenticator.shared.isTouchIDAvailable,
                initialMode: initialMode,
                onSelectLocalTouchID: { [weak self] chosen in
                    guard let self, let vm = viewModelRef else { return }
                    vm.isBusy = true
                    vm.errorMessage = nil
                    self.activePrompt?.cableSession?.cancel()
                    self.activePrompt?.cableSession = nil
                    Task { @MainActor in
                        let response = await onLocalTouchID(chosen)
                        guard self.activePrompt?.requestID == requestID else { return }
                        if response["ok"] as? Bool == true {
                            self.finishActivePrompt(with: response)
                        } else {
                            vm.isBusy = false
                            vm.errorMessage = (response["message"] as? String)
                                ?? L10n.string("Authentication failed. Try again or use a phone QR code.")
                        }
                    }
                },
                onStartPhoneQR: {
                    beginPhoneQR()
                },
                onCancel: { [weak self] in
                    self?.finishActivePrompt(with: [
                        "error": "NotAllowedError",
                        "message": "Passkey request cancelled by user."
                    ])
                }
            )
            viewModelRef = viewModel

            let rootView = PasskeyPromptSheetView(viewModel: viewModel)
                .withTheme()
                .environment(\.locale, LocalizationManager.shared.locale)
            let hostingController = NSHostingController(rootView: rootView)
            let sheetWindow = NSWindow(contentViewController: hostingController)
            sheetWindow.styleMask = [.titled, .fullSizeContentView]
            sheetWindow.titleVisibility = .hidden
            sheetWindow.titlebarAppearsTransparent = true
            sheetWindow.isMovableByWindowBackground = true
            sheetWindow.isReleasedWhenClosed = false

            let resolvedHost = hostWindow ?? NSApp.keyWindow ?? NSApp.mainWindow
            activePrompt = ActivePrompt(
                requestID: requestID,
                hostWindow: resolvedHost,
                sheetWindow: sheetWindow,
                cableSession: nil,
                continuation: continuation
            )

            if let resolvedHost {
                resolvedHost.beginSheet(sheetWindow)
            } else {
                sheetWindow.center()
                sheetWindow.makeKeyAndOrderFront(nil)
            }

            if initialMode == .phoneQR {
                beginPhoneQR()
            }
        }
    }

    private func finishActivePrompt(with response: [String: Any]) {
        guard let current = activePrompt else { return }
        activePrompt = nil

        current.cableSession?.cancel()
        if let hostWindow = current.hostWindow {
            hostWindow.endSheet(current.sheetWindow)
        } else {
            current.sheetWindow.close()
        }
        current.continuation?.resume(returning: response)
    }
}
