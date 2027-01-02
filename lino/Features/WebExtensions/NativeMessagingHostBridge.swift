import AppKit
import Foundation
import os.log
import WebKit

private let nativeMessagingLogger = Logger(
    subsystem: "com.linobrowser.lino",
    category: "NativeMessaging"
)

enum NativeMessagingError: LocalizedError, Equatable {
    case invalidHostName(String)
    case hostNotFound(String)
    case invalidManifest(String)
    case extensionNotAllowed(String)
    case binaryNotFound(String)
    case userDenied(String)
    case invalidMessage(String)
    case messageTooLarge(Int)
    case processLaunchFailed(String)
    case hostDisconnected(Int32?)
    case timeout

    var errorDescription: String? {
        switch self {
        case .invalidHostName(let name):
            return "Invalid native messaging host name: \(name)"
        case .hostNotFound(let name):
            return "Specified native messaging host not found: \(name)"
        case .invalidManifest(let detail):
            return "Invalid native messaging host manifest: \(detail)"
        case .extensionNotAllowed(let name):
            return "Access to the specified native messaging host is forbidden: \(name)"
        case .binaryNotFound(let path):
            return "Native messaging host executable not found or not executable: \(path)"
        case .userDenied(let name):
            return "User denied native messaging access to \(name)."
        case .invalidMessage(let detail):
            return "Invalid native messaging JSON payload: \(detail)"
        case .messageTooLarge(let size):
            return "Native messaging payload exceeds size limit (\(size) bytes)."
        case .processLaunchFailed(let detail):
            return "Failed to launch native messaging host: \(detail)"
        case .hostDisconnected(let status):
            if let status {
                return "Native messaging host exited (status \(status))."
            }
            return "Native messaging host disconnected."
        case .timeout:
            return "Native messaging host timed out waiting for a response."
        }
    }
}

// MARK: - Wire Framing Codec (Chrome / Firefox 4-byte LE UInt32 + UTF-8 JSON)

enum NativeMessagingWireCodec {
    static let maxInboundMessageBytes = 4 * 1024 * 1024
    static let maxOutboundMessageBytes = 16 * 1024 * 1024

    static func encode(_ message: Any) throws -> Data {
        let payload: Data
        do {
            payload = try JSONSerialization.data(
                withJSONObject: message,
                options: [.fragmentsAllowed]
            )
        } catch {
            throw NativeMessagingError.invalidMessage(error.localizedDescription)
        }
        guard payload.count <= maxOutboundMessageBytes else {
            throw NativeMessagingError.messageTooLarge(payload.count)
        }
        var length = UInt32(payload.count).littleEndian
        var framed = Data(capacity: 4 + payload.count)
        withUnsafeBytes(of: &length) { framed.append(contentsOf: $0) }
        framed.append(payload)
        return framed
    }
}

final class NativeMessagingFrameReader {
    private var buffer = Data()
    private let maxMessageBytes: Int

    init(maxMessageBytes: Int = NativeMessagingWireCodec.maxInboundMessageBytes) {
        self.maxMessageBytes = maxMessageBytes
    }

    func append(_ chunk: Data) throws -> [Any] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)

        var decoded: [Any] = []
        var cursor = 0

        while buffer.count - cursor >= 4 {
            let b0 = UInt32(buffer[cursor])
            let b1 = UInt32(buffer[cursor + 1]) << 8
            let b2 = UInt32(buffer[cursor + 2]) << 16
            let b3 = UInt32(buffer[cursor + 3]) << 24
            let length = Int(b0 | b1 | b2 | b3)

            guard length > 0 else {
                buffer.removeAll(keepingCapacity: false)
                throw NativeMessagingError.invalidMessage("Zero-length native messaging frame.")
            }
            guard length <= maxMessageBytes else {
                buffer.removeAll(keepingCapacity: false)
                throw NativeMessagingError.messageTooLarge(length)
            }

            let frameEnd = cursor + 4 + length
            guard buffer.count >= frameEnd else {
                break
            }

            let payload = buffer.subdata(in: (cursor + 4)..<frameEnd)
            cursor = frameEnd

            do {
                let obj = try JSONSerialization.jsonObject(with: payload, options: [.fragmentsAllowed])
                decoded.append(obj)
            } catch {
                buffer.removeAll(keepingCapacity: false)
                throw NativeMessagingError.invalidMessage(error.localizedDescription)
            }
        }

        if cursor > 0 {
            if cursor >= buffer.count {
                buffer.removeAll(keepingCapacity: true)
            } else {
                buffer.removeSubrange(0..<cursor)
            }
        }
        return decoded
    }
}

