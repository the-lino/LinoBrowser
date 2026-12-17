import Darwin
import Foundation

/// Editable proxy settings. Credentials are never used in automatic labels or diagnostics.
struct ManualProxyConfiguration: Equatable {
    enum Kind: String, Identifiable, CaseIterable {
        case socks5
        case http

        var id: String { rawValue }
        var defaultPort: String { self == .socks5 ? "1080" : "8080" }
        var proxyProtocol: ProxyProtocol { self == .socks5 ? .socks5 : .http }
    }

    var kind: Kind
    var server = ""
    var port: String
    var username = ""
    var password = ""
    var name = ""
    var tlsEnabled = false

    private var originalNode: ProxyNode?

    enum ValidationError: String, LocalizedError {
        case invalidLink = "Enter a valid proxy link"
        case invalidServer = "Enter a valid proxy hostname or IP address"
        case invalidPort = "Proxy port must be a number from 1 to 65535"
        case unsupportedLinkOptions = "Proxy links cannot contain a path or query"
        case missingUsername = "Enter a username when using a proxy password"
        case credentialsTooLong = "Proxy credentials exceed the protocol size limit"
        case invalidCredentials = "Proxy credentials contain unsupported characters"

        var errorDescription: String? { L10n.string(rawValue) }
    }

    init(kind: Kind = .socks5) {
        self.kind = kind
        port = kind.defaultPort
    }

    init(node: ProxyNode) {
        self.init(kind: node.protocolType == .http ? .http : .socks5)
        originalNode = node
        tlsEnabled = kind == .http && node.tlsEnabled
        server = node.server
        port = String(node.port)
        username = node.username ?? ""
        password = node.password ?? ""
        name = node.name
    }

    static func parse(link: String) throws -> Self {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              trimmed.range(of: "%(?![0-9A-Fa-f]{2})", options: .regularExpression) == nil,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              ["socks5", "socks", "http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              let schemeEnd = trimmed.range(of: "://")
        else { throw ValidationError.invalidLink }
        guard components.path.isEmpty, components.query == nil else {
            throw ValidationError.unsupportedLinkOptions
        }

        // URLComponents.port returns nil for both absent and overflowing ports.
        // Validate the original authority so malformed ports never use a default.
        let defaultPort = scheme == "https" ? "443" : (scheme == "http" ? "80" : "1080")
        let authority = trimmed[schemeEnd.upperBound...].prefix { !"/?#".contains($0) }
        let hostAndPort = authority.split(separator: "@", omittingEmptySubsequences: false).last ?? ""
        let portText: String
        if hostAndPort.hasPrefix("[") {
            guard let close = hostAndPort.firstIndex(of: "]") else { throw ValidationError.invalidLink }
            let suffix = hostAndPort[hostAndPort.index(after: close)...]
            if suffix.isEmpty {
                portText = defaultPort
            } else {
                guard suffix.hasPrefix(":") else { throw ValidationError.invalidLink }
                portText = String(suffix.dropFirst())
            }
        } else {
            let pieces = hostAndPort.split(separator: ":", omittingEmptySubsequences: false)
            guard pieces.count <= 2 else { throw ValidationError.invalidLink }
            portText = pieces.count == 2 ? String(pieces[1]) : defaultPort
        }

        var configuration = Self(kind: scheme == "http" || scheme == "https" ? .http : .socks5)
        configuration.tlsEnabled = scheme == "https"
        configuration.server = host
        configuration.port = portText
        // These properties are already percent-decoded by Foundation. Decode exactly once.
        configuration.username = components.user ?? ""
        configuration.password = components.password ?? ""
        configuration.name = components.fragment ?? ""
        let node = try configuration.makeNode()
        return Self(node: node)
    }

    func makeNode(id: UUID? = nil) throws -> ProxyNode {
        let host = try Self.normalizedServer(server)
        let portText = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !portText.isEmpty, portText.utf8.allSatisfy({ (48 ... 57).contains($0) }),
              let portNumber = Int(portText), (1 ... 65535).contains(portNumber)
        else { throw ValidationError.invalidPort }
        guard password.isEmpty || !username.isEmpty else { throw ValidationError.missingUsername }
        switch kind {
        case .socks5:
            guard username.utf8.count <= 255, password.utf8.count <= 255 else {
                throw ValidationError.credentialsTooLong
            }
        case .http:
            guard !username.unicodeScalars.contains(where: { $0.value == 58 }),
                  !username.unicodeScalars.contains(where: { $0.value == 13 || $0.value == 10 }),
                  !password.unicodeScalars.contains(where: { $0.value == 13 || $0.value == 10 })
            else { throw ValidationError.invalidCredentials }
        }

        let displayHost = host.contains(":") ? "[\(host)]" : host
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Editing changes only exposed fields; preserve existing TLS/SNI and extension settings.
        var node = originalNode ?? ProxyNode(name: "", protocolType: kind.proxyProtocol, server: host, port: portNumber)
        node.id = id ?? originalNode?.id ?? UUID()
        node.name = label.isEmpty ? "\(displayHost):\(portNumber)" : label
        node.protocolType = kind.proxyProtocol
        node.server = host
        node.port = portNumber
        node.username = username.isEmpty ? nil : username
        node.password = password.isEmpty ? nil : password
        node.tlsEnabled = kind == .http && tlsEnabled
        return node
    }

    private static func normalizedServer(_ value: String) throws -> String {
        var host = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        guard !host.isEmpty,
              !host.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              !host.contains(where: { "/@?#%[]".contains($0) })
        else { throw ValidationError.invalidServer }

        if host.contains(":") {
            guard isIPv6(host) else { throw ValidationError.invalidServer }
            return host
        }
        if host.allSatisfy({ $0.isNumber || $0 == "." }) {
            guard isIPv4(host) else { throw ValidationError.invalidServer }
            return host
        }

        // Foundation converts internationalized hostnames to their ASCII form.
        guard let asciiHost = URL(string: "http://\(host)")?.host,
              asciiHost.utf8.count <= 253
        else { throw ValidationError.invalidServer }
        let dnsName = asciiHost.hasSuffix(".") ? String(asciiHost.dropLast()) : asciiHost
        let labels = dnsName.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
                && label.utf8.allSatisfy { (48 ... 57).contains($0) || (65 ... 90).contains($0) || (97 ... 122).contains($0) || $0 == 45 }
        }) else { throw ValidationError.invalidServer }
        return asciiHost
    }

    private static func isIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy {
            !$0.isEmpty && $0.utf8.allSatisfy { (48 ... 57).contains($0) }
                && $0.count <= 3 && Int($0).map { (0 ... 255).contains($0) } == true
        }
    }

    private static func isIPv6(_ value: String) -> Bool {
        var address = in6_addr()
        return value.withCString { inet_pton(AF_INET6, $0, &address) == 1 }
    }
}
