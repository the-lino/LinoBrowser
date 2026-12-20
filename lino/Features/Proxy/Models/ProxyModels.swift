import Foundation

enum ProxyProtocol: String, Codable, CaseIterable, Hashable {
    case vless
    case vmess
    case trojan
    case shadowsocks
    case anytls
    case mieru
    case hysteria2
    case tuic
    case socks5
    case http
    case customSingBoxJSON

    var displayName: String {
        switch self {
        case .socks5: return "SOCKS5"
        case .http: return "HTTP / HTTPS"
        case .vless: return "VLESS"
        case .vmess: return "VMess"
        case .trojan: return "Trojan"
        case .shadowsocks: return "Shadowsocks"
        case .hysteria2: return "Hysteria2"
        case .anytls: return "AnyTLS"
        case .mieru: return "Mieru"
        case .tuic: return "TUIC"
        case .customSingBoxJSON: return L10n.string("Custom JSON")
        }
    }

    func badgeLabel(tlsEnabled: Bool) -> String {
        switch self {
        case .socks5: return "SOCKS5"
        case .http: return tlsEnabled ? "HTTPS" : "HTTP"
        case .vless: return "VLESS"
        case .vmess: return "VMess"
        case .trojan: return "Trojan"
        case .shadowsocks: return "SS"
        case .hysteria2: return "Hy2"
        case .anytls: return "AnyTLS"
        case .mieru: return "Mieru"
        case .tuic: return "TUIC"
        case .customSingBoxJSON: return "JSON"
        }
    }

    func defaultPort(tlsEnabled: Bool = false) -> Int {
        switch self {
        case .socks5: return 1080
        case .http: return tlsEnabled ? 443 : 8080
        case .shadowsocks: return 8388
        case .vless, .vmess, .trojan, .hysteria2, .anytls, .mieru, .tuic, .customSingBoxJSON:
            return 443
        }
    }
}

struct ProxyNode: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var protocolType: ProxyProtocol
    var server: String
    var port: Int
    var username: String?
    var password: String?
    var uuid: String?
    var method: String?
    var flow: String?
    var network: String?
    var tlsEnabled: Bool
    var serverName: String?
    var allowInsecure: Bool
    var alpn: [String]?
    var realityPublicKey: String?
    var realityShortId: String?
    var fingerprint: String?
    var wsPath: String?
    var wsHost: String?
    var grpcServiceName: String?
    var portsRange: String?
    var hopInterval: Int?
    var upMbps: Int?
    var downMbps: Int?
    var obfsType: String?
    var obfsPassword: String?
    var mieruTransport: String?
    var mieruMultiplexing: String?
    var rawOutboundJSON: String?
    var lastLatencyMs: Int?
    var socksVersion: String?
    var udpOverTCP: Bool?
    var httpPath: String?
    var httpHeaders: [String: String]?
    var congestionControl: String?
    var udpRelayMode: String?
    var plugin: String?
    var pluginOpts: String?
    var lastExitIP: String?
    var lastCountryCode: String?

    var protocolBadge: String {
        protocolType.badgeLabel(tlsEnabled: tlsEnabled)
    }

    var withoutTestResults: ProxyNode {
        var copy = self
        copy.lastLatencyMs = nil
        copy.lastExitIP = nil
        copy.lastCountryCode = nil
        return copy
    }

    var hasAuthentication: Bool {
        !(username?.isEmpty ?? true)
            || !(password?.isEmpty ?? true)
            || !(uuid?.isEmpty ?? true)
    }

    var endpointSummary: String {
        if protocolType == .customSingBoxJSON {
            return L10n.string("sing-box JSON")
        }
        let host = server.contains(":") ? "[\(server)]" : server
        return "\(host):\(port)"
    }

    init(
        id: UUID = UUID(),
        name: String,
        protocolType: ProxyProtocol,
        server: String,
        port: Int,
        username: String? = nil,
        password: String? = nil,
        uuid: String? = nil,
        method: String? = nil,
        flow: String? = nil,
        network: String? = nil,
        tlsEnabled: Bool = false,
        serverName: String? = nil,
        allowInsecure: Bool = false,
        alpn: [String]? = nil,
        realityPublicKey: String? = nil,
        realityShortId: String? = nil,
        fingerprint: String? = nil,
        wsPath: String? = nil,
        wsHost: String? = nil,
        grpcServiceName: String? = nil,
        portsRange: String? = nil,
        hopInterval: Int? = nil,
        upMbps: Int? = nil,
        downMbps: Int? = nil,
        obfsType: String? = nil,
        obfsPassword: String? = nil,
        mieruTransport: String? = nil,
        mieruMultiplexing: String? = nil,
        rawOutboundJSON: String? = nil,
        lastLatencyMs: Int? = nil,
        socksVersion: String? = nil,
        udpOverTCP: Bool? = nil,
        httpPath: String? = nil,
        httpHeaders: [String: String]? = nil,
        congestionControl: String? = nil,
        udpRelayMode: String? = nil,
        plugin: String? = nil,
        pluginOpts: String? = nil,
        lastExitIP: String? = nil,
        lastCountryCode: String? = nil
    ) {
        self.id = id
        self.name = name
        self.protocolType = protocolType
        self.server = server
        self.port = port
        self.username = username
        self.password = password
        self.uuid = uuid
        self.method = method
        self.flow = flow
        self.network = network
        self.tlsEnabled = tlsEnabled
        self.serverName = serverName
        self.allowInsecure = allowInsecure
        self.alpn = alpn
        self.realityPublicKey = realityPublicKey
        self.realityShortId = realityShortId
        self.fingerprint = fingerprint
        self.wsPath = wsPath
        self.wsHost = wsHost
        self.grpcServiceName = grpcServiceName
        self.portsRange = portsRange
        self.hopInterval = hopInterval
        self.upMbps = upMbps
        self.downMbps = downMbps
        self.obfsType = obfsType
        self.obfsPassword = obfsPassword
        self.mieruTransport = mieruTransport
        self.mieruMultiplexing = mieruMultiplexing
        self.rawOutboundJSON = rawOutboundJSON
        self.lastLatencyMs = lastLatencyMs
        self.socksVersion = socksVersion
        self.udpOverTCP = udpOverTCP
        self.httpPath = httpPath
        self.httpHeaders = httpHeaders
        self.congestionControl = congestionControl
        self.udpRelayMode = udpRelayMode
        self.plugin = plugin
        self.pluginOpts = pluginOpts
        self.lastExitIP = lastExitIP
        self.lastCountryCode = lastCountryCode
    }
}

