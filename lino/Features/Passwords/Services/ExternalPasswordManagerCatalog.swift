import Foundation

struct ExternalPasswordManagerPreset: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let faviconHost: String
    let firefoxAMOSlug: String
    let chromeExtensionID: String
    let geckoExtensionID: String
    let nativeMessagingHostName: String?
    let nativeMessagingSetupHint: String?
    let matchKeywords: [String]

    var firefoxInstallURL: String {
        "https://addons.mozilla.org/en-US/firefox/addon/\(firefoxAMOSlug)/"
    }

    var chromeInstallURL: String {
        "https://chromewebstore.google.com/detail/\(chromeExtensionID)"
    }
}

enum ExternalPasswordManagerCatalog {
    static let presets: [ExternalPasswordManagerPreset] = [
        ExternalPasswordManagerPreset(
            id: "bitwarden",
            name: "Bitwarden",
            subtitle: "Open-source, supports Vaultwarden.",
            faviconHost: "bitwarden.com",
            firefoxAMOSlug: "bitwarden-password-manager",
            chromeExtensionID: "nngceckbapebfimnlniiiahkandclblb",
            geckoExtensionID: "{446900e4-71c2-419f-a6a7-df9c091e268b}",
            nativeMessagingHostName: "com.8bit.bitwarden",
            nativeMessagingSetupHint: "Enable Browser Integration in Bitwarden Desktop for Touch ID.",
            matchKeywords: ["bitwarden", "vaultwarden"]
        ),
        ExternalPasswordManagerPreset(
            id: "onepassword",
            name: "1Password",
            subtitle: "Standalone extension autofill.",
            faviconHost: "1password.com",
            firefoxAMOSlug: "1password-x-password-manager",
            chromeExtensionID: "aeblfdkhhhdcdjpifhhbdiojplfjncoa",
            geckoExtensionID: "{d634138d-c276-4fc8-924b-40a0ea21d284}",
            nativeMessagingHostName: nil,
            nativeMessagingSetupHint: nil,
            matchKeywords: ["1password"]
        ),
        ExternalPasswordManagerPreset(
            id: "keepassxc",
            name: "KeePassXC",
            subtitle: "Local KeePass database.",
            faviconHost: "keepassxc.org",
            firefoxAMOSlug: "keepassxc-browser",
            chromeExtensionID: "oboonakemofpalcgghocfoadofidjkkk",
            geckoExtensionID: "keepassxc-browser@keepassxc.org",
            nativeMessagingHostName: "org.keepassxc.keepassxc_browser",
            nativeMessagingSetupHint: "Enable Browser Integration in KeePassXC settings.",
            matchKeywords: ["keepassxc"]
        ),
        ExternalPasswordManagerPreset(
            id: "protonpass",
            name: "Proton Pass",
            subtitle: "Encrypted passwords and passkeys.",
            faviconHost: "proton.me",
            firefoxAMOSlug: "proton-pass",
            chromeExtensionID: "ghmbeldphafepmbegfdlkpapadhbakde",
            geckoExtensionID: "78272b6fa58f4a1abaac99321d503a20@proton.me",
            nativeMessagingHostName: nil,
            nativeMessagingSetupHint: nil,
            matchKeywords: ["proton pass", "protonpass"]
        )
    ]

    private static let generalPasswordManagerKeywords: [String] = [
        "bitwarden", "vaultwarden", "keepass", "1password", "proton pass", "protonpass",
        "dashlane", "enpass", "nordpass", "keeper", "roboform", "lastpass",
        "strongbox", "passbolt", "password manager"
    ]

    static func preset(
        matching record: WebExtensionRecord,
        originalExtensionID: String?
    ) -> ExternalPasswordManagerPreset? {
        let origLower = originalExtensionID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sourceLower = record.sourcePath.lowercased()
        let nameLower = record.name.lowercased()

        for preset in presets {
            if let origLower, !origLower.isEmpty {
                if origLower == preset.chromeExtensionID.lowercased()
                    || origLower == preset.geckoExtensionID.lowercased()
                {
                    return preset
                }
            }
            if sourceLower.contains(preset.chromeExtensionID.lowercased())
                || sourceLower.contains(preset.firefoxAMOSlug.lowercased())
            {
                return preset
            }
            if preset.matchKeywords.contains(where: { nameLower.contains($0) }) {
                return preset
            }
        }
        return nil
    }

    static func isLikelyPasswordManagerExtension(
        _ record: WebExtensionRecord,
        originalExtensionID: String?
    ) -> Bool {
        if preset(matching: record, originalExtensionID: originalExtensionID) != nil {
            return true
        }
        let nameLower = record.name.lowercased()
        return generalPasswordManagerKeywords.contains { nameLower.contains($0) }
    }

    static func installedPasswordExtensions(
        in spaceID: UUID,
        store: WebExtensionStore = .shared
    ) -> [WebExtensionRecord] {
        store.extensions(for: spaceID).filter { record in
            isLikelyPasswordManagerExtension(
                record,
                originalExtensionID: store.resolvedOriginalExtensionID(for: record)
            )
        }
    }

    static func isPresetInstalled(
        _ preset: ExternalPasswordManagerPreset,
        in spaceID: UUID,
        store: WebExtensionStore = .shared
    ) -> Bool {
        store.extensions(for: spaceID).contains { record in
            self.preset(
                matching: record,
                originalExtensionID: store.resolvedOriginalExtensionID(for: record)
            )?.id == preset.id
        }
    }

    static func matchingLocalBrowserExtensions(
        from discovered: [DiscoveredBrowserExtension]
    ) -> [DiscoveredBrowserExtension] {
        discovered
            .filter { item in
                let lower = item.name.lowercased()
                return generalPasswordManagerKeywords.contains { lower.contains($0) }
            }
            .sorted { lhs, rhs in
                // Prefer Firefox -> Chrome -> Safari so WebKit-friendly builds appear first.
                func rank(_ kind: WebExtensionSourceKind) -> Int {
                    switch kind {
                    case .firefox: return 0
                    case .chrome: return 1
                    case .unpacked: return 2
                    case .safari: return 3
                    }
                }
                let lr = rank(lhs.sourceKind)
                let rr = rank(rhs.sourceKind)
                if lr != rr { return lr < rr }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    static func nativeMessagingDiagnostics(
        searchLocations: [NativeMessagingSearchLocation]? = nil
    ) -> [(preset: ExternalPasswordManagerPreset, diagnostic: NativeMessagingHostDiagnostic)] {
        presets.compactMap { preset in
            guard let hostName = preset.nativeMessagingHostName else { return nil }
            let diagnostic = NativeMessagingHostResolver.diagnose(
                hostName: hostName,
                searchLocations: searchLocations
            )
            return (preset, diagnostic)
        }
    }
}