// MARK: - Host Manifest Discovery & Authorization

struct NativeMessagingHostManifest: Codable, Equatable, Sendable {
    let name: String
    let description: String?
    let path: String
    let type: String
    let allowedOrigins: [String]?
    let allowedExtensions: [String]?

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case path
        case type
        case allowedOrigins = "allowed_origins"
        case allowedExtensions = "allowed_extensions"
    }
}

enum NativeMessagingHostSource: String, Equatable, Sendable {
    case lino = "Lino"
    case firefox = "Firefox"
    case chrome = "Chrome"
    case chromium = "Chromium"
    case brave = "Brave"
    case edge = "Microsoft Edge"
    case arc = "Arc"
    case systemFirefox = "System (Mozilla)"
    case systemChrome = "System (Chrome)"
}

enum NativeMessagingMatchFlavor: Equatable, Sendable {
    case chromeOrigin(String)
    case firefoxExtension(String)
    case linoExplicit(String)
}

struct NativeMessagingHostResolution: Equatable, Sendable {
    let manifest: NativeMessagingHostManifest
    let manifestURL: URL
    let canonicalBinaryURL: URL
    let source: NativeMessagingHostSource
    let matchFlavor: NativeMessagingMatchFlavor

    var launchArguments: [String] {
        switch matchFlavor {
        case .chromeOrigin(let origin):
            return [origin]
        case .firefoxExtension(let extensionID):
            return [manifestURL.path, extensionID]
        case .linoExplicit(let identifier):
            return [manifestURL.path, identifier]
        }
    }
}

enum NativeMessagingHostDiagnostic: Equatable, Sendable {
    case ready(manifestPath: String, binaryPath: String, sourceLabel: String)
    case binaryMissing(manifestPath: String, expectedBinary: String, sourceLabel: String)
    case notInstalled
}

struct NativeMessagingSearchLocation: Equatable, Sendable {
    let source: NativeMessagingHostSource
    let directoryURL: URL
}

