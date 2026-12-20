@testable import Lino
import WebKit
import XCTest

final class SpaceEnvironmentAndProxyTests: XCTestCase {
    func testAcceptLanguageReissueOnlyForPlainMainFrameGets() {
        let ja = "ja-JP, ja;q=0.9, en-US;q=0.8"
        let current = URL(string: "https://example.com/a")!
        func check(_ url: String, _ type: WKNavigationType = .linkActivated, method: String = "GET", header: String? = nil) -> Bool {
            var req = URLRequest(url: URL(string: url)!)
            req.httpMethod = method
            req.setValue(header, forHTTPHeaderField: "Accept-Language")
            return BrowserPage.needsAcceptLanguageReissue(request: req, navigationType: type, currentURL: current, acceptLanguage: ja)
        }
        XCTAssertTrue(check("https://example.com/b"))
        XCTAssertTrue(check("https://example.com/b", .other))
        XCTAssertTrue(check("https://example.com/b", header: "zh-CN"))
        XCTAssertFalse(check("https://example.com/b", header: ja))
        XCTAssertFalse(check("https://example.com/b", .backForward))
        XCTAssertFalse(check("https://example.com/b", .reload))
        XCTAssertFalse(check("https://example.com/b", .formSubmitted, method: "POST"))
        XCTAssertFalse(check("https://example.com/a#top"))
        XCTAssertTrue(check("https://example.com/b#top"))
        XCTAssertFalse(check("about:blank"))
    }

    func testMacDevicePresetsCountAndUniqueness() {
        XCTAssertEqual(MacDevicePreset.allPresets.count, 34)
        let uniqueIds = Set(MacDevicePreset.allPresets.map(\.id))
        XCTAssertEqual(uniqueIds.count, 34)

        let id1 = UUID()
        let presetA = MacDevicePreset.defaultPreset(for: id1)
        let presetB = MacDevicePreset.defaultPreset(for: id1)
        XCTAssertEqual(presetA.id, presetB.id)
    }

    func testShareLinkParsing() {
        let vless = "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=reality&sni=cdn.example.com&fp=chrome&pbk=pubKey123&sid=ab12&type=tcp#US-Reality"
        let parsedVLESS = ProxySubscriptionParser.parseShareLink(vless)
        XCTAssertEqual(parsedVLESS?.protocolType, .vless)
        XCTAssertEqual(parsedVLESS?.server, "example.com")
        XCTAssertEqual(parsedVLESS?.port, 443)
        XCTAssertEqual(parsedVLESS?.realityPublicKey, "pubKey123")
        XCTAssertEqual(parsedVLESS?.name, "US-Reality")

        let hy2 = "hysteria2://secret@hy.example.com:8443?sni=hy.example.com&mport=20000-30000#JP-Hy2"
        let parsedHy2 = ProxySubscriptionParser.parseShareLink(hy2)
        XCTAssertEqual(parsedHy2?.protocolType, .hysteria2)
        XCTAssertEqual(parsedHy2?.portsRange, "20000-30000")
        XCTAssertEqual(parsedHy2?.name, "JP-Hy2")
    }

    func testClashYAMLParsingIgnoresRulesAndParsesNodes() {
        let yaml = """
        port: 7890
        proxies:
          - name: "SG-Trojan"
            type: trojan
            server: sg.example.com
            port: 443
            password: pass
            sni: sg.example.com
          - {name: "US-SS", type: ss, server: us.example.com, port: 8388, cipher: aes-256-gcm, password: secret}
        rules:
          - MATCH,DIRECT
        """
        let nodes = ProxySubscriptionParser.parseClashYAML(yaml)
        XCTAssertEqual(nodes.count, 2)
        XCTAssertEqual(nodes[0].protocolType, .trojan)
        XCTAssertEqual(nodes[1].protocolType, .shadowsocks)
        XCTAssertEqual(nodes[1].method, "aes-256-gcm")
    }

