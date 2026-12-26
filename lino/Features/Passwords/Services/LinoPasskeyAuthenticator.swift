import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
import Security

enum PasskeyStorageKind: String, Codable, Equatable, Hashable {
    case secureEnclave
    case software
}

struct StoredPasskeySummary: Identifiable, Codable, Equatable, Hashable {
    var id: String { credentialIDBase64URL }
    let credentialIDBase64URL: String
    let rpID: String
    let rpName: String?
    let userIDBase64URL: String
    let userName: String
    let userDisplayName: String?
    var signCount: UInt32
    let createdAt: Date
    var lastUsedAt: Date?
    let containerID: UUID?
    var storageKind: PasskeyStorageKind?

    var effectiveStorageKind: PasskeyStorageKind {
        storageKind ?? .software
    }

    var displayAccount: String {
        if let display = userDisplayName, !display.isEmpty, display != userName {
            return "\(display) (\(userName))"
        }
        return userName.isEmpty ? "Passkey" : userName
    }
}

/// Minimal deterministic CBOR encoder (RFC 8949) for WebAuthn COSE EC2 P-256 keys & attestationObject.
enum WebAuthnCBOREncoder {
    static func encodeUnsigned(_ value: UInt64) -> Data {
        encodeHead(majorType: 0, value: value)
    }

    static func encodeNegative(_ value: Int64) -> Data {
        precondition(value < 0)
        return encodeHead(majorType: 1, value: UInt64(-1 - value))
    }

    static func encodeInt(_ value: Int64) -> Data {
        value >= 0 ? encodeUnsigned(UInt64(value)) : encodeNegative(value)
    }

    static func encodeBytes(_ data: Data) -> Data {
        var out = encodeHead(majorType: 2, value: UInt64(data.count))
        out.append(data)
        return out
    }

    static func encodeText(_ text: String) -> Data {
        let utf8 = Data(text.utf8)
        var out = encodeHead(majorType: 3, value: UInt64(utf8.count))
        out.append(utf8)
        return out
    }

    static func encodeMap(_ entries: [(Data, Data)]) -> Data {
        var out = encodeHead(majorType: 5, value: UInt64(entries.count))
        for (k, v) in entries {
            out.append(k)
            out.append(v)
        }
        return out
    }

    /// Encodes a P-256 public key as a COSE_Key (kty=EC2(2), alg=ES256(-7), crv=P-256(1), x, y).
    static func encodeCOSEP256PublicKey(x: Data, y: Data) -> Data {
        encodeMap([
            (encodeInt(1), encodeInt(2)),
            (encodeInt(3), encodeInt(-7)),
            (encodeInt(-1), encodeInt(1)),
            (encodeInt(-2), encodeBytes(x)),
            (encodeInt(-3), encodeBytes(y))
        ])
    }

    /// Encodes a WebAuthn `"none"` attestationObject.
    static func encodeNoneAttestationObject(authData: Data) -> Data {
        encodeMap([
            (encodeText("fmt"), encodeText("none")),
            (encodeText("attStmt"), encodeMap([])),
            (encodeText("authData"), encodeBytes(authData))
        ])
    }

    private static func encodeHead(majorType: UInt8, value: UInt64) -> Data {
        let major = majorType << 5
        var out = Data()
        if value < 24 {
            out.append(major | UInt8(value))
        } else if value <= UInt64(UInt8.max) {
            out.append(major | 24)
            out.append(UInt8(value))
        } else if value <= UInt64(UInt16.max) {
            out.append(major | 25)
            var be = UInt16(value).bigEndian
            out.append(Data(bytes: &be, count: 2))
        } else if value <= UInt64(UInt32.max) {
            out.append(major | 26)
            var be = UInt32(value).bigEndian
            out.append(Data(bytes: &be, count: 4))
        } else {
            out.append(major | 27)
            var be = value.bigEndian
            out.append(Data(bytes: &be, count: 8))
        }
        return out
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}

/// Lino's built-in local Touch ID Passkey (WebAuthn Platform Authenticator) for unsigned / ad-hoc builds.
/// On Apple Silicon, stores non-exportable P-256 keys inside the Secure Enclave via opaque
/// `dataRepresentation` blob files (0600) + `LAContext` Touch ID, avoiding Data Protection Keychain
/// `OSStatus -34018` errors. Automatically falls back to software P-256 keys in VMs or unit tests.
@MainActor
final class LinoPasskeyAuthenticator: ObservableObject {
    static let shared = LinoPasskeyAuthenticator()

