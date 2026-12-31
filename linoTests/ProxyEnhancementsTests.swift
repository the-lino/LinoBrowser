@testable import Lino
import XCTest

final class ProxyEnhancementsTests: XCTestCase {
    func testWithoutTestResultsIgnoresLatencyButNotRouting() throws {
        let node = try ManualProxyConfiguration.parse(link: "socks5://a:b@proxy.example.com:1080").makeNode()
        var tested = node
        tested.lastLatencyMs = 120
        tested.lastExitIP = "203.0.113.1"
        tested.lastCountryCode = "US"
        XCTAssertEqual(tested.withoutTestResults, node.withoutTestResults)

        var moved = node
        moved.port = 1081
        XCTAssertNotEqual(moved.withoutTestResults, node.withoutTestResults)
    }

    func testFlexibleParsingSupportsProviderFormatsAndSocks5h() throws {
        let socks5h = try ManualProxyConfiguration.parse(link: "socks5h://alice:secret@proxy.example.com:1080#HQ").makeNode()
        XCTAssertEqual(socks5h.protocolType, .socks5)
        XCTAssertEqual(socks5h.server, "proxy.example.com")
        XCTAssertEqual(socks5h.port, 1080)
        XCTAssertEqual(socks5h.username, "alice")
        XCTAssertEqual(socks5h.password, "secret")
        XCTAssertEqual(socks5h.name, "HQ")

        // Residential provider host:port:user:pass (including colon inside password)
        let hostPortUserPass = try ManualProxyConfiguration.parseFlexible("198.51.100.10:12321:res_user:p@ss:word", defaultKind: .socks5).makeNode()
        XCTAssertEqual(hostPortUserPass.protocolType, .socks5)
        XCTAssertEqual(hostPortUserPass.server, "198.51.100.10")
        XCTAssertEqual(hostPortUserPass.port, 12321)
        XCTAssertEqual(hostPortUserPass.username, "res_user")
        XCTAssertEqual(hostPortUserPass.password, "p@ss:word")

        // user:pass@host:port without scheme
        let userAtHost = try ManualProxyConfiguration.parseFlexible("bob:pw@proxy.example.com:8080#Office", defaultKind: .http).makeNode()
        XCTAssertEqual(userAtHost.protocolType, .http)
        XCTAssertEqual(userAtHost.server, "proxy.example.com")
        XCTAssertEqual(userAtHost.port, 8080)
        XCTAssertEqual(userAtHost.username, "bob")
        XCTAssertEqual(userAtHost.password, "pw")
        XCTAssertEqual(userAtHost.name, "Office")

        // IPv6 host:port:user:pass
        let ipv6Quad = try ManualProxyConfiguration.parseFlexible("[2001:db8::1]:1080:u:p", defaultKind: .socks5).makeNode()
        XCTAssertEqual(ipv6Quad.server, "2001:db8::1")
        XCTAssertEqual(ipv6Quad.port, 1080)
        XCTAssertEqual(ipv6Quad.username, "u")
        XCTAssertEqual(ipv6Quad.password, "p")

        // Plain host:port
        let hostPort = try ManualProxyConfiguration.parseFlexible("127.0.0.1:7890", defaultKind: .http).makeNode()
        XCTAssertEqual(hostPort.protocolType, .http)
        XCTAssertEqual(hostPort.server, "127.0.0.1")
        XCTAssertEqual(hostPort.port, 7890)
        XCTAssertNil(hostPort.username)
    }

    func testImportInputClassificationDistinguishesHTTPProxyFromSubscription() {
        XCTAssertEqual(ProxySubscriptionParser.classifyImportInput("http://user:pass@1.2.3.4:8080"), .nodes)
        XCTAssertEqual(ProxySubscriptionParser.classifyImportInput("https://1.2.3.4:8443"), .nodes)
        XCTAssertEqual(ProxySubscriptionParser.classifyImportInput("socks5h://1.2.3.4:1080"), .nodes)
        XCTAssertEqual(ProxySubscriptionParser.classifyImportInput("1.2.3.4:1080:user:pass"), .nodes)
        XCTAssertEqual(ProxySubscriptionParser.classifyImportInput("https://sub.example.com/api/v1/client/subscribe?token=abc"), .subscriptionURL)
        XCTAssertEqual(ProxySubscriptionParser.classifyImportInput("/Users/test/clash.yaml"), .localFile)
    }

