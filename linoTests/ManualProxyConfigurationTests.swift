@testable import Lino
import XCTest

final class ManualProxyConfigurationTests: XCTestCase {
    func testDefaultConfigurationRequiresServer() {
        XCTAssertThrowsError(try ManualProxyConfiguration().makeNode()) {
            XCTAssertEqual($0 as? ManualProxyConfiguration.ValidationError, .invalidServer)
        }
    }

    func testParsesUnauthenticatedLinkWithDefaultPort() throws {
        let node = try ManualProxyConfiguration.parse(link: "socks5://proxy.example.com").makeNode()
        XCTAssertEqual(node.protocolType, .socks5)
        XCTAssertEqual(node.server, "proxy.example.com")
        XCTAssertEqual(node.port, 1080)
        XCTAssertNil(node.username)
        XCTAssertNil(node.password)
        XCTAssertEqual(node.name, "proxy.example.com:1080")
    }

    func testParsesSocksAliasAndOuterWhitespace() throws {
        let node = try ManualProxyConfiguration.parse(link: "  SOCKS://127.0.0.1:9050  ").makeNode()
        XCTAssertEqual(node.server, "127.0.0.1")
        XCTAssertEqual(node.port, 9050)
    }

    func testCredentialsAreDecodedExactlyOnce() throws {
        let node = try ManualProxyConfiguration.parse(link: "socks5://a%2540b:p%253Ass@proxy.example:1080").makeNode()
        XCTAssertEqual(node.username, "a%40b")
        XCTAssertEqual(node.password, "p%3Ass")
        XCTAssertFalse(node.name.contains("a%40b"))
        XCTAssertFalse(node.name.contains("p%3Ass"))
    }

    func testSpecialCharactersAndFragmentAreDecoded() throws {
        let node = try ManualProxyConfiguration.parse(link: "socks5://user%40name:p%3Aa%2Fs%23%25%20@proxy.example:1080#My%20Proxy").makeNode()
        XCTAssertEqual(node.username, "user@name")
        XCTAssertEqual(node.password, "p:a/s#% ")
        XCTAssertEqual(node.name, "My Proxy")
    }

    func testManualCredentialsRetainWhitespace() throws {
        var configuration = ManualProxyConfiguration()
        configuration.server = "  proxy.example  "
        configuration.port = " 1080 "
        configuration.username = " user "
        configuration.password = " pass "
        let node = try configuration.makeNode()
        XCTAssertEqual(node.server, "proxy.example")
        XCTAssertEqual(node.username, " user ")
        XCTAssertEqual(node.password, " pass ")
    }

    func testUsernameWithoutPasswordIsSupported() throws {
        let node = try ManualProxyConfiguration.parse(link: "socks5://user@proxy.example").makeNode()
        XCTAssertEqual(node.username, "user")
        XCTAssertNil(node.password)
    }

    func testPasswordRequiresUsername() {
        var configuration = ManualProxyConfiguration()
        configuration.server = "proxy.example"
        configuration.password = "test-password"
        XCTAssertThrowsError(try configuration.makeNode()) {
            XCTAssertEqual($0 as? ManualProxyConfiguration.ValidationError, .missingUsername)
        }
        XCTAssertThrowsError(try ManualProxyConfiguration.parse(link: "socks5://:test-password@proxy.example"))
    }

    func testCredentialLimitsUseUTF8Bytes() throws {
        var configuration = ManualProxyConfiguration()
        configuration.server = "proxy.example"
        configuration.username = String(repeating: "u", count: 255)
        configuration.password = String(repeating: "p", count: 255)
        XCTAssertNoThrow(try configuration.makeNode())
        configuration.username += "u"
        XCTAssertThrowsError(try configuration.makeNode()) {
            XCTAssertEqual($0 as? ManualProxyConfiguration.ValidationError, .credentialsTooLong)
        }
        configuration.username = "user"
        configuration.password = String(repeating: "密", count: 86)
        XCTAssertThrowsError(try configuration.makeNode())
    }

