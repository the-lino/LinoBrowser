@testable import Lino
import JavaScriptCore
import Network
import WebKit
import XCTest

final class SpaceEnvironmentAndProxyTests: XCTestCase {
    func testAcceptLanguageReissueOnlyForPlainMainFrameGets() {
        let ja = "ja-JP,ja;q=0.9,en-US;q=0.8"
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
        XCTAssertFalse(check("https://example.com/b", .reload, header: ja))
        XCTAssertFalse(check("https://example.com/b", .reload, method: "POST"))
        XCTAssertFalse(check("https://example.com/b", .formSubmitted))
        XCTAssertFalse(check("https://example.com/b", .formSubmitted, method: "POST"))
        XCTAssertFalse(check("https://example.com/b", .formResubmitted))
        XCTAssertFalse(check("https://example.com/a", .other))
        XCTAssertFalse(check("https://example.com/a#top"))
        XCTAssertTrue(check("https://example.com/b#top"))
        XCTAssertFalse(check("https://example.com/cdn-cgi/challenge-platform/h/b/orchestrate", .other))
        XCTAssertFalse(check("https://example.com/b?__cf_chl_tk=abc123", .other))
        XCTAssertFalse(check("https://example.com/b?cf_chl_rt_tk=abc123", .other))
        // Post-challenge redirect back from a __cf_chl URL to the clean target URL must also not be canceled.
        var postChlReq = URLRequest(url: URL(string: "https://example.com/b")!)
        postChlReq.httpMethod = "GET"
        XCTAssertFalse(BrowserPage.needsAcceptLanguageReissue(
            request: postChlReq,
            navigationType: .other,
            currentURL: URL(string: "https://example.com/b?__cf_chl_rt_tk=xyz")!,
            acceptLanguage: ja
        ))
        // Custom /challenge routes (e.g. linux.do/challenge) and POST->302->GET redirects must never be canceled.
        XCTAssertFalse(check("https://linux.do/challenge", .other))
        XCTAssertFalse(BrowserPage.needsAcceptLanguageReissue(
            request: postChlReq,
            navigationType: .other,
            currentURL: URL(string: "https://linux.do/challenge")!,
            acceptLanguage: ja
        ))
        XCTAssertFalse(BrowserPage.needsAcceptLanguageReissue(
            request: postChlReq,
            navigationType: .other,
            currentURL: current,
            acceptLanguage: ja,
            isPostOrChallengeRedirect: true
        ))
        // Popups and server redirects must never cancel-and-reissue (webView.load severs window.opener).
        XCTAssertFalse(BrowserPage.needsAcceptLanguageReissue(
            request: postChlReq,
            navigationType: .other,
            currentURL: current,
            acceptLanguage: ja,
            isPopup: true
        ))
        XCTAssertFalse(BrowserPage.needsAcceptLanguageReissue(
            request: postChlReq,
            navigationType: .other,
            currentURL: current,
            acceptLanguage: ja,
            isRedirect: true
        ))
        XCTAssertFalse(check("about:blank"))
    }