enum NativeMessagingHostResolver {
    static func isValidHostName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 255 else { return false }
        let segments = name.split(separator: ".", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return false }
        for segment in segments {
            guard !segment.isEmpty else { return false }
            for scalar in segment.unicodeScalars {
                let isLower = scalar.value >= 97 && scalar.value <= 122
                let isDigit = scalar.value >= 48 && scalar.value <= 57
                let isUnderscore = scalar.value == 95
                if !(isLower || isDigit || isUnderscore) {
                    return false
                }
            }
        }
        return true
    }

    static func defaultSearchLocations(
        preferFirefox: Bool = false,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        systemLibrary: URL = URL(fileURLWithPath: "/Library", isDirectory: true)
    ) -> [NativeMessagingSearchLocation] {
        let appSupport = homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        let lino = NativeMessagingSearchLocation(
            source: .lino,
            directoryURL: appSupport.appendingPathComponent("Lino/NativeMessagingHosts", isDirectory: true)
        )
        let firefox = NativeMessagingSearchLocation(
            source: .firefox,
            directoryURL: appSupport.appendingPathComponent("Mozilla/NativeMessagingHosts", isDirectory: true)
        )
        let chrome = NativeMessagingSearchLocation(
            source: .chrome,
            directoryURL: appSupport.appendingPathComponent("Google/Chrome/NativeMessagingHosts", isDirectory: true)
        )
        let chromium = NativeMessagingSearchLocation(
            source: .chromium,
            directoryURL: appSupport.appendingPathComponent("Chromium/NativeMessagingHosts", isDirectory: true)
        )
        let brave = NativeMessagingSearchLocation(
            source: .brave,
            directoryURL: appSupport.appendingPathComponent("BraveSoftware/Brave-Browser/NativeMessagingHosts", isDirectory: true)
        )
        let edge = NativeMessagingSearchLocation(
            source: .edge,
            directoryURL: appSupport.appendingPathComponent("Microsoft Edge/NativeMessagingHosts", isDirectory: true)
        )
        let arc = NativeMessagingSearchLocation(
            source: .arc,
            directoryURL: appSupport.appendingPathComponent("Arc/User Data/NativeMessagingHosts", isDirectory: true)
        )
        let systemFirefox = NativeMessagingSearchLocation(
            source: .systemFirefox,
            directoryURL: systemLibrary.appendingPathComponent("Application Support/Mozilla/NativeMessagingHosts", isDirectory: true)
        )
        let systemChrome = NativeMessagingSearchLocation(
            source: .systemChrome,
            directoryURL: systemLibrary.appendingPathComponent("Google/Chrome/NativeMessagingHosts", isDirectory: true)
        )

        if preferFirefox {
            return [lino, firefox, systemFirefox, chrome, chromium, brave, edge, arc, systemChrome]
        }
        return [lino, chrome, chromium, brave, edge, arc, firefox, systemChrome, systemFirefox]
    }

    static func resolve(
        hostName: String,
        linoExtensionID: String,
        originalExtensionID: String?,
        sourceKind: WebExtensionSourceKind,
        searchLocations: [NativeMessagingSearchLocation]? = nil,
        fileManager: FileManager = .default
    ) -> Swift.Result<NativeMessagingHostResolution, NativeMessagingError> {
        let trimmedHost = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidHostName(trimmedHost) else {
            return .failure(.invalidHostName(hostName))
        }

        let preferFirefox = sourceKind == .firefox
            || (originalExtensionID?.contains("@") == true)
            || (originalExtensionID?.hasPrefix("{") == true)
        let locations = searchLocations ?? defaultSearchLocations(preferFirefox: preferFirefox)

        var lastNonNotFoundError: NativeMessagingError?

        for location in locations {
            let manifestURL = location.directoryURL.appendingPathComponent("\(trimmedHost).json", isDirectory: false)
            guard fileManager.fileExists(atPath: manifestURL.path) else {
                continue
            }

            let manifest: NativeMessagingHostManifest
            do {
                let data = try Data(contentsOf: manifestURL)
                manifest = try JSONDecoder().decode(NativeMessagingHostManifest.self, from: data)
            } catch {
                lastNonNotFoundError = .invalidManifest("\(manifestURL.lastPathComponent): \(error.localizedDescription)")
                continue
            }

            guard manifest.name == trimmedHost else {
                lastNonNotFoundError = .invalidManifest("Manifest name '\(manifest.name)' does not match '\(trimmedHost)'.")
                continue
            }
            guard manifest.type.lowercased() == "stdio" else {
                lastNonNotFoundError = .invalidManifest("Unsupported native messaging type '\(manifest.type)'.")
                continue
            }

            guard let matchFlavor = authorizeExtension(
                manifest: manifest,
                source: location.source,
                linoExtensionID: linoExtensionID,
                originalExtensionID: originalExtensionID
            ) else {
                lastNonNotFoundError = .extensionNotAllowed(trimmedHost)
                continue
            }

            guard let canonicalBinary = validateExecutable(at: manifest.path, fileManager: fileManager) else {
                lastNonNotFoundError = .binaryNotFound(manifest.path)
                continue
            }

            return .success(
                NativeMessagingHostResolution(
                    manifest: manifest,
                    manifestURL: manifestURL,
                    canonicalBinaryURL: canonicalBinary,
                    source: location.source,
                    matchFlavor: matchFlavor
                )
            )
        }

        return .failure(lastNonNotFoundError ?? .hostNotFound(trimmedHost))
    }

    static func diagnose(
        hostName: String,
        searchLocations: [NativeMessagingSearchLocation]? = nil,
        fileManager: FileManager = .default
    ) -> NativeMessagingHostDiagnostic {
        let trimmedHost = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidHostName(trimmedHost) else { return .notInstalled }

        let locations = searchLocations ?? defaultSearchLocations(preferFirefox: true)
        var firstMissingBinary: (manifestPath: String, expectedBinary: String, sourceLabel: String)?

        for location in locations {
            let manifestURL = location.directoryURL.appendingPathComponent("\(trimmedHost).json", isDirectory: false)
            guard fileManager.fileExists(atPath: manifestURL.path),
                  let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(NativeMessagingHostManifest.self, from: data),
                  manifest.name == trimmedHost,
                  manifest.type.lowercased() == "stdio"
            else {
                continue
            }
            if let canonicalBinary = validateExecutable(at: manifest.path, fileManager: fileManager) {
                return .ready(
                    manifestPath: manifestURL.path,
                    binaryPath: canonicalBinary.path,
                    sourceLabel: location.source.rawValue
                )
            }
            if firstMissingBinary == nil {
                firstMissingBinary = (manifestURL.path, manifest.path, location.source.rawValue)
            }
        }

        if let missing = firstMissingBinary {
            return .binaryMissing(
                manifestPath: missing.manifestPath,
                expectedBinary: missing.expectedBinary,
                sourceLabel: missing.sourceLabel
            )
        }
        return .notInstalled
    }

    private static func authorizeExtension(
        manifest: NativeMessagingHostManifest,
        source: NativeMessagingHostSource,
        linoExtensionID: String,
        originalExtensionID: String?
    ) -> NativeMessagingMatchFlavor? {
        let normalizedOriginal = originalExtensionID?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let allowedExtensions = manifest.allowedExtensions, !allowedExtensions.isEmpty {
            if let orig = normalizedOriginal, !orig.isEmpty,
               allowedExtensions.contains(where: { $0.caseInsensitiveCompare(orig) == .orderedSame })
            {
                return .firefoxExtension(orig)
            }
            if source == .lino,
               allowedExtensions.contains(where: { $0 == "*" || $0.caseInsensitiveCompare(linoExtensionID) == .orderedSame })
            {
                return .linoExplicit(linoExtensionID)
            }
        }

        if let allowedOrigins = manifest.allowedOrigins, !allowedOrigins.isEmpty {
            if let orig = normalizedOriginal, !orig.isEmpty {
                let expectedOrigin = "chrome-extension://\(orig.lowercased())/"
                if allowedOrigins.contains(where: { $0.lowercased() == expectedOrigin }) {
                    return .chromeOrigin(expectedOrigin)
                }
            }
            if source == .lino {
                let linoOrigin = "chrome-extension://\(linoExtensionID.lowercased())/"
                if allowedOrigins.contains(where: { $0 == "*" || $0.lowercased() == linoOrigin }) {
                    return .linoExplicit(linoExtensionID)
                }
            }
        }

        return nil
    }

    private static func validateExecutable(at rawPath: String, fileManager: FileManager) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let resolved = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              fileManager.isExecutableFile(atPath: resolved.path)
        else {
            return nil
        }
        return resolved
    }
}

