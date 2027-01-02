import AppKit
import Foundation

enum WebExtensionSourceKind: String, Codable, Equatable, Sendable, CaseIterable {
    case chrome
    case firefox
    case safari
    case unpacked

    var displayName: String {
        switch self {
        case .chrome: return "Chrome"
        case .firefox: return "Firefox"
        case .safari: return "Safari"
        case .unpacked: return "WebExtension"
        }
    }
}

struct WebExtensionCommandShortcut: Codable, Equatable, Sendable {
    /// Primary key (e.g. "s", "t"), or `nil` when cleared/unbound.
    var activationKey: String?
    /// Raw value of `NSEvent.ModifierFlags` (masked to command/option/control/shift).
    var modifierFlagsRaw: UInt

    var displayString: String {
        guard let key = activationKey, !key.isEmpty else {
            return "None"
        }
        let flags = NSEvent.ModifierFlags(rawValue: modifierFlagsRaw)
        var out = ""
        if flags.contains(.control) { out += "⌃" }
        if flags.contains(.option) { out += "⌥" }
        if flags.contains(.shift) { out += "⇧" }
        if flags.contains(.command) { out += "⌘" }
        out += key.uppercased()
        return out
    }
}

struct WebExtensionRecord: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let spaceID: UUID
    var name: String
    var version: String
    var descriptionText: String?
    var manifestVersion: Double
    var permissions: [String]
    var hostPatterns: [String]
    var sourcePath: String
    /// Origin browser/package type (`chrome`, `firefox`, `safari`, `unpacked`). Optional for backward compatibility.
    var sourceKind: WebExtensionSourceKind?
    /// Upstream Chrome 32-char extension ID or Firefox Gecko ID (`browser_specific_settings.gecko.id`),
    /// preserved for Native Messaging `allowed_origins` / `allowed_extensions` checks and preset matching.
    var originalExtensionID: String?
    /// Relative directory name inside `WebExtensions/<spaceID>/` containing `manifest.json`.
    let folderName: String
    /// Disabled by default on install for safety.
    var isEnabled: Bool
    /// Whether this extension is allowed to run in Private Browsing windows (default `false`).
    var allowInPrivateBrowsing: Bool?
    /// User-customized command shortcuts keyed by `WKWebExtension.Command.id`.
    var commandShortcuts: [String: WebExtensionCommandShortcut]?
    let installedAt: Date
    var updatedAt: Date

    var isAllowedInPrivateBrowsing: Bool {
        allowInPrivateBrowsing ?? false
    }

    var resolvedSourceKind: WebExtensionSourceKind {
        sourceKind ?? .unpacked
    }
}

struct WebExtensionInstallCandidate: Identifiable, Sendable {
    let id = UUID()
    let spaceID: UUID
    let sourceURL: URL
    let resolvedResourceDirectory: URL
    let sourceKind: WebExtensionSourceKind
    let originalExtensionID: String?
    let sourceDisplay: String
    /// Temporary extraction/download folder owned by this candidate, cleaned up on commit or cancel.
    let temporaryStagingDirectory: URL?
    let name: String
    let version: String
    let descriptionText: String?
    let manifestVersion: Double
    let permissions: [String]
    let hostPatterns: [String]
}

struct DiscoveredBrowserExtension: Identifiable, Equatable, Sendable {
    let id: String
    let browserName: String
    let sourceKind: WebExtensionSourceKind
    let name: String
    let version: String
    let descriptionText: String?
    let sourceURL: URL
}

struct TrustedNativeMessagingHost: Codable, Equatable, Identifiable, Sendable {
    let extensionID: String
    let extensionName: String
    let hostName: String
    let canonicalBinaryPath: String
    let grantedAt: Date

    var id: String {
        "\(extensionID)|\(hostName)|\(canonicalBinaryPath)"
    }
}

enum WebExtensionError: LocalizedError {
    case manifestNotFound
    case invalidManifest(String)
    case invalidPackage(String)
    case unsupportedURL
    case downloadFailed(String)
    case unsupportedOS

    var errorDescription: String? {
        switch self {
        case .manifestNotFound:
            return L10n.string("No manifest.json found in the selected extension package (.crx, .xpi, .zip, .appex, .app) or folder.")
        case .invalidManifest(let detail):
            return L10n.format("Invalid manifest.json: %@", detail)
        case .invalidPackage(let detail):
            return L10n.format("Failed to unpack extension package: %@", detail)
        case .unsupportedURL:
            return L10n.string("Enter a Chrome Web Store URL or ID, Firefox Add-ons URL, or direct .crx / .xpi / .zip link.")
        case .downloadFailed(let detail):
            return L10n.format("Failed to download extension: %@", detail)
        case .unsupportedOS:
            return L10n.string("Web Extensions (WKWebExtension) require macOS 15.4 or later.")
        }
    }
}
