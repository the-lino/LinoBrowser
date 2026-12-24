import AppKit
import Foundation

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
}

struct WebExtensionInstallCandidate: Identifiable, Sendable {
    let id = UUID()
    let spaceID: UUID
    let sourceURL: URL
    let resolvedResourceDirectory: URL
    let name: String
    let version: String
    let descriptionText: String?
    let manifestVersion: Double
    let permissions: [String]
    let hostPatterns: [String]
}

enum WebExtensionError: LocalizedError {
    case manifestNotFound
    case invalidManifest(String)
    case unsupportedOS

    var errorDescription: String? {
        switch self {
        case .manifestNotFound:
            return L10n.string("No manifest.json found in the selected extension folder or .appex bundle.")
        case .invalidManifest(let detail):
            return L10n.format("Invalid manifest.json: %@", detail)
        case .unsupportedOS:
            return L10n.string("Safari Web Extensions (WKWebExtension) require macOS 15.4 or later.")
        }
    }
}
