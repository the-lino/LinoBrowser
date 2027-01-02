import Foundation

enum PasswordManagerProviderKind: String, CaseIterable, Codable, Identifiable {
    case lino
    case externalExtension

    var id: String {
        rawValue
    }

    /// Maps current and legacy persisted raw strings (`vellum`, `llino`, `onePassword`, `bitwarden`)
    /// onto active provider kinds without breaking existing user preferences.
    init(persistedRawValue raw: String) {
        switch raw {
        case "lino", "vellum", "llino":
            self = .lino
        case "externalExtension", "onePassword", "bitwarden":
            self = .externalExtension
        default:
            self = .lino
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(persistedRawValue: raw)
    }
}

enum PasswordManagerAutofillMode {
    case builtInOverlay
    case externalExtension
    /// Reserved for future direct-protocol adapters (e.g. native KeePassXC or CLI vault bridges).
    case nativeAdapter
}

/// Minimal vault contract satisfied by Lino's built-in Keychain service and future native adapters.
protocol PasswordVaultProvider: AnyObject {
    func matchingEntries(for url: URL, containerID: UUID?) -> [SavedPasswordSummary]
}

extension PasswordManagerService: PasswordVaultProvider {}

struct PasswordManagerProviderDescriptor: Identifiable, Hashable {
    let kind: PasswordManagerProviderKind
    let title: String
    let summary: String
    let vaultStoredInLino: Bool
    let autofillMode: PasswordManagerAutofillMode
    let yieldsPasskeyByDefault: Bool
    let isAvailable: Bool

    var id: PasswordManagerProviderKind {
        kind
    }

    var usesBuiltInVault: Bool {
        vaultStoredInLino
    }

    var usesBuiltInOverlay: Bool {
        autofillMode == .builtInOverlay
    }

    var usesExternalExtension: Bool {
        autofillMode == .externalExtension
    }
}

final class PasswordManagerProviderRegistry {
    static let shared = PasswordManagerProviderRegistry()

    let providers: [PasswordManagerProviderDescriptor] = [
        PasswordManagerProviderDescriptor(
            kind: .lino,
            title: "Lino Passwords",
            summary: "Store encrypted credentials in Lino and show Lino's autofill overlay.",
            vaultStoredInLino: true,
            autofillMode: .builtInOverlay,
            yieldsPasskeyByDefault: false,
            isAvailable: true
        ),
        PasswordManagerProviderDescriptor(
            kind: .externalExtension,
            title: "External Password Manager",
            summary: "Use Bitwarden, KeePassXC, 1Password, Proton Pass, or another browser extension without conflicting with Lino's built-in autofill.",
            vaultStoredInLino: false,
            autofillMode: .externalExtension,
            yieldsPasskeyByDefault: true,
            isAvailable: true
        )
    ]

    private init() {}

    func descriptor(for kind: PasswordManagerProviderKind) -> PasswordManagerProviderDescriptor {
        providers.first(where: { $0.kind == kind }) ?? providers[0]
    }
}