// MARK: - Subprocess Session

final class NativeMessagingProcessSession: @unchecked Sendable {
    let id: UUID
    let resolution: NativeMessagingHostResolution

    private let ioQueue = DispatchQueue(label: "com.linobrowser.native-messaging.io")
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let reader = NativeMessagingFrameReader()
    private let stateLock = NSLock()

    private var hasStarted = false
    private var isClosed = false
    private var onMessage: ((Any) -> Void)?
    private var onDisconnect: ((Error?) -> Void)?

    init(
        id: UUID = UUID(),
        resolution: NativeMessagingHostResolution,
        onMessage: @escaping (Any) -> Void,
        onDisconnect: @escaping (Error?) -> Void
    ) {
        self.id = id
        self.resolution = resolution
        self.onMessage = onMessage
        self.onDisconnect = onDisconnect
    }

    func start() throws {
        stateLock.lock()
        guard !hasStarted, !isClosed else {
            stateLock.unlock()
            return
        }
        hasStarted = true
        stateLock.unlock()

        process.executableURL = resolution.canonicalBinaryURL
        process.arguments = resolution.launchArguments
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutHandle = stdoutPipe.fileHandleForReading
        stdoutHandle.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else { return }
            self.ioQueue.async {
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    self.finishDisconnect(error: nil)
                    return
                }
                do {
                    let messages = try self.reader.append(chunk)
                    for message in messages {
                        self.deliverMessage(message)
                    }
                } catch {
                    handle.readabilityHandler = nil
                    self.terminateInternal(disconnectError: error)
                }
            }
        }

        // Continuously drain stderr so noisy hosts never block on a full OS pipe buffer.
        let stderrHandle = stderrPipe.fileHandleForReading
        stderrHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data.prefix(512), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty
            {
                let host = self?.resolution.manifest.name ?? "unknown"
                nativeMessagingLogger.debug("Host \(host, privacy: .public) stderr: \(text, privacy: .public)")
            }
        }

        process.terminationHandler = { [weak self] proc in
            guard let self else { return }
            self.ioQueue.async {
                let status = proc.terminationStatus
                let err: Error? = status == 0 ? nil : NativeMessagingError.hostDisconnected(status)
                self.finishDisconnect(error: err)
            }
        }

        do {
            try process.run()
        } catch {
            stdoutHandle.readabilityHandler = nil
            stderrHandle.readabilityHandler = nil
            closePipes()
            throw NativeMessagingError.processLaunchFailed(error.localizedDescription)
        }
    }

    func send(_ message: Any) throws {
        let framed = try NativeMessagingWireCodec.encode(message)
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let closed = self.isClosed
            self.stateLock.unlock()
            guard !closed else { return }
            do {
                try self.stdinPipe.fileHandleForWriting.write(contentsOf: framed)
            } catch {
                self.terminateInternal(disconnectError: error)
            }
        }
    }

    func closeStdin() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            try? self.stdinPipe.fileHandleForWriting.close()
        }
    }

    func terminate() {
        ioQueue.async { [weak self] in
            self?.terminateInternal(disconnectError: nil)
        }
    }

    private func deliverMessage(_ message: Any) {
        stateLock.lock()
        let handler = isClosed ? nil : onMessage
        stateLock.unlock()
        handler?(message)
    }

    private func terminateInternal(disconnectError: Error?) {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        closePipes()
        if process.isRunning {
            process.terminate()
        }
        finishDisconnect(error: disconnectError)
    }

    private func finishDisconnect(error: Error?) {
        stateLock.lock()
        guard !isClosed else {
            stateLock.unlock()
            return
        }
        isClosed = true
        let handler = onDisconnect
        onMessage = nil
        onDisconnect = nil
        stateLock.unlock()

        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        closePipes()
        handler?(error)
    }

    private func closePipes() {
        try? stdinPipe.fileHandleForWriting.close()
        try? stdoutPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForReading.close()
    }
}