struct ProxySubscription: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var sourceURL: String
    var isLocalFile: Bool
    var lastUpdated: Date?
    var nodes: [ProxyNode]

    init(
        id: UUID = UUID(),
        name: String,
        sourceURL: String,
        isLocalFile: Bool = false,
        lastUpdated: Date? = nil,
        nodes: [ProxyNode] = []
    ) {
        self.id = id
        self.name = name
        self.sourceURL = sourceURL
        self.isLocalFile = isLocalFile
        self.lastUpdated = lastUpdated
        self.nodes = nodes
    }
}

enum PreHopProxyReference: Codable, Equatable, Hashable {
    case customNode(UUID)
    case savedProxy(UUID)
    case subscriptionNode(ProxyNode)
    case customSingBoxJSON(String)
}

struct SavedProxyProfile: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var primaryNode: ProxyNode
    var preHop: PreHopProxyReference?

    init(
        id: UUID = UUID(),
        name: String,
        primaryNode: ProxyNode,
        preHop: PreHopProxyReference? = nil
    ) {
        self.id = id
        self.name = name
        self.primaryNode = primaryNode
        self.preHop = preHop
    }
}

struct ProxyConnectionTestResult: Equatable {
    let exitIP: String
    let countryCode: String?
    let timezone: String?
    let latencyMs: Int
}

enum ProxyDiagnosticError: LocalizedError, Equatable {
    case authFailed(String?)
    case unreachable(String?)
    case timeout
    case tlsHandshakeFailed(String?)
    case dnsResolutionFailed(String?)
    case invalidConfig(String)
    case noPhysicalInterface
    case missingBinary
    case unknown(String)

    var errorDescription: String? {
        switch self {
        case .authFailed:
            return L10n.string("Proxy authentication failed")
        case .unreachable:
            return L10n.string("Unable to reach proxy server")
        case .timeout:
            return L10n.string("Proxy connection timed out")
        case .tlsHandshakeFailed:
            return L10n.string("TLS handshake failed")
        case .dnsResolutionFailed:
            return L10n.string("Proxy DNS resolution failed")
        case .invalidConfig(let detail):
            return detail.isEmpty
                ? L10n.string("Invalid proxy configuration")
                : L10n.format("Invalid proxy configuration: %@", detail)
        case .noPhysicalInterface:
            return L10n.string("No active physical network interface found")
        case .missingBinary:
            return L10n.string("Built-in proxy engine is unavailable")
        case .unknown(let detail):
            return detail.isEmpty ? L10n.string("Connection failed") : detail
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .authFailed:
            return L10n.string("Check your proxy username and password.")
        case .unreachable:
            return L10n.string("Verify the server address, port, and that the proxy is running.")
        case .timeout:
            return L10n.string("The server did not respond in time. Check network connectivity or try another node.")
        case .tlsHandshakeFailed:
            return L10n.string("Check SNI settings or enable 'Skip certificate verification' in Advanced options.")
        case .dnsResolutionFailed:
            return L10n.string("Verify the proxy hostname or try using an IP address.")
        case .invalidConfig:
            return L10n.string("Check required fields and JSON syntax.")
        case .noPhysicalInterface:
            return L10n.string("Connect to Wi-Fi or Ethernet, or switch to standard Direct mode.")
        case .missingBinary:
            return L10n.string("Reinstall Lino Browser to restore the sing-box binary.")
        case .unknown:
            return nil
        }
    }

    var shortSummary: String {
        let base = errorDescription ?? L10n.string("Connection failed")
        switch self {
        case .authFailed(let detail), .unreachable(let detail), .tlsHandshakeFailed(let detail), .dnsResolutionFailed(let detail):
            if let detail, !detail.isEmpty {
                return "\(base) (\(detail))"
            }
            return base
        default:
            return base
        }
    }
}

enum SpaceProxyRuntimeStatus: Equatable {
    case system
    case direct
    case connecting
    case connected(exitIP: String?, countryCode: String?, latencyMs: Int?)
    case failed(ProxyDiagnosticError)
}