    @Published private(set) var passkeys: [StoredPasskeySummary] = []

    private let keychainService = "com.linobrowser.app.passkeys"
    private let metadataURL: URL
    private let keysDirectoryURL: URL
    private let forceSoftwareKeys: Bool

    init(
        metadataURL: URL? = nil,
        keysDirectoryURL: URL? = nil,
        forceSoftwareKeys: Bool? = nil
    ) {
        if let metadataURL {
            self.metadataURL = metadataURL
            self.keysDirectoryURL = keysDirectoryURL
                ?? metadataURL.deletingLastPathComponent().appendingPathComponent("passkeys", isDirectory: true)
            self.forceSoftwareKeys = forceSoftwareKeys ?? true
        } else {
            let dir = AppSupportMigrator.migrateIfNeeded()
            self.metadataURL = dir.appendingPathComponent("passkeys-metadata.json")
            self.keysDirectoryURL = keysDirectoryURL ?? dir.appendingPathComponent("passkeys", isDirectory: true)
            self.forceSoftwareKeys = forceSoftwareKeys ?? false
        }
        ensureKeysDirectory()
        self.passkeys = loadMetadataFromDisk()
    }

    private nonisolated static let touchIDCacheLock = NSLock()
    private nonisolated(unsafe) static var cachedTouchIDAvailability: (value: Bool, expiresAt: CFAbsoluteTime)?
    private nonisolated(unsafe) static var touchIDRefreshInFlight = false
    private nonisolated static let touchIDCacheTTL: TimeInterval = 60.0

    /// Evaluates `LAContext` availability once off the main thread so new-tab creation never
    /// blocks on synchronous `coreauthd` XPC (~10-67 ms) or touches disk passkey metadata.
    nonisolated static func prewarmPlatformAuthenticatorAvailability() {
        touchIDCacheLock.lock()
        let now = CFAbsoluteTimeGetCurrent()
        if touchIDRefreshInFlight {
            touchIDCacheLock.unlock()
            return
        }
        if let cached = cachedTouchIDAvailability, cached.expiresAt > now {
            touchIDCacheLock.unlock()
            return
        }
        touchIDRefreshInFlight = true
        touchIDCacheLock.unlock()

        DispatchQueue.global(qos: .utility).async {
            let available = evaluateTouchIDAvailabilitySync()
            touchIDCacheLock.lock()
            cachedTouchIDAvailability = (available, CFAbsoluteTimeGetCurrent() + touchIDCacheTTL)
            touchIDRefreshInFlight = false
            touchIDCacheLock.unlock()
        }
    }

    nonisolated static func cachedPlatformAuthenticatorAvailable() -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        touchIDCacheLock.lock()
        if let cached = cachedTouchIDAvailability {
            let value = cached.value
            let expired = cached.expiresAt <= now
            touchIDCacheLock.unlock()
            if expired {
                prewarmPlatformAuthenticatorAvailability()
            }
            return value
        }
        touchIDCacheLock.unlock()

        let available = evaluateTouchIDAvailabilitySync()
        touchIDCacheLock.lock()
        cachedTouchIDAvailability = (available, CFAbsoluteTimeGetCurrent() + touchIDCacheTTL)
        touchIDCacheLock.unlock()
        return available
    }

    private nonisolated static func evaluateTouchIDAvailabilitySync() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
            || context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    var isTouchIDAvailable: Bool {
        Self.cachedPlatformAuthenticatorAvailable()
    }

    var usesSecureEnclave: Bool {
        !forceSoftwareKeys && SecureEnclave.isAvailable
    }

    func passkeys(for containerID: UUID?) -> [StoredPasskeySummary] {
        guard let containerID else { return passkeys }
        return passkeys.filter { $0.containerID == nil || $0.containerID == containerID }
    }

    func refresh() {
        passkeys = loadMetadataFromDisk()
    }

    func deletePasskey(_ summary: StoredPasskeySummary) {
        deleteStoredKeyMaterial(credentialID: summary.credentialIDBase64URL)
        passkeys.removeAll { $0.credentialIDBase64URL == summary.credentialIDBase64URL }
        saveMetadataToDisk(passkeys)
    }