    func testIPv6LinkNormalizesBrackets() throws {
        let node = try ManualProxyConfiguration.parse(link: "socks5://[2001:db8::1]:1081").makeNode()
        XCTAssertEqual(node.server, "2001:db8::1")
        XCTAssertEqual(node.name, "[2001:db8::1]:1081")
        XCTAssertEqual(node.port, 1081)
    }

    func testManualIPv6FormsAndMappedAddress() throws {
        for host in ["::1", "[::1]", "2001:db8:0:0:0:0:0:1", "::ffff:192.0.2.1"] {
            var configuration = ManualProxyConfiguration()
            configuration.server = host
            let node = try configuration.makeNode()
            XCTAssertFalse(node.server.contains("["))
            XCTAssertEqual(node.port, 1080)
        }
    }

    func testInvalidServersAreRejected() {
        for host in ["", " ", "proxy host", "https://proxy.example", "user@proxy.example", "proxy.example:1080", "256.1.1.1", "127.1", "-bad.example", "bad..example", "[blah:blah]", ":::1", "1:2:3:4:5:6:7:", "1::2::3", "1:2:3:4:5:6:7:8:9", "192.0.2.1::", "1:2:3:4:5:192.0.2.1::"] {
            var configuration = ManualProxyConfiguration()
            configuration.server = host
            XCTAssertThrowsError(try configuration.makeNode(), "Invalid server accepted")
        }
    }

    func testInternationalizedHostname() throws {
        let node = try ManualProxyConfiguration.parse(link: "socks5://bücher.example:1080").makeNode()
        XCTAssertEqual(node.server, "xn--bcher-kva.example")
    }

    func testBoundaryPortsAreAccepted() throws {
        for port in ["1", "65535"] {
            var configuration = ManualProxyConfiguration()
            configuration.server = "localhost"
            configuration.port = port
            XCTAssertEqual(try configuration.makeNode().port, Int(port))
        }
    }

    func testInvalidPortsNeverFallBackToDefault() {
        for port in ["", "0", "65536", "-1", "+1080", "1.0", "abc", "999999999999999999999999999999"] {
            var configuration = ManualProxyConfiguration()
            configuration.server = "proxy.example"
            configuration.port = port
            XCTAssertThrowsError(try configuration.makeNode(), "Invalid manual port accepted")
            XCTAssertThrowsError(try ManualProxyConfiguration.parse(link: "socks5://proxy.example:\(port)"), "Invalid link port accepted")
        }
    }

    func testPathsQueriesWrongSchemesAndMalformedLinksAreRejected() {
        for link in ["ftp://proxy.example:1080", "socks4://proxy.example", "socks5://", "socks5:///", "socks5://proxy.example/path", "socks5://proxy.example/", "socks5://proxy.example?udp=true", "socks5://proxy.example?", "socks5://user%GG@proxy.example", "socks5://2001:db8::1:1080"] {
            XCTAssertThrowsError(try ManualProxyConfiguration.parse(link: link), "Invalid link accepted")
        }
    }

    func testReeditingPreservesConfigurationAndNodeIdentity() throws {
        let initial = try ManualProxyConfiguration.parse(link: "socks5://user:pass@proxy.example:1080#Work").makeNode()
        var edited = ManualProxyConfiguration(node: initial)
        edited.port = "1081"
        let updated = try edited.makeNode()
        XCTAssertEqual(updated.id, initial.id)
        XCTAssertEqual(updated.name, initial.name)
        XCTAssertEqual(updated.username, initial.username)
        XCTAssertEqual(updated.password, initial.password)
        XCTAssertEqual(updated.port, 1081)
    }

    func testSpaceBindingCodableRoundTrip() throws {
        let node = try ManualProxyConfiguration.parse(link: "socks5://user:pass@[::1]:1080#Local").makeNode()
        let binding = SpaceProxyBinding.node(node)
        let data = try JSONEncoder().encode(binding)
        XCTAssertEqual(try JSONDecoder().decode(SpaceProxyBinding.self, from: data), binding)
        XCTAssertTrue(binding.requiresSingBox)
    }

