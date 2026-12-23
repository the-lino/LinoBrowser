import Foundation

enum ProxySubscriptionError: LocalizedError {
    case invalidURL
    case httpError(Int)
    case emptyContent
    case unsupportedFormat

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return L10n.string("Invalid subscription URL or file path")
        case .httpError(let code):
            return L10n.format("Subscription request failed with HTTP %lld", code)
        case .emptyContent:
            return L10n.string("Subscription returned empty content")
        case .unsupportedFormat:
            return L10n.string("No supported proxy nodes found in subscription")
        }
    }
}

enum ProxyImportInputKind: Equatable {
    case nodes
    case subscriptionURL
    case localFile
}

struct ProxyBulkParseResult: Equatable {
    let nodes: [ProxyNode]
    let skippedLines: [String]
}

enum ProxySubscriptionParser {
    // MARK: - Input Classification & Bulk Parsing

    static func classifyImportInput(_ raw: String) -> ProxyImportInputKind {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .nodes }

        if trimmed.contains("\n") || trimmed.contains("\r") {
            return .nodes
        }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("file://") {
            return .localFile
        }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") || trimmed.contains("proxies:") {
            return .nodes
        }

        let lower = trimmed.lowercased()
        let explicitNodeSchemes = [
            "vless://", "vmess://", "trojan://", "ss://",
            "hy2://", "hysteria2://", "anytls://", "tuic://",
            "socks5://", "socks5h://", "socks://"
        ]
        if explicitNodeSchemes.contains(where: { lower.hasPrefix($0) }) {
            return .nodes
        }

        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            if let comps = URLComponents(string: trimmed) {
                let hasUserInfo = !(comps.user?.isEmpty ?? true) || !(comps.password?.isEmpty ?? true)
                let hasExplicitPort = comps.port != nil
                let isBareProxyAuthority = comps.path.isEmpty && comps.query == nil
                if isBareProxyAuthority && (hasUserInfo || hasExplicitPort) {
                    if (try? ManualProxyConfiguration.parse(link: trimmed)) != nil {
                        return .nodes
                    }
                }
            }
            return .subscriptionURL
        }

        if (try? ManualProxyConfiguration.parseFlexible(trimmed)) != nil {
            return .nodes
        }
        if !trimmed.contains("://"),
           let data = decodeBase64Flexible(trimmed),
           let str = String(data: data, encoding: .utf8),
           str.contains("://")
        {
            return .nodes
        }
        return .subscriptionURL
    }

    static func parseBulkText(
        _ raw: String,
        defaultManualKind: ManualProxyConfiguration.Kind = .socks5
    ) -> ProxyBulkParseResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ProxyBulkParseResult(nodes: [], skippedLines: []) }

        if trimmed.contains("proxies:") {
            let yamlNodes = parseClashYAML(trimmed)
            if !yamlNodes.isEmpty {
                return ProxyBulkParseResult(nodes: yamlNodes, skippedLines: [])
            }
        }

        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            let jsonNodes = parseSingBoxJSON(trimmed)
            if !jsonNodes.isEmpty {
                return ProxyBulkParseResult(nodes: jsonNodes, skippedLines: [])
            }
        }

        let decoded: String
        if !trimmed.contains("://"),
           !trimmed.contains("\n"),
           !trimmed.contains(":"),
           let data = decodeBase64Flexible(trimmed),
           let str = String(data: data, encoding: .utf8),
           str.contains("://")
        {
            decoded = str
        } else if !trimmed.contains("://"),
                  !trimmed.contains(":"),
                  let data = decodeBase64Flexible(trimmed.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")),
                  let str = String(data: data, encoding: .utf8),
                  str.contains("://")
        {
            decoded = str
        } else {
            decoded = trimmed
        }

        var nodes: [ProxyNode] = []
        var skipped: [String] = []
        for rawLine in decoded.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { continue }
            if let node = parseShareLink(line) {
                nodes.append(node)
            } else if let manual = try? ManualProxyConfiguration.parseFlexible(line, defaultKind: defaultManualKind),
                      let node = try? manual.makeNode()
            {
                nodes.append(node)
            } else {
                skipped.append(line)
            }
        }
        return ProxyBulkParseResult(nodes: nodes, skippedLines: skipped)
    }

    // MARK: - Fetch & Parse

    static func fetchAndParse(urlString: String, isLocalFile: Bool = false) async throws -> [ProxyNode] {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if isLocalFile || trimmed.hasPrefix("/") || trimmed.hasPrefix("file://") {
            let fileURL = trimmed.hasPrefix("file://")
                ? URL(string: trimmed)
                : URL(fileURLWithPath: trimmed)
            guard let fileURL else { throw ProxySubscriptionError.invalidURL }
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let nodes = parseContent(content)
            guard !nodes.isEmpty else { throw ProxySubscriptionError.unsupportedFormat }
            return nodes
        }

        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else {
            throw ProxySubscriptionError.invalidURL
        }

        let (content, statusCode) = try await downloadText(from: url, forceDirect: false)
        var finalContent = content
        if statusCode == 403 {
            let (retryContent, retryStatus) = try await downloadText(from: url, forceDirect: true)
            guard (200 ..< 300).contains(retryStatus) else {
                throw ProxySubscriptionError.httpError(retryStatus)
            }
            finalContent = retryContent
        } else if !(200 ..< 300).contains(statusCode) {
            throw ProxySubscriptionError.httpError(statusCode)
        }

        var nodes = parseContent(finalContent)

        // If remote subscription has Hysteria2 links that failed direct import, request Clash format and merge
        let rawLines = finalContent.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let hasFailedHy2 = rawLines.contains { line in
            (line.hasPrefix("hysteria2://") || line.hasPrefix("hy2://")) &&
                !nodes.contains(where: { $0.protocolType == .hysteria2 })
        }
        if hasFailedHy2, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            var items = comps.queryItems ?? []
            if !items.contains(where: { $0.name == "flag" }) {
                items.append(URLQueryItem(name: "flag", value: "clash"))
            }
            comps.queryItems = items
            if let clashURL = comps.url,
               let (clashText, clashStatus) = try? await downloadText(from: clashURL, forceDirect: false),
               (200 ..< 300).contains(clashStatus)
            {
                let clashNodes = parseClashYAML(clashText)
                if !clashNodes.isEmpty {
                    let existingNames = Set(nodes.map(\.name))
                    for node in clashNodes where !existingNames.contains(node.name) {
                        nodes.append(node)
                    }
                }
            }
        }

        guard !nodes.isEmpty else { throw ProxySubscriptionError.unsupportedFormat }
        return nodes
    }

    private static func downloadText(from url: URL, forceDirect: Bool) async throws -> (String, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        if forceDirect {
            config.connectionProxyDictionary = [:]
        }
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("clash.meta/1.18.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        return (text, status)
    }

    // MARK: - Content Dispatch

    static func parseContent(_ raw: String) -> [ProxyNode] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if trimmed.contains("proxies:") {
            let yamlNodes = parseClashYAML(trimmed)
            if !yamlNodes.isEmpty {
                return yamlNodes
            }
        }

        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            let jsonNodes = parseSingBoxJSON(trimmed)
            if !jsonNodes.isEmpty {
                return jsonNodes
            }
        }

        // Try base64 decode if no scheme markers present
        let decoded: String
        if !trimmed.contains("://"), let data = decodeBase64Flexible(trimmed),
           let str = String(data: data, encoding: .utf8), str.contains("://")
        {
            decoded = str
        } else {
            decoded = trimmed
        }

        return decoded
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .compactMap { parseShareLink($0) }
    }

    // MARK: - Share Link Parsers

    static func parseShareLink(_ line: String) -> ProxyNode? {
        let lower = line.lowercased()
        if lower.hasPrefix("vless://") {
            return parseVLESS(line)
        } else if lower.hasPrefix("vmess://") {
            return parseVMess(line)
        } else if lower.hasPrefix("trojan://") {
            return parseTrojan(line)
        } else if lower.hasPrefix("ss://") {
            return parseShadowsocks(line)
        } else if lower.hasPrefix("hysteria2://") || lower.hasPrefix("hy2://") {
            return parseHysteria2(line)
        } else if lower.hasPrefix("anytls://") {
            return parseAnyTLS(line)
        } else if lower.hasPrefix("tuic://") {
            return parseTUIC(line)
        } else if lower.hasPrefix("socks5://") || lower.hasPrefix("socks5h://") || lower.hasPrefix("socks://") {
            return parseSocksOrHTTP(line, protocolType: .socks5)
        } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return parseSocksOrHTTP(line, protocolType: .http)
        }
        return nil
    }

    private static func parseVLESS(_ link: String) -> ProxyNode? {
        guard let comps = URLComponents(string: link),
              let host = comps.host, !host.isEmpty,
              let port = comps.port,
              let uuid = comps.user, !uuid.isEmpty
        else { return nil }

        let query = queryDict(comps)
        let name = comps.fragment ?? "\(host):\(port)"
        let security = query["security"]?.lowercased() ?? "none"
        let tls = security == "tls" || security == "reality"

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .vless,
            server: host,
            port: port,
            uuid: uuid,
            flow: query["flow"],
            network: query["type"] ?? "tcp",
            tlsEnabled: tls,
            serverName: query["sni"] ?? query["peer"],
            allowInsecure: query["allowInsecure"] == "1" || query["insecure"] == "1",
            alpn: query["alpn"]?.split(separator: ",").map(String.init),
            realityPublicKey: query["pbk"],
            realityShortId: query["sid"],
            fingerprint: query["fp"],
            wsPath: query["path"],
            wsHost: query["host"],
            grpcServiceName: query["serviceName"]
        )
    }

    private static func parseVMess(_ link: String) -> ProxyNode? {
        let body = String(link.dropFirst("vmess://".count))
        guard let data = decodeBase64Flexible(body),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let host = json["add"] as? String, !host.isEmpty,
              let uuid = json["id"] as? String, !uuid.isEmpty
        else { return nil }

        let port: Int
        if let p = json["port"] as? Int {
            port = p
        } else if let pStr = json["port"] as? String, let p = Int(pStr) {
            port = p
        } else {
            return nil
        }

        let name = (json["ps"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tls = (json["tls"] as? String)?.lowercased() == "tls"
        let net = (json["net"] as? String)?.lowercased() ?? "tcp"

        let alpnRaw = (json["alpn"] as? String)?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let skipCert = (json["allowInsecure"] as? Bool == true)
            || ((json["allowInsecure"] as? Int) == 1)
            || ((json["allowInsecure"] as? String) == "1")
            || ((json["allowInsecure"] as? String)?.lowercased() == "true")

        return ProxyNode(
            name: (name?.isEmpty == false ? name! : "\(host):\(port)"),
            protocolType: .vmess,
            server: host,
            port: port,
            uuid: uuid,
            method: (json["scy"] as? String) ?? "auto",
            network: net,
            tlsEnabled: tls,
            serverName: json["sni"] as? String ?? json["host"] as? String,
            allowInsecure: skipCert,
            alpn: alpnRaw?.isEmpty == false ? alpnRaw : nil,
            fingerprint: json["fp"] as? String,
            wsPath: json["path"] as? String,
            wsHost: json["host"] as? String
        )
    }

    private static func parseTrojan(_ link: String) -> ProxyNode? {
        guard let comps = URLComponents(string: link),
              let host = comps.host, !host.isEmpty,
              let port = comps.port,
              let password = comps.user, !password.isEmpty
        else { return nil }

        let query = queryDict(comps)
        let name = comps.fragment ?? "\(host):\(port)"

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .trojan,
            server: host,
            port: port,
            password: password,
            network: query["type"] ?? "tcp",
            tlsEnabled: true,
            serverName: query["sni"] ?? query["peer"],
            allowInsecure: query["allowInsecure"] == "1" || query["insecure"] == "1",
            alpn: query["alpn"]?.split(separator: ",").map(String.init),
            fingerprint: query["fp"],
            wsPath: query["path"],
            wsHost: query["host"],
            grpcServiceName: query["serviceName"]
        )
    }

    private static func parseShadowsocks(_ link: String) -> ProxyNode? {
        let withoutScheme = String(link.dropFirst("ss://".count))
        let parts = withoutScheme.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let name = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? "") : ""
        let mainAndQuery = String(parts[0]).split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let mainPart = mainAndQuery.first, !mainPart.isEmpty else { return nil }
        var pluginName: String?
        var pluginOpts: String?
        if mainAndQuery.count > 1,
           let comps = URLComponents(string: "ss://dummy?\(mainAndQuery[1])"),
           let pluginParam = queryDict(comps)["plugin"],
           !pluginParam.isEmpty
        {
            let pluginParts = pluginParam.split(separator: ";", maxSplits: 1)
            pluginName = String(pluginParts[0])
            if pluginParts.count > 1 {
                pluginOpts = String(pluginParts[1])
            }
        }

        let userHost = mainPart.split(separator: "@", maxSplits: 1)
        var method = ""
        var password = ""
        var host = ""
        var port = 0

        if userHost.count == 2 {
            let userInfoRaw = String(userHost[0])
            let decodedUser: String
            if let data = decodeBase64Flexible(userInfoRaw), let str = String(data: data, encoding: .utf8) {
                decodedUser = str
            } else {
                decodedUser = userInfoRaw.removingPercentEncoding ?? userInfoRaw
            }
            let creds = decodedUser.split(separator: ":", maxSplits: 1)
            guard creds.count == 2 else { return nil }
            method = String(creds[0])
            password = String(creds[1])

            let hp = parseHostPort(String(userHost[1]))
            guard let h = hp.host, let p = hp.port else { return nil }
            host = h
            port = p
        } else if let data = decodeBase64Flexible(String(mainPart)),
                  let decoded = String(data: data, encoding: .utf8)
        {
            let uh = decoded.split(separator: "@", maxSplits: 1)
            guard uh.count == 2 else { return nil }
            let creds = uh[0].split(separator: ":", maxSplits: 1)
            guard creds.count == 2 else { return nil }
            method = String(creds[0])
            password = String(creds[1])
            let hp = parseHostPort(String(uh[1]))
            guard let h = hp.host, let p = hp.port else { return nil }
            host = h
            port = p
        } else {
            return nil
        }

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .shadowsocks,
            server: host,
            port: port,
            password: password,
            method: method,
            plugin: pluginName,
            pluginOpts: pluginOpts
        )
    }

    private static func parseHysteria2(_ link: String) -> ProxyNode? {
        let normalized = link.hasPrefix("hy2://")
            ? "hysteria2://" + link.dropFirst("hy2://".count)
            : link
        guard let comps = URLComponents(string: normalized),
              let host = comps.host, !host.isEmpty
        else { return nil }

        let port = comps.port ?? 443
        let password = comps.user ?? ""
        let query = queryDict(comps)
        let name = comps.fragment ?? "\(host):\(port)"

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .hysteria2,
            server: host,
            port: port,
            password: password,
            tlsEnabled: true,
            serverName: query["sni"],
            allowInsecure: query["insecure"] == "1" || query["allowInsecure"] == "1",
            portsRange: query["mport"],
            obfsType: query["obfs"],
            obfsPassword: query["obfs-password"]
        )
    }

    private static func parseAnyTLS(_ link: String) -> ProxyNode? {
        guard let comps = URLComponents(string: link),
              let host = comps.host, !host.isEmpty
        else { return nil }

        let port = comps.port ?? 443
        let password = comps.user ?? ""
        let query = queryDict(comps)
        let name = comps.fragment ?? "\(host):\(port)"

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .anytls,
            server: host,
            port: port,
            password: password,
            tlsEnabled: true,
            serverName: query["sni"],
            allowInsecure: query["insecure"] == "1" || query["allowInsecure"] == "1",
            fingerprint: query["fp"]
        )
    }

    private static func parseTUIC(_ link: String) -> ProxyNode? {
        guard let comps = URLComponents(string: link),
              let host = comps.host, !host.isEmpty
        else { return nil }

        let port = comps.port ?? 443
        let uuid = comps.user ?? ""
        let password = comps.password ?? ""
        guard !uuid.isEmpty else { return nil }
        let query = queryDict(comps)
        let name = comps.fragment ?? "\(host):\(port)"

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .tuic,
            server: host,
            port: port,
            password: password.isEmpty ? nil : password,
            uuid: uuid,
            tlsEnabled: true,
            serverName: query["sni"],
            allowInsecure: query["allow_insecure"] == "1" || query["insecure"] == "1" || query["allowInsecure"] == "1",
            alpn: query["alpn"]?.split(separator: ",").map(String.init),
            congestionControl: query["congestion_control"] ?? "bbr",
            udpRelayMode: query["udp_relay_mode"] ?? "native"
        )
    }

    private static func parseSocksOrHTTP(_ link: String, protocolType: ProxyProtocol) -> ProxyNode? {
        guard let comps = URLComponents(string: link),
              let host = comps.host, !host.isEmpty
        else { return nil }
        let scheme = comps.scheme?.lowercased()
        let defaultPort = protocolType == .socks5 ? 1080 : (scheme == "https" ? 443 : 8080)
        let port = comps.port ?? defaultPort
        let name = comps.fragment ?? "\(host):\(port)"
        let query = queryDict(comps)

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: protocolType,
            server: host,
            port: port,
            username: comps.user?.isEmpty == true ? nil : comps.user,
            password: comps.password?.isEmpty == true ? nil : comps.password,
            tlsEnabled: protocolType == .http && scheme == "https",
            serverName: query["sni"],
            allowInsecure: query["allowInsecure"] == "1" || query["insecure"] == "1"
        )
    }

    // MARK: - sing-box JSON Parser

    static func parseSingBoxJSON(_ raw: String) -> [ProxyNode] {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data)
        else { return [] }

        var rawOutbounds: [[String: Any]] = []
        if let root = obj as? [String: Any] {
            if let list = root["outbounds"] as? [[String: Any]] {
                rawOutbounds = list
            } else if root["type"] is String {
                rawOutbounds = [root]
            }
        } else if let list = obj as? [[String: Any]] {
            rawOutbounds = list
        }

        let ignoredTypes: Set<String> = ["direct", "block", "dns", "selector", "urltest"]
        return rawOutbounds.compactMap { outbound -> ProxyNode? in
            guard let type = (outbound["type"] as? String)?.lowercased(),
                  !ignoredTypes.contains(type)
            else { return nil }
            return singBoxOutboundToNode(outbound)
        }
    }

    private static func singBoxOutboundToNode(_ dict: [String: Any]) -> ProxyNode? {
        guard let type = (dict["type"] as? String)?.lowercased() else { return nil }
        let tag = (dict["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let server = dict["server"] as? String ?? ""
        let port = dict["server_port"] as? Int ?? 443
        let fallbackName = server.isEmpty ? type.uppercased() : "\(server):\(port)"
        let name = (tag?.isEmpty == false) ? tag! : fallbackName

        let tlsDict = dict["tls"] as? [String: Any]
        let tlsEnabled = (tlsDict?["enabled"] as? Bool) ?? false
        let sni = tlsDict?["server_name"] as? String
        let insecure = (tlsDict?["insecure"] as? Bool) ?? false
        let alpn = tlsDict?["alpn"] as? [String]
        let utls = tlsDict?["utls"] as? [String: Any]
        let fp = utls?["fingerprint"] as? String
        let reality = tlsDict?["reality"] as? [String: Any]
        let pbk = reality?["public_key"] as? String
        let sid = reality?["short_id"] as? String

        let transport = dict["transport"] as? [String: Any]
        let network = transport?["type"] as? String
        let wsPath = transport?["path"] as? String
        let wsHost = (transport?["headers"] as? [String: Any])?["Host"] as? String
            ?? (transport?["host"] as? [String])?.first
        let grpcService = transport?["service_name"] as? String

        switch type {
        case "socks":
            guard !server.isEmpty else { return nil }
            let uot = (dict["udp_over_tcp"] as? Bool) ?? ((dict["udp_over_tcp"] as? [String: Any])?["enabled"] as? Bool)
            return ProxyNode(
                name: name,
                protocolType: .socks5,
                server: server,
                port: port,
                username: dict["username"] as? String,
                password: dict["password"] as? String,
                socksVersion: dict["version"] as? String,
                udpOverTCP: uot == true ? true : nil
            )
        case "http":
            guard !server.isEmpty else { return nil }
            return ProxyNode(
                name: name,
                protocolType: .http,
                server: server,
                port: port,
                username: dict["username"] as? String,
                password: dict["password"] as? String,
                tlsEnabled: tlsEnabled,
                serverName: sni,
                allowInsecure: insecure,
                alpn: alpn,
                httpPath: dict["path"] as? String,
                httpHeaders: dict["headers"] as? [String: String]
            )
        case "shadowsocks":
            guard !server.isEmpty else { return nil }
            return ProxyNode(
                name: name,
                protocolType: .shadowsocks,
                server: server,
                port: port,
                password: dict["password"] as? String,
                method: dict["method"] as? String,
                plugin: dict["plugin"] as? String,
                pluginOpts: dict["plugin_opts"] as? String
            )
        case "vless":
            guard !server.isEmpty else { return nil }
            return ProxyNode(
                name: name,
                protocolType: .vless,
                server: server,
                port: port,
                uuid: dict["uuid"] as? String,
                flow: dict["flow"] as? String,
                network: network ?? "tcp",
                tlsEnabled: tlsEnabled || pbk != nil,
                serverName: sni,
                allowInsecure: insecure,
                alpn: alpn,
                realityPublicKey: pbk,
                realityShortId: sid,
                fingerprint: fp,
                wsPath: wsPath,
                wsHost: wsHost,
                grpcServiceName: grpcService
            )
        case "vmess":
            guard !server.isEmpty else { return nil }
            return ProxyNode(
                name: name,
                protocolType: .vmess,
                server: server,
                port: port,
                uuid: dict["uuid"] as? String,
                method: dict["security"] as? String ?? "auto",
                network: network ?? "tcp",
                tlsEnabled: tlsEnabled,
                serverName: sni,
                allowInsecure: insecure,
                alpn: alpn,
                fingerprint: fp,
                wsPath: wsPath,
                wsHost: wsHost,
                grpcServiceName: grpcService
            )
        case "trojan":
            guard !server.isEmpty else { return nil }
            return ProxyNode(
                name: name,
                protocolType: .trojan,
                server: server,
                port: port,
                password: dict["password"] as? String,
                network: network ?? "tcp",
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: insecure,
                alpn: alpn,
                fingerprint: fp,
                wsPath: wsPath,
                wsHost: wsHost,
                grpcServiceName: grpcService
            )
        case "hysteria2":
            guard !server.isEmpty else { return nil }
            let obfs = dict["obfs"] as? [String: Any]
            let portsRange = (dict["server_ports"] as? [String])?.first
            return ProxyNode(
                name: name,
                protocolType: .hysteria2,
                server: server,
                port: port,
                password: dict["password"] as? String,
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: insecure,
                alpn: alpn,
                portsRange: portsRange,
                upMbps: dict["up_mbps"] as? Int,
                downMbps: dict["down_mbps"] as? Int,
                obfsType: obfs?["type"] as? String,
                obfsPassword: obfs?["password"] as? String
            )
        case "anytls":
            guard !server.isEmpty else { return nil }
            return ProxyNode(
                name: name,
                protocolType: .anytls,
                server: server,
                port: port,
                password: dict["password"] as? String,
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: insecure,
                alpn: alpn,
                fingerprint: fp
            )
        case "tuic":
            guard !server.isEmpty else { return nil }
            return ProxyNode(
                name: name,
                protocolType: .tuic,
                server: server,
                port: port,
                password: dict["password"] as? String,
                uuid: dict["uuid"] as? String,
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: insecure,
                alpn: alpn,
                congestionControl: dict["congestion_control"] as? String,
                udpRelayMode: dict["udp_relay_mode"] as? String
            )
        case "mieru":
            guard !server.isEmpty else { return nil }
            return ProxyNode(
                name: name,
                protocolType: .mieru,
                server: server,
                port: port,
                username: dict["username"] as? String,
                password: dict["password"] as? String,
                portsRange: (dict["server_ports"] as? [String])?.first,
                mieruTransport: dict["transport"] as? String,
                mieruMultiplexing: dict["multiplexing"] as? String
            )
        default:
            guard let prettyData = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
                  let rawJSON = String(data: prettyData, encoding: .utf8)
            else { return nil }
            return ProxyNode(
                name: name,
                protocolType: .customSingBoxJSON,
                server: server,
                port: port,
                rawOutboundJSON: rawJSON
            )
        }
    }

    // MARK: - Clash YAML Parser (Nodes Only)

    static func parseClashYAML(_ yaml: String) -> [ProxyNode] {
        let lines = yaml.components(separatedBy: .newlines)
        var inProxiesSection = false
        var itemBlocks: [[String: String]] = []
        var currentItem: [String: String]?
        var listItemIndent: Int?
        var itemKeyIndent: Int?
        var currentSection: String?
        var currentSubSection: String?
        var currentSubSectionIndent: Int?

        func applyNestedKey(_ key: String, value: String, section: String, subSection: String?) {
            guard !value.isEmpty else { return }
            let lowerKey = key.lowercased()
            switch section {
            case "ws-opts", "h2-opts", "http-opts":
                if subSection == "headers", lowerKey == "host" {
                    currentItem?["Host"] = value
                } else if subSection == nil, lowerKey == "path" {
                    currentItem?["path"] = value
                } else if subSection == nil, lowerKey == "host" {
                    currentItem?["Host"] = value
                }
            case "grpc-opts":
                if lowerKey == "grpc-service-name" {
                    currentItem?["grpc-service-name"] = value
                }
            case "reality-opts":
                if lowerKey == "public-key" {
                    currentItem?["public-key"] = value
                } else if lowerKey == "short-id" {
                    currentItem?["short-id"] = value
                }
            default:
                // Ignore other nested blocks (e.g., plugin-opts, smux, etc.) so they never overwrite top-level keys.
                break
            }
        }

        func applyInlineNestedMap(_ rawMap: String, section: String) {
            let parsed = parseInlineYAMLMap(rawMap)
            for (subKey, subVal) in parsed {
                if subKey.lowercased() == "headers", subVal.hasPrefix("{"), subVal.hasSuffix("}") {
                    let headers = parseInlineYAMLMap(subVal)
                    for (hk, hv) in headers {
                        applyNestedKey(hk, value: hv, section: section, subSection: "headers")
                    }
                } else {
                    applyNestedKey(subKey, value: subVal, section: section, subSection: nil)
                }
            }
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            let indent = rawLine.prefix(while: { $0 == " " }).count

            if !inProxiesSection {
                if trimmed == "proxies:" || trimmed.hasPrefix("proxies:") {
                    inProxiesSection = true
                }
                continue
            }

            if indent == 0, !trimmed.hasPrefix("-") {
                // Reached next top-level key (e.g., proxy-groups:, rules:)
                break
            }

            let isListSequenceItem = trimmed.hasPrefix("- ") || trimmed == "-"
            let isTopLevelProxyItem = isListSequenceItem && (listItemIndent == nil || indent <= listItemIndent!)

            if isTopLevelProxyItem, trimmed.hasPrefix("- {"), trimmed.hasSuffix("}") {
                // Inline flow-style YAML map: - {name: ..., type: ..., server: ..., port: ...}
                if listItemIndent == nil { listItemIndent = indent }
                if let item = currentItem { itemBlocks.append(item); currentItem = nil }
                itemKeyIndent = nil
                currentSection = nil
                currentSubSection = nil
                currentSubSectionIndent = nil
                let inline = parseInlineYAMLMap(String(trimmed.dropFirst(2)))
                if !inline.isEmpty { itemBlocks.append(inline) }
                continue
            }

            if isTopLevelProxyItem {
                if listItemIndent == nil { listItemIndent = indent }
                if let item = currentItem { itemBlocks.append(item) }
                currentItem = [:]
                currentSection = nil
                currentSubSection = nil
                currentSubSectionIndent = nil

                let afterDash = rawLine.dropFirst(indent + 1)
                let spacesAfterDash = afterDash.prefix(while: { $0 == " " }).count
                let rest = afterDash.trimmingCharacters(in: .whitespaces)
                if rest.isEmpty {
                    itemKeyIndent = nil
                } else {
                    itemKeyIndent = indent + 1 + spacesAfterDash
                    if let (k, v) = splitYAMLKeyValue(rest) {
                        if v.isEmpty {
                            currentSection = k.lowercased()
                        } else if v.hasPrefix("{"), v.hasSuffix("}") {
                            applyInlineNestedMap(v, section: k.lowercased())
                        } else {
                            currentItem?[k] = v
                        }
                    }
                }
                continue
            }

            guard currentItem != nil, let baseListIndent = listItemIndent, indent > baseListIndent else {
                continue
            }

            // Nested sequence element (e.g., alpn: \n  - h2): do not start a new proxy item or overwrite keys
            if isListSequenceItem {
                continue
            }

            if itemKeyIndent == nil {
                itemKeyIndent = indent
            }
            guard let topKeyIndent = itemKeyIndent else { continue }

            if indent <= topKeyIndent {
                // Back at top-level keys of the current proxy item
                currentSection = nil
                currentSubSection = nil
                currentSubSectionIndent = nil
                if let (k, v) = splitYAMLKeyValue(trimmed) {
                    if v.isEmpty {
                        currentSection = k.lowercased()
                    } else if v.hasPrefix("{"), v.hasSuffix("}") {
                        applyInlineNestedMap(v, section: k.lowercased())
                    } else {
                        currentItem?[k] = v
                    }
                }
            } else if let section = currentSection {
                // Indented nested key under `section` (e.g., ws-opts, grpc-opts, reality-opts, plugin-opts)
                if let subIndent = currentSubSectionIndent, indent <= subIndent {
                    currentSubSection = nil
                    currentSubSectionIndent = nil
                }
                if let (k, v) = splitYAMLKeyValue(trimmed) {
                    if v.isEmpty {
                        currentSubSection = k.lowercased()
                        currentSubSectionIndent = indent
                    } else if v.hasPrefix("{"), v.hasSuffix("}"), k.lowercased() == "headers" {
                        let headers = parseInlineYAMLMap(v)
                        for (hk, hv) in headers {
                            applyNestedKey(hk, value: hv, section: section, subSection: "headers")
                        }
                    } else {
                        applyNestedKey(k, value: v, section: section, subSection: currentSubSection)
                    }
                }
            }
        }
        if let item = currentItem { itemBlocks.append(item) }

        return itemBlocks.compactMap { clashDictToNode($0) }
    }

    private static func clashDictToNode(_ dict: [String: String]) -> ProxyNode? {
        guard let type = dict["type"]?.lowercased(),
              let server = dict["server"], !server.isEmpty,
              let portStr = dict["port"], let port = Int(portStr)
        else { return nil }

        let name = dict["name"] ?? "\(server):\(port)"
        let tls = dict["tls"]?.lowercased() == "true"
        let skipCert = dict["skip-cert-verify"]?.lowercased() == "true"
        let sni = dict["sni"] ?? dict["servername"]
        let fp = dict["client-fingerprint"] ?? dict["fingerprint"]

        switch type {
        case "http", "https":
            return ProxyNode(
                name: name,
                protocolType: .http,
                server: server,
                port: port,
                username: dict["username"],
                password: dict["password"],
                tlsEnabled: type == "https" || tls,
                serverName: sni,
                allowInsecure: skipCert
            )
        case "socks5":
            return ProxyNode(
                name: name,
                protocolType: .socks5,
                server: server,
                port: port,
                username: dict["username"],
                password: dict["password"],
                tlsEnabled: tls,
                serverName: sni,
                allowInsecure: skipCert
            )
        case "ss":
            return ProxyNode(
                name: name,
                protocolType: .shadowsocks,
                server: server,
                port: port,
                password: dict["password"],
                method: dict["cipher"]
            )
        case "vmess":
            return ProxyNode(
                name: name,
                protocolType: .vmess,
                server: server,
                port: port,
                uuid: dict["uuid"],
                method: dict["cipher"] ?? "auto",
                network: dict["network"] ?? "tcp",
                tlsEnabled: tls,
                serverName: sni,
                allowInsecure: skipCert,
                fingerprint: fp,
                wsPath: dict["path"],
                wsHost: dict["Host"]
            )
        case "trojan":
            return ProxyNode(
                name: name,
                protocolType: .trojan,
                server: server,
                port: port,
                password: dict["password"],
                network: dict["network"] ?? "tcp",
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: skipCert,
                fingerprint: fp,
                wsPath: dict["path"],
                wsHost: dict["Host"],
                grpcServiceName: dict["grpc-service-name"]
            )
        case "vless":
            return ProxyNode(
                name: name,
                protocolType: .vless,
                server: server,
                port: port,
                uuid: dict["uuid"],
                flow: dict["flow"],
                network: dict["network"] ?? "tcp",
                tlsEnabled: tls || dict["public-key"] != nil,
                serverName: sni,
                allowInsecure: skipCert,
                realityPublicKey: dict["public-key"],
                realityShortId: dict["short-id"],
                fingerprint: fp,
                wsPath: dict["path"],
                wsHost: dict["Host"],
                grpcServiceName: dict["grpc-service-name"]
            )
        case "anytls":
            return ProxyNode(
                name: name,
                protocolType: .anytls,
                server: server,
                port: port,
                password: dict["password"],
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: skipCert,
                fingerprint: fp
            )
        case "mieru":
            return ProxyNode(
                name: name,
                protocolType: .mieru,
                server: server,
                port: port,
                username: dict["username"],
                password: dict["password"],
                portsRange: dict["port-range"],
                mieruTransport: dict["transport"] ?? "TCP",
                mieruMultiplexing: dict["multiplexing"] ?? "MULTIPLEXING_LOW"
            )
        case "hysteria2":
            return ProxyNode(
                name: name,
                protocolType: .hysteria2,
                server: server,
                port: port,
                password: dict["password"],
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: skipCert,
                portsRange: dict["ports"],
                hopInterval: dict["hop-interval"].flatMap(Int.init),
                upMbps: parseMbps(dict["up"]),
                downMbps: parseMbps(dict["down"]),
                obfsType: dict["obfs"],
                obfsPassword: dict["obfs-password"]
            )
        case "tuic":
            return ProxyNode(
                name: name,
                protocolType: .tuic,
                server: server,
                port: port,
                password: dict["password"],
                uuid: dict["uuid"],
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: skipCert,
                congestionControl: dict["congestion-controller"] ?? dict["congestion-control"] ?? "bbr",
                udpRelayMode: dict["udp-relay-mode"] ?? "native"
            )
        default:
            return nil
        }
    }

    // MARK: - Helpers

    private static func parseInlineYAMLMap(_ text: String) -> [String: String] {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("{") { trimmed.removeFirst() }
        if trimmed.hasSuffix("}") { trimmed.removeLast() }
        var result: [String: String] = [:]
        var current = ""
        var depth = 0
        var inQuotes = false
        var quoteChar: Character = "\""

        for char in trimmed {
            if (char == "\"" || char == "'") && depth == 0 {
                if inQuotes && char == quoteChar {
                    inQuotes = false
                } else if !inQuotes {
                    inQuotes = true
                    quoteChar = char
                }
                current.append(char)
            } else if !inQuotes && (char == "{" || char == "[") {
                depth += 1
                current.append(char)
            } else if !inQuotes && (char == "}" || char == "]") {
                depth = max(0, depth - 1)
                current.append(char)
            } else if !inQuotes && depth == 0 && char == "," {
                if let (k, v) = splitYAMLKeyValue(current.trimmingCharacters(in: .whitespaces)) {
                    result[k] = v
                }
                current = ""
            } else {
                current.append(char)
            }
        }
        if let (k, v) = splitYAMLKeyValue(current.trimmingCharacters(in: .whitespaces)) {
            result[k] = v
        }
        return result
    }

    private static func splitYAMLKeyValue(_ line: String) -> (String, String)? {
        guard let colonIdx = line.firstIndex(of: ":") else { return nil }
        let key = String(line[..<colonIdx]).trimmingCharacters(in: .whitespaces)
        var val = String(line[line.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
        if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
            if val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }
        }
        guard !key.isEmpty else { return nil }
        return (key, val)
    }

    private static func parseMbps(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let digits = raw.filter(\.isNumber)
        return Int(digits)
    }

    private static func queryDict(_ comps: URLComponents) -> [String: String] {
        var dict: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            if let value = item.value {
                dict[item.name] = value
            }
        }
        return dict
    }

    private static func parseHostPort(_ raw: String) -> (host: String?, port: Int?) {
        if raw.hasPrefix("["), let closeBracket = raw.firstIndex(of: "]") {
            let host = String(raw[raw.index(after: raw.startIndex) ..< closeBracket])
            let rest = raw[raw.index(after: closeBracket)...]
            if rest.hasPrefix(":"), let port = Int(rest.dropFirst()) {
                return (host, port)
            }
            return (host, nil)
        }
        let parts = raw.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let port = Int(parts[1]) else { return (nil, nil) }
        return (String(parts[0]), port)
    }

    private static func decodeBase64Flexible(_ raw: String) -> Data? {
        var base64 = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}