    func testBulkParseAndSingBoxJSONAndTUIC() {
        let bulk = """
        # comment line
        socks5://u:p@1.2.3.4:1080#S1
        198.51.100.2:8080:user2:pass2
        tuic://11111111-1111-1111-1111-111111111111:tuicpass@tuic.example.com:8443?congestion_control=bbr&udp_relay_mode=native&sni=tuic.example.com&alpn=h3#JP-TUIC
        not-a-valid-line
        """
        let result = ProxySubscriptionParser.parseBulkText(bulk, defaultManualKind: .http)
        XCTAssertEqual(result.nodes.count, 3)
        XCTAssertEqual(result.skippedLines, ["not-a-valid-line"])
        XCTAssertEqual(result.nodes[0].protocolType, .socks5)
        XCTAssertEqual(result.nodes[1].protocolType, .http)
        XCTAssertEqual(result.nodes[2].protocolType, .tuic)
        XCTAssertEqual(result.nodes[2].congestionControl, "bbr")
        XCTAssertEqual(result.nodes[2].udpRelayMode, "native")
        XCTAssertEqual(result.nodes[2].name, "JP-TUIC")

        let singBoxJSON = """
        {
          "outbounds": [
            { "type": "direct", "tag": "direct" },
            { "type": "socks", "tag": "Local-S5", "server": "127.0.0.1", "server_port": 1080, "udp_over_tcp": true },
            { "type": "http", "tag": "Corp-HTTPS", "server": "proxy.corp.test", "server_port": 8443, "tls": { "enabled": true, "server_name": "proxy.corp.test" } }
          ]
        }
        """
        let jsonNodes = ProxySubscriptionParser.parseSingBoxJSON(singBoxJSON)
        XCTAssertEqual(jsonNodes.count, 2)
        XCTAssertEqual(jsonNodes[0].protocolType, .socks5)
        XCTAssertEqual(jsonNodes[0].udpOverTCP, true)
        XCTAssertEqual(jsonNodes[1].protocolType, .http)
        XCTAssertTrue(jsonNodes[1].tlsEnabled)
        XCTAssertEqual(jsonNodes[1].serverName, "proxy.corp.test")
    }

    func testProxyLinkSerializerRoundTripsProtocols() throws {
        let socks = ProxyNode(name: "S5", protocolType: .socks5, server: "1.2.3.4", port: 1080, username: "u", password: "p")
        let parsedSocks = try XCTUnwrap(ProxySubscriptionParser.parseShareLink(ProxyLinkSerializer.serialize(socks)))
        XCTAssertEqual(parsedSocks.server, "1.2.3.4")
        XCTAssertEqual(parsedSocks.username, "u")
        XCTAssertEqual(parsedSocks.password, "p")
        XCTAssertEqual(parsedSocks.name, "S5")

        let https = ProxyNode(name: "HTTPS", protocolType: .http, server: "proxy.example.com", port: 8443, username: "u", password: "p", tlsEnabled: true)
        let serializedHTTPS = ProxyLinkSerializer.serialize(https)
        XCTAssertTrue(serializedHTTPS.hasPrefix("https://"))
        let parsedHTTPS = try XCTUnwrap(ProxySubscriptionParser.parseShareLink(serializedHTTPS))
        XCTAssertTrue(parsedHTTPS.tlsEnabled)
        XCTAssertEqual(parsedHTTPS.port, 8443)

        let tuic = ProxyNode(
            name: "TUIC-Node",
            protocolType: .tuic,
            server: "tuic.example.com",
            port: 443,
            password: "pw",
            uuid: "11111111-1111-1111-1111-111111111111",
            tlsEnabled: true,
            serverName: "tuic.example.com",
            congestionControl: "bbr",
            udpRelayMode: "quic"
        )
        let parsedTUIC = try XCTUnwrap(ProxySubscriptionParser.parseShareLink(ProxyLinkSerializer.serialize(tuic)))
        XCTAssertEqual(parsedTUIC.protocolType, .tuic)
        XCTAssertEqual(parsedTUIC.uuid, tuic.uuid)
        XCTAssertEqual(parsedTUIC.password, tuic.password)
        XCTAssertEqual(parsedTUIC.udpRelayMode, "quic")
    }