    func testSocks5OutboundContainsServerAndCredentials() throws {
        let node = try ManualProxyConfiguration.parse(link: "socks5://user:p%2540ss@[2001:db8::1]:1081").makeNode()
        let data = try SingBoxConfigBuilder.buildConfigData(listenPort: 19999, binding: .node(node), savedProxies: [], physicalInterface: nil)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let outbounds = try XCTUnwrap(json["outbounds"] as? [[String: Any]])
        let outbound = try XCTUnwrap(outbounds.first { $0["tag"] as? String == "proxy" })
        XCTAssertEqual(outbound["type"] as? String, "socks")
        XCTAssertEqual(outbound["version"] as? String, "5")
        XCTAssertEqual(outbound["server"] as? String, "2001:db8::1")
        XCTAssertEqual(outbound["server_port"] as? Int, 1081)
        XCTAssertEqual(outbound["username"] as? String, "user")
        XCTAssertEqual(outbound["password"] as? String, "p%40ss")
        XCTAssertEqual((json["route"] as? [String: Any])?["final"] as? String, "proxy")
    }

    func testUnauthenticatedOutboundOmitsCredentials() throws {
        let node = try ManualProxyConfiguration.parse(link: "socks5://127.0.0.1").makeNode()
        let outbound = try SingBoxConfigBuilder.buildOutbound(from: node, tag: "proxy", detourTag: nil)
        XCTAssertNil(outbound["username"])
        XCTAssertNil(outbound["password"])
    }

    func testKindDefaultsAndProtocols() throws {
        XCTAssertEqual(ManualProxyConfiguration.Kind.allCases, [.socks5, .http])
        for kind in ManualProxyConfiguration.Kind.allCases {
            var configuration = ManualProxyConfiguration(kind: kind)
            configuration.server = "proxy.example"
            XCTAssertEqual(configuration.port, kind.defaultPort)
            XCTAssertEqual(try configuration.makeNode().protocolType, kind.proxyProtocol)
        }
        XCTAssertEqual(ManualProxyConfiguration(kind: .http).port, "8080")
    }

    func testHTTPAndHTTPSLinksUseSchemeDefaultPorts() throws {
        for (link, port, tlsEnabled) in [
            ("http://proxy.example", 80, false),
            ("https://proxy.example", 443, true),
            ("  HTTPS://proxy.example:8443  ", 8443, true),
            ("http://proxy.example:3128", 3128, false),
        ] {
            let configuration = try ManualProxyConfiguration.parse(link: link)
            let node = try configuration.makeNode()
            XCTAssertEqual(configuration.kind, .http)
            XCTAssertEqual(node.protocolType, .http)
            XCTAssertEqual(node.port, port)
            XCTAssertEqual(node.tlsEnabled, tlsEnabled)
        }
    }

    func testHTTPEmptyAuthenticationIsOmitted() throws {
        for link in ["http://proxy.example", "http://@proxy.example", "https://:@proxy.example"] {
            let node = try ManualProxyConfiguration.parse(link: link).makeNode()
            XCTAssertNil(node.username)
            XCTAssertNil(node.password)
            let outbound = try SingBoxConfigBuilder.buildOutbound(from: node, tag: "proxy", detourTag: nil)
            XCTAssertNil(outbound["username"])
            XCTAssertNil(outbound["password"])
        }
    }

    func testHTTPUsernameWithoutPasswordIsSupported() throws {
        let node = try ManualProxyConfiguration.parse(link: "http://user@proxy.example").makeNode()
        XCTAssertEqual(node.username, "user")
        XCTAssertNil(node.password)
    }

    func testHTTPPasswordRequiresUsername() {
        var configuration = ManualProxyConfiguration(kind: .http)
        configuration.server = "proxy.example"
        configuration.password = "secret"
        XCTAssertThrowsError(try configuration.makeNode()) {
            XCTAssertEqual($0 as? ManualProxyConfiguration.ValidationError, .missingUsername)
        }
        XCTAssertThrowsError(try ManualProxyConfiguration.parse(link: "https://:secret@proxy.example"))
    }

