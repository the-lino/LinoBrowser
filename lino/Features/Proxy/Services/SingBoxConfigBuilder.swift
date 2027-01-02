import Darwin
import Foundation

enum SingBoxConfigBuilder {
    static let localNetworkCIDRs = [
        "10.0.0.0/8",
        "172.16.0.0/12",
        "192.168.0.0/16",
        "169.254.0.0/16",
        "fc00::/7",
        "fe80::/10"
    ]

    struct ParsedBypassRules: Equatable {
        var domains: [String] = []
        var domainSuffixes: [String] = []
        var ipCIDRs: [String] = []
    }

    static func parseBypassRules(_ rawRules: [String]) -> ParsedBypassRules {
        var result = ParsedBypassRules()
        var seenDomains: Set<String> = []
        var seenSuffixes: Set<String> = []
        var seenCIDRs: Set<String> = []

        for raw in rawRules {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }

            if let cidr = normalizedCIDR(trimmed) {
                if seenCIDRs.insert(cidr).inserted {
                    result.ipCIDRs.append(cidr)
                }
                continue
            }

            if trimmed.hasPrefix("*.") {
                let base = String(trimmed.dropFirst(2))
                guard !base.isEmpty else { continue }
                let suffix = ".\(base)"
                if seenSuffixes.insert(suffix).inserted {
                    result.domainSuffixes.append(suffix)
                }
                continue
            }

            if trimmed.hasPrefix(".") {
                guard trimmed.count > 1 else { continue }
                if seenSuffixes.insert(trimmed).inserted {
                    result.domainSuffixes.append(trimmed)
                }
                continue
            }

            if seenDomains.insert(trimmed).inserted {
                result.domains.append(trimmed)
            }
            let suffix = ".\(trimmed)"
            if seenSuffixes.insert(suffix).inserted {
                result.domainSuffixes.append(suffix)
            }
        }
        return result
    }

    static func webKitExcludedDomains(
        bypassLocalNetworks: Bool,
        bypassRules: [String]
    ) -> [String] {
        var domains: [String] = ["localhost", "*.localhost", "127.0.0.1", "::1"]
        if bypassLocalNetworks {
            domains.append("*.local")
        }
        var seen = Set(domains)
        for raw in bypassRules {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.contains("/") else { continue }
            if trimmed.hasPrefix(".") {
                let entry = "*\(trimmed)"
                if seen.insert(entry).inserted { domains.append(entry) }
            } else if trimmed.hasPrefix("*.") || isIPv4(trimmed) || isIPv6(trimmed) {
                if seen.insert(trimmed).inserted { domains.append(trimmed) }
            } else {
                if seen.insert(trimmed).inserted { domains.append(trimmed) }
                let wildcard = "*.\(trimmed)"
                if seen.insert(wildcard).inserted { domains.append(wildcard) }
            }
        }
        return domains
    }

    static func validateCustomOutboundJSON(_ raw: String) -> Swift.Result<[String: Any], ProxyDiagnosticError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.invalidConfig(L10n.string("JSON content cannot be empty")))
        }
        guard let data = trimmed.data(using: .utf8) else {
            return .failure(.invalidConfig(L10n.string("Invalid UTF-8 encoding")))
        }
        do {
            let obj = try JSONSerialization.jsonObject(with: data)
            guard let dict = obj as? [String: Any] else {
                return .failure(.invalidConfig(L10n.string("Outbound JSON must be a JSON object")))
            }
            guard let type = dict["type"] as? String, !type.trimmingCharacters(in: .whitespaces).isEmpty else {
                return .failure(.invalidConfig(L10n.string("Outbound JSON must include a non-empty \"type\" field")))
            }
            return .success(dict)
        } catch {
            return .failure(.invalidConfig(error.localizedDescription))
        }
    }

    static func buildConfigData(
        listenPort: Int,
        binding: SpaceProxyBinding,
        customNodes: [ProxyNode] = [],
        savedProxies: [SavedProxyProfile],
        physicalInterface: String?,
        bypassLocalNetworks: Bool = true,
        bypassRules: [String] = [],
        clashAPIPort: Int? = nil
    ) throws -> Data {
        var outbounds: [[String: Any]] = []
        var defaultOutboundTag = "proxy"

        switch binding {
        case .system:
            defaultOutboundTag = "direct"
            outbounds.append(["type": "direct", "tag": "direct"])

        case .direct(let bypassSystemProxy):
            if bypassSystemProxy {
                guard let iface = physicalInterface, !iface.isEmpty else {
                    // Fail-closed: no physical interface available -> block traffic
                    defaultOutboundTag = "block"
                    outbounds.append(["type": "block", "tag": "block"])
                    break
                }
                defaultOutboundTag = "direct"
                outbounds.append([
                    "type": "direct",
                    "tag": "direct",
                    "bind_interface": iface
                ])
            } else {
                defaultOutboundTag = "direct"
                outbounds.append(["type": "direct", "tag": "direct"])
            }

        case .node(let node):
            outbounds.append(try buildOutbound(from: node, tag: "proxy", detourTag: nil))

        case .customNode(let nodeId):
            guard let node = customNodes.first(where: { $0.id == nodeId }) else {
                defaultOutboundTag = "block"
                outbounds.append(["type": "block", "tag": "block"])
                break
            }
            outbounds.append(try buildOutbound(from: node, tag: "proxy", detourTag: nil))

        case .savedProxy(let profileId):
            guard let profile = savedProxies.first(where: { $0.id == profileId }) else {
                defaultOutboundTag = "block"
                outbounds.append(["type": "block", "tag": "block"])
                break
            }

            if let preHop = profile.preHop {
                let preHopOutbound = try buildPreHopOutbound(
                    preHop,
                    tag: "pre-hop",
                    customNodes: customNodes,
                    savedProxies: savedProxies,
                    excludingProfileId: profile.id
                )
                outbounds.append(try buildOutbound(from: profile.primaryNode, tag: "proxy", detourTag: "pre-hop"))
                outbounds.append(preHopOutbound)
            } else {
                outbounds.append(try buildOutbound(from: profile.primaryNode, tag: "proxy", detourTag: nil))
            }
        }

        if defaultOutboundTag == "proxy",
           !outbounds.contains(where: { ($0["tag"] as? String) == "direct" })
        {
            outbounds.append(["type": "direct", "tag": "direct"])
        }
        if !outbounds.contains(where: { ($0["tag"] as? String) == "block" }) {
            outbounds.append(["type": "block", "tag": "block"])
        }

        var dnsConfig: [String: Any]
        if defaultOutboundTag == "proxy" {
            let remoteDNS: [String: Any] = [
                "tag": "remote-dns",
                "type": "https",
                "server": "1.1.1.1",
                "detour": defaultOutboundTag
            ]
            dnsConfig = [
                "servers": [
                    remoteDNS,
                    [
                        "tag": "local-dns",
                        "type": "local"
                    ]
                ],
                "final": "remote-dns",
                "strategy": "prefer_ipv4",
                "cache_capacity": 4096
            ]
        } else {
            // Direct / block modes must resolve via local-dns instead of direct DoH to 1.1.1.1
            // (which is blocked or heavily throttled on many corporate and mainland networks).
            dnsConfig = [
                "servers": [
                    [
                        "tag": "local-dns",
                        "type": "local"
                    ]
                ],
                "final": "local-dns",
                "strategy": "prefer_ipv4",
                "cache_capacity": 4096
            ]
        }
        var routeConfig: [String: Any] = [
            "final": defaultOutboundTag,
            "default_domain_resolver": "local-dns"
        ]
        if defaultOutboundTag == "proxy" {
            // Keep loopback OAuth/dev callbacks local even if a request enters sing-box.
            var dnsRules: [[String: Any]] = [
                [
                    "domain": ["localhost"],
                    "domain_suffix": [".localhost"],
                    "server": "local-dns"
                ]
            ]
            var routeRules: [[String: Any]] = [
                [
                    "ip_cidr": ["127.0.0.0/8", "::1/128"],
                    "outbound": "direct"
                ],
                [
                    "domain": ["localhost"],
                    "domain_suffix": [".localhost"],
                    "outbound": "direct"
                ]
            ]

            if bypassLocalNetworks {
                dnsRules.append([
                    "domain_suffix": [".local"],
                    "server": "local-dns"
                ])
                routeRules.append([
                    "ip_cidr": localNetworkCIDRs,
                    "outbound": "direct"
                ])
                routeRules.append([
                    "domain_suffix": [".local"],
                    "outbound": "direct"
                ])
            }

            let parsedBypass = parseBypassRules(bypassRules)
            if !parsedBypass.domains.isEmpty || !parsedBypass.domainSuffixes.isEmpty {
                var customDNSRule: [String: Any] = ["server": "local-dns"]
                var customRouteRule: [String: Any] = ["outbound": "direct"]
                if !parsedBypass.domains.isEmpty {
                    customDNSRule["domain"] = parsedBypass.domains
                    customRouteRule["domain"] = parsedBypass.domains
                }
                if !parsedBypass.domainSuffixes.isEmpty {
                    customDNSRule["domain_suffix"] = parsedBypass.domainSuffixes
                    customRouteRule["domain_suffix"] = parsedBypass.domainSuffixes
                }
                dnsRules.append(customDNSRule)
                routeRules.append(customRouteRule)
            }
            if !parsedBypass.ipCIDRs.isEmpty {
                routeRules.append([
                    "ip_cidr": parsedBypass.ipCIDRs,
                    "outbound": "direct"
                ])
            }

            dnsConfig["rules"] = dnsRules
            routeConfig["rules"] = routeRules
        }

        var config: [String: Any] = [
            "log": ["level": "warn"],
            "dns": dnsConfig,
            "inbounds": [
                [
                    "type": "mixed",
                    "tag": "mixed-in",
                    "listen": "127.0.0.1",
                    "listen_port": listenPort
                ]
            ],
            "outbounds": outbounds,
            "route": routeConfig
        ]
        if let clashAPIPort {
            config["experimental"] = [
                "clash_api": [
                    "external_controller": "127.0.0.1:\(clashAPIPort)"
                ]
            ]
        }

        return try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
    }

    struct SpaceInboundSpec {
        let spaceId: UUID
        let listenPort: Int
        let binding: SpaceProxyBinding
        let physicalInterface: String?
    }

    /// Builds a single unified `sing-box` configuration hosting one dedicated loopback `mixed`
    /// inbound per active Space and routing each inbound to its own outbound/DNS resolver via
    /// `sing-box`'s native `route.rules` (`inbound -> outbound`) inside one shared OS process.
    static func buildUnifiedConfigData(
        spaces: [SpaceInboundSpec],
        customNodes: [ProxyNode] = [],
        savedProxies: [SavedProxyProfile] = [],
        bypassLocalNetworks: Bool = true,
        bypassRules: [String] = [],
        clashAPIPort: Int? = nil
    ) throws -> Data {
        let sortedSpaces = spaces.sorted { $0.spaceId.uuidString < $1.spaceId.uuidString }

        var inbounds: [[String: Any]] = []
        var outbounds: [[String: Any]] = [
            ["type": "direct", "tag": "direct"],
            ["type": "block", "tag": "block"]
        ]
        var seenOutboundTags: Set<String> = ["direct", "block"]
        var dnsServers: [[String: Any]] = [
            ["tag": "local-dns", "type": "local"]
        ]
        var dnsRules: [[String: Any]] = [
            [
                "domain": ["localhost"],
                "domain_suffix": [".localhost"],
                "server": "local-dns"
            ]
        ]
        var routeRules: [[String: Any]] = [
            [
                "ip_cidr": ["127.0.0.0/8", "::1/128"],
                "outbound": "direct"
            ],
            [
                "domain": ["localhost"],
                "domain_suffix": [".localhost"],
                "outbound": "direct"
            ]
        ]

        var proxiedInboundTags: [String] = []
        var perSpaceRouteRules: [[String: Any]] = []
        var perSpaceDNSRules: [[String: Any]] = []

        for spec in sortedSpaces {
            let sid = spec.spaceId.uuidString
            let inboundTag = "in-\(sid)"
            inbounds.append([
                "type": "mixed",
                "tag": inboundTag,
                "listen": "127.0.0.1",
                "listen_port": spec.listenPort
            ])

            let targetOutboundTag: String
            var isProxiedSpace = false

            switch spec.binding {
            case .system:
                targetOutboundTag = "direct"

            case .direct(let bypassSystemProxy):
                if bypassSystemProxy {
                    if let iface = spec.physicalInterface, !iface.isEmpty {
                        let physTag = "direct-phys-\(iface)"
                        if seenOutboundTags.insert(physTag).inserted {
                            outbounds.append([
                                "type": "direct",
                                "tag": physTag,
                                "bind_interface": iface
                            ])
                        }
                        targetOutboundTag = physTag
                    } else {
                        // Fail-closed: no physical interface available -> block this Space's traffic.
                        targetOutboundTag = "block"
                    }
                } else {
                    targetOutboundTag = "direct"
                }

            case .node(let node):
                let tag = "proxy-\(sid)"
                outbounds.append(try buildOutbound(from: node, tag: tag, detourTag: nil))
                seenOutboundTags.insert(tag)
                targetOutboundTag = tag
                isProxiedSpace = true

            case .customNode(let nodeId):
                if let node = customNodes.first(where: { $0.id == nodeId }) {
                    let tag = "proxy-\(sid)"
                    outbounds.append(try buildOutbound(from: node, tag: tag, detourTag: nil))
                    seenOutboundTags.insert(tag)
                    targetOutboundTag = tag
                    isProxiedSpace = true
                } else {
                    targetOutboundTag = "block"
                }

            case .savedProxy(let profileId):
                if let profile = savedProxies.first(where: { $0.id == profileId }) {
                    let tag = "proxy-\(sid)"
                    if let preHop = profile.preHop {
                        let preTag = "pre-hop-\(sid)"
                        let preHopOutbound = try buildPreHopOutbound(
                            preHop,
                            tag: preTag,
                            customNodes: customNodes,
                            savedProxies: savedProxies,
                            excludingProfileId: profile.id
                        )
                        outbounds.append(try buildOutbound(from: profile.primaryNode, tag: tag, detourTag: preTag))
                        outbounds.append(preHopOutbound)
                        seenOutboundTags.insert(preTag)
                    } else {
                        outbounds.append(try buildOutbound(from: profile.primaryNode, tag: tag, detourTag: nil))
                    }
                    seenOutboundTags.insert(tag)
                    targetOutboundTag = tag
                    isProxiedSpace = true
                } else {
                    targetOutboundTag = "block"
                }
            }

            if isProxiedSpace {
                proxiedInboundTags.append(inboundTag)
                let dnsTag = "remote-dns-\(sid)"
                dnsServers.append([
                    "tag": dnsTag,
                    "type": "https",
                    "server": "1.1.1.1",
                    "detour": targetOutboundTag
                ])
                perSpaceDNSRules.append([
                    "inbound": [inboundTag],
                    "server": dnsTag
                ])
            }

            perSpaceRouteRules.append([
                "inbound": [inboundTag],
                "outbound": targetOutboundTag
            ])
        }

        if !proxiedInboundTags.isEmpty {
            if bypassLocalNetworks {
                dnsRules.append([
                    "inbound": proxiedInboundTags,
                    "domain_suffix": [".local"],
                    "server": "local-dns"
                ])
                routeRules.append([
                    "inbound": proxiedInboundTags,
                    "ip_cidr": localNetworkCIDRs,
                    "outbound": "direct"
                ])
                routeRules.append([
                    "inbound": proxiedInboundTags,
                    "domain_suffix": [".local"],
                    "outbound": "direct"
                ])
            }

            let parsedBypass = parseBypassRules(bypassRules)
            if !parsedBypass.domains.isEmpty || !parsedBypass.domainSuffixes.isEmpty {
                var customDNSRule: [String: Any] = [
                    "inbound": proxiedInboundTags,
                    "server": "local-dns"
                ]
                var customRouteRule: [String: Any] = [
                    "inbound": proxiedInboundTags,
                    "outbound": "direct"
                ]
                if !parsedBypass.domains.isEmpty {
                    customDNSRule["domain"] = parsedBypass.domains
                    customRouteRule["domain"] = parsedBypass.domains
                }
                if !parsedBypass.domainSuffixes.isEmpty {
                    customDNSRule["domain_suffix"] = parsedBypass.domainSuffixes
                    customRouteRule["domain_suffix"] = parsedBypass.domainSuffixes
                }
                dnsRules.append(customDNSRule)
                routeRules.append(customRouteRule)
            }
            if !parsedBypass.ipCIDRs.isEmpty {
                routeRules.append([
                    "inbound": proxiedInboundTags,
                    "ip_cidr": parsedBypass.ipCIDRs,
                    "outbound": "direct"
                ])
            }
        }

        dnsRules.append(contentsOf: perSpaceDNSRules)
        routeRules.append(contentsOf: perSpaceRouteRules)

        let dnsConfig: [String: Any] = [
            "servers": dnsServers,
            "rules": dnsRules,
            "final": "local-dns",
            "strategy": "prefer_ipv4",
            "cache_capacity": 4096
        ]
        let routeConfig: [String: Any] = [
            "rules": routeRules,
            "final": "block",
            "default_domain_resolver": "local-dns"
        ]

        var config: [String: Any] = [
            "log": ["level": "warn"],
            "dns": dnsConfig,
            "inbounds": inbounds,
            "outbounds": outbounds,
            "route": routeConfig
        ]
        if let clashAPIPort {
            config["experimental"] = [
                "clash_api": [
                    "external_controller": "127.0.0.1:\(clashAPIPort)"
                ]
            ]
        }

        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
    }

    /// Builds a single sing-box config with all nodes as outbounds and Clash API enabled
    /// so batch latency testing uses sing-box's native `/proxies/{tag}/delay` engine in one process.
    static func buildBatchDelayTestConfigData(
        clashAPIPort: Int,
        nodes: [ProxyNode]
    ) throws -> (data: Data, nodeTags: [(UUID, String)]) {
        var outbounds: [[String: Any]] = []
        var nodeTags: [(UUID, String)] = []
        outbounds.reserveCapacity(nodes.count + 1)
        nodeTags.reserveCapacity(nodes.count)

        for node in nodes {
            let tag = "node-\(node.id.uuidString)"
            if let outbound = try? buildOutbound(from: node, tag: tag, detourTag: nil) {
                outbounds.append(outbound)
                nodeTags.append((node.id, tag))
            }
        }
        outbounds.append(["type": "direct", "tag": "direct"])

        let config: [String: Any] = [
            "log": ["level": "error"],
            "dns": [
                "servers": [
                    [
                        "tag": "local-dns",
                        "type": "local"
                    ]
                ],
                "final": "local-dns",
                "strategy": "prefer_ipv4"
            ],
            "inbounds": [],
            "outbounds": outbounds,
            "route": [
                "final": "direct",
                "default_domain_resolver": "local-dns"
            ],
            "experimental": [
                "clash_api": [
                    "external_controller": "127.0.0.1:\(clashAPIPort)"
                ]
            ]
        ]

        let data = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
        return (data, nodeTags)
    }

    private static func buildPreHopOutbound(
        _ ref: PreHopProxyReference,
        tag: String,
        customNodes: [ProxyNode],
        savedProxies: [SavedProxyProfile],
        excludingProfileId: UUID? = nil
    ) throws -> [String: Any] {
        switch ref {
        case .customNode(let id):
            guard let found = customNodes.first(where: { $0.id == id }) else {
                return ["type": "block", "tag": tag]
            }
            return try buildOutbound(from: found, tag: tag, detourTag: nil)
        case .savedProxy(let id):
            guard id != excludingProfileId,
                  let found = savedProxies.first(where: { $0.id == id })
            else {
                return ["type": "block", "tag": tag]
            }
            return try buildOutbound(from: found.primaryNode, tag: tag, detourTag: nil)
        case .subscriptionNode(let node):
            return try buildOutbound(from: node, tag: tag, detourTag: nil)
        case .customSingBoxJSON(let rawJSON):
            guard let data = rawJSON.data(using: .utf8),
                  var dict = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                return ["type": "block", "tag": tag]
            }
            dict["tag"] = tag
            return dict
        }
    }

    private static func normalizedCIDR(_ raw: String) -> String? {
        if let slash = raw.firstIndex(of: "/") {
            let ipPart = String(raw[..<slash])
            let prefixPart = String(raw[raw.index(after: slash)...])
            guard let prefix = Int(prefixPart) else { return nil }
            if isIPv4(ipPart), (0 ... 32).contains(prefix) { return "\(ipPart)/\(prefix)" }
            if isIPv6(ipPart), (0 ... 128).contains(prefix) { return "\(ipPart)/\(prefix)" }
            return nil
        }
        if isIPv4(raw) { return "\(raw)/32" }
        if isIPv6(raw) { return "\(raw)/128" }
        return nil
    }

    private static func isIPv4(_ value: String) -> Bool {
        var addr = in_addr()
        return value.withCString { inet_pton(AF_INET, $0, &addr) == 1 }
    }

    private static func isIPv6(_ value: String) -> Bool {
        var addr = in6_addr()
        return value.withCString { inet_pton(AF_INET6, $0, &addr) == 1 }
    }

    static func buildOutbound(
        from node: ProxyNode,
        tag: String,
        detourTag: String?
    ) throws -> [String: Any] {
        if node.protocolType == .customSingBoxJSON,
           let raw = node.rawOutboundJSON,
           let data = raw.data(using: .utf8),
           var dict = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            dict["tag"] = tag
            if let detourTag { dict["detour"] = detourTag }
            return dict
        }

        var dict: [String: Any] = [
            "tag": tag,
            "server": node.server,
            "server_port": node.port
        ]
        if let detourTag {
            dict["detour"] = detourTag
        }

        switch node.protocolType {
        case .socks5:
            dict["type"] = "socks"
            dict["version"] = node.socksVersion ?? "5"
            if let user = node.username, !user.isEmpty { dict["username"] = user }
            if let pass = node.password, !pass.isEmpty { dict["password"] = pass }
            if node.udpOverTCP == true {
                dict["udp_over_tcp"] = true
            }

        case .http:
            dict["type"] = "http"
            if let user = node.username, !user.isEmpty { dict["username"] = user }
            if let pass = node.password, !pass.isEmpty { dict["password"] = pass }
            if let path = node.httpPath, !path.isEmpty { dict["path"] = path }
            if let headers = node.httpHeaders, !headers.isEmpty { dict["headers"] = headers }
            if node.tlsEnabled {
                dict["tls"] = buildTLS(node)
            }

        case .shadowsocks:
            dict["type"] = "shadowsocks"
            dict["method"] = node.method ?? "aes-256-gcm"
            dict["password"] = node.password ?? ""
            if let plugin = node.plugin, !plugin.isEmpty {
                dict["plugin"] = plugin
                if let opts = node.pluginOpts, !opts.isEmpty {
                    dict["plugin_opts"] = opts
                }
            }

        case .vmess:
            dict["type"] = "vmess"
            dict["uuid"] = node.uuid ?? ""
            dict["security"] = node.method ?? "auto"
            if node.tlsEnabled { dict["tls"] = buildTLS(node) }
            if let transport = buildTransport(node) { dict["transport"] = transport }

        case .vless:
            dict["type"] = "vless"
            dict["uuid"] = node.uuid ?? ""
            if let flow = node.flow, !flow.isEmpty { dict["flow"] = flow }
            if node.tlsEnabled || node.realityPublicKey != nil {
                dict["tls"] = buildTLS(node)
            }
            if let transport = buildTransport(node) { dict["transport"] = transport }

        case .trojan:
            dict["type"] = "trojan"
            dict["password"] = node.password ?? ""
            dict["tls"] = buildTLS(node)
            if let transport = buildTransport(node) { dict["transport"] = transport }

        case .anytls:
            dict["type"] = "anytls"
            dict["password"] = node.password ?? ""
            dict["tls"] = buildTLS(node)

        case .hysteria2:
            dict["type"] = "hysteria2"
            dict["password"] = node.password ?? ""
            if let up = node.upMbps { dict["up_mbps"] = up }
            if let down = node.downMbps { dict["down_mbps"] = down }
            if let ports = node.portsRange, !ports.isEmpty {
                let normalizedPorts = ports
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: ":") }
                    .filter { !$0.isEmpty }
                    .map { $0.contains(":") ? $0 : "\($0):\($0)" }
                if !normalizedPorts.isEmpty {
                    dict["server_ports"] = normalizedPorts
                    dict.removeValue(forKey: "server_port")
                }
            }
            if let hop = node.hopInterval { dict["hop_interval"] = "\(hop)s" }
            if let obfsType = node.obfsType, !obfsType.isEmpty {
                dict["obfs"] = [
                    "type": obfsType,
                    "password": node.obfsPassword ?? ""
                ]
            }
            dict["tls"] = buildTLS(node)

        case .mieru:
            dict["type"] = "mieru"
            if let user = node.username { dict["username"] = user }
            if let pass = node.password { dict["password"] = pass }
            dict["transport"] = node.mieruTransport ?? "TCP"
            dict["multiplexing"] = node.mieruMultiplexing ?? "MULTIPLEXING_LOW"
            if let portsRange = node.portsRange, !portsRange.isEmpty {
                dict["server_ports"] = [portsRange]
                dict.removeValue(forKey: "server_port")
            }

        case .tuic:
            dict["type"] = "tuic"
            dict["uuid"] = node.uuid ?? ""
            if let pass = node.password, !pass.isEmpty { dict["password"] = pass }
            dict["congestion_control"] = node.congestionControl ?? "bbr"
            dict["udp_relay_mode"] = node.udpRelayMode ?? "native"
            dict["tls"] = buildTLS(node)

        case .customSingBoxJSON:
            break
        }

        return dict
    }

    private static func buildTLS(_ node: ProxyNode) -> [String: Any] {
        var tls: [String: Any] = ["enabled": true]
        if let sni = node.serverName, !sni.isEmpty {
            tls["server_name"] = sni
        }
        if node.allowInsecure {
            tls["insecure"] = true
        }
        if let alpn = node.alpn, !alpn.isEmpty {
            tls["alpn"] = alpn
        }
        if let fp = node.fingerprint, !fp.isEmpty {
            tls["utls"] = [
                "enabled": true,
                "fingerprint": fp
            ]
        }
        if let pbk = node.realityPublicKey, !pbk.isEmpty {
            var reality: [String: Any] = [
                "enabled": true,
                "public_key": pbk
            ]
            if let sid = node.realityShortId {
                reality["short_id"] = sid
            }
            tls["reality"] = reality
        }
        return tls
    }

    private static func buildTransport(_ node: ProxyNode) -> [String: Any]? {
        switch node.network?.lowercased() {
        case "ws":
            var ws: [String: Any] = ["type": "ws"]
            if let path = node.wsPath, !path.isEmpty { ws["path"] = path }
            if let host = node.wsHost, !host.isEmpty {
                ws["headers"] = ["Host": host]
            }
            return ws
        case "grpc":
            var grpc: [String: Any] = ["type": "grpc"]
            if let service = node.grpcServiceName, !service.isEmpty {
                grpc["service_name"] = service
            }
            return grpc
        case "http", "h2":
            var http: [String: Any] = ["type": "http"]
            if let path = node.wsPath, !path.isEmpty { http["path"] = path }
            if let host = node.wsHost, !host.isEmpty { http["host"] = [host] }
            return http
        default:
            return nil
        }
    }
}
