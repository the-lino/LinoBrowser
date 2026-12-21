import Foundation
import LinoCable
import os

enum CableStage: String, Sendable {
    case initializing
    case waitingForScan
    case connected
    case connecting
    case handshaking
    case confirmOnPhone = "confirm_on_phone"
    case processing
}

enum CableEvent: Sendable {
    case qr(String)
    case status(CableStage)
    case result([String: Any])
    case error(name: String, message: String, bluetoothPermissionDenied: Bool)
}

/// Thread-safe Swift wrapper around the in-process Rust `liblino_cable.a` static library
/// (wrapping `webauthn-authenticator-rs` caBLE v2 / Hybrid Passkey transport).
final class LinoCableHybridClient: Sendable {
    private static let registryLock = OSAllocatedUnfairLock<RegistryState>(initialState: RegistryState())

    private struct RegistryState {
        var nextToken: Int = 1
        var handlers: [Int: (String) -> Void] = [:]
    }

    final class Session: @unchecked Sendable {
        private let token: Int
        private var rustHandle: UInt64 = 0
        private let lock = NSLock()
        private var isCancelled = false

        init(token: Int) {
            self.token = token
        }

        fileprivate func setRustHandle(_ handle: UInt64) {
            lock.lock()
            let shouldCancel = isCancelled
            rustHandle = handle
            lock.unlock()
            if shouldCancel, handle != 0 {
                lino_cable_cancel(handle)
            }
        }

        func cancel() {
            lock.lock()
            isCancelled = true
            let handle = rustHandle
            rustHandle = 0
            lock.unlock()

            LinoCableHybridClient.unregister(token: token)
            if handle != 0 {
                lino_cable_cancel(handle)
            }
        }

        deinit {
            cancel()
        }
    }

    static func startMakeCredential(
        requestPayload: [String: Any],
        onEvent: @escaping @MainActor (CableEvent) -> Void
    ) -> Session {
        startSession(isCreate: true, requestPayload: requestPayload, onEvent: onEvent)
    }

    static func startGetAssertion(
        requestPayload: [String: Any],
        onEvent: @escaping @MainActor (CableEvent) -> Void
    ) -> Session {
        startSession(isCreate: false, requestPayload: requestPayload, onEvent: onEvent)
    }

    private static func startSession(
        isCreate: Bool,
        requestPayload: [String: Any],
        onEvent: @escaping @MainActor (CableEvent) -> Void
    ) -> Session {
        let token = registryLock.withLock { state -> Int in
            let current = state.nextToken
            state.nextToken &+= 1
            if state.nextToken == 0 { state.nextToken = 1 }
            state.handlers[current] = { rawJSON in
                let parsed = parseEvent(rawJSON)
                if case .result = parsed {
                    unregister(token: current)
                } else if case .error = parsed {
                    unregister(token: current)
                }
                Task { @MainActor in
                    onEvent(parsed)
                }
            }
            return current
        }

        let session = Session(token: token)

        guard let data = try? JSONSerialization.data(withJSONObject: requestPayload),
              let jsonString = String(data: data, encoding: .utf8)
        else {
            unregister(token: token)
            Task { @MainActor in
                onEvent(.error(
                    name: "DataError",
                    message: "Failed to serialize passkey request.",
                    bluetoothPermissionDenied: false
                ))
            }
            return session
        }

        let ctx = UnsafeMutableRawPointer(bitPattern: token)
        let handle: UInt64 = jsonString.withCString { cStr in
            if isCreate {
                return lino_cable_start_make_credential(cStr, linoCableEventTrampoline, ctx)
            } else {
                return lino_cable_start_get_assertion(cStr, linoCableEventTrampoline, ctx)
            }
        }
        session.setRustHandle(handle)
        return session
    }

    fileprivate static func dispatchRawEvent(token: Int, json: String) {
        let handler = registryLock.withLock { $0.handlers[token] }
        handler?(json)
    }

    private static func unregister(token: Int) {
        registryLock.withLock { state in
            state.handlers.removeValue(forKey: token)
        }
    }

    private static func parseEvent(_ rawJSON: String) -> CableEvent {
        guard let data = rawJSON.data(using: .utf8),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = dict["type"] as? String
        else {
            return .error(
                name: "UnknownError",
                message: "Unexpected response from phone passkey module.",
                bluetoothPermissionDenied: false
            )
        }

        switch type {
        case "qr":
            if let uri = dict["uri"] as? String, !uri.isEmpty {
                return .qr(uri)
            }
            return .status(.initializing)
        case "status":
            let rawStage = (dict["stage"] as? String) ?? "connecting"
            return .status(CableStage(rawValue: rawStage) ?? .connecting)
        case "result":
            var payload = dict
            payload.removeValue(forKey: "type")
            return .result(payload)
        case "error":
            let name = (dict["name"] as? String) ?? "NotAllowedError"
            let message = (dict["message"] as? String) ?? "Phone passkey authentication failed."
            let btDenied = (dict["bluetoothPermissionDenied"] as? Bool) ?? false
            return .error(name: name, message: message, bluetoothPermissionDenied: btDenied)
        default:
            return .status(.connecting)
        }
    }
}

private func linoCableEventTrampoline(ctx: UnsafeMutableRawPointer?, eventJSON: UnsafePointer<CChar>?) {
    guard let ctx, let eventJSON else { return }
    let token = Int(bitPattern: ctx)
    let json = String(cString: eventJSON)
    LinoCableHybridClient.dispatchRawEvent(token: token, json: json)
}
