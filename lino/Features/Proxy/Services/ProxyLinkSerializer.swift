import Foundation

/// Serializes any ProxyNode back to a standard share link or sing-box outbound JSON for easy copying & sharing.
enum ProxyLinkSerializer {
    static func serialize(_ node: ProxyNode) -> String {
        switch node.protocolType {
        case .socks5:
            return serializeAuthorityLink(scheme: "socks5", node: node)
        case .http:
            return serializeAuthorityLink(scheme: node.tlsEnabled ? "https" : "http", node: node)
        case .shadowsocks:
            return serializeShadowsocks(node)
        case .trojan:
            return serializeTrojan(node)
        case .vless:
            return serializeVLESS(node)
        case .vmess:
            return serializeVMess(node)
        case .hysteria2:
            return serializeHysteria2(node)
        case .anytls:
            return serializeAnyTLS(node)
        case .tuic:
            return serializeTUIC(node)
        case .mieru, .customSingBoxJSON:
            return serializeOutboundJSON(node)
        }
    }

    private static func serializeAuthorityLink(scheme: String, node: ProxyNode) -> String {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = node.server
        comps.port = node.port
        if let user = node.username, !user.isEmpty {
            comps.user = user
            if let pass = node.password, !pass.isEmpty {
                comps.password = pass
            }
        }
        if !node.name.isEmpty, node.name != node.endpointSummary {
            comps.fragment = node.name
        }
        return comps.string ?? "\(scheme)://\(node.endpointSummary)"
    }

    private static func serializeShadowsocks(_ node: ProxyNode) -> String {
        let method = node.method ?? "aes-256-gcm"
        let password = node.password ?? ""
        let creds = Data("\(method):\(password)".utf8).base64EncodedString()
        let host = node.server.contains(":") ? "[\(node.server)]" : node.server
        var url = "ss://\(creds)@\(host):\(node.port)"
        if let plugin = node.plugin, !plugin.isEmpty {
            let fullPlugin = (node.pluginOpts?.isEmpty == false) ? "\(plugin);\(node.pluginOpts!)" : plugin
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+;")
            if let encoded = fullPlugin.addingPercentEncoding(withAllowedCharacters: allowed) {
                url += "?plugin=\(encoded)"
            }
        }
        if !node.name.isEmpty {
            let frag = node.name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? node.name
            url += "#\(frag)"
        }
        return url
    }

    private static func serializeTrojan(_ node: ProxyNode) -> String {
        var comps = URLComponents()
        comps.scheme = "trojan"
        comps.user = node.password ?? ""
        comps.host = node.server
        comps.port = node.port
        var items: [URLQueryItem] = []
        if let net = node.network, !net.isEmpty, net != "tcp" { items.append(.init(name: "type", value: net)) }
        if let sni = node.serverName, !sni.isEmpty { items.append(.init(name: "sni", value: sni)) }
        if node.allowInsecure { items.append(.init(name: "allowInsecure", value: "1")) }
        if let fp = node.fingerprint, !fp.isEmpty { items.append(.init(name: "fp", value: fp)) }
        if let alpn = node.alpn, !alpn.isEmpty { items.append(.init(name: "alpn", value: alpn.joined(separator: ","))) }
        if let path = node.wsPath, !path.isEmpty { items.append(.init(name: "path", value: path)) }
        if let host = node.wsHost, !host.isEmpty { items.append(.init(name: "host", value: host)) }
        if let svc = node.grpcServiceName, !svc.isEmpty { items.append(.init(name: "serviceName", value: svc)) }
        if !items.isEmpty { comps.queryItems = items }
        if !node.name.isEmpty { comps.fragment = node.name }
        return comps.string ?? "trojan://\(node.endpointSummary)"
    }

    private static func serializeVLESS(_ node: ProxyNode) -> String {
        var comps = URLComponents()
        comps.scheme = "vless"
        comps.user = node.uuid ?? ""
        comps.host = node.server
        comps.port = node.port
        var items: [URLQueryItem] = []
        items.append(.init(name: "type", value: node.network ?? "tcp"))
        if let pbk = node.realityPublicKey, !pbk.isEmpty {
            items.append(.init(name: "security", value: "reality"))
            items.append(.init(name: "pbk", value: pbk))
            if let sid = node.realityShortId, !sid.isEmpty { items.append(.init(name: "sid", value: sid)) }
        } else if node.tlsEnabled {
            items.append(.init(name: "security", value: "tls"))
        } else {
            items.append(.init(name: "security", value: "none"))
        }
        if let flow = node.flow, !flow.isEmpty { items.append(.init(name: "flow", value: flow)) }
        if let sni = node.serverName, !sni.isEmpty { items.append(.init(name: "sni", value: sni)) }
        if node.allowInsecure { items.append(.init(name: "allowInsecure", value: "1")) }
        if let fp = node.fingerprint, !fp.isEmpty { items.append(.init(name: "fp", value: fp)) }
        if let alpn = node.alpn, !alpn.isEmpty { items.append(.init(name: "alpn", value: alpn.joined(separator: ","))) }
        if let path = node.wsPath, !path.isEmpty { items.append(.init(name: "path", value: path)) }
        if let host = node.wsHost, !host.isEmpty { items.append(.init(name: "host", value: host)) }
        if let svc = node.grpcServiceName, !svc.isEmpty { items.append(.init(name: "serviceName", value: svc)) }
        comps.queryItems = items
        if !node.name.isEmpty { comps.fragment = node.name }
        return comps.string ?? "vless://\(node.endpointSummary)"
    }