    func testSingBoxConfigBuilderTwoHopChainAndFailClosedDirect() throws {
        let preHop = ProxyNode(name: "Pre", protocolType: .socks5, server: "10.0.0.1", port: 1080)
        let primary = ProxyNode(name: "Exit", protocolType: .http, server: "1.2.3.4", port: 8080)
        let saved = SavedProxyProfile(
            name: "Chained",
            primaryNode: primary,
            preHop: .subscriptionNode(preHop)
        )

        let chainData = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 12345,
            binding: .savedProxy(saved.id),
            savedProxies: [saved],
            physicalInterface: nil
        )
        let chainJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: chainData) as? [String: Any])
        let outbounds = try XCTUnwrap(chainJSON["outbounds"] as? [[String: Any]])
        let proxyOutbound = outbounds.first { ($0["tag"] as? String) == "proxy" }
        XCTAssertEqual(proxyOutbound?["detour"] as? String, "pre-hop")

        let dns = try XCTUnwrap(chainJSON["dns"] as? [String: Any])
        let dnsServers = try XCTUnwrap(dns["servers"] as? [[String: Any]])
        XCTAssertEqual(dnsServers.first?["type"] as? String, "https")
        XCTAssertEqual(dnsServers.first?["server"] as? String, "1.1.1.1")
        XCTAssertNil(dnsServers.first?["address"])
        XCTAssertTrue(dnsServers.contains(where: { ($0["tag"] as? String) == "local-dns" && ($0["type"] as? String) == "local" }))
        let chainRoute = try XCTUnwrap(chainJSON["route"] as? [String: Any])
        XCTAssertEqual(chainRoute["default_domain_resolver"] as? String, "local-dns")

        // Direct bypass with nil physical interface must fail closed to "block"
        let blockedData = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 12346,
            binding: .direct(bypassSystemProxy: true),
            savedProxies: [],
            physicalInterface: nil
        )
        let blockedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: blockedData) as? [String: Any])
        let route = try XCTUnwrap(blockedJSON["route"] as? [String: Any])
        XCTAssertEqual(route["final"] as? String, "block")
    }

    func testBrowserEnvironmentScriptBuilder() {
        var settings = SpaceEnvironmentSettings(
            isIsolationEnabled: false,
            devicePresetId: "mbp16-m4max-16c"
        )
        XCTAssertTrue(BrowserEnvironmentScriptBuilder.userScripts(for: settings).isEmpty)

        settings.isIsolationEnabled = true
        settings.timezoneMode = .custom("Asia/Tokyo")
        settings.languageMode = .followTimezone
        let scripts = BrowserEnvironmentScriptBuilder.userScripts(for: settings)
        XCTAssertEqual(scripts.count, 1)
        XCTAssertTrue(scripts[0].source.contains("Asia/Tokyo"))
        XCTAssertTrue(scripts[0].source.contains("ja-JP"))
        XCTAssertTrue(scripts[0].source.contains("Apple M4 Max"))
        XCTAssertTrue(scripts[0].source.contains("CanvasRenderingContext2D"))
        XCTAssertTrue(scripts[0].source.contains("RTCPeerConnection"))
        XCTAssertTrue(scripts[0].source.contains("deviceMemory"))
        XCTAssertTrue(scripts[0].source.contains("createAnswer"))
        // Font isolation must keep the fontFamily setter but must NOT wrap setProperty (destroys JSC ICs).
        XCTAssertTrue(scripts[0].source.contains("set fontFamily"))
        XCTAssertFalse(scripts[0].source.contains("CSSStyleDeclaration.prototype.setProperty ="))
    }

    func testClashYAMLNestedPluginOptsDoesNotOverwriteTopLevelFields() {
        let yaml = """
        proxies:
          - name: "Nested-SS"
            type: ss
            server: ss.example.com
            port: 443
            cipher: aes-256-gcm
            password: real-password
            plugin: obfs
            plugin-opts:
              mode: tls
              type: bogus-nested-type
              password: bogus-nested-password
        """
        let nodes = ProxySubscriptionParser.parseClashYAML(yaml)
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes[0].protocolType, .shadowsocks)
        XCTAssertEqual(nodes[0].password, "real-password")
    }

    func testFingerprintingProfileUsesWebKitWebGLAndAppleVendor() {
        let script = BrowserPrivacyService.fingerprintingProtectionScriptSource()
        XCTAssertTrue(script.contains("WebKit WebGL"))
        XCTAssertTrue(script.contains("Apple Computer, Inc."))
        XCTAssertFalse(script.contains("OpenGL ES 2.0 Chromium"))
    }

    func testSingBoxRestartsWhenSavedProxyConfigChanges() throws {
        guard SingBoxManager.shared.binaryURL != nil else {
            throw XCTSkip("sing-box binary not bundled in test host")
        }
        let spaceId = UUID()
        defer { SingBoxManager.shared.stopInstance(for: spaceId) }

        let profileId = UUID()
        let node1 = ProxyNode(name: "N1", protocolType: .socks5, server: "127.0.0.1", port: 19001)
        let profile1 = SavedProxyProfile(id: profileId, name: "P1", primaryNode: node1)
        let binding: SpaceProxyBinding = .savedProxy(profileId)

        let port1 = SingBoxManager.shared.ensureProxyPort(for: spaceId, binding: binding, savedProxies: [profile1])
        XCTAssertNotNil(port1)
        XCTAssertEqual(
            SingBoxManager.shared.runningPortIfMatching(for: spaceId, binding: binding, savedProxies: [profile1]),
            port1
        )

        // Mutate the SavedProxyProfile referenced by the SAME binding UUID -> must detect config drift!
        let node2 = ProxyNode(name: "N1", protocolType: .socks5, server: "127.0.0.1", port: 19002)
        let profile2 = SavedProxyProfile(id: profileId, name: "P1", primaryNode: node2)
        XCTAssertNil(
            SingBoxManager.shared.runningPortIfMatching(for: spaceId, binding: binding, savedProxies: [profile2])
        )

        let port2 = SingBoxManager.shared.ensureProxyPort(for: spaceId, binding: binding, savedProxies: [profile2])
        XCTAssertNotNil(port2)
        XCTAssertEqual(
            SingBoxManager.shared.runningPortIfMatching(for: spaceId, binding: binding, savedProxies: [profile2]),
            port2
        )
    }

    func testSingBoxConfigUsesMixedInboundAndOmitsDetourForNonProxyRoutes() throws {
        let node = ProxyNode(name: "LA", protocolType: .vless, server: "1.2.3.4", port: 443, uuid: "u", tlsEnabled: true)
        let proxyData = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 15000,
            binding: .node(node),
            savedProxies: [],
            physicalInterface: nil
        )
        let proxyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: proxyData) as? [String: Any])
        let inbounds = try XCTUnwrap(proxyJSON["inbounds"] as? [[String: Any]])
        XCTAssertEqual(inbounds.first?["type"] as? String, "mixed")
        let proxyDNS = try XCTUnwrap((proxyJSON["dns"] as? [String: Any])?["servers"] as? [[String: Any]])
        XCTAssertEqual(proxyDNS.first?["detour"] as? String, "proxy")

        let directData = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 15001,
            binding: .direct(bypassSystemProxy: true),
            savedProxies: [],
            physicalInterface: "en0"
        )
        let directJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: directData) as? [String: Any])
        let directDNS = try XCTUnwrap((directJSON["dns"] as? [String: Any])?["servers"] as? [[String: Any]])
        XCTAssertNil(directDNS.first?["detour"])

        // Proxy routes must keep loopback OAuth callbacks (localhost, *.localhost, 127.0.0.0/8, ::1/128) local.
        let proxyOutbounds = try XCTUnwrap(proxyJSON["outbounds"] as? [[String: Any]])
        XCTAssertTrue(proxyOutbounds.contains(where: { ($0["tag"] as? String) == "direct" && ($0["type"] as? String) == "direct" }))
        let proxyDNSRules = try XCTUnwrap((proxyJSON["dns"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertTrue(proxyDNSRules.contains(where: {
            ($0["server"] as? String) == "local-dns"
                && ($0["domain"] as? [String])?.contains("localhost") == true
                && ($0["domain_suffix"] as? [String])?.contains(".localhost") == true
        }))
        let proxyRouteRules = try XCTUnwrap((proxyJSON["route"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertTrue(proxyRouteRules.contains(where: {
            ($0["outbound"] as? String) == "direct"
                && ($0["ip_cidr"] as? [String])?.contains("127.0.0.0/8") == true
                && ($0["ip_cidr"] as? [String])?.contains("::1/128") == true
        }))
        XCTAssertTrue(proxyRouteRules.contains(where: {
            ($0["outbound"] as? String) == "direct"
                && ($0["domain"] as? [String])?.contains("localhost") == true
                && ($0["domain_suffix"] as? [String])?.contains(".localhost") == true
        }))

        // Fail-closed routes must not add a direct loopback bypass.
        let failClosedData = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 15002,
            binding: .direct(bypassSystemProxy: true),
            savedProxies: [],
            physicalInterface: nil
        )
        let failClosedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: failClosedData) as? [String: Any])
        XCTAssertNil((failClosedJSON["route"] as? [String: Any])?["rules"])
    }

    func testConnectionProbeParserSupportsAllFallbackEndpointsAndRejectsRateLimits() throws {
        // ipwho.is rate-limited response must return nil so fallback endpoints run
        let rateLimited = Data(#"{"ip":"1.2.3.4","success":false,"message":"You've hit the monthly limit"}"#.utf8)
        XCTAssertNil(SingBoxManager.parseConnectionTestResponse(endpoint: .ipWhoIs, data: rateLimited, latencyMs: 120))

        // ipwho.is valid response
        let ipWhoOK = Data(#"{"ip":"38.60.92.197","success":true,"country_code":"US","timezone":{"id":"America/Los_Angeles"}}"#.utf8)
        let r1 = SingBoxManager.parseConnectionTestResponse(endpoint: .ipWhoIs, data: ipWhoOK, latencyMs: 210)
        XCTAssertEqual(r1?.exitIP, "38.60.92.197")
        XCTAssertEqual(r1?.countryCode, "US")
        XCTAssertEqual(r1?.timezone, "America/Los_Angeles")
        XCTAssertEqual(r1?.latencyMs, 210)

        // ipinfo.io fallback
        let ipInfoOK = Data(#"{"ip":"38.60.92.197","country":"US","timezone":"America/Los_Angeles"}"#.utf8)
        let r2 = SingBoxManager.parseConnectionTestResponse(endpoint: .ipInfo, data: ipInfoOK, latencyMs: 180)
        XCTAssertEqual(r2?.exitIP, "38.60.92.197")
        XCTAssertEqual(r2?.countryCode, "US")
        XCTAssertEqual(r2?.timezone, "America/Los_Angeles")

        // api.ip.sb fallback
        let ipSBOK = Data(#"{"ip":"38.60.92.197","country_code":"US","timezone":"America/Los_Angeles"}"#.utf8)
        let r3 = SingBoxManager.parseConnectionTestResponse(endpoint: .ipSB, data: ipSBOK, latencyMs: 190)
        XCTAssertEqual(r3?.exitIP, "38.60.92.197")
        XCTAssertEqual(r3?.countryCode, "US")
        XCTAssertEqual(r3?.timezone, "America/Los_Angeles")

        // Cloudflare trace fallback
        let cfTrace = Data("fl=447f187\nip=38.60.92.197\nloc=US\ntls=TLSv1.3\n".utf8)
        let r4 = SingBoxManager.parseConnectionTestResponse(endpoint: .cloudflareTrace, data: cfTrace, latencyMs: 95)
        XCTAssertEqual(r4?.exitIP, "38.60.92.197")
        XCTAssertEqual(r4?.countryCode, "US")
        XCTAssertNil(r4?.timezone)
    }

    func testEnvironmentApplyActionProxySwitchDependsOnIsolationState() {
        let laNode = ProxyNode(name: "LA", protocolType: .vless, server: "1.2.3.4", port: 443)
        let osakaNode = ProxyNode(name: "Osaka", protocolType: .vless, server: "5.6.7.8", port: 443)

        // 1. Isolation OFF + switch proxy -> switch directly without reloading tabs
        let prevOff = SpaceEnvironmentSettings(isIsolationEnabled: false, proxyBinding: .node(laNode))
        let nextOff = SpaceEnvironmentSettings(isIsolationEnabled: false, proxyBinding: .node(osakaNode))
        XCTAssertEqual(
            SettingsStore.environmentApplyAction(from: prevOff, to: nextOff),
            .applyWithoutReload
        )

        // 2. Isolation ON + switch proxy (.followProxy, unresolved tz) -> resolve timezone then reload
        let prevOn = SpaceEnvironmentSettings(
            isIsolationEnabled: true,
            timezoneMode: .followProxy,
            languageMode: .followTimezone,
            proxyBinding: .node(laNode),
            resolvedProxyTimezone: "America/Los_Angeles",
            resolvedProxyCountryCode: "US"
        )
        let nextOnUnresolved = SpaceEnvironmentSettings(
            isIsolationEnabled: true,
            timezoneMode: .followProxy,
            languageMode: .followTimezone,
            proxyBinding: .node(osakaNode),
            resolvedProxyTimezone: nil,
            resolvedProxyCountryCode: nil
        )
        XCTAssertEqual(
            SettingsStore.environmentApplyAction(from: prevOn, to: nextOnUnresolved),
            .applyAndResolveTimezoneThenReloadTabs
        )

        // 3. Isolation ON + switch to system proxy (.followProxy, unresolved tz) -> resolve timezone then reload
        let nextOnSystem = SpaceEnvironmentSettings(
            isIsolationEnabled: true,
            timezoneMode: .followProxy,
            languageMode: .followTimezone,
            proxyBinding: .system,
            resolvedProxyTimezone: nil,
            resolvedProxyCountryCode: nil
        )
        XCTAssertEqual(
            SettingsStore.environmentApplyAction(from: prevOn, to: nextOnSystem),
            .applyAndResolveTimezoneThenReloadTabs
        )

        // 4. Isolation ON + switch proxy (.followProxy, already resolved in Edit modal) -> reload immediately
        var nextOnResolved = nextOnUnresolved
        nextOnResolved.resolvedProxyTimezone = "Asia/Tokyo"
        nextOnResolved.resolvedProxyCountryCode = "JP"
        XCTAssertEqual(
            SettingsStore.environmentApplyAction(from: prevOn, to: nextOnResolved),
            .applyAndReloadTabs
        )

        // 5. Isolation ON + switch proxy (custom timezone mode) -> reload immediately
        var prevCustom = prevOn
        prevCustom.timezoneMode = .custom("Asia/Tokyo")
        var nextCustom = nextOnUnresolved
        nextCustom.timezoneMode = .custom("Asia/Tokyo")
        XCTAssertEqual(
            SettingsStore.environmentApplyAction(from: prevCustom, to: nextCustom),
            .applyAndReloadTabs
        )

        // 6. Turning isolation OFF -> reload tabs to clear injected scripts
        var turnedOff = prevOn
        turnedOff.isIsolationEnabled = false
        XCTAssertEqual(
            SettingsStore.environmentApplyAction(from: prevOn, to: turnedOff),
            .applyAndReloadTabs
        )

        // 7. Identical settings (e.g. rename only) -> no-op
        XCTAssertEqual(
            SettingsStore.environmentApplyAction(from: prevOn, to: prevOn),
            .none
        )
    }
}