    func testMacDevicePresetsCountAndUniqueness() {
        XCTAssertEqual(MacDevicePreset.allPresets.count, 34)
        let uniqueIds = Set(MacDevicePreset.allPresets.map(\.id))
        XCTAssertEqual(uniqueIds.count, 34)
        XCTAssertTrue(MacDevicePreset.allPresets.allSatisfy { $0.webglVendor == "Apple Inc." && $0.webglRenderer == "Apple GPU" })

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
        let scripts = BrowserEnvironmentScriptBuilder.userScripts(for: settings, fingerprintSeed: 0x1234_5678)
        XCTAssertEqual(scripts.count, 1)
        XCTAssertTrue(scripts[0].source.contains("Asia/Tokyo"))
        XCTAssertTrue(scripts[0].source.contains("ja-JP"))
        // Standard Apple Silicon presets rely on Safari's genuine native "Apple GPU" without WebGL JS hooks.
        XCTAssertFalse(scripts[0].source.contains("Apple M4 Max"))
        XCTAssertFalse(scripts[0].source.contains("37446"))
        XCTAssertTrue(scripts[0].source.contains("RTCPeerConnection"))
        XCTAssertTrue(scripts[0].source.contains("iceServers = []"))
        XCTAssertFalse(scripts[0].source.contains("screenWidth"))
        XCTAssertTrue(scripts[0].source.contains("SpeechSynthesis"))
        XCTAssertTrue(scripts[0].source.contains("createAnswer"))
        // Non-Chinese isolated Spaces filter Chinese font probes via font/fontFamily setters (never setProperty).
        XCTAssertTrue(scripts[0].source.contains("fontFamily"))
        XCTAssertFalse(scripts[0].source.contains("setProperty"))
        var zhSettings = settings
        zhSettings.languageMode = .custom(["zh-CN", "zh"])
        XCTAssertFalse(BrowserEnvironmentScriptBuilder.buildScriptSource(for: zhSettings).contains("cnFontRe"))
        XCTAssertTrue(scripts[0].source.contains("ja-JP,ja;q=0.9"))
        XCTAssertTrue(scripts[0].source.contains("const install = (win, realURL, force)"))
        XCTAssertTrue(scripts[0].source.contains("'contentWindow'"))
        XCTAssertTrue(scripts[0].source.contains("['Worker', 'SharedWorker']"))
        // Service Workers must remain natively available (storage is isolated per WKWebsiteDataStore).
        XCTAssertFalse(scripts[0].source.contains("ServiceWorkerContainer"))
        XCTAssertTrue(scripts[0].source.contains("\"fpSeed\":305419896"))

        let otherSeed = BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings, fingerprintSeed: 0x8765_4321)
        XCTAssertNotEqual(scripts[0].source, otherSeed)
    }

    /// Runs the injected script in real JavaScriptCore with minimal window stubs.
    func testEnvironmentScriptRuntimeConsistencyInJSC() throws {
        let zone = "America/Los_Angeles"
        guard TimeZone.current.identifier != zone else { throw XCTSkip("host already in \(zone)") }
        let settings = SpaceEnvironmentSettings(
            isIsolationEnabled: true,
            timezoneMode: .custom(zone),
            languageMode: .custom(["en-US", "en"])
        )
        let source = BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings)
        let ctx = try XCTUnwrap(JSContext())
        var jsError: String?
        ctx.exceptionHandler = { _, value in jsError = value?.toString() }
        ctx.evaluateScript("""
        var window = globalThis; window.top = window; var location = { protocol: 'https:' };
        function Navigator() {}
        Object.defineProperties(Navigator.prototype, Object.getOwnPropertyDescriptors({
            get language() { return 'zh-CN'; }, get languages() { return ['zh-CN']; }
        }));
        var navigator = Object.create(Navigator.prototype);
        var __rtcConfigs = [];
        function RTCPeerConnection(cfg) {
            this._cfg = cfg;
            __rtcConfigs.push(cfg);
        }
        RTCPeerConnection.prototype.setConfiguration = function(cfg) { this._cfg = cfg; __rtcConfigs.push(cfg); };
        RTCPeerConnection.prototype.createOffer = function() {
            return Promise.resolve({
                type: 'offer',
                sdp: 'v=0\\r\\na=candidate:1 1 udp 2122260223 192.168.1.10 54321 typ host\\r\\na=candidate:2 1 udp 1686052607 1.2.3.4 54322 typ srflx\\r\\na=candidate:3 1 udp 41885439 9.9.9.9 54323 typ relay raddr 0.0.0.0 rport 0\\r\\n'
            });
        };
        RTCPeerConnection.prototype.createAnswer = RTCPeerConnection.prototype.createOffer;
        Object.defineProperty(RTCPeerConnection.prototype, 'localDescription', {
            get: function() {
                return {
                    type: 'offer',
                    sdp: 'v=0\\r\\na=candidate:1 1 udp 1 10.0.0.1 5000 typ host\\r\\na=candidate:2 1 udp 2 9.9.9.9 5001 typ relay\\r\\n'
                };
            },
            configurable: true
        });
        Object.defineProperty(RTCPeerConnection.prototype, 'onicecandidate', {
            get: function() { return this._onice || null; },
            set: function(fn) { this._onice = fn; },
            configurable: true
        });
        """)
        ctx.evaluateScript(source)
        XCTAssertNil(jsError)

        func eval(_ js: String) -> JSValue { ctx.evaluateScript(js) }
        XCTAssertEqual(eval("navigator.language").toString(), "en-US")
        XCTAssertEqual(eval("Intl.DateTimeFormat().resolvedOptions().timeZone").toString(), zone)
        XCTAssertEqual(eval("Intl.DateTimeFormat().resolvedOptions().locale").toString(), "en-US")
        // Empty locale array `[]` must also resolve to the spoofed locale rather than host macOS locale.
        XCTAssertEqual(eval("new Intl.DateTimeFormat([]).resolvedOptions().locale").toString(), "en-US")
        XCTAssertEqual(eval("new Intl.NumberFormat([]).resolvedOptions().locale").toString(), "en-US")
        XCTAssertEqual(
            eval("typeof Intl.DurationFormat === 'undefined' ? 'en-US' : new Intl.DurationFormat([]).resolvedOptions().locale").toString(),
            "en-US"
        )
        // WebRTC zero-leak policy clears iceServers (blocks STUN and TURN UDP) and strips all SDP candidates.
        XCTAssertEqual(
            eval("""
            (function() {
                var pc = new RTCPeerConnection({ iceServers: [{ urls: 'turn:turn.example.com' }] });
                var sdp = pc.localDescription.sdp;
                return [
                    Array.isArray(pc._cfg.iceServers) && pc._cfg.iceServers.length === 0,
                    sdp.indexOf('a=candidate:') === -1
                ].join('|');
            })()
            """).toString(),
            "true|true"
        )
        // Historical year-1113 LMT timezone round-trip (CreepJS getTimezoneOffsetHistory precision check).
        XCTAssertEqual(
            eval("""
            (function() {
                var fmt = new Intl.DateTimeFormat('en', {
                    timeZone: 'America/Los_Angeles',
                    year: 'numeric', month: 'numeric', day: 'numeric',
                    hour: 'numeric', minute: 'numeric', second: 'numeric'
                });
                return (+new Date('7/1/1113')) === (+new Date(fmt.format(new Date('7/1/1113'))));
            })()
            """).toBool(),
            true
        )
        // Winter: UTC-8. Local fields, offset and string forms must agree.
        XCTAssertEqual(eval("new Date(Date.UTC(2025, 0, 15, 18, 30)).getHours()").toInt32(), 10)
        XCTAssertEqual(eval("new Date(Date.UTC(2025, 0, 15, 18, 30)).getTimezoneOffset()").toInt32(), 480)
        XCTAssertEqual(eval("new Date(Date.UTC(2025, 6, 15, 18, 30)).getTimezoneOffset()").toInt32(), 420)
        XCTAssertEqual(eval("new Date(Date.UTC(2025, 0, 1, 3)).getDate()").toInt32(), 31)
        XCTAssertTrue(eval("new Date(Date.UTC(2025, 0, 15, 18, 30)).toString()").toString().contains("10:30:00 GMT-0800"))
        XCTAssertEqual(eval("new Date(2025, 0, 15, 10, 30).getTime() === Date.UTC(2025, 0, 15, 18, 30)").toBool(), true)
        XCTAssertEqual(eval("Date.parse('2025/01/15 10:30') === Date.UTC(2025, 0, 15, 18, 30)").toBool(), true)
        XCTAssertEqual(eval("Date.parse('2025-01-15T10:30:00Z') === Date.UTC(2025, 0, 15, 10, 30)").toBool(), true)
        XCTAssertEqual(eval("Date.parse('2025-01-15') === Date.UTC(2025, 0, 15)").toBool(), true)
        // DST spring-forward day: 2025-03-09 03:30 local exists and is UTC-7.
        XCTAssertEqual(eval("new Date(2025, 2, 9, 3, 30).getTime() === Date.UTC(2025, 2, 9, 10, 30)").toBool(), true)
        XCTAssertEqual(eval("(function(){ var d = new Date(Date.UTC(2025, 0, 15, 18, 30)); d.setHours(23); return d.getTime() === Date.UTC(2025, 0, 16, 7, 30); })()").toBool(), true)
        XCTAssertEqual(eval("new Date() instanceof Date && typeof Date() === 'string'").toBool(), true)
        // Patched functions must look native.
        XCTAssertEqual(eval("'prototype' in Date.prototype.getHours").toBool(), false)
        XCTAssertEqual(eval("Date.prototype.getHours.name").toString(), "getHours")
        XCTAssertEqual(eval("String.prototype.localeCompare.length").toInt32(), 1)
        XCTAssertTrue(eval("Date.prototype.getHours.toString()").toString().contains("[native code]"))
        XCTAssertTrue(eval("Function.prototype.toString.call(Date)").toString().contains("[native code]"))
        XCTAssertTrue(eval("Function.prototype.toString.toString()").toString().contains("[native code]"))
        XCTAssertEqual(
            eval("Object.getOwnPropertyDescriptor(Navigator.prototype, 'language').get.name").toString(),
            "get language"
        )
    }

    func testLanguagesFollowExitIPCountryBeforeTimezone() {
        var s = SpaceEnvironmentSettings(
            isIsolationEnabled: true,
            timezoneMode: .custom("America/Los_Angeles"),
            languageMode: .followTimezone
        )
        XCTAssertEqual(s.effectiveLanguages, ["en-US", "en"])
        XCTAssertTrue(s.needsGeoIPResolution)

        s.resolvedProxyCountryCode = "JP"
        XCTAssertEqual(s.effectiveLanguages?.first, "ja-JP")
        XCTAssertEqual(s.acceptLanguageHeader, "ja-JP,ja;q=0.9,en-US;q=0.8,en;q=0.7")
        XCTAssertFalse(s.needsGeoIPResolution)

        s.resolvedProxyCountryCode = nil
        s.timezoneMode = .custom("Asia/Shanghai")
        XCTAssertEqual(s.effectiveLanguages?.first, "zh-CN")

        s.languageMode = .custom(["en-GB"])
        s.resolvedProxyCountryCode = "CN"
        XCTAssertEqual(s.effectiveLanguages, ["en-GB"])

        s.isIsolationEnabled = false
        XCTAssertNil(s.acceptLanguageHeader)
        XCTAssertFalse(s.needsGeoIPResolution)
    }

    /// Real WebKit: main frame, a fresh about:blank iframe and a Worker must all report the spoofed values.
    @MainActor
    func testEnvironmentConsistentAcrossFramesAndWorkersInWebKit() async throws {
        let zone = "America/Los_Angeles"
        guard TimeZone.current.identifier != zone else { throw XCTSkip("host already in \(zone)") }
        let settings = SpaceEnvironmentSettings(
            isIsolationEnabled: true,
            timezoneMode: .custom(zone),
            languageMode: .custom(["en-US", "en"])
        )
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(
            source: BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings, fingerprintSeed: 0x1234_5678),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        let webView = WKWebView(frame: .zero, configuration: config)
        let loaded = expectation(description: "loaded")
        final class NavDelegate: NSObject, WKNavigationDelegate {
            let done: () -> Void
            init(_ done: @escaping () -> Void) { self.done = done }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
        }
        let delegate = NavDelegate { loaded.fulfill() }
        webView.navigationDelegate = delegate
        webView.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://example.test/")!)
        await fulfillment(of: [loaded], timeout: 10)

        let probe = "[navigator.language, Intl.DateTimeFormat().resolvedOptions().timeZone, new Date(Date.UTC(2025, 0, 15, 18, 30)).getHours()].join('|')"
        let expected = "en-US|\(zone)|10"
        let main = try await webView.callAsyncJavaScript("return \(probe);", contentWorld: .page) as? String
        XCTAssertEqual(main, expected)

        let intlEmpty = try await webView.callAsyncJavaScript("""
            const dtf = new Intl.DateTimeFormat([]).resolvedOptions().locale;
            const dur = typeof Intl.DurationFormat === 'function' ? new Intl.DurationFormat([]).resolvedOptions().locale : 'en-US';
            return dtf + '|' + dur;
            """, contentWorld: .page) as? String
        XCTAssertEqual(intlEmpty, "en-US|en-US")

        let frame = try await webView.callAsyncJavaScript("""
            const f = document.createElement('iframe');
            document.body.appendChild(f);
            const w = f.contentWindow;
            const crossRealmToString = w.Function.prototype.toString.call(window.Date).includes('[native code]');

            // CreepJS PHANTOM_DARKNESS check: fresh iframe inserted via DocumentFragment and accessed via self[n].
            const n = self.length;
            const frag = new DocumentFragment();
            const div = document.createElement('div');
            frag.appendChild(div);
            div.innerHTML = '<div><iframe></iframe></div>';
            document.body.appendChild(frag);
            const pw = self[n];
            const phantomToString = pw.Function.prototype.toString.call(window.Function.prototype.toString).includes('[native code]');

            // Illegal invocation brand checks: accessing patched getters on prototypes must throw TypeError.
            let hcIllegalThrows = false;
            try { void Navigator.prototype.hardwareConcurrency; } catch (e) { hcIllegalThrows = e instanceof TypeError; }
            let langIllegalThrows = false;
            try { void Navigator.prototype.language; } catch (e) { langIllegalThrows = e instanceof TypeError; }

            return [
                w.navigator.language,
                w.Intl.DateTimeFormat().resolvedOptions().timeZone,
                new w.Date(Date.UTC(2025, 0, 15, 18, 30)).getHours(),
                crossRealmToString,
                phantomToString,
                hcIllegalThrows,
                langIllegalThrows
            ].join('|');
            """, contentWorld: .page) as? String
        XCTAssertEqual(frame, "\(expected)|true|true|true|true")

        let screenAndMedia = try await webView.callAsyncJavaScript("""
            const mql = window.matchMedia('(color-gamut: p3)');
            let listenerOk = false;
            try {
                const fn = () => {};
                mql.addEventListener('change', fn);
                mql.removeEventListener('change', fn);
                listenerOk = true;
            } catch (_) {}
            const devWMatch = window.matchMedia('(device-width: ' + screen.width + 'px)').matches;
            const voices = (window.speechSynthesis && window.speechSynthesis.getVoices()) || [];
            const enIdx = voices.findIndex((v) => String(v.lang).toLowerCase().replace('_', '-') === 'en-us');
            const zhIdx = voices.findIndex((v) => String(v.lang).toLowerCase().replace('_', '-') === 'zh-cn');
            const voicesOrdered = (enIdx === -1 || zhIdx === -1) ? true : (enIdx < zhIdx);
            return [
                screen.colorDepth,
                screen.pixelDepth,
                screen.availTop + screen.availHeight <= screen.height,
                devWMatch,
                listenerOk,
                voicesOrdered
            ].join('|');
            """, contentWorld: .page) as? String
        XCTAssertEqual(screenAndMedia, "24|24|true|true|true|true")

        let worker = try await webView.callAsyncJavaScript("""
            // Empty MIME type (`new Blob([src])`) + immediate `URL.revokeObjectURL(url)` (Iphey / MDN pattern).
            const url = URL.createObjectURL(new Blob([src]));
            return await new Promise((resolve) => {
                const w = new Worker(url);
                URL.revokeObjectURL(url);
                w.onmessage = (e) => resolve(e.data);
                w.onerror = (e) => resolve('error:' + e.message);
                setTimeout(() => resolve('timeout'), 5000);
            });
            """, arguments: ["src": "postMessage(\(probe));"], in: nil, contentWorld: .page) as? String
        XCTAssertEqual(worker, expected)

        let moduleWorker = try await webView.callAsyncJavaScript("""
            const url = URL.createObjectURL(new Blob([src], { type: 'text/javascript' }));
            return await new Promise((resolve) => {
                const w = new Worker(url, { type: 'module' });
                w.onmessage = (e) => resolve(e.data);
                w.onerror = (e) => resolve('error:' + e.message);
                setTimeout(() => resolve('timeout'), 5000);
            });
            """, arguments: ["src": "postMessage(\(probe));"], in: nil, contentWorld: .page) as? String
        XCTAssertEqual(moduleWorker, expected)

        let shared = try await webView.callAsyncJavaScript("""
            const url = URL.createObjectURL(new Blob([src], { type: 'text/javascript' }));
            return await new Promise((resolve) => {
                const w = new SharedWorker(url);
                w.port.onmessage = (e) => resolve(e.data);
                w.onerror = (e) => resolve('error:' + e.message);
                setTimeout(() => resolve('timeout'), 5000);
            });
            """, arguments: ["src": "onconnect = (e) => e.ports[0].postMessage(\(probe));"], in: nil, contentWorld: .page) as? String
        XCTAssertEqual(shared, expected)

        let rtcCheck = try await webView.callAsyncJavaScript("""
            if (typeof RTCPeerConnection !== 'function') return 'no-rtc';
            const pc = new RTCPeerConnection({ iceServers: [{ urls: 'turn:turn.example.com', username: 'u', credential: 'p' }] });
            const cfg = pc.getConfiguration();
            pc.close();
            return String(cfg.iceServers ? cfg.iceServers.length : -1);
            """, contentWorld: .page) as? String
        XCTAssertTrue(["no-rtc", "0"].contains(rtcCheck ?? ""), "got \(rtcCheck ?? "nil")")

        let swCheck = try await webView.callAsyncJavaScript("""
            if (!navigator.serviceWorker) return 'no-sw';
            return String(navigator.serviceWorker.register).includes('[native code]') ? 'native' : 'patched';
            """, contentWorld: .page) as? String
        XCTAssertTrue(["no-sw", "native"].contains(swCheck ?? ""), "got \(swCheck ?? "nil")")

        let looksNative = try await webView.callAsyncJavaScript(
            "return [String(fetch).includes('[native code]'), 'prototype' in fetch, fetch.name, String(Worker).includes('[native code]')].join('|');",
            contentWorld: .page
        ) as? String
        XCTAssertEqual(looksNative, "true|false|fetch|true")
        XCTAssertNotNil(
            class_getInstanceMethod(WKPreferences.self, NSSelectorFromString("_setShouldAllowUserInstalledFonts:")),
            "native font isolation SPI missing; fonts would silently stop being isolated"
        )
        XCTAssertNotNil(
            class_getInstanceMethod(WKPreferences.self, NSSelectorFromString("_setICECandidateFilteringEnabled:")),
            "native ICE candidate filtering SPI missing"
        )
        XCTAssertNotNil(
            class_getInstanceMethod(WKPreferences.self, NSSelectorFromString("_setDNSPrefetchingEnabled:")),
            "native DNS prefetch SPI missing"
        )
    }

    @MainActor
    func testNativeProcessPoolTimeZoneOverrideAppliesWithoutJavaScript() async throws {
        let zone = "America/Los_Angeles"
        guard TimeZone.current.identifier != zone else { throw XCTSkip("host already in \(zone)") }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.processPool = BrowserEngine.shared.processPool(isPrivate: true, timeZoneOverride: zone)
        let webView = WKWebView(frame: .zero, configuration: config)
        let loaded = expectation(description: "native-tz-loaded")
        final class NavDelegate: NSObject, WKNavigationDelegate {
            let done: () -> Void
            init(_ done: @escaping () -> Void) { self.done = done }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
        }
        let nav = NavDelegate { loaded.fulfill() }
        webView.navigationDelegate = nav
        webView.loadHTMLString("<html><body>ok</body></html>", baseURL: URL(string: "https://example.test/")!)
        await fulfillment(of: [loaded], timeout: 10)

        let actual = try await webView.callAsyncJavaScript(
            "return Intl.DateTimeFormat().resolvedOptions().timeZone + '|' + new Date(Date.UTC(2025, 0, 15, 18, 30)).getTimezoneOffset();",
            contentWorld: .page
        ) as? String
        XCTAssertEqual(actual, "\(zone)|480")
    }

    @MainActor
    func testDeterministicCanvasAndAudioFarblingAcrossSpacesInWebKit() async throws {
        let settings = SpaceEnvironmentSettings(
            isIsolationEnabled: true,
            timezoneMode: .system,
            languageMode: .system
        )

        func makeWebView(seed: UInt32) async -> WKWebView {
            let config = WKWebViewConfiguration()
            config.userContentController.addUserScript(WKUserScript(
                source: BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings, fingerprintSeed: seed),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
            let wv = WKWebView(frame: .zero, configuration: config)
            let loaded = expectation(description: "loaded-\(seed)")
            final class NavDelegate: NSObject, WKNavigationDelegate {
                let done: () -> Void
                init(_ done: @escaping () -> Void) { self.done = done }
                func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
            }
            let nav = NavDelegate { loaded.fulfill() }
            wv.navigationDelegate = nav
            wv.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://example.test/")!)
            await fulfillment(of: [loaded], timeout: 10)
            return wv
        }

        let probeJS = """
            // 1. 1-color solid probe must remain 100% unmodified
            const c1 = document.createElement('canvas'); c1.width = 20; c1.height = 20;
            const ctx1 = c1.getContext('2d');
            ctx1.fillStyle = 'rgb(12, 34, 56)';
            ctx1.fillRect(0, 0, 20, 20);
            const d1 = ctx1.getImageData(0, 0, 20, 20).data;
            let solid1Intact = true;
            for (let i = 0; i < d1.length; i += 4) {
                if (d1[i] !== 12 || d1[i+1] !== 34 || d1[i+2] !== 56 || d1[i+3] !== 255) { solid1Intact = false; break; }
            }

            // 2. 2-color solid-box probe must remain 100% unmodified
            const c2 = document.createElement('canvas'); c2.width = 20; c2.height = 20;
            const ctx2 = c2.getContext('2d');
            ctx2.fillStyle = 'rgb(100, 110, 120)'; ctx2.fillRect(0, 0, 20, 20);
            ctx2.fillStyle = 'rgb(200, 50, 40)'; ctx2.fillRect(4, 4, 12, 12);
            const d2 = ctx2.getImageData(0, 0, 20, 20).data;
            let solid2Intact = true;
            for (let y = 0; y < 20 && solid2Intact; y++) {
                for (let x = 0; x < 20; x++) {
                    const idx = (y * 20 + x) * 4;
                    const inside = x >= 4 && x < 16 && y >= 4 && y < 16;
                    const er = inside ? 200 : 100, eg = inside ? 50 : 110, eb = inside ? 40 : 120;
                    if (d2[idx] !== er || d2[idx+1] !== eg || d2[idx+2] !== eb || d2[idx+3] !== 255) { solid2Intact = false; break; }
                }
            }

            // 3. Multi-color complex canvas: repeatable, sub-rect consistent, and seed-dependent
            const c3 = document.createElement('canvas'); c3.width = 200; c3.height = 60;
            const ctx3 = c3.getContext('2d');
            const grad = ctx3.createLinearGradient(0, 0, 200, 60);
            grad.addColorStop(0, '#ff3366');
            grad.addColorStop(0.5, '#33aa55');
            grad.addColorStop(1, '#2244cc');
            ctx3.fillStyle = grad;
            ctx3.fillRect(0, 0, 200, 60);
            ctx3.fillStyle = '#ffffff';
            ctx3.font = '18px sans-serif';
            ctx3.fillText('Lino Space FP 123', 12, 36);

            const url1 = c3.toDataURL();
            const url2 = c3.toDataURL();
            const full = ctx3.getImageData(0, 0, 200, 60).data;
            const sub = ctx3.getImageData(10, 10, 80, 40).data;
            let subRectMatches = true;
            for (let y = 0; y < 40 && subRectMatches; y++) {
                for (let x = 0; x < 80; x++) {
                    const fi = ((y + 10) * 200 + (x + 10)) * 4;
                    const si = (y * 80 + x) * 4;
                    if (full[fi] !== sub[si] || full[fi+1] !== sub[si+1] || full[fi+2] !== sub[si+2] || full[fi+3] !== sub[si+3]) {
                        subRectMatches = false; break;
                    }
                }
            }

            // 4. OfflineAudioContext idempotent farbling
            async function renderAudioHash() {
                const oac = new OfflineAudioContext(1, 2048, 44100);
                const osc = oac.createOscillator();
                osc.type = 'triangle';
                osc.frequency.value = 440;
                osc.connect(oac.destination);
                osc.start(0);
                const buf = await oac.startRendering();
                const chA = buf.getChannelData(0);
                const chB = buf.getChannelData(0);
                let sumA = 0, sumB = 0;
                for (let i = 0; i < chA.length; i++) { sumA += chA[i]; sumB += chB[i]; }
                return { sumA: sumA.toFixed(10), identicalReads: sumA === sumB };
            }
            const audio1 = await renderAudioHash();
            const audio2 = await renderAudioHash();

            return JSON.stringify({
                solid1Intact,
                solid2Intact,
                urlRepeatable: url1 === url2,
                subRectMatches,
                canvasDataURL: url1,
                audioIdempotent: audio1.identicalReads && audio1.sumA === audio2.sumA,
                audioSum: audio1.sumA
            });
            """

        let wvA = await makeWebView(seed: 0x1111_2222)
        let wvB = await makeWebView(seed: 0x3333_4444)

        let maybeRawA = try await wvA.callAsyncJavaScript(probeJS, contentWorld: .page) as? String
        let maybeRawB = try await wvB.callAsyncJavaScript(probeJS, contentWorld: .page) as? String
        let rawA = try XCTUnwrap(maybeRawA)
        let rawB = try XCTUnwrap(maybeRawB)
        let resA = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(rawA.utf8)) as? [String: Any])
        let resB = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(rawB.utf8)) as? [String: Any])

        XCTAssertEqual(resA["solid1Intact"] as? Bool, true)
        XCTAssertEqual(resA["solid2Intact"] as? Bool, true)
        XCTAssertEqual(resA["urlRepeatable"] as? Bool, true)
        XCTAssertEqual(resA["subRectMatches"] as? Bool, true)
        XCTAssertEqual(resA["audioIdempotent"] as? Bool, true)
        XCTAssertEqual(resB["solid1Intact"] as? Bool, true)
        XCTAssertEqual(resB["solid2Intact"] as? Bool, true)
        XCTAssertEqual(resB["subRectMatches"] as? Bool, true)
        XCTAssertEqual(resB["audioIdempotent"] as? Bool, true)
        XCTAssertNotEqual(resA["canvasDataURL"] as? String, resB["canvasDataURL"] as? String)
        XCTAssertNotEqual(resA["audioSum"] as? String, resB["audioSum"] as? String)
    }

    @MainActor
    func testStrictCSPWorkerFallbackAndNativeGlobalPrivacyControl() async throws {
        var capturedHeaders = ""
        let headerLock = NSLock()
        let queue = DispatchQueue(label: "lino.test.csp-gpc")
        let listener = try NWListener(using: .tcp, on: .any)
        let ready = expectation(description: "listener ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let req = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = req.split(separator: "\r\n").first.map(String.init) ?? ""
                let body: String
                let contentType: String
                var extraHeaders = ""
                if firstLine.contains("GET /worker.js") {
                    body = """
                    onmessage = (e) => {
                        if (e.ports && e.ports[0]) {
                            e.ports[0].postMessage('port:' + e.data);
                        } else {
                            postMessage('echo:' + e.data);
                        }
                    };
                    """
                    contentType = "application/javascript"
                } else if firstLine.contains("GET /xorigin") {
                    body = """
                    <!doctype html><html><body><script>
                    try {
                        const f = document.createElement('iframe');
                        document.body.appendChild(f);
                        const d = Object.getOwnPropertyDescriptor(Navigator.prototype, 'hardwareConcurrency');
                        const s1 = f.contentWindow.Function.prototype.toString.call(d.get);
                        const s2 = f.contentWindow.Function.prototype.toString.call(Object.defineProperty);
                        const ok = /\\[native code\\]/.test(s1) && /\\[native code\\]/.test(s2);
                        const cb = new f.contentWindow.Blob(['onmessage = (e) => postMessage("cb:" + e.data);'], { type: 'application/javascript' });
                        const cu = f.contentWindow.URL.createObjectURL(cb);
                        const cw = new Worker(cu);
                        f.contentWindow.URL.revokeObjectURL(cu);
                        cw.onmessage = (e) => parent.postMessage({ kind: 'xorigin-toString', ok: ok && e.data === 'cb:ok' && e.isTrusted === true, s1, s2 }, '*');
                        cw.onerror = (e) => parent.postMessage({ kind: 'xorigin-toString', ok: false, err: e.message || 'worker-err' }, '*');
                        cw.postMessage('ok');
                    } catch (err) {
                        parent.postMessage({ kind: 'xorigin-toString', ok: false, err: String(err) }, '*');
                    }
                    </script></body></html>
                    """
                    contentType = "text/html; charset=utf-8"
                } else {
                    headerLock.lock()
                    capturedHeaders = req
                    headerLock.unlock()
                    body = "<!doctype html><html><body>ok</body></html>"
                    contentType = "text/html; charset=utf-8"
                    extraHeaders = "Content-Security-Policy: worker-src 'self'\r\n"
                }
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\n\(extraHeaders)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        listener.start(queue: queue)
        await fulfillment(of: [ready], timeout: 5)
        defer { listener.cancel() }

        let port = try XCTUnwrap(listener.port?.rawValue)
        let url = URL(string: "http://127.0.0.1:\(port)/")!

        let envSettings = SpaceEnvironmentSettings(
            isIsolationEnabled: true,
            timezoneMode: .custom("America/Los_Angeles"),
            languageMode: .custom(["en-US", "en"])
        )
        let privacySettings = SpacePrivacySettings(blockThirdPartyTrackers: true)
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let nativeTZ = BrowserEngine.shared.hasNativeTimeZoneOverride(for: envSettings.effectiveTimezone)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: BrowserEnvironmentScriptBuilder.userScripts(
                for: envSettings,
                fingerprintSeed: profile.fingerprintSeed,
                nativeTimeZoneApplied: nativeTZ
            ),
            privacySettings: privacySettings,
            environmentSettings: envSettings
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        page.load(URLRequest(url: url))
        _ = try await page.waitForNavigationFinish(timeoutMs: 5000)

        headerLock.lock()
        let rawHeaders = capturedHeaders.lowercased()
        headerLock.unlock()
        XCTAssertTrue(rawHeaders.contains("sec-gpc: 1"), "Expected Sec-GPC: 1 header, got:\n\(rawHeaders)")
        XCTAssertTrue(rawHeaders.contains("accept-language: en-us,en;q=0.9"), "Expected Safari Accept-Language, got:\n\(rawHeaders)")

        let result = try await page.callPageJavaScript("""
            const gpc = navigator.globalPrivacyControl === true;

            // 1. Strict HTTP CSP Worker fallback MUST return a real native Worker (not Proxy),
            // preserve native `isTrusted === true` on w.onmessage & w.addEventListener,
            // support Worker.prototype.postMessage.call / EventTarget.prototype.addEventListener.call,
            // AND preserve Transferable MessagePorts across fallback without hanging.
            const workerProtoCheck = await new Promise((resolve) => {
                try {
                    const w = new Worker('/worker.js');
                    const ch = new MessageChannel();
                    let msgReply = null;
                    let trustedReply = null;
                    let portReply = null;
                    const done = () => {
                        if (msgReply && trustedReply && portReply) resolve(msgReply + '+' + trustedReply + '+' + portReply);
                    };
                    w.addEventListener('message', (e) => {
                        trustedReply = e.data + ':' + String(e.isTrusted);
                        done();
                    });
                    EventTarget.prototype.addEventListener.call(w, 'message', (e) => {
                        msgReply = e.data;
                        done();
                    });
                    ch.port1.onmessage = (e) => {
                        portReply = e.data;
                        done();
                    };
                    Worker.prototype.postMessage.call(w, 'ping');
                    Worker.prototype.postMessage.call(w, 'hello', [ch.port2]);
                    setTimeout(() => resolve('timeout:' + msgReply + ':' + trustedReply + ':' + portReply), 4000);
                } catch (err) {
                    resolve('throw:' + err);
                }
            });

            // 2. Nested about:blank iframe inside a cross-origin iframe (Turnstile pattern) must
            // delegate Function.prototype.toString to its own same-origin parent without leaking wrapper source.
            const xoriginOk = await new Promise((resolve) => {
                window.addEventListener('message', (e) => {
                    if (e.data && e.data.kind === 'xorigin-toString') resolve(String(e.data.ok));
                });
                const ifr = document.createElement('iframe');
                ifr.src = 'http://localhost:\(port)/xorigin';
                document.body.appendChild(ifr);
                setTimeout(() => resolve('timeout'), 4000);
            });

            // 3. With native process-pool timezone override, Date is native (no Proxy), year-1113 LMT is exact,
            // and Date.prototype.toString localizes the timezone name to target locale (en-US).
            const dWinter = new Date(Date.UTC(2025, 0, 15, 18, 30));
            const d1113Offset = new Date(1113, 0, 1).getTimezoneOffset();
            const tzResolved = Intl.DateTimeFormat().resolvedOptions();
            const tzStringEn = dWinter.toString().includes('(Pacific Standard Time)');

            // 4. Chinese font canvas/CSS/FontFaceSet probes are stripped in non-Chinese isolated Spaces
            // without wrapping CSSStyleDeclaration.prototype.setProperty.
            const probeCanvas = document.createElement('canvas');
            const pctx = probeCanvas.getContext('2d');
            pctx.font = '72px monospace';
            const baseW = pctx.measureText('mmmmmmmmmmlli').width;
            pctx.font = '72px "PingFang SC", monospace';
            const pfFontReadback = pctx.font.includes('PingFang SC');
            const pfW = pctx.measureText('mmmmmmmmmmlli').width;
            pctx.font = '72px "SimSun", monospace';
            const ssW = pctx.measureText('mmmmmmmmmmlli').width;
            pctx.font = '72px "Hiragino Sans GB", monospace';
            const hgW = pctx.measureText('mmmmmmmmmmlli').width;
            pctx.font = '72px "STSong", monospace';
            const stW = pctx.measureText('mmmmmmmmmmlli').width;
            const cnFontsFiltered = pfFontReadback && (pfW === baseW) && (ssW === baseW) && (hgW === baseW) && (stW === baseW)
                && !document.fonts.check('12px "PingFang SC"');

            // 5. Sub-rect getImageData (>=16px) matches full getImageData on farbled edge pixels, and
            // canvas.toDataURL() never invokes a page-hooked document.createElement.
            const c5 = document.createElement('canvas');
            c5.width = 40; c5.height = 20;
            const g5 = c5.getContext('2d');
            g5.fillStyle = '#112233'; g5.fillRect(0, 0, 40, 20);
            g5.fillStyle = '#cc4455'; g5.fillRect(2, 2, 16, 16);
            g5.fillStyle = '#22aa66'; g5.fillRect(10, 4, 18, 12);
            g5.fillStyle = '#eeee11'; g5.fillRect(18, 6, 16, 10);
            const full5 = g5.getImageData(0, 0, 40, 20).data;
            const sub5 = g5.getImageData(1, 5, 16, 4).data;
            let subRectMatch = true;
            for (let y = 0; y < 4 && subRectMatch; y++) {
                for (let x = 0; x < 16; x++) {
                    const sOff = (y * 16 + x) * 4;
                    const fOff = ((y + 5) * 40 + (x + 1)) * 4;
                    if (sub5[sOff] !== full5[fOff] || sub5[sOff + 1] !== full5[fOff + 1] || sub5[sOff + 2] !== full5[fOff + 2] || sub5[sOff + 3] !== full5[fOff + 3]) {
                        subRectMatch = false;
                        break;
                    }
                }
            }
            let createElCalled = 0;
            const prevCreateEl = document.createElement;
            document.createElement = function() { createElCalled++; return prevCreateEl.apply(this, arguments); };
            try { c5.toDataURL(); } finally { document.createElement = prevCreateEl; }
            const canvasStealthOk = subRectMatch && createElCalled === 0;

            return [gpc, workerProtoCheck, xoriginOk, d1113Offset, tzResolved.timeZone, tzResolved.locale, tzStringEn, cnFontsFiltered, canvasStealthOk].join('|');
            """) as? String
        XCTAssertEqual(result, "true|echo:ping+echo:ping:true+port:hello|true|472|America/Los_Angeles|en-US|true|true|true")

        // Deterministic seed invariant: persistent Spaces are deterministic, ephemeral Spaces are non-zero.
        let spaceId = UUID()
        XCTAssertEqual(
            BrowserEngineProfile.deterministicFingerprintSeed(for: spaceId),
            BrowserEngineProfile.deterministicFingerprintSeed(for: spaceId)
        )
        XCTAssertNotEqual(BrowserEngineProfile.deterministicFingerprintSeed(for: spaceId), 0)
        XCTAssertNotEqual(profile.fingerprintSeed, 0)
    }

    func testSystemProxyGeoIPRefreshOnlyForIsolatedSystemSpacesWithCache() {
        var s = SpaceEnvironmentSettings(isIsolationEnabled: true, proxyBinding: .system, resolvedProxyCountryCode: "US")
        XCTAssertTrue(SettingsStore.shouldRefreshSystemProxyGeoIP(s))
        s.resolvedProxyCountryCode = nil
        XCTAssertFalse(SettingsStore.shouldRefreshSystemProxyGeoIP(s), "nothing cached: the normal first probe handles it")
        s.resolvedProxyCountryCode = "US"
        s.isIsolationEnabled = false
        XCTAssertFalse(SettingsStore.shouldRefreshSystemProxyGeoIP(s))
        s.isIsolationEnabled = true
        s.proxyBinding = .node(ProxyNode(name: "LA", protocolType: .vless, server: "1.2.3.4", port: 443))
        XCTAssertFalse(SettingsStore.shouldRefreshSystemProxyGeoIP(s), "Lino-managed exits do not follow the Mac VPN")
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

        // 5. Custom timezone + auto language still needs the exit IP country; custom language does not
        var prevCustom = prevOn
        prevCustom.timezoneMode = .custom("Asia/Tokyo")
        var nextCustom = nextOnUnresolved
        nextCustom.timezoneMode = .custom("Asia/Tokyo")
        XCTAssertEqual(
            SettingsStore.environmentApplyAction(from: prevCustom, to: nextCustom),
            .applyAndResolveTimezoneThenReloadTabs
        )
        nextCustom.languageMode = .custom(["ja-JP"])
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

    @MainActor
    func testChallengeFrameAlignsLocaleAndPasskeyShimLeavesNoGlobalMarkers() async throws {
        let settings = SpaceEnvironmentSettings(
            isIsolationEnabled: true,
            devicePresetId: "mbp16-m4max-16c",
            timezoneMode: .custom("America/Los_Angeles"),
            languageMode: .custom(["en-US", "en"]),
            fontIsolationEnabled: true,
            preventWebRTCLeak: true
        )
        let envScript = BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings, fingerprintSeed: 0x1234_5678)
        let passkeyScript = PasskeyScriptBuilder.buildScriptSource(platformAvailable: true)

        final class NavWaiter: NSObject, WKNavigationDelegate {
            let done: () -> Void
            init(_ done: @escaping () -> Void) { self.done = done }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
        }
        final class DummyHandler: NSObject, WKScriptMessageHandlerWithReply {
            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
                replyHandler(["error": "NotAllowedError"], nil)
            }
        }

        // 1. Dedicated challenge frame skips JS monkey-patching completely (no hang on Turnstile VM).
        let chlCfg = WKWebViewConfiguration()
        chlCfg.userContentController.addUserScript(WKUserScript(source: envScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        chlCfg.userContentController.addUserScript(WKUserScript(source: passkeyScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let chlWV = WKWebView(frame: .zero, configuration: chlCfg)
        let chlLoaded = expectation(description: "chl-loaded")
        let chlNav = NavWaiter { chlLoaded.fulfill() }
        chlWV.navigationDelegate = chlNav
        chlWV.loadHTMLString("<html><body><iframe id='nested'></iframe></body></html>", baseURL: URL(string: "https://challenges.cloudflare.com/cdn-cgi/challenge-platform/h/b/turnstile/f/ov2/")!)
        await fulfillment(of: [chlLoaded], timeout: 10)
        let chlResult = try await chlWV.evaluateJavaScript("""
            (() => {
                const nestedWin = document.getElementById('nested').contentWindow;
                return {
                    toStringNative: /\\[native code\\]/.test(Function.prototype.toString.call(Function.prototype.toString)),
                    hasPasskeyMarker: Object.getOwnPropertyNames(window).some((k) => k.indexOf('__lino') === 0),
                    nestedToStringNative: /\\[native code\\]/.test(nestedWin.Function.prototype.toString.call(nestedWin.Function.prototype.toString)),
                    nestedLang: nestedWin.navigator.language
                };
            })()
        """) as? [String: Any]
        XCTAssertEqual(chlResult?["toStringNative"] as? Bool, true)
        XCTAssertEqual(chlResult?["hasPasskeyMarker"] as? Bool, false)
        XCTAssertEqual(chlResult?["nestedToStringNative"] as? Bool, true)
        XCTAssertNotEqual(chlResult?["nestedLang"] as? String, "ja-JP")

        // 1b. Anti-bot HTTP challenge response detection triggers bypass on 403 cf-mitigated: challenge, never on normal 200.
        let cfChallengeResp = HTTPURLResponse(
            url: URL(string: "https://linux.do/t/topic/3366408/57")!,
            statusCode: 403,
            httpVersion: "HTTP/2",
            headerFields: ["cf-mitigated": "challenge", "server": "cloudflare"]
        )!
        let cfChallengePathResp = HTTPURLResponse(
            url: URL(string: "https://linux.do/challenge")!,
            statusCode: 403,
            httpVersion: "HTTP/2",
            headerFields: ["cf-ray": "999999-LAX", "server": "cloudflare"]
        )!
        let normalResp = HTTPURLResponse(
            url: URL(string: "https://linux.do/t/topic/3366408/57")!,
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: ["server": "cloudflare"]
        )!
        let spoofed200CfResp = HTTPURLResponse(
            url: URL(string: "https://evil.test/probe")!,
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: ["cf-mitigated": "challenge", "server": "cloudflare"]
        )!
        let spoofed200AwsResp = HTTPURLResponse(
            url: URL(string: "https://evil.test/probe")!,
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: ["x-amzn-waf-action": "challenge"]
        )!
        let realAwsWafResp = HTTPURLResponse(
            url: URL(string: "https://shop.example/item")!,
            statusCode: 202,
            httpVersion: "HTTP/2",
            headerFields: ["x-amzn-waf-action": "challenge"]
        )!
        XCTAssertTrue(BrowserPage.isAntiBotChallengeResponse(cfChallengeResp))
        XCTAssertTrue(BrowserPage.isAntiBotChallengeResponse(cfChallengePathResp))
        XCTAssertTrue(BrowserPage.isAntiBotChallengeResponse(realAwsWafResp))
        XCTAssertFalse(BrowserPage.isAntiBotChallengeResponse(normalResp))
        XCTAssertFalse(BrowserPage.isAntiBotChallengeResponse(spoofed200CfResp))
        XCTAssertFalse(BrowserPage.isAntiBotChallengeResponse(spoofed200AwsResp))

        // 1c. Same-origin /cdn-cgi/challenge-platform/ on an arbitrary host must NOT bypass Space isolation
        // (otherwise a fingerprinter could read real host values via a same-origin iframe).
        let probeCfg = WKWebViewConfiguration()
        probeCfg.userContentController.addUserScript(WKUserScript(source: envScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let probeWV = WKWebView(frame: .zero, configuration: probeCfg)
        let probeLoaded = expectation(description: "probe-loaded")
        let probeNav = NavWaiter { probeLoaded.fulfill() }
        probeWV.navigationDelegate = probeNav
        probeWV.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://evil.test/cdn-cgi/challenge-platform/probe.html")!)
        await fulfillment(of: [probeLoaded], timeout: 10)
        let probeResult = try await probeWV.evaluateJavaScript("""
            ({ lang: navigator.language, cores: navigator.hardwareConcurrency })
        """) as? [String: Any]
        XCTAssertEqual(probeResult?["lang"] as? String, "en-US")
        XCTAssertEqual(probeResult?["cores"] as? Int, 16)

        // 2. Normal top-level page with both env + passkey scripts leaves zero window.__lino* keys,
        // zero own properties on navigator.credentials, and [native code] toString on all patched APIs.
        let topCfg = WKWebViewConfiguration()
        topCfg.userContentController.addScriptMessageHandler(DummyHandler(), contentWorld: .page, name: PasskeyScriptBuilder.messageHandlerName)
        topCfg.userContentController.addUserScript(WKUserScript(source: envScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        topCfg.userContentController.addUserScript(WKUserScript(source: passkeyScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let topWV = WKWebView(frame: .zero, configuration: topCfg)
        let topLoaded = expectation(description: "top-loaded")
        let topNav = NavWaiter { topLoaded.fulfill() }
        topWV.navigationDelegate = topNav
        topWV.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://example.test/challenge")!)
        await fulfillment(of: [topLoaded], timeout: 10)
        let topResult = try await topWV.evaluateJavaScript("""
            ({
                hasWindowMarker: Object.getOwnPropertyNames(window).some((k) => k.indexOf('__lino') === 0),
                credOwnKeys: navigator.credentials ? Object.getOwnPropertyNames(navigator.credentials) : [],
                createNative: navigator.credentials ? /\\[native code\\]/.test(Function.prototype.toString.call(navigator.credentials.create)) : true,
                getNative: navigator.credentials ? /\\[native code\\]/.test(Function.prototype.toString.call(navigator.credentials.get)) : true,
                toStringNative: /\\[native code\\]/.test(Function.prototype.toString.call(Function.prototype.toString)),
                langNative: /\\[native code\\]/.test(Function.prototype.toString.call(Object.getOwnPropertyDescriptor(Navigator.prototype, 'language').get))
            })
        """) as? [String: Any]
        XCTAssertEqual(topResult?["hasWindowMarker"] as? Bool, false)
        XCTAssertEqual(topResult?["credOwnKeys"] as? [String], [])
        XCTAssertEqual(topResult?["createNative"] as? Bool, true)
        XCTAssertEqual(topResult?["getNative"] as? Bool, true)
        XCTAssertEqual(topResult?["toStringNative"] as? Bool, true)
        XCTAssertEqual(topResult?["langNative"] as? Bool, true)
    }

    @MainActor
    func testPasskeyShimProducesSpecPrototypesAndArrayBuffersInWebKit() async throws {
        final class MockPasskeyReplyHandler: NSObject, WKScriptMessageHandlerWithReply {
            func userContentController(
                _ userContentController: WKUserContentController,
                didReceive message: WKScriptMessage,
                replyHandler: @escaping (Any?, String?) -> Void
            ) {
                guard let body = message.body as? [String: Any],
                      let action = body["action"] as? String else {
                    replyHandler(["error": "DataError"], nil)
                    return
                }
                if action == "get" {
                    replyHandler([
                        "ok": true,
                        "id": "AQID",
                        "rawId": "AQID",
                        "clientDataJSON": "eyJ0eXBlIjoid2ViYXV0aG4uZ2V0In0",
                        "authenticatorData": "AQIDBA",
                        "signature": "BQYHCA",
                        "userHandle": "dXNlci0x",
                        "authenticatorAttachment": "cross-platform"
                    ], nil)
                } else if action == "create" {
                    replyHandler([
                        "ok": true,
                        "id": "AQID",
                        "rawId": "AQID",
                        "clientDataJSON": "eyJ0eXBlIjoid2ViYXV0aG4uY3JlYXRlIn0",
                        "attestationObject": "oWNmbXRkbm9uZQ",
                        "authenticatorData": "AQIDBA",
                        "publicKey": "BQYHCA",
                        "publicKeyAlgorithm": -7,
                        "transports": ["hybrid", "internal"],
                        "authenticatorAttachment": "cross-platform"
                    ], nil)
                } else {
                    replyHandler(["ok": true], nil)
                }
            }
        }

        final class NavWaiter: NSObject, WKNavigationDelegate {
            let onFinish: () -> Void
            init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onFinish() }
        }

        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addScriptMessageHandler(
            MockPasskeyReplyHandler(),
            contentWorld: .page,
            name: PasskeyScriptBuilder.messageHandlerName
        )
        cfg.userContentController.addUserScript(PasskeyScriptBuilder.userScript(platformAvailable: true))
        let wv = WKWebView(frame: .zero, configuration: cfg)
        let loaded = expectation(description: "passkey-proto-loaded")
        let nav = NavWaiter { loaded.fulfill() }
        wv.navigationDelegate = nav
        wv.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://accounts.google.com/v3/signin")!)
        await fulfillment(of: [loaded], timeout: 10)

        let assertionResult = try await wv.callAsyncJavaScript("""
            const c = await navigator.credentials.get({
              publicKey: {
                challenge: new Uint8Array([1, 2, 3, 4]),
                rpId: 'google.com'
              }
            });
            const j = c.toJSON();
            return {
              isPKC: typeof PublicKeyCredential === 'function' ? (c instanceof PublicKeyCredential) : true,
              isAssertResp: typeof AuthenticatorAssertionResponse === 'function' ? (c.response instanceof AuthenticatorAssertionResponse) : true,
              isAuthResp: typeof AuthenticatorResponse === 'function' ? (c.response instanceof AuthenticatorResponse) : true,
              clientDataIsAB: c.response.clientDataJSON instanceof ArrayBuffer,
              authDataIsAB: c.response.authenticatorData instanceof ArrayBuffer,
              sigIsAB: c.response.signature instanceof ArrayBuffer,
              userHandleIsAB: c.response.userHandle instanceof ArrayBuffer,
              attachment: c.authenticatorAttachment,
              jsonUserHandle: j.response.userHandle
            };
        """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]

        XCTAssertEqual(assertionResult?["isPKC"] as? Bool, true)
        XCTAssertEqual(assertionResult?["isAssertResp"] as? Bool, true)
        XCTAssertEqual(assertionResult?["isAuthResp"] as? Bool, true)
        XCTAssertEqual(assertionResult?["clientDataIsAB"] as? Bool, true)
        XCTAssertEqual(assertionResult?["authDataIsAB"] as? Bool, true)
        XCTAssertEqual(assertionResult?["sigIsAB"] as? Bool, true)
        XCTAssertEqual(assertionResult?["userHandleIsAB"] as? Bool, true)
        XCTAssertEqual(assertionResult?["attachment"] as? String, "cross-platform")
        XCTAssertEqual(assertionResult?["jsonUserHandle"] as? String, "dXNlci0x")

        let createResult = try await wv.callAsyncJavaScript("""
            const c = await navigator.credentials.create({
              publicKey: {
                rp: { id: 'google.com', name: 'Google' },
                user: { id: new Uint8Array([9, 8]), name: 'u@example.com', displayName: 'U' },
                challenge: new Uint8Array([1, 2, 3, 4]),
                pubKeyCredParams: [{ type: 'public-key', alg: -7 }],
                extensions: { credProps: true }
              }
            });
            return {
              isPKC: typeof PublicKeyCredential === 'function' ? (c instanceof PublicKeyCredential) : true,
              isAttestResp: typeof AuthenticatorAttestationResponse === 'function' ? (c.response instanceof AuthenticatorAttestationResponse) : true,
              isAuthResp: typeof AuthenticatorResponse === 'function' ? (c.response instanceof AuthenticatorResponse) : true,
              transports: c.response.getTransports(),
              alg: c.response.getPublicKeyAlgorithm(),
              pubKeyIsAB: c.response.getPublicKey() instanceof ArrayBuffer,
              credPropsRk: !!(c.getClientExtensionResults().credProps && c.getClientExtensionResults().credProps.rk)
            };
        """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]

        XCTAssertEqual(createResult?["isPKC"] as? Bool, true)
        XCTAssertEqual(createResult?["isAttestResp"] as? Bool, true)
        XCTAssertEqual(createResult?["isAuthResp"] as? Bool, true)
        XCTAssertEqual(createResult?["transports"] as? [String], ["hybrid", "internal"])
        XCTAssertEqual(createResult?["alg"] as? Int, -7)
        XCTAssertEqual(createResult?["pubKeyIsAB"] as? Bool, true)
        XCTAssertEqual(createResult?["credPropsRk"] as? Bool, true)
    }

    @MainActor
    func testChallengeBypassRestoresSpaceIsolationAndIsolatesPopups() async throws {
        let queue = DispatchQueue(label: "lino.test.challenge-lifecycle")
        let lock = NSLock()
        var apiHeadersByPath: [String: String] = [:]

        let listener = try NWListener(using: .tcp, on: .any)
        let ready = expectation(description: "challenge listener ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let req = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = req.split(separator: "\r\n").first.map(String.init) ?? ""
                let status: String
                let extraHeaders: String
                let body: String
                if firstLine.contains("GET /challenge") {
                    status = "403 Forbidden"
                    extraHeaders = "cf-mitigated: challenge\r\nServer: cloudflare\r\n"
                    body = "<!doctype html><html><body><script>window.__langAtStart = navigator.language;</script>challenge</body></html>"
                } else if firstLine.contains("GET /api/fetch") || firstLine.contains("GET /api/xhr") {
                    let key = firstLine.contains("/api/fetch") ? "fetch" : "xhr"
                    lock.lock()
                    apiHeadersByPath[key] = req.lowercased()
                    lock.unlock()
                    status = "200 OK"
                    extraHeaders = ""
                    body = "{\"ok\":true}"
                } else {
                    status = "200 OK"
                    extraHeaders = "Server: cloudflare\r\n"
                    body = "<!doctype html><html><body><script>window.__CF$cv$params={r:'abc'};window.__langAtStart=navigator.language;window.__coresAtStart=navigator.hardwareConcurrency;</script>landing</body></html>"
                }
                let resp = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n\(extraHeaders)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        listener.start(queue: queue)
        await fulfillment(of: [ready], timeout: 5)
        defer { listener.cancel() }

        let port = try XCTUnwrap(listener.port?.rawValue)
        let challengeURL = URL(string: "http://127.0.0.1:\(port)/challenge")!
        let landingURL = URL(string: "http://127.0.0.1:\(port)/landing")!

        // Use a distinctive Space locale (fr-FR) + 16c preset to verify bypass vs restoration unambiguously.
        let envSettings = SpaceEnvironmentSettings(
            isIsolationEnabled: true,
            devicePresetId: "mbp16-m4max-16c",
            timezoneMode: .custom("America/Los_Angeles"),
            languageMode: .custom(["fr-FR", "fr"])
        )
        let privacySettings = SpacePrivacySettings(blockThirdPartyTrackers: true)
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let nativeTZ = BrowserEngine.shared.hasNativeTimeZoneOverride(for: envSettings.effectiveTimezone)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: BrowserEnvironmentScriptBuilder.userScripts(
                for: envSettings,
                fingerprintSeed: profile.fingerprintSeed,
                nativeTimeZoneApplied: nativeTZ
            ),
            privacySettings: privacySettings,
            environmentSettings: envSettings
        )

        final class PopupCatcher: BrowserPageDelegate {
            var popupPage: BrowserPage?
            var onPopup: ((BrowserPage) -> Void)?
            func browserPage(_ page: BrowserPage, didCreatePopupPage popupPage: BrowserPage, for navigationAction: BrowserNavigationAction) -> Bool {
                self.popupPage = popupPage
                onPopup?(popupPage)
                return true
            }
        }

        let catcher = PopupCatcher()
        let page = BrowserPage(profile: profile, configuration: config, delegate: catcher)
        var tornDownParent = false
        defer {
            if !tornDownParent { page.teardown() }
            catcher.popupPage?.teardown()
        }

        // 1. 403 cf-mitigated: challenge bypasses Space JS spoofing synchronously before document commit.
        page.load(URLRequest(url: challengeURL))
        _ = try await page.waitForNavigationFinish(timeoutMs: 5000)
        let chlLang = try await page.callPageJavaScript("return window.__langAtStart;") as? String
        XCTAssertNotEqual(chlLang, "fr-FR", "403 cf-mitigated challenge should bypass JS locale spoofing")

        // 2. Navigating to a normal 200 OK page immediately restores Space isolation BEFORE commit,
        //    and Cloudflare Bot Fight Mode's window.__CF$cv$params does NOT disable Accept-Language on fetch/XHR.
        page.load(URLRequest(url: landingURL))
        _ = try await page.waitForNavigationFinish(timeoutMs: 5000)
        let landingRaw = try await page.callPageJavaScript("""
            await fetch('/api/fetch');
            await new Promise((resolve) => {
                const x = new XMLHttpRequest();
                x.onload = resolve;
                x.onerror = resolve;
                x.open('GET', '/api/xhr', true);
                x.send();
            });
            return { lang: window.__langAtStart, cores: window.__coresAtStart };
        """)
        let landingCheck = landingRaw as? [String: Any]
        XCTAssertEqual(landingCheck?["lang"] as? String, "fr-FR")
        XCTAssertEqual(landingCheck?["cores"] as? Int, 16)
        let (fetchHdrs, xhrHdrs) = lock.withLock {
            (apiHeadersByPath["fetch"] ?? "", apiHeadersByPath["xhr"] ?? "")
        }
        XCTAssertTrue(fetchHdrs.contains("accept-language: fr-fr,fr;q=0.9"), "Expected Space Accept-Language on fetch, got:\n\(fetchHdrs)")
        XCTAssertTrue(xhrHdrs.contains("accept-language: fr-fr,fr;q=0.9"), "Expected Space Accept-Language on XHR, got:\n\(xhrHdrs)")

        // 3. Re-enter 403 challenge, then open a popup to /landing; popup must own its own WKUserContentController
        //    and keep full Space isolation + window.opener even while parent is bypassed and after parent teardown.
        page.load(URLRequest(url: challengeURL))
        _ = try await page.waitForNavigationFinish(timeoutMs: 5000)
        let popupCreated = expectation(description: "popup created")
        catcher.onPopup = { _ in popupCreated.fulfill() }
        _ = try await page.callPageJavaScript("window.__pop = window.open('\(landingURL.absoluteString)'); return true;")
        await fulfillment(of: [popupCreated], timeout: 5)
        let popup = try XCTUnwrap(catcher.popupPage)
        _ = try await popup.waitForNavigationFinish(timeoutMs: 5000)
        let popupRaw = try await popup.callPageJavaScript("""
            return { lang: window.__langAtStart, cores: window.__coresAtStart, hasOpener: !!window.opener };
        """)
        let popupCheck = popupRaw as? [String: Any]
        XCTAssertEqual(popupCheck?["lang"] as? String, "fr-FR")
        XCTAssertEqual(popupCheck?["cores"] as? Int, 16)
        XCTAssertEqual(popupCheck?["hasOpener"] as? Bool, true)

        // Closing the parent tab must NOT wipe the popup's Space isolation scripts on subsequent navigations.
        page.teardown()
        tornDownParent = true
        popup.load(URLRequest(url: landingURL))
        _ = try await popup.waitForNavigationFinish(timeoutMs: 5000)
        let afterTeardownLang = try await popup.callPageJavaScript("return window.__langAtStart;") as? String
        XCTAssertEqual(afterTeardownLang, "fr-FR")
    }

    func testEnvironmentScriptBlobTrackingRestrictsToScriptMIMEsAndCapsTotalBytes() {
        var settings = SpaceEnvironmentSettings()
        settings.isIsolationEnabled = true
        settings.languageMode = .custom(["en-US", "en"])
        let source = BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings, fingerprintSeed: 42)
        XCTAssertTrue(source.contains("isScriptLikeBlob"))
        XCTAssertTrue(source.contains("blobTotalBytes"))
        XCTAssertTrue(source.contains("8388608"))
    }

    @MainActor
    func testPopupOAuthFlowUnderSpaceIsolationPreservesOpenerAndCloses() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "lino.test.oauth.popup")
        let portReady = expectation(description: "listener ready")
        var port: UInt16 = 0
        listener.stateUpdateHandler = { state in
            if case .ready = state, let boundPort = listener.port?.rawValue {
                port = boundPort
                portReady.fulfill()
            }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let raw = String(data: data ?? Data(), encoding: .utf8) ?? ""
                let firstLine = raw.split(separator: "\r\n").first ?? ""
                let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let response: String
                if path == "/opener" {
                    let body = """
                    <!doctype html><html><body><script>
                    window.__oauthMessages = [];
                    window.addEventListener('message', (e) => {
                        window.__oauthMessages.push(e.data);
                        if (e.source) e.source.postMessage('ack:' + e.data, '*');
                    });
                    </script>opener</body></html>
                    """
                    response = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                } else if path == "/google-auth" {
                    response = "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(port)/callback\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                } else {
                    let body = """
                    <!doctype html><html><body><script>
                    window.addEventListener('message', (e) => {
                        if (e.data === 'ack:oauth-ok') window.close();
                    });
                    if (window.opener) window.opener.postMessage('oauth-ok', '*');
                    </script>callback</body></html>
                    """
                    response = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                }
                conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        await fulfillment(of: [portReady], timeout: 5)

        var envSettings = SpaceEnvironmentSettings()
        envSettings.isIsolationEnabled = true
        envSettings.languageMode = .custom(["fr-FR", "fr"])
        let privacySettings = SpacePrivacySettings(blockThirdPartyTrackers: false, adBlocking: false)
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: BrowserEnvironmentScriptBuilder.userScripts(
                for: envSettings,
                fingerprintSeed: profile.fingerprintSeed
            ),
            privacySettings: privacySettings,
            environmentSettings: envSettings
        )

        final class OAuthPopupDelegate: BrowserPageDelegate {
            var popupPage: BrowserPage?
            var onClose: (() -> Void)?
            func browserPage(_ page: BrowserPage, didCreatePopupPage popupPage: BrowserPage, for navigationAction: BrowserNavigationAction) -> Bool {
                self.popupPage = popupPage
                popupPage.delegate = self
                return true
            }
            func browserPageDidRequestClose(_ page: BrowserPage) {
                if page === popupPage {
                    onClose?()
                }
            }
        }

        let delegate = OAuthPopupDelegate()
        let closed = expectation(description: "popup closed after postMessage ACK")
        delegate.onClose = { closed.fulfill() }

        let openerPage = BrowserPage(profile: profile, configuration: config, delegate: delegate)
        defer {
            delegate.popupPage?.teardown()
            openerPage.teardown()
        }

        openerPage.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/opener")!))
        _ = try await openerPage.waitForNavigationFinish(timeoutMs: 5000)

        _ = try await openerPage.callPageJavaScript(
            "window.__pop = window.open('http://localhost:\(port)/google-auth', 'oauth', 'width=500,height=600'); return !!window.__pop;"
        )
        await fulfillment(of: [closed], timeout: 5)

        let msgs = try await openerPage.callPageJavaScript("return window.__oauthMessages;") as? [String]
        XCTAssertEqual(msgs, ["oauth-ok"])
    }
}