    private static func serializeVMess(_ node: ProxyNode) -> String {
        var payload: [String: Any] = [
            "v": "2",
            "ps": node.name,
            "add": node.server,
            "port": node.port,
            "id": node.uuid ?? "",
            "aid": 0,
            "scy": node.method ?? "auto",
            "net": node.network ?? "tcp",
            "tls": node.tlsEnabled ? "tls" : ""
        ]
        if let sni = node.serverName, !sni.isEmpty { payload["sni"] = sni }
        if let host = node.wsHost, !host.isEmpty { payload["host"] = host }
        if let path = node.wsPath, !path.isEmpty { payload["path"] = path }
        if let fp = node.fingerprint, !fp.isEmpty { payload["fp"] = fp }
        if let alpn = node.alpn, !alpn.isEmpty { payload["alpn"] = alpn.joined(separator: ",") }
        if node.allowInsecure { payload["allowInsecure"] = true }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return "vmess://"
        }
        return "vmess://\(data.base64EncodedString())"
    }

    private static func serializeHysteria2(_ node: ProxyNode) -> String {
        var comps = URLComponents()
        comps.scheme = "hysteria2"
        comps.user = node.password ?? ""
        comps.host = node.server
        comps.port = node.port
        var items: [URLQueryItem] = []
        if let sni = node.serverName, !sni.isEmpty { items.append(.init(name: "sni", value: sni)) }
        if node.allowInsecure { items.append(.init(name: "insecure", value: "1")) }
        if let ports = node.portsRange, !ports.isEmpty { items.append(.init(name: "mport", value: ports)) }
        if let obfs = node.obfsType, !obfs.isEmpty {
            items.append(.init(name: "obfs", value: obfs))
            if let pass = node.obfsPassword, !pass.isEmpty { items.append(.init(name: "obfs-password", value: pass)) }
        }
        if !items.isEmpty { comps.queryItems = items }
        if !node.name.isEmpty { comps.fragment = node.name }
        return comps.string ?? "hysteria2://\(node.endpointSummary)"
    }

    private static func serializeAnyTLS(_ node: ProxyNode) -> String {
        var comps = URLComponents()
        comps.scheme = "anytls"
        comps.user = node.password ?? ""
        comps.host = node.server
        comps.port = node.port
        var items: [URLQueryItem] = []
        if let sni = node.serverName, !sni.isEmpty { items.append(.init(name: "sni", value: sni)) }
        if node.allowInsecure { items.append(.init(name: "insecure", value: "1")) }
        if let fp = node.fingerprint, !fp.isEmpty { items.append(.init(name: "fp", value: fp)) }
        if !items.isEmpty { comps.queryItems = items }
        if !node.name.isEmpty { comps.fragment = node.name }
        return comps.string ?? "anytls://\(node.endpointSummary)"
    }

    private static func serializeTUIC(_ node: ProxyNode) -> String {
        var comps = URLComponents()
        comps.scheme = "tuic"
        comps.user = node.uuid ?? ""
        comps.password = node.password
        comps.host = node.server
        comps.port = node.port
        var items: [URLQueryItem] = []
        if let cc = node.congestionControl, !cc.isEmpty { items.append(.init(name: "congestion_control", value: cc)) }
        if let relay = node.udpRelayMode, !relay.isEmpty { items.append(.init(name: "udp_relay_mode", value: relay)) }
        if let sni = node.serverName, !sni.isEmpty { items.append(.init(name: "sni", value: sni)) }
        if node.allowInsecure { items.append(.init(name: "allow_insecure", value: "1")) }
        if let alpn = node.alpn, !alpn.isEmpty { items.append(.init(name: "alpn", value: alpn.joined(separator: ","))) }
        if !items.isEmpty { comps.queryItems = items }
        if !node.name.isEmpty { comps.fragment = node.name }
        return comps.string ?? "tuic://\(node.endpointSummary)"
    }

    private static func serializeOutboundJSON(_ node: ProxyNode) -> String {
        if let raw = node.rawOutboundJSON, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return raw
        }
        if let outbound = try? SingBoxConfigBuilder.buildOutbound(from: node, tag: node.name, detourTag: nil),
           let data = try? JSONSerialization.data(withJSONObject: outbound, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8)
        {
            return text
        }
        return "{}"
    }
}