    func testHTTPDoesNotInheritSocksCredentialByteLimit() throws {
        var configuration = ManualProxyConfiguration(kind: .http)
        configuration.server = "proxy.example"
        configuration.username = String(repeating: "u", count: 256)
        configuration.password = String(repeating: "密", count: 256)
        let node = try configuration.makeNode()
        XCTAssertEqual(node.username, configuration.username)
        XCTAssertEqual(node.password, configuration.password)
    }

    func testHTTPRejectsCredentialLineBreaksAndUsernameColons() {
        for (username, password) in [("user\r", "pass"), ("user\n", "pass"), ("user", "p\rass"), ("user", "p\nass"), ("user:name", "pass"), ("user:\u{0301}name", "pass"), ("user\r\n", "pass"), ("user", "pass\r\n")] {
            var configuration = ManualProxyConfiguration(kind: .http)
            configuration.server = "proxy.example"
            configuration.username = username
            configuration.password = password
            XCTAssertThrowsError(try configuration.makeNode()) {
                XCTAssertEqual($0 as? ManualProxyConfiguration.ValidationError, .invalidCredentials)
            }
        }
        for userInfo in ["user%0D:pass", "user%0A:pass", "user:pass%0D", "user:pass%0A", "user%3Aname:pass", "user%3A%CC%81name:pass", "user%0D%0A:pass", "user:pass%0D%0A"] {
            XCTAssertThrowsError(try ManualProxyConfiguration.parse(link: "http://\(userInfo)@proxy.example"))
        }
    }

    func testHTTPPasswordAllowsColonsAndDecodesOnlyOnce() throws {
        let node = try ManualProxyConfiguration.parse(link: "https://a%2540b:p%3Aa%2Fs%23%25%20@proxy.example#Work%20Proxy").makeNode()
        XCTAssertEqual(node.username, "a%40b")
        XCTAssertEqual(node.password, "p:a/s#% ")
        XCTAssertEqual(node.name, "Work Proxy")
    }

    func testHTTPManualCredentialsRetainWhitespace() throws {
        var configuration = ManualProxyConfiguration(kind: .http)
        configuration.server = " proxy.example "
        configuration.username = " user "
        configuration.password = " pass "
        let node = try configuration.makeNode()
        XCTAssertEqual(node.server, "proxy.example")
        XCTAssertEqual(node.username, " user ")
        XCTAssertEqual(node.password, " pass ")
    }

    func testHTTPHostsAndPortsUseTheSameValidation() throws {
        for scheme in ["http", "https"] {
            let node = try ManualProxyConfiguration.parse(link: "\(scheme)://[2001:db8::1]").makeNode()
            XCTAssertEqual(node.server, "2001:db8::1")
            XCTAssertEqual(try ManualProxyConfiguration.parse(link: "\(scheme)://bücher.example").makeNode().server, "xn--bcher-kva.example")
            for port in ["1", "65535"] {
                XCTAssertEqual(try ManualProxyConfiguration.parse(link: "\(scheme)://proxy.example:\(port)").makeNode().port, Int(port))
            }
            for port in ["", "0", "65536", "-1", "+80", "1.0", "abc", "999999999999999999999999999999"] {
                XCTAssertThrowsError(try ManualProxyConfiguration.parse(link: "\(scheme)://proxy.example:\(port)"))
            }
            for suffix in ["/", "/path", "?", "?udp=true"] {
                XCTAssertThrowsError(try ManualProxyConfiguration.parse(link: "\(scheme)://proxy.example\(suffix)"))
            }
        }
    }

    func testHTTPMalformedEscapesAndHostsAreRejected() {
        for link in ["http://", "https:///", "http://user%GG@proxy.example", "https://proxy%GG.example", "http://256.1.1.1", "http://bad..example", "https://2001:db8::1:443"] {
            XCTAssertThrowsError(try ManualProxyConfiguration.parse(link: link))
        }
    }