    func deletePasskeys(for spaceID: UUID) {
        let matching = passkeys.filter { $0.containerID == spaceID }
        guard !matching.isEmpty else { return }
        for summary in matching {
            deleteStoredKeyMaterial(credentialID: summary.credentialIDBase64URL)
        }
        passkeys.removeAll { $0.containerID == spaceID }
        saveMetadataToDisk(passkeys)
    }

    // MARK: - Origin & RP ID Validation

    private static let disallowedPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
        "com.au", "net.au", "org.au", "gov.au",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp",
        "co.kr", "or.kr", "com.hk", "com.tw", "com.sg",
        "com.br", "co.in", "co.nz", "co.za",
        "github.io", "gitlab.io", "pages.dev", "workers.dev",
        "vercel.app", "netlify.app", "appspot.com", "herokuapp.com",
        "amazonaws.com", "cloudfront.net", "azurewebsites.net",
        "firebaseapp.com", "web.app", "fly.dev"
    ]

    static func authoritativeSecureOrigin(from pageURL: URL?) -> (origin: String, host: String)? {
        guard let pageURL,
              let scheme = pageURL.scheme?.lowercased(),
              let rawHost = pageURL.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty
        else {
            return nil
        }

        let normalizedHost = rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
            ? String(rawHost.dropFirst().dropLast())
            : rawHost

        let isLoopbackHost = normalizedHost == "localhost"
            || normalizedHost == "127.0.0.1"
            || normalizedHost == "::1"

        guard scheme == "https" || (scheme == "http" && isLoopbackHost) else {
            return nil
        }

        let formattedHost = normalizedHost.contains(":") ? "[\(normalizedHost)]" : normalizedHost
        let defaultPort = (scheme == "https") ? 443 : 80
        if let port = pageURL.port, port != defaultPort {
            return ("\(scheme)://\(formattedHost):\(port)", normalizedHost)
        }
        return ("\(scheme)://\(formattedHost)", normalizedHost)
    }

    static func isValidRPID(_ rpID: String, forPageHost host: String) -> Bool {
        let normalizedRP = rpID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedRP.isEmpty, !normalizedHost.isEmpty else { return false }
        guard !normalizedRP.hasPrefix("."), !normalizedRP.hasSuffix("."), !normalizedRP.contains("..") else {
            return false
        }

        let isLoopbackRP = normalizedRP == "localhost" || normalizedRP == "::1"
        if !normalizedRP.contains("."), !isLoopbackRP {
            return false
        }
        if disallowedPublicSuffixes.contains(normalizedRP) {
            return false
        }

        if normalizedRP == normalizedHost { return true }
        return normalizedHost.hasSuffix(".\(normalizedRP)") && normalizedRP.contains(".")
    }

    // MARK: - Candidate Matching

    func matchingCandidates(
        rpID: String,
        spaceID: UUID,
        allowCredentialIDs: Set<String>
    ) -> [StoredPasskeySummary] {
        let normalizedRP = rpID.lowercased()
        return passkeys.filter { entry in
            guard entry.rpID == normalizedRP else { return false }
            if let entryContainer = entry.containerID, entryContainer != spaceID {
                return false
            }
            if !allowCredentialIDs.isEmpty {
                return allowCredentialIDs.contains(entry.credentialIDBase64URL)
            }
            return true
        }
    }

    func hasExcludedCredential(
        rpID: String,
        spaceID: UUID,
        excludeCredentialIDs: Set<String>
    ) -> Bool {
        guard !excludeCredentialIDs.isEmpty else { return false }
        let normalizedRP = rpID.lowercased()
        return passkeys.contains { entry in
            entry.rpID == normalizedRP
                && (entry.containerID == nil || entry.containerID == spaceID)
                && excludeCredentialIDs.contains(entry.credentialIDBase64URL)
        }
    }

    // MARK: - Touch ID Authenticated Operations

    func createCredentialWithTouchID(
        rpID: String,
        rpName: String?,
        origin: String,
        crossOrigin: Bool = false,
        challengeBase64URL: String,
        userIDBase64URL: String,
        userName: String,
        userDisplayName: String?,
        spaceID: UUID
    ) async -> [String: Any] {
        let authReason = L10n.format("Create a passkey for %@", rpID)
        guard let authContext = await evaluateBiometricContext(reason: authReason) else {
            return ["error": "NotAllowedError", "message": "Touch ID authentication failed or cancelled."]
        }

        do {
            return try createCredential(
                rpID: rpID,
                rpName: rpName,
                origin: origin,
                crossOrigin: crossOrigin,
                challengeBase64URL: challengeBase64URL,
                userIDBase64URL: userIDBase64URL,
                userName: userName,
                userDisplayName: userDisplayName,
                spaceID: spaceID,
                authenticationContext: authContext
            )
        } catch {
            return ["error": "UnknownError", "message": error.localizedDescription]
        }
    }

    func signAssertionWithTouchID(
        for summary: StoredPasskeySummary,
        origin: String,
        crossOrigin: Bool = false,
        challengeBase64URL: String
    ) async -> [String: Any] {
        let authReason = L10n.format("Sign in to %@ as %@", summary.rpID, summary.displayAccount)
        guard let authContext = await evaluateBiometricContext(reason: authReason) else {
            return ["error": "NotAllowedError", "message": "Touch ID authentication failed or cancelled."]
        }

        do {
            return try signAssertion(
                for: summary,
                origin: origin,
                crossOrigin: crossOrigin,
                challengeBase64URL: challengeBase64URL,
                authenticationContext: authContext
            )
        } catch {
            return ["error": "UnknownError", "message": error.localizedDescription]
        }
    }

    // MARK: - Core WebAuthn Cryptographic Operations

    func createCredential(
        rpID: String,
        rpName: String?,
        origin: String,
        crossOrigin: Bool = false,
        challengeBase64URL: String,
        userIDBase64URL: String,
        userName: String,
        userDisplayName: String?,
        spaceID: UUID?,
        authenticationContext: LAContext? = nil
    ) throws -> [String: Any] {
        let generated = try generateAndPersistKeyPair(authenticationContext: authenticationContext)
        let credIDB64 = generated.credentialIDBase64URL
        let credIDData = generated.credentialIDData

        let rawPub = generated.publicKeyRawRepresentation
        let xCoord = rawPub.prefix(32)
        let yCoord = rawPub.suffix(32)
        let coseKey = WebAuthnCBOREncoder.encodeCOSEP256PublicKey(x: Data(xCoord), y: Data(yCoord))

        let rpIDHash = Data(SHA256.hash(data: Data(rpID.utf8)))
        // UP (0x01) | UV (0x04) | BE (0x08) | BS (0x10) | AT (0x40) = 0x5D (or 0x45 for device-bound)
        // Secure Enclave passkeys are device-bound (non-synced), so UP|UV|AT = 0x45.
        let flags: UInt8 = 0x45
        var signCountBE = UInt32(0).bigEndian
        let aaguid = Data(repeating: 0, count: 16)
        var credLenBE = UInt16(credIDData.count).bigEndian

        var authData = Data()
        authData.append(rpIDHash)
        authData.append(flags)
        authData.append(Data(bytes: &signCountBE, count: 4))
        authData.append(aaguid)
        authData.append(Data(bytes: &credLenBE, count: 2))
        authData.append(credIDData)
        authData.append(coseKey)

        let attestationObject = WebAuthnCBOREncoder.encodeNoneAttestationObject(authData: authData)
        let clientDataJSON = try Self.encodeClientDataJSON(
            type: "webauthn.create",
            challenge: challengeBase64URL,
            origin: origin,
            crossOrigin: crossOrigin
        )
        let spkiData = generated.publicKeyDERRepresentation

        let summary = StoredPasskeySummary(
            credentialIDBase64URL: credIDB64,
            rpID: rpID.lowercased(),
            rpName: rpName,
            userIDBase64URL: userIDBase64URL,
            userName: userName,
            userDisplayName: userDisplayName,
            signCount: 0,
            createdAt: Date(),
            lastUsedAt: Date(),
            containerID: spaceID,
            storageKind: generated.storageKind
        )
        let replacedPasskeys = passkeys.filter {
            $0.rpID == summary.rpID && $0.userIDBase64URL == userIDBase64URL && $0.containerID == spaceID
        }
        for replaced in replacedPasskeys {
            deleteStoredKeyMaterial(credentialID: replaced.credentialIDBase64URL)
        }
        passkeys.removeAll { $0.rpID == summary.rpID && $0.userIDBase64URL == userIDBase64URL && $0.containerID == spaceID }
        passkeys.insert(summary, at: 0)
        saveMetadataToDisk(passkeys)

        return [
            "ok": true,
            "id": credIDB64,
            "rawId": credIDB64,
            "clientDataJSON": Base64URL.encode(clientDataJSON),
            "attestationObject": Base64URL.encode(attestationObject),
            "authenticatorData": Base64URL.encode(authData),
            "publicKey": Base64URL.encode(spkiData),
            "publicKeyAlgorithm": -7,
            "transports": ["internal"],
            "authenticatorAttachment": "platform"
        ]
    }

    func signAssertion(
        for summary: StoredPasskeySummary,
        origin: String,
        crossOrigin: Bool = false,
        challengeBase64URL: String,
        authenticationContext: LAContext? = nil
    ) throws -> [String: Any] {
        let nextSignCount = summary.signCount &+ 1
        let rpIDHash = Data(SHA256.hash(data: Data(summary.rpID.utf8)))
        // UP (0x01) | UV (0x04) = 0x05 (device-bound platform authenticator)
        let flags: UInt8 = 0x05
        var signCountBE = nextSignCount.bigEndian

        var authData = Data()
        authData.append(rpIDHash)
        authData.append(flags)
        authData.append(Data(bytes: &signCountBE, count: 4))

        let clientDataJSON = try Self.encodeClientDataJSON(
            type: "webauthn.get",
            challenge: challengeBase64URL,
            origin: origin,
            crossOrigin: crossOrigin
        )
        let clientDataHash = Data(SHA256.hash(data: clientDataJSON))

        var signedPayload = Data()
        signedPayload.append(authData)
        signedPayload.append(clientDataHash)

        let signatureDER = try signPayload(
            signedPayload,
            credentialID: summary.credentialIDBase64URL,
            storageKind: summary.effectiveStorageKind,
            authenticationContext: authenticationContext
        )

        if let idx = passkeys.firstIndex(where: { $0.credentialIDBase64URL == summary.credentialIDBase64URL }) {
            passkeys[idx].signCount = nextSignCount
            passkeys[idx].lastUsedAt = Date()
            saveMetadataToDisk(passkeys)
        }

        return [
            "ok": true,
            "id": summary.credentialIDBase64URL,
            "rawId": summary.credentialIDBase64URL,
            "clientDataJSON": Base64URL.encode(clientDataJSON),
            "authenticatorData": Base64URL.encode(authData),
            "signature": Base64URL.encode(signatureDER),
            "userHandle": summary.userIDBase64URL,
            "authenticatorAttachment": "platform"
        ]
    }

    private static func encodeClientDataJSON(
        type: String,
        challenge: String,
        origin: String,
        crossOrigin: Bool
    ) throws -> Data {
        let obj: [String: Any] = [
            "type": type,
            "challenge": challenge,
            "origin": origin,
            "crossOrigin": crossOrigin
        ]
        return try JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
    }

    // MARK: - Biometrics

    private func evaluateBiometricContext(reason: String) async -> LAContext? {
        let context = LAContext()
        var error: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
            ? .deviceOwnerAuthenticationWithBiometrics
            : .deviceOwnerAuthentication
        do {
            let ok = try await context.evaluatePolicy(policy, localizedReason: reason)
            return ok ? context : nil
        } catch {
            return nil
        }
    }

    // MARK: - Secure Enclave Blob & Software Key Persistence

    private struct GeneratedKeyPair {
        let credentialIDData: Data
        let credentialIDBase64URL: String
        let publicKeyRawRepresentation: Data
        let publicKeyDERRepresentation: Data
        let storageKind: PasskeyStorageKind
    }

    private func generateAndPersistKeyPair(authenticationContext: LAContext?) throws -> GeneratedKeyPair {
        var randomBytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)

        if usesSecureEnclave, let seKey = try? makeSecureEnclaveKey(authenticationContext: authenticationContext) {
            let credIDData = status == errSecSuccess
                ? Data(randomBytes)
                : Data(SHA256.hash(data: seKey.publicKey.rawRepresentation))
            let credIDB64 = Base64URL.encode(credIDData)
            try writeProtectedKeyFile(seKey.dataRepresentation, url: secureEnclaveKeyURL(for: credIDB64))
            return GeneratedKeyPair(
                credentialIDData: credIDData,
                credentialIDBase64URL: credIDB64,
                publicKeyRawRepresentation: seKey.publicKey.rawRepresentation,
                publicKeyDERRepresentation: seKey.publicKey.derRepresentation,
                storageKind: .secureEnclave
            )
        }

        // Software fallback for VMs without Secure Enclave passthrough or unit tests.
        let swKey = P256.Signing.PrivateKey()
        let credIDData = status == errSecSuccess
            ? Data(randomBytes)
            : Data(SHA256.hash(data: swKey.publicKey.rawRepresentation))
        let credIDB64 = Base64URL.encode(credIDData)
        try writeProtectedKeyFile(swKey.rawRepresentation, url: softwareKeyURL(for: credIDB64))
        return GeneratedKeyPair(
            credentialIDData: credIDData,
            credentialIDBase64URL: credIDB64,
            publicKeyRawRepresentation: swKey.publicKey.rawRepresentation,
            publicKeyDERRepresentation: swKey.publicKey.derRepresentation,
            storageKind: .software
        )
    }

    private func makeSecureEnclaveKey(authenticationContext: LAContext?) throws -> SecureEnclave.P256.Signing.PrivateKey {
        var accessError: Unmanaged<CFError>?
        let accessControl = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            [.privateKeyUsage, .biometryCurrentSet],
            &accessError
        ) ?? SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            [.privateKeyUsage, .userPresence],
            nil
        )

        if let accessControl {
            return try SecureEnclave.P256.Signing.PrivateKey(
                accessControl: accessControl,
                authenticationContext: authenticationContext
            )
        }
        return try SecureEnclave.P256.Signing.PrivateKey(
            compactRepresentable: false,
            authenticationContext: authenticationContext
        )
    }

    private func signPayload(
        _ payload: Data,
        credentialID: String,
        storageKind: PasskeyStorageKind,
        authenticationContext: LAContext?
    ) throws -> Data {
        let seURL = secureEnclaveKeyURL(for: credentialID)
        if storageKind == .secureEnclave || FileManager.default.fileExists(atPath: seURL.path) {
            let blob = try Data(contentsOf: seURL)
            let seKey = try SecureEnclave.P256.Signing.PrivateKey(
                dataRepresentation: blob,
                authenticationContext: authenticationContext
            )
            return try seKey.signature(for: payload).derRepresentation
        }

        let swURL = softwareKeyURL(for: credentialID)
        let keyData: Data
        if FileManager.default.fileExists(atPath: swURL.path) {
            keyData = try Data(contentsOf: swURL)
        } else {
            keyData = try loadLegacyKeyFromKeychain(credentialID: credentialID)
        }
        let swKey = try P256.Signing.PrivateKey(rawRepresentation: keyData)
        return try swKey.signature(for: payload).derRepresentation
    }

    private func secureEnclaveKeyURL(for credentialID: String) -> URL {
        keysDirectoryURL.appendingPathComponent("\(credentialID).sekey")
    }

    private func softwareKeyURL(for credentialID: String) -> URL {
        keysDirectoryURL.appendingPathComponent("\(credentialID).key")
    }

    private func ensureKeysDirectory() {
        try? FileManager.default.createDirectory(at: keysDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: keysDirectoryURL.path)
    }

    private func writeProtectedKeyFile(_ data: Data, url: URL) throws {
        ensureKeysDirectory()
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func deleteStoredKeyMaterial(credentialID: String) {
        try? FileManager.default.removeItem(at: secureEnclaveKeyURL(for: credentialID))
        try? FileManager.default.removeItem(at: softwareKeyURL(for: credentialID))
        deleteLegacyKeyFromKeychain(credentialID: credentialID)
    }

    private func loadLegacyKeyFromKeychain(credentialID: String) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: credentialID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Passkey private key not found (OSStatus \(status))."
            ])
        }
        return data
    }

    private func deleteLegacyKeyFromKeychain(credentialID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: credentialID
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func loadMetadataFromDisk() -> [StoredPasskeySummary] {
        guard let data = try? Data(contentsOf: metadataURL),
              let decoded = try? JSONDecoder().decode([StoredPasskeySummary].self, from: data)
        else {
            return []
        }
        return decoded
    }

    private func saveMetadataToDisk(_ items: [StoredPasskeySummary]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: metadataURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadataURL.path)
    }
}
