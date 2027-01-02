import Foundation
@testable import Lino
import Network
import ObjectiveC
@preconcurrency import WebKit
import XCTest

/// Phase 0 runtime verification of native macOS WebKit SPIs used by the refactored backend:
/// - `_WKCustomHeaderFields` / `WKWebpagePreferences._setCustomHeaderFields:` (C++ Accept-Language)
/// - `WKWebpagePreferences._setContentRuleListsEnabled:exceptions:` (zero-IPC per-site allowlist)
/// - Native WebRTC / privacy selectors on `WKPreferences`
final class WebKitNativeCapabilitiesTests: XCTestCase {

    // MARK: - Lightweight Loopback HTTP Server

    private final class LoopbackHTTPServer: @unchecked Sendable {
        struct CapturedRequest {
            let path: String
            let headers: [String: String]
        }

        private let listener: NWListener
        private let queue = DispatchQueue(label: "com.linobrowser.test.loopback-http")
        private let lock = NSLock()
        private var captured: [CapturedRequest] = []
        private let responder: (String) -> (status: String, contentType: String, body: String)
        private(set) var port: UInt16 = 0

        init(responder: @escaping (String) -> (status: String, contentType: String, body: String)) throws {
            self.responder = responder
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
            self.listener = try NWListener(using: params)

            let ready = DispatchSemaphore(value: 0)
            var resolvedPort: UInt16 = 0
            listener.stateUpdateHandler = { [weak listener] state in
                if case .ready = state {
                    resolvedPort = listener?.port?.rawValue ?? 0
                    ready.signal()
                } else if case .failed = state {
                    ready.signal()
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.handle(connection: conn)
            }
            listener.start(queue: queue)
            _ = ready.wait(timeout: .now() + 5)
            guard resolvedPort > 0 else {
                listener.cancel()
                throw NSError(domain: "LoopbackHTTPServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to bind loopback port"])
            }
            self.port = resolvedPort
        }

        deinit {
            listener.cancel()
        }

        func stop() {
            listener.cancel()
        }

        func requests() -> [CapturedRequest] {
            lock.lock()
            defer { lock.unlock() }
            return captured
        }

        private func handle(connection: NWConnection) {
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
                guard let self, let data, let raw = String(data: data, encoding: .utf8) else {
                    connection.cancel()
                    return
                }
                let lines = raw.components(separatedBy: "\r\n")
                let requestLine = lines.first ?? ""
                let parts = requestLine.split(separator: " ")
                let path = parts.count >= 2 ? String(parts[1]) : "/"
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    if line.isEmpty { break }
                    if let colon = line.firstIndex(of: ":") {
                        let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                        let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                        headers[key] = val
                    }
                }
                self.lock.lock()
                self.captured.append(CapturedRequest(path: path, headers: headers))
                self.lock.unlock()

                let resp = self.responder(path)
                let bodyData = Data(resp.body.utf8)
                let head = "HTTP/1.1 \(resp.status)\r\nContent-Type: \(resp.contentType)\r\nContent-Length: \(bodyData.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                var payload = Data(head.utf8)
                payload.append(bodyData)
                connection.send(content: payload, completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
    }

    // MARK: - SPI Verification: _WKCustomHeaderFields Constraint (X-* only)

    func testCustomHeaderFieldsRejectsNonXPrefixHeadersInWebKit() throws {
        guard let customHeaderClass = NSClassFromString("_WKCustomHeaderFields") as? NSObject.Type else {
            XCTFail("_WKCustomHeaderFields unavailable on this macOS WebKit build")
            return
        }
        let headerField = customHeaderClass.init()
        headerField.setValue(["Accept-Language": "ja-JP", "X-Lino-Probe": "1"], forKey: "fields")
        let stored = headerField.value(forKey: "fields") as? [String: String] ?? [:]
        // WebKit's CustomHeaderFields intentionally only permits X-* headers; Accept-Language is stripped.
        XCTAssertEqual(stored["X-Lino-Probe"], "1")
        XCTAssertNil(stored["Accept-Language"])
    }

    // MARK: - SPI Verification: _setContentRuleListsEnabled:exceptions:

    @MainActor
    func testNativePerNavigationContentRuleListExceptionsWithoutRemovingRuleList() throws {
        let sel = NSSelectorFromString("_setContentRuleListsEnabled:exceptions:")
        XCTAssertTrue(
            WKWebpagePreferences.instancesRespond(to: sel),
            "WKWebpagePreferences must respond to _setContentRuleListsEnabled:exceptions:"
        )

        let server = try LoopbackHTTPServer { path in
            switch path {
            case "/test":
                let html = """
                <!doctype html><html><body><script>
                fetch('/blocked-ad.js').then(r => { window.__adStatus = r.status; }).catch(() => { window.__adStatus = -1; });
                </script></body></html>
                """
                return ("200 OK", "text/html; charset=utf-8", html)
            case "/blocked-ad.js":
                return ("200 OK", "application/javascript", "console.log('ad');")
            default:
                return ("404 Not Found", "text/plain", "nope")
            }
        }
        defer { server.stop() }

        let ruleJSON = #"[{"trigger":{"url-filter":"blocked-ad\\.js"},"action":{"type":"block"}}]"#
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-spi-crl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = try XCTUnwrap(WKContentRuleListStore(url: tmpDir))
        let compileExp = expectation(description: "Compile rule list")
        var ruleList: WKContentRuleList?
        store.compileContentRuleList(forIdentifier: "spi-ad-test", encodedContentRuleList: ruleJSON) { list, _ in
            ruleList = list
            compileExp.fulfill()
        }
        wait(for: [compileExp], timeout: 10)
        let compiled = try XCTUnwrap(ruleList)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(compiled)

        final class RuleNavDelegate: NSObject, WKNavigationDelegate {
            var allowlistCurrentPage = false
            var onFinish: (() -> Void)?
            func webView(
                _ webView: WKWebView,
                decidePolicyFor navigationAction: WKNavigationAction,
                preferences: WKWebpagePreferences,
                decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
            ) {
                let sel = NSSelectorFromString("_setContentRuleListsEnabled:exceptions:")
                if let method = class_getInstanceMethod(type(of: preferences), sel) {
                    typealias Fn = @convention(c) (AnyObject, Selector, Bool, NSSet?) -> Void
                    let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
                    if allowlistCurrentPage {
                        // Disable all rule lists except none (or disable specific identifier)
                        fn(preferences, sel, false, nil)
                    } else {
                        fn(preferences, sel, true, nil)
                    }
                }
                decisionHandler(.allow, preferences)
            }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish?()
            }
        }

        let delegate = RuleNavDelegate()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        webView.navigationDelegate = delegate

        func loadAndCheckStatus(allowlisted: Bool) -> Int {
            delegate.allowlistCurrentPage = allowlisted
            let finishExp = expectation(description: "Load allowlisted=\(allowlisted)")
            delegate.onFinish = { finishExp.fulfill() }
            webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/test")!))
            wait(for: [finishExp], timeout: 10)

            let statusExp = expectation(description: "Fetch settled allowlisted=\(allowlisted)")
            var status = 0
            func poll() {
                webView.evaluateJavaScript("window.__adStatus") { val, _ in
                    if let n = val as? Int {
                        status = n
                        statusExp.fulfill()
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { poll() }
                    }
                }
            }
            poll()
            wait(for: [statusExp], timeout: 10)
            return status
        }

        // Pass 1: Rule list active -> blocked (-1)
        XCTAssertEqual(loadAndCheckStatus(allowlisted: false), -1)
        // Pass 2: Allowlisted via WKWebpagePreferences WITHOUT removing rule list -> allowed (200)
        XCTAssertEqual(loadAndCheckStatus(allowlisted: true), 200)
        // Pass 3: Re-enabled -> blocked (-1) again
        XCTAssertEqual(loadAndCheckStatus(allowlisted: false), -1)
    }

    // MARK: - SPI Verification: Native WebKit Privacy & WebRTC Selectors

    func testNativePrivacyAndWebRTCSelectorsExist() {
        let prefs = WKPreferences()
        XCTAssertTrue(prefs.responds(to: NSSelectorFromString("_setShouldAllowUserInstalledFonts:")))
        XCTAssertTrue(prefs.responds(to: NSSelectorFromString("_setICECandidateFilteringEnabled:")))
        XCTAssertTrue(prefs.responds(to: NSSelectorFromString("_setEnumeratingAllNetworkInterfacesEnabled:")))
        XCTAssertTrue(WKWebpagePreferences.instancesRespond(to: NSSelectorFromString("_setNetworkConnectionIntegrityPolicy:")))
        XCTAssertTrue(BrowserEngine.supportsNativeTimeZoneOverride)
    }
}