// MARK: - Trust Prompt & Bridge Manager

enum NativeMessagingTrustDecision: Equatable {
    case allowAndRemember
    case allowOnce
    case deny
}

@available(macOS 15.4, *)
@MainActor
final class NativeMessagingBridgeManager {
    static let shared = NativeMessagingBridgeManager()

    private struct ActiveSessionEntry {
        let controllerKey: String
        let extensionID: UUID
        let session: NativeMessagingProcessSession
        weak var port: WKWebExtension.MessagePort?
    }

    private var activeSessions: [UUID: ActiveSessionEntry] = [:]

    /// Overridable in tests to avoid blocking on modal UI alerts.
    var trustPromptHandler: ((_ extensionName: String, _ resolution: NativeMessagingHostResolution) -> NativeMessagingTrustDecision)?

    private init() {}

    func connect(
        port: WKWebExtension.MessagePort,
        record: WebExtensionRecord,
        originalExtensionID: String?,
        controllerKey: String,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        guard let hostName = port.applicationIdentifier, !hostName.isEmpty else {
            completionHandler(NativeMessagingError.invalidHostName(""))
            return
        }

        let resolutionResult = NativeMessagingHostResolver.resolve(
            hostName: hostName,
            linoExtensionID: record.id.uuidString,
            originalExtensionID: originalExtensionID,
            sourceKind: record.resolvedSourceKind
        )

        let resolution: NativeMessagingHostResolution
        switch resolutionResult {
        case .success(let resolved):
            resolution = resolved
        case .failure(let error):
            nativeMessagingLogger.warning("Native messaging resolve failed for \(hostName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            completionHandler(error)
            return
        }

        guard ensureTrusted(record: record, resolution: resolution) else {
            completionHandler(NativeMessagingError.userDenied(hostName))
            return
        }

        let sessionID = UUID()
        let session = NativeMessagingProcessSession(
            id: sessionID,
            resolution: resolution,
            onMessage: { [weak self] payload in
                Task { @MainActor [weak self] in
                    guard let self, let entry = self.activeSessions[sessionID], let port = entry.port else { return }
                    do {
                        try await port.sendMessage(payload)
                    } catch {
                        nativeMessagingLogger.debug("Failed forwarding native message to extension: \(error.localizedDescription, privacy: .public)")
                    }
                }
            },
            onDisconnect: { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self, let entry = self.activeSessions.removeValue(forKey: sessionID) else { return }
                    entry.port?.disconnect(throwing: error)
                }
            }
        )

        port.messageHandler = { [weak session] message, error in
            if let error {
                nativeMessagingLogger.debug("Extension port message error: \(error.localizedDescription, privacy: .public)")
                return
            }
            guard let session, let message else { return }
            do {
                try session.send(message)
            } catch {
                session.terminate()
            }
        }

        port.disconnectHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let entry = self.activeSessions.removeValue(forKey: sessionID) else { return }
                entry.session.terminate()
            }
        }

        activeSessions[sessionID] = ActiveSessionEntry(
            controllerKey: controllerKey,
            extensionID: record.id,
            session: session,
            port: port
        )

        do {
            try session.start()
            completionHandler(nil)
        } catch {
            activeSessions.removeValue(forKey: sessionID)
            port.messageHandler = nil
            port.disconnectHandler = nil
            completionHandler(error)
        }
    }

    func sendOneShotMessage(
        _ message: Any,
        toHost hostName: String?,
        record: WebExtensionRecord,
        originalExtensionID: String?,
        controllerKey: String,
        timeout: TimeInterval = 15,
        replyHandler: @escaping (Any?, (any Error)?) -> Void
    ) {
        guard let hostName, !hostName.isEmpty else {
            replyHandler(nil, NativeMessagingError.invalidHostName(""))
            return
        }

        let resolutionResult = NativeMessagingHostResolver.resolve(
            hostName: hostName,
            linoExtensionID: record.id.uuidString,
            originalExtensionID: originalExtensionID,
            sourceKind: record.resolvedSourceKind
        )

        let resolution: NativeMessagingHostResolution
        switch resolutionResult {
        case .success(let resolved):
            resolution = resolved
        case .failure(let error):
            replyHandler(nil, error)
            return
        }

        guard ensureTrusted(record: record, resolution: resolution) else {
            replyHandler(nil, NativeMessagingError.userDenied(hostName))
            return
        }

        var didReply = false
        var timeoutTask: Task<Void, Never>?
        let sessionID = UUID()

        let complete: @MainActor (Any?, Error?) -> Void = { [weak self] reply, error in
            guard !didReply else { return }
            didReply = true
            timeoutTask?.cancel()
            timeoutTask = nil
            if let entry = self?.activeSessions.removeValue(forKey: sessionID) {
                entry.session.terminate()
            }
            replyHandler(reply, error)
        }

        let session = NativeMessagingProcessSession(
            id: sessionID,
            resolution: resolution,
            onMessage: { payload in
                Task { @MainActor in
                    complete(payload, nil)
                }
            },
            onDisconnect: { error in
                Task { @MainActor in
                    complete(nil, error ?? NativeMessagingError.hostDisconnected(nil))
                }
            }
        )

        activeSessions[sessionID] = ActiveSessionEntry(
            controllerKey: controllerKey,
            extensionID: record.id,
            session: session,
            port: nil
        )

        timeoutTask = Task { @MainActor in
            let ns = UInt64(max(timeout, 0.5) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            complete(nil, NativeMessagingError.timeout)
        }

        do {
            try session.start()
            try session.send(message)
            session.closeStdin()
        } catch {
            complete(nil, error)
        }
    }

    func disconnectAll(forControllerKey controllerKey: String) {
        let matching = activeSessions.filter { $0.value.controllerKey == controllerKey }
        for (id, entry) in matching {
            activeSessions.removeValue(forKey: id)
            entry.session.terminate()
            entry.port?.disconnect(throwing: nil)
        }
    }

    func disconnectAll(forExtensionID extensionID: UUID) {
        let matching = activeSessions.filter { $0.value.extensionID == extensionID }
        for (id, entry) in matching {
            activeSessions.removeValue(forKey: id)
            entry.session.terminate()
            entry.port?.disconnect(throwing: nil)
        }
    }

    func disconnectAllSessions() {
        let all = activeSessions
        activeSessions.removeAll()
        for (_, entry) in all {
            entry.session.terminate()
            entry.port?.disconnect(throwing: nil)
        }
    }

    private func ensureTrusted(
        record: WebExtensionRecord,
        resolution: NativeMessagingHostResolution
    ) -> Bool {
        let settings = SettingsStore.shared
        let extensionKey = record.id.uuidString
        let hostName = resolution.manifest.name
        let binaryPath = resolution.canonicalBinaryURL.path

        if settings.isNativeMessagingHostTrusted(
            extensionID: extensionKey,
            hostName: hostName,
            canonicalBinaryPath: binaryPath
        ) {
            return true
        }

        let decision: NativeMessagingTrustDecision
        if let trustPromptHandler {
            decision = trustPromptHandler(record.name, resolution)
        } else {
            decision = presentTrustAlert(extensionName: record.name, resolution: resolution)
        }

        switch decision {
        case .allowAndRemember:
            settings.trustNativeMessagingHost(
                extensionID: extensionKey,
                extensionName: record.name,
                hostName: hostName,
                canonicalBinaryPath: binaryPath
            )
            return true
        case .allowOnce:
            return true
        case .deny:
            return false
        }
    }

    private func presentTrustAlert(
        extensionName: String,
        resolution: NativeMessagingHostResolution
    ) -> NativeMessagingTrustDecision {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.format(
            "Allow \"%@\" to connect to native app \"%@\"?",
            extensionName,
            resolution.manifest.name
        )
        alert.informativeText = L10n.format(
            "This extension wants to launch and exchange messages with:\n%@\n\nDiscovered via %@.",
            resolution.canonicalBinaryURL.path,
            resolution.source.rawValue
        )
        alert.addButton(withTitle: L10n.string("Allow & Remember"))
        alert.addButton(withTitle: L10n.string("Allow Once"))
        alert.addButton(withTitle: L10n.string("Deny"))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .allowAndRemember
        case .alertSecondButtonReturn:
            return .allowOnce
        default:
            return .deny
        }
    }
}