    func testDirectModeRequiresSingBoxAndBypassRulesEmitDNSAndRouteRules() throws {
        XCTAssertTrue(SpaceProxyBinding.direct(bypassSystemProxy: false).requiresSingBox)
        XCTAssertTrue(SpaceProxyBinding.direct(bypassSystemProxy: true).requiresSingBox)
        XCTAssertFalse(SpaceProxyBinding.system.requiresSingBox)

        let directData = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 16000,
            binding: .direct(bypassSystemProxy: false),
            savedProxies: [],
            physicalInterface: nil
        )
        let directJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: directData) as? [String: Any])
        XCTAssertEqual((directJSON["route"] as? [String: Any])?["final"] as? String, "direct")
        let directDNS = try XCTUnwrap(directJSON["dns"] as? [String: Any])
        XCTAssertEqual(directDNS["final"] as? String, "local-dns")
        let directDNSServers = try XCTUnwrap(directDNS["servers"] as? [[String: Any]])
        XCTAssertFalse(directDNSServers.contains { ($0["tag"] as? String) == "remote-dns" })

        let customNode = ProxyNode(
            name: "MyS5",
            protocolType: .socks5,
            server: "203.0.113.5",
            port: 1080,
            udpOverTCP: true
        )
        let configData = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 16001,
            binding: .customNode(customNode.id),
            customNodes: [customNode],
            savedProxies: [],
            physicalInterface: nil,
            bypassLocalNetworks: true,
            bypassRules: ["*.corp.internal", "intranet.example", "192.168.50.0/24"]
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: configData) as? [String: Any])
        let outbounds = try XCTUnwrap(json["outbounds"] as? [[String: Any]])
        let proxyOutbound = try XCTUnwrap(outbounds.first { ($0["tag"] as? String) == "proxy" })
        XCTAssertEqual(proxyOutbound["udp_over_tcp"] as? Bool, true)

        let routeRules = try XCTUnwrap((json["route"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertTrue(routeRules.contains { ($0["ip_cidr"] as? [String])?.contains("192.168.0.0/16") == true })
        XCTAssertTrue(routeRules.contains { ($0["ip_cidr"] as? [String])?.contains("192.168.50.0/24") == true })
        XCTAssertTrue(routeRules.contains { ($0["domain_suffix"] as? [String])?.contains(".corp.internal") == true })
        XCTAssertTrue(routeRules.contains { ($0["domain"] as? [String])?.contains("intranet.example") == true })

        let excluded = SingBoxConfigBuilder.webKitExcludedDomains(
            bypassLocalNetworks: true,
            bypassRules: ["*.corp.internal", "intranet.example", "192.168.50.0/24"]
        )
        XCTAssertTrue(excluded.contains("*.local"))
        XCTAssertTrue(excluded.contains("*.corp.internal"))
        XCTAssertTrue(excluded.contains("intranet.example"))
        XCTAssertTrue(excluded.contains("*.intranet.example"))
        XCTAssertFalse(excluded.contains("192.168.50.0/24"))
    }

    func testCustomJSONValidationAndErrorClassification() {
        switch SingBoxConfigBuilder.validateCustomOutboundJSON("{\"type\":\"socks\",\"server\":\"127.0.0.1\",\"server_port\":1080}") {
        case .success(let dict):
            XCTAssertEqual(dict["type"] as? String, "socks")
        case .failure(let err):
            XCTFail("Unexpected error: \(err)")
        }

        if case .success = SingBoxConfigBuilder.validateCustomOutboundJSON("{\"server\":\"127.0.0.1\"}") {
            XCTFail("Expected missing type failure")
        }

        XCTAssertTrue(SingBoxManager.latencyProbeURLs.allSatisfy { $0.scheme == "http" && $0.path.contains("generate_204") })

        let batchNode = ProxyNode(name: "TestS5", protocolType: .socks5, server: "127.0.0.1", port: 1080)
        let batch = try? SingBoxConfigBuilder.buildBatchDelayTestConfigData(clashAPIPort: 19090, nodes: [batchNode])
        XCTAssertEqual(batch?.nodeTags.count, 1)
        if let data = batch?.data,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let exp = json["experimental"] as? [String: Any],
           let clashAPI = exp["clash_api"] as? [String: Any]
        {
            XCTAssertEqual(clashAPI["external_controller"] as? String, "127.0.0.1:19090")
        } else {
            XCTFail("Expected experimental.clash_api.external_controller in batch delay test config")
        }

        if case .authFailed = SingBoxManager.classifyError(urlError: nil, httpStatus: 407, stderr: "") {
            // expected
        } else {
            XCTFail("Expected authFailed for HTTP 407")
        }

        if case .tlsHandshakeFailed = SingBoxManager.classifyError(urlError: URLError(.serverCertificateUntrusted), httpStatus: nil, stderr: "") {
            // expected
        } else {
            XCTFail("Expected tlsHandshakeFailed")
        }

        if case .invalidConfig = SingBoxManager.classifyError(urlError: nil, httpStatus: nil, stderr: "FATAL[0000] decode config: unknown outbound type") {
            // expected
        } else {
            XCTFail("Expected invalidConfig")
        }
    }

    func testDecoupledMigrationResetsInactiveLegacySpaceProxy() throws {
        let suiteName = "com.linobrowser.test.migration.\(UUID().uuidString)"
        let testDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let inactiveSpaceID = UUID()
        let activeSpaceID = UUID()
        let node = ProxyNode(name: "Legacy", protocolType: .socks5, server: "1.2.3.4", port: 1080)

        let inactiveEnv = SpaceEnvironmentSettings(isIsolationEnabled: false, proxyBinding: .node(node))
        let activeEnv = SpaceEnvironmentSettings(isIsolationEnabled: true, proxyBinding: .node(node))
        let encoder = JSONEncoder()
        testDefaults.set(try encoder.encode(inactiveEnv), forKey: "settings.container.\(inactiveSpaceID.uuidString).environment")
        testDefaults.set(try encoder.encode(activeEnv), forKey: "settings.container.\(activeSpaceID.uuidString).environment")

        SettingsStore.shared.migrateProxySettingsIfNeeded(userDefaults: testDefaults)

        let decoder = JSONDecoder()
        let migratedInactive = try decoder.decode(
            SpaceEnvironmentSettings.self,
            from: XCTUnwrap(testDefaults.data(forKey: "settings.container.\(inactiveSpaceID.uuidString).environment"))
        )
        let migratedActive = try decoder.decode(
            SpaceEnvironmentSettings.self,
            from: XCTUnwrap(testDefaults.data(forKey: "settings.container.\(activeSpaceID.uuidString).environment"))
        )

        XCTAssertEqual(migratedInactive.proxyBinding, .system)
        XCTAssertEqual(migratedActive.proxyBinding, .node(node))
    }

    func testBrowserEngineProfileSkipsRedundantProxyConfigurationReassignment() {
        let spaceID = UUID()
        let profile = BrowserEngineProfile(identifier: spaceID, isPrivate: true)
        let settings = SpaceEnvironmentSettings(isIsolationEnabled: false, proxyBinding: .system)

        let exp1 = expectation(description: "first apply")
        profile.applyEnvironmentProxyAsync(settings, savedProxies: []) { exp1.fulfill() }
        wait(for: [exp1], timeout: 2)
        let countAfterFirst = profile.proxyConfigurationApplyCount
        XCTAssertEqual(countAfterFirst, 1)

        // Calling applyEnvironmentProxyAsync again with identical proxy state must be a no-op
        // so active connections/streams in the shared WKWebsiteDataStore are never reset.
        let exp2 = expectation(description: "second apply")
        profile.applyEnvironmentProxyAsync(settings, savedProxies: []) { exp2.fulfill() }
        wait(for: [exp2], timeout: 2)
        XCTAssertEqual(profile.proxyConfigurationApplyCount, countAfterFirst)
    }
}