    func testReeditingPreservesHTTPIdentityAndExtendedFields() throws {
        let original = ProxyNode(
            name: "Custom HTTPS", protocolType: .http, server: "proxy.example", port: 8443,
            username: "user", password: "pass", tlsEnabled: true, serverName: "sni.example",
            allowInsecure: true, alpn: ["http/1.1"], fingerprint: "chrome", lastLatencyMs: 42
        )
        var edited = ManualProxyConfiguration(node: original)
        XCTAssertEqual(edited.kind, .http)
        XCTAssertTrue(edited.tlsEnabled)
        XCTAssertEqual(try edited.makeNode(), original)
        edited.port = "9443"
        var expected = original
        expected.port = 9443
        XCTAssertEqual(try edited.makeNode(), expected)
        let separateID = UUID()
        XCTAssertEqual(try edited.makeNode(id: separateID).id, separateID)
    }

    func testSocksNeverEnablesTLS() throws {
        var configuration = ManualProxyConfiguration()
        configuration.server = "proxy.example"
        configuration.tlsEnabled = true
        let node = try configuration.makeNode()
        XCTAssertFalse(node.tlsEnabled)
        let outbound = try SingBoxConfigBuilder.buildOutbound(from: node, tag: "proxy", detourTag: nil)
        XCTAssertNil(outbound["tls"])
    }

    func testHTTPAndHTTPSOutboundMatchesProductionConfig() throws {
        for (scheme, tlsEnabled) in [("http", false), ("https", true)] {
            let node = try ManualProxyConfiguration.parse(link: "\(scheme)://user:p%3Ass@[2001:db8::1]:8443").makeNode()
            let data = try SingBoxConfigBuilder.buildConfigData(listenPort: 19999, binding: .node(node), savedProxies: [], physicalInterface: nil)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let outbounds = try XCTUnwrap(json["outbounds"] as? [[String: Any]])
            let outbound = try XCTUnwrap(outbounds.first { $0["tag"] as? String == "proxy" })
            XCTAssertEqual(outbound["type"] as? String, "http")
            XCTAssertEqual(outbound["server"] as? String, "2001:db8::1")
            XCTAssertEqual(outbound["server_port"] as? Int, 8443)
            XCTAssertEqual(outbound["username"] as? String, "user")
            XCTAssertEqual(outbound["password"] as? String, "p:ss")
            if tlsEnabled {
                XCTAssertEqual((outbound["tls"] as? [String: Any])?["enabled"] as? Bool, true)
            } else {
                XCTAssertNil(outbound["tls"])
            }
            XCTAssertEqual((json["route"] as? [String: Any])?["final"] as? String, "proxy")
        }
    }

    func testHTTPSPreservedTLSSettingsReachTheOutbound() throws {
        let original = ProxyNode(name: "HTTPS", protocolType: .http, server: "proxy.example", port: 443, tlsEnabled: true, serverName: "sni.example", allowInsecure: true, alpn: ["http/1.1"])
        let node = try ManualProxyConfiguration(node: original).makeNode()
        let outbound = try SingBoxConfigBuilder.buildOutbound(from: node, tag: "proxy", detourTag: nil)
        let tls = try XCTUnwrap(outbound["tls"] as? [String: Any])
        XCTAssertEqual(tls["server_name"] as? String, "sni.example")
        XCTAssertEqual(tls["insecure"] as? Bool, true)
        XCTAssertEqual(tls["alpn"] as? [String], ["http/1.1"])
    }

    func testHTTPAndHTTPSBindingCodableRoundTrip() throws {
        for scheme in ["http", "https"] {
            let node = try ManualProxyConfiguration.parse(link: "\(scheme)://user:pass@[::1]#Local").makeNode()
            let binding = SpaceProxyBinding.node(node)
            XCTAssertEqual(try JSONDecoder().decode(SpaceProxyBinding.self, from: JSONEncoder().encode(binding)), binding)
            XCTAssertTrue(binding.requiresSingBox)
        }
    }
}
