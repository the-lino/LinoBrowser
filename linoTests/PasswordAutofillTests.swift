import AppKit
import Foundation
import Network
import SwiftData
import SwiftUI
@testable import Lino
import Testing
@preconcurrency import WebKit

private final class PasswordTestLoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "lino.tests.password-loopback")
    private let routes: [String: String]
    let port: UInt16

    init(routes: [String: String]) throws {
        self.routes = routes
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener

        let ready = DispatchSemaphore(value: 0)
        var boundPort: UInt16 = 0
        var startError: Error?

        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                boundPort = listener.port?.rawValue ?? 0
                ready.signal()
            case let .failed(error):
                startError = error
                ready.signal()
            default:
                break
            }
        }

        listener.newConnectionHandler = { [routes, queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let rawRequest = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = rawRequest.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
                let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let isJSON = path.hasPrefix("/api/")
                let body = routes[path] ?? (isJSON ? "{\"ok\":true}" : "<!doctype html><html><body>OK</body></html>")
                let contentType = isJSON ? "application/json; charset=utf-8" : "text/html; charset=utf-8"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }

        listener.start(queue: queue)
        ready.wait()
        if let startError {
            throw startError
        }
        self.port = boundPort
    }

    func url(for path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    func stop() {
        listener.cancel()
    }
}

private final class AutofillCaptureDelegate: BrowserPageDelegate {
    let coordinator: PasswordAutofillCoordinator
    var receivedMessageNames: [String] = []

    init(coordinator: PasswordAutofillCoordinator) {
        self.coordinator = coordinator
    }

    func browserPage(
        _ page: BrowserPage,
        didReceiveAutofillMessage name: String,
        body: Any,
        frameURL: URL?,
        isMainFrame: Bool,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        receivedMessageNames.append(name)
        coordinator.handleAutofillMessage(
            name: name,
            body: body,
            frameURL: frameURL ?? page.currentURL,
            pageURL: page.currentURL,
            isMainFrame: isMainFrame,
            replyHandler: replyHandler
        )
    }
}

@Suite(.serialized)
struct PasswordAutofillTests {
    // MARK: - CSV Codec

    @Test func parsesChromeSafariBitwardenAndOnePasswordCSVFormats() throws {
        let chromeCSV = "\u{FEFF}name,url,username,password,note\nGitHub,https://github.com/login,alice@example.com,\"p@ss,word\"\"1\",work account\n"
        let chromeRecords = try PasswordCSVCodec.parse(chromeCSV)
        #expect(chromeRecords.count == 1)
        #expect(chromeRecords[0].urlString == "https://github.com/login")
        #expect(chromeRecords[0].username == "alice@example.com")
        #expect(chromeRecords[0].password == "p@ss,word\"1")
        #expect(chromeRecords[0].notes == "work account")

        let bitwardenCSV = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n,,login,Example,\"line1\nline2\",,0,https://example.com,bob,secret123,\n,,note,Secure Note,ignore me,,,,,,"
        let bwRecords = try PasswordCSVCodec.parse(bitwardenCSV)
        #expect(bwRecords.count == 1)
        #expect(bwRecords[0].urlString == "https://example.com")
        #expect(bwRecords[0].username == "bob")
        #expect(bwRecords[0].password == "secret123")
        #expect(bwRecords[0].notes == "line1\nline2")

        let onePasswordCSV = "Title,Website,Username,Password,Notes\nNotion,notion.so,carol@example.com,hunter2,personal\n"
        let opRecords = try PasswordCSVCodec.parse(onePasswordCSV)
        #expect(opRecords.count == 1)
        #expect(opRecords[0].urlString == "notion.so")
        #expect(opRecords[0].username == "carol@example.com")
        #expect(opRecords[0].password == "hunter2")
    }

    @Test func serializesAndRoundTripsCSVWithSpecialCharacters() throws {
        let exported = [
            ExportedPasswordRecord(
                name: "example.com",
                url: "https://example.com",
                username: "alice,jr",
                password: "pa\"ss,word\nline2",
                note: "quoted \"note\""
            )
        ]

        let csv = PasswordCSVCodec.serialize(exported)
        let parsed = try PasswordCSVCodec.parse(csv)
        #expect(parsed.count == 1)
        #expect(parsed[0].urlString == "https://example.com")
        #expect(parsed[0].username == "alice,jr")
        #expect(parsed[0].password == "pa\"ss,word\nline2")
        #expect(parsed[0].notes == "quoted \"note\"")
    }

    @Test func rejectsEmptyOrInvalidHeaderCSV() {
        #expect(throws: PasswordCSVCodecError.emptyFile) {
            _ = try PasswordCSVCodec.parse("   \n  ")
        }
        #expect(throws: PasswordCSVCodecError.missingRequiredColumns) {
            _ = try PasswordCSVCodec.parse("foo,bar\n1,2\n")
        }
    }

    @MainActor
    @Test func readsUTF8AndUTF16PasswordCSVFiles() throws {
        let csv = "url,username,password\nhttps://example.com,alice,secret123\n"
        let utf16URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("passwords-utf16-\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: utf16URL) }

        try csv.write(to: utf16URL, atomically: true, encoding: .utf16)
        let loaded = try PasswordCSVTransferHelper.readCSVText(from: utf16URL)
        let parsed = try PasswordCSVCodec.parse(loaded)
        #expect(parsed.count == 1)
        #expect(parsed[0].username == "alice")
        #expect(parsed[0].password == "secret123")
    }

    // MARK: - URL & Domain Normalization

    @Test func normalizesWebURLsAndRegistrableDomains() {
        #expect(PasswordManagerService.normalizeWebURL(from: "github.com")?.absoluteString == "https://github.com")
        #expect(PasswordManagerService.normalizeWebURL(from: "http://127.0.0.1:8080/login")?.absoluteString == "http://127.0.0.1:8080/login")
        #expect(PasswordManagerService.normalizeWebURL(from: "javascript:alert(1)") == nil)

        #expect(PasswordManagerService.registrableDomain(for: "accounts.google.com") == "google.com")
        #expect(PasswordManagerService.registrableDomain(for: "login.example.co.uk") == "example.co.uk")
        #expect(PasswordManagerService.registrableDomain(for: "127.0.0.1") == "127.0.0.1")
        #expect(PasswordManagerService.registrableDomain(for: "localhost") == "localhost")
    }

    // MARK: - 5-Minute Unlock Session Cache

    @Test func cachesAuthenticationForFiveMinutesAndInvalidatesOnLock() async {
        let service = PasswordManagerService(
            serviceName: "com.linobrowser.tests.auth.\(UUID().uuidString)",
            preload: false
        )
        var currentDate = Date(timeIntervalSince1970: 1_700_000_000)
        var promptCount = 0

        service.nowProvider = { currentDate }
        service.unlockSessionDuration = 300
        service.authenticationEvaluator = { _ in
            promptCount += 1
            return true
        }

        let first = await service.authenticate(reason: "Unlock 1")
        #expect(first == true)
        #expect(promptCount == 1)
        #expect(service.hasActiveUnlockSession == true)

        currentDate = currentDate.addingTimeInterval(120)
        let second = await service.authenticate(reason: "Unlock 2")
        #expect(second == true)
        #expect(promptCount == 1)

        currentDate = currentDate.addingTimeInterval(301)
        #expect(service.hasActiveUnlockSession == false)
        let third = await service.authenticate(reason: "Unlock 3")
        #expect(third == true)
        #expect(promptCount == 2)

        service.lockSession()
        #expect(service.hasActiveUnlockSession == false)
        let fourth = await service.authenticate(reason: "Unlock 4")
        #expect(fourth == true)
        #expect(promptCount == 3)
    }

    // MARK: - Isolated Keychain CRUD, Space Isolation, and CSV Import/Export

    @Test func keychainsCRUDAndSpaceIsolationAndCSVImportExport() throws {
        let serviceName = "com.linobrowser.tests.vault.\(UUID().uuidString)"
        let service = PasswordManagerService(serviceName: serviceName, preload: false)
        let spaceA = UUID()
        let spaceB = UUID()

        defer {
            for entry in service.entries(for: nil) {
                try? service.delete(entry)
            }
        }

        let githubURL = try #require(URL(string: "https://github.com/login"))
        let subdomainURL = try #require(URL(string: "https://gist.github.com/"))

        try service.upsertCredential(
            for: githubURL,
            username: "alice@example.com",
            password: "initial-password-123",
            notes: "primary",
            containerID: spaceA
        )

        let entriesA = service.entries(for: spaceA)
        let entriesB = service.entries(for: spaceB)
        #expect(entriesA.count == 1)
        #expect(entriesB.isEmpty)
        #expect(service.entries(for: nil).count == 1)

        let entry = try #require(entriesA.first)
        #expect(try service.revealPassword(for: entry) == "initial-password-123")
        #expect(entry.notes == "primary")

        // Registrable domain matching within the same Space on HTTPS
        #expect(service.matchingEntries(for: subdomainURL, containerID: spaceA).count == 1)
        #expect(service.matchingEntries(for: subdomainURL, containerID: spaceB).isEmpty)

        // Edit existing credential
        try service.updateCredential(
            entry,
            url: try #require(URL(string: "https://github.com")),
            username: "alice+updated@example.com",
            password: "updated-password-456",
            notes: "updated note",
            containerID: spaceB
        )
        #expect(service.entries(for: spaceA).isEmpty)
        #expect(service.entries(for: spaceB).count == 1)
        let updatedEntry = try #require(service.entries(for: spaceB).first)
        #expect(updatedEntry.username == "alice+updated@example.com")
        #expect(try service.revealPassword(for: updatedEntry) == "updated-password-456")
        #expect(updatedEntry.notes == "updated note")

        // CSV import & export
        let importRecords = [
            ImportedPasswordRecord(urlString: "https://github.com", username: "alice+updated@example.com", password: "imported-password-789", notes: nil),
            ImportedPasswordRecord(urlString: "example.com", username: "bob", password: "bob-password", notes: "work"),
            ImportedPasswordRecord(urlString: "not a valid :::", username: "bad", password: "bad", notes: nil),
            ImportedPasswordRecord(urlString: "https://empty.example", username: "empty", password: "", notes: nil)
        ]
        let importResult = try service.importCredentials(importRecords, into: spaceB)
        #expect(importResult == PasswordImportResult(addedCount: 1, updatedCount: 1, skippedCount: 2))

        let exportedCSV = try service.exportCSV(for: spaceB)
        let reparsed = try PasswordCSVCodec.parse(exportedCSV)
        #expect(reparsed.count == 2)
        #expect(reparsed.contains(where: { $0.username == "bob" && $0.password == "bob-password" }))
        #expect(reparsed.contains(where: { $0.username == "alice+updated@example.com" && $0.password == "imported-password-789" }))
    }

    // MARK: - DuckDuckGo Script Builder & Secret Verification

    @Test func buildsDuckDuckGoAutofillScriptWithoutRemainingPlaceholders() throws {
        let secret = "test-secret-\(UUID().uuidString)"
        let script = try #require(
            DuckDuckGoAutofillScriptBuilder.buildScript(
                secret: secret,
                languageCode: "zh",
                isEnabled: true,
                isAutofillEnabled: true,
                isSaveEnabled: true
            )
        )

        #expect(script.contains(secret))
        #expect(!script.contains("PLACEHOLDER_SECRET"))
        #expect(!script.contains("// INJECT isApp HERE"))
        #expect(!script.contains("// INJECT supportsTopFrame HERE"))
        #expect(!script.contains("// INJECT hasModernWebkitAPI HERE"))
        #expect(!script.contains("// INJECT contentScope HERE"))
        #expect(!script.contains("// INJECT userPreferences HERE"))

        // Verify source-built performance & CJK/SPA patches compiled cleanly into the bundled autofill script
        #expect(!script.contains("if (trigger !== \"pointerdown\")"))
        #expect(script.contains("if (isScrollGated()) return;"))
        #expect(script.contains("const ins = addedNode.getElementsByTagName(\"input\");"))
        #expect(script.contains("if (outgoing.length > 0) this.enqueue(outgoing);"))
        #expect(script.contains("}, 120);"))
        #expect(script.contains("if (forms.size === 0) return;"))
        #expect(script.contains("if (!(event.target instanceof HTMLInputElement) && !event.target.shadowRoot) return;"))
        #expect(script.contains("if (!activeTooltip) return;"))
        #expect(script.contains("{ passive: true }"))
        #expect(script.contains("const bootAutofill = () => {"))
        #expect(script.contains("const isLoginishInput = (el) => {"))
        #expect(script.contains("lastSubmitLikeAt: 0"))
        #expect(script.contains("const hasFilledPassword = [...this.inputs.credentials].some"))
        #expect(script.contains("trackedForm.submitHandler(\"form removed after interaction\")"))
        #expect(script.contains("sign[-_]?up|register|registration|create[-_]?account"))
        #expect(script.contains("create|register|join|get started|complete|finish|agree|注册|创建"))
        #expect(script.contains("if (!window.isSecureContext && location.protocol !== \"http:\") return false;"))
        #expect(script.contains("function findElementsInShadowTree(root, selector, depth = 0)"))
        #expect(script.contains("const isMaskedTextPassword = input.type !== \"password\""))
        #expect(script.contains("if (autoVal === \"new-password\")"))
        #expect(script.contains("isSignup: this.isSignup,"))
        #expect(script.contains("this.increaseSignalBy(8, \"two password fields\")"))
        #expect(script.contains("this.increaseHybridSignal(1, \"neutral single-password form\")"))
        #expect(script.contains("let bestMultiInputContainer = null;"))
        #expect(script.contains("if (window.__linoFastBootAutofill)"))
        #expect(script.contains("window.__linoPendingAutofillFocus === input"))
        #expect(script.contains("window.addEventListener(\"pagehide\""))
        #expect(script.contains("验证码|校验码|动态码"))
        #expect(!script.contains("if (t.tagName === 'INPUT' || t.shadowRoot)"))

        let loader = DuckDuckGoAutofillScriptBuilder.buildLoaderScript(secret: secret)
        #expect(loader.utf8.count < 4096)
        #expect(loader.contains(DuckDuckGoAutofillScriptBuilder.runtimeRequestMessageName))
        #expect(loader.contains(secret))
        #expect(loader.contains("function isLoginishInput(el)"))
        #expect(loader.contains("composedPath"))
        #expect(loader.contains("webkitTextSecurity"))
        #expect(loader.contains("document.addEventListener('pointerdown'"))
        #expect(loader.contains("document.addEventListener('input'"))
        #expect(loader.contains(#"document.querySelector('input[type="password"]')"#))
        #expect(loader.contains("protocol !== 'http:'"))
        #expect(!loader.contains("if (t.tagName === 'INPUT' || t.shadowRoot)"))

        // Second call with a different secret uses the cached split template cleanly
        let secret2 = "test-secret-2-\(UUID().uuidString)"
        let script2 = try #require(
            DuckDuckGoAutofillScriptBuilder.buildScript(
                secret: secret2,
                languageCode: "zh",
                isEnabled: true,
                isAutofillEnabled: true,
                isSaveEnabled: true
            )
        )
        #expect(script2.contains(secret2))
        #expect(!script2.contains(secret))
        #expect(!script2.contains("PLACEHOLDER_SECRET"))

        #expect(DuckDuckGoAutofillScriptBuilder.verifySecret(
            in: ["messageHandling": ["secret": secret]],
            expectedSecret: secret
        ))
        #expect(!DuckDuckGoAutofillScriptBuilder.verifySecret(
            in: ["messageHandling": ["secret": "wrong"]],
            expectedSecret: secret
        ))
        #expect(!DuckDuckGoAutofillScriptBuilder.verifySecret(in: [:], expectedSecret: secret))
    }

    // MARK: - Two-Step Login Stitching & Non-Blocking Save State

    @Test @MainActor func stitchesTwoStepLoginAndTriggersSavePopoverState() throws {
        let service = PasswordManagerService(
            serviceName: "com.linobrowser.tests.twostep.\(UUID().uuidString)",
            preload: false
        )
        defer {
            for entry in service.entries(for: nil) {
                try? service.delete(entry)
            }
        }

        let (tab, _) = try makeTestTab()
        let coordinator = PasswordAutofillCoordinator(tab: tab, passwordManager: service)
        tab.passwordCoordinator = coordinator

        let step1URL = try #require(URL(string: "https://accounts.example.com/signin/identifier"))
        let step2URL = try #require(URL(string: "https://accounts.example.com/signin/challenge/pwd"))

        // Step 1: partial save with username only
        coordinator.handleStoreFormData(
            ["credentials": ["username": "alice@example.com"], "trigger": "partialSave"],
            effectiveURL: step1URL
        )
        #expect(tab.pendingPasswordSave == nil)

        // Step 2: password-only submit on same registrable domain
        coordinator.handleStoreFormData(
            ["credentials": ["password": "SuperSecret!42"], "trigger": "formSubmission"],
            effectiveURL: step2URL
        )
        let pending = try #require(tab.pendingPasswordSave)
        #expect(pending.username == "alice@example.com")
        #expect(pending.password == "SuperSecret!42")
        #expect(pending.isUpdate == false)
        #expect(tab.isPasswordSavePopoverPresented == true)

        // Commit save with edited username
        let commitResult = coordinator.commitPendingSave(username: "alice.edited@example.com", password: "SuperSecret!42")
        if case let .failure(error) = commitResult {
            Issue.record("Expected commitPendingSave to succeed, got error: \(error)")
        }
        #expect(tab.pendingPasswordSave == nil)
        #expect(service.matchingEntries(for: step2URL, containerID: tab.container.id).first?.username == "alice.edited@example.com")

        // Same password again should NOT re-prompt
        coordinator.handleStoreFormData(
            ["credentials": ["username": "alice.edited@example.com", "password": "SuperSecret!42"]],
            effectiveURL: step2URL
        )
        #expect(tab.pendingPasswordSave == nil)

        // New password should prompt with isUpdate == true
        coordinator.handleStoreFormData(
            ["credentials": ["username": "alice.edited@example.com", "password": "NewSecret!99"]],
            effectiveURL: step2URL
        )
        #expect(tab.pendingPasswordSave?.isUpdate == true)
    }

    // MARK: - Live WKWebView + DuckDuckGo Autofill End-to-End Integration Tests

    @Test @MainActor func capturesStandardFormAndSPALoginSubmissionsInLiveWKWebView() async throws {
        let standardLoginHTML = """
        <!doctype html>
        <html>
        <body>
            <form id="login-form" action="/done" method="get">
                <input id="user" name="username" type="email" autocomplete="username" />
                <input id="pass" name="password" type="password" autocomplete="current-password" />
                <button id="submit-btn" type="submit">Sign In</button>
            </form>
        </body>
        </html>
        """

        let spaLoginHTML = """
        <!doctype html>
        <html>
        <body>
            <div id="spa-login">
                <input id="spa-user" name="email" type="email" placeholder="Email" autocomplete="username" />
                <input id="spa-pass" name="password" type="password" placeholder="Password" autocomplete="current-password" />
                <button id="spa-btn" type="button" onclick="fetch('/api/login', { method: 'POST' })">Sign in</button>
            </div>
        </body>
        </html>
        """

        let server = try PasswordTestLoopbackServer(routes: [
            "/login": standardLoginHTML,
            "/spa": spaLoginHTML,
            "/done": "<!doctype html><html><body>Logged in</body></html>",
            "/api/login": "{\"ok\":true}"
        ])
        defer { server.stop() }

        let service = PasswordManagerService(
            serviceName: "com.linobrowser.tests.e2e.\(UUID().uuidString)",
            preload: false
        )
        defer {
            for entry in service.entries(for: nil) {
                try? service.delete(entry)
            }
        }

        let (tab, _) = try makeTestTab()
        let coordinator = PasswordAutofillCoordinator(tab: tab, passwordManager: service)
        tab.passwordCoordinator = coordinator
        let delegate = AutofillCaptureDelegate(coordinator: coordinator)

        let profileID = UUID()
        let profile = BrowserEngine.shared.makeProfile(identifier: profileID, isPrivate: false)
        defer {
            BrowserEngine.shared.releaseProfile(identifier: profileID, isPrivate: false)
            WKWebsiteDataStore.remove(forIdentifier: profileID) { _ in }
        }
        let page = BrowserPage(
            profile: profile,
            configuration: BrowserPageConfiguration.linoDefault(
                userScripts: LinoBrowserScripts.userScripts(),
                privacySettings: SpacePrivacySettings(),
                environmentSettings: SpaceEnvironmentSettings()
            ),
            delegate: delegate,
            initialURL: server.url(for: "/login")
        )
        let hostWindow = NSWindow(
            contentRect: NSRect(x: -2000, y: -2000, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        page.contentView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        hostWindow.contentView = page.contentView
        hostWindow.orderBack(nil)
        tab.browserPage = page
        defer {
            page.teardown()
            hostWindow.orderOut(nil)
        }

        let activateAutofillVisibility: () async throws -> Void = {
            _ = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                page.evaluateAutofillJavaScript("""
                (function() {
                    if (document.visibilityState !== 'visible') {
                        Object.defineProperty(document, 'visibilityState', {
                            get: function() { return 'visible'; },
                            configurable: true
                        });
                        document.dispatchEvent(new Event('visibilitychange'));
                    }
                })();
                """) { _, error in
                    if let error { cont.resume(throwing: error) } else { cont.resume(returning: ()) }
                }
            }
        }

        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()

        let initialized = await waitUntil(timeoutSeconds: 4.0) {
            delegate.receivedMessageNames.contains("getRuntimeConfiguration")
        }
        #expect(initialized, "Expected DuckDuckGo Autofill to call getRuntimeConfiguration; got: \(delegate.receivedMessageNames)")
        try await Task.sleep(nanoseconds: 500_000_000)

        let visState = try await page.callPageJavaScript("return { secure: window.isSecureContext };") as? [String: Any]
        #expect(visState?["secure"] as? Bool == true)

        // 1) Standard HTML form submit
        _ = try await page.callPageJavaScript("""
        const u = document.getElementById('user');
        const p = document.getElementById('pass');
        u.focus(); u.value = 'form-user@example.com'; u.dispatchEvent(new Event('input', { bubbles: true }));
        p.focus(); p.value = 'FormPass!123'; p.dispatchEvent(new Event('input', { bubbles: true }));
        document.getElementById('submit-btn').click();
        return true;
        """)

        let capturedStandard = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "FormPass!123"
        }
        #expect(capturedStandard)
        #expect(tab.pendingPasswordSave?.username == "form-user@example.com")

        // Commit save and verify live autofill back into /login
        let commitResult = coordinator.commitPendingSave(username: "form-user@example.com", password: "FormPass!123")
        if case let .failure(error) = commitResult {
            Issue.record("Expected commitPendingSave to succeed, got \(error)")
        }

        page.load(URLRequest(url: server.url(for: "/login")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const p = document.getElementById('pass');
        p.focus();
        p.click();
        return true;
        """)

        let overlayShown = await waitUntil(timeoutSeconds: 4.0) {
            tab.passwordOverlayState != nil
        }
        #expect(overlayShown)
        if let overlay = tab.passwordOverlayState,
           let savedEntry = overlay.savedPasswordEntries.first
        {
            coordinator.autofill(savedEntry, for: overlay)
            let filled = await waitUntil(timeoutSeconds: 4.0) {
                tab.passwordOverlayState == nil
            }
            #expect(filled)
            var domValues: [String: Any]?
            let fillDeadline = Date().addingTimeInterval(2.5)
            while Date() < fillDeadline {
                domValues = try await page.callPageJavaScript("""
                return {
                    user: document.getElementById('user').value,
                    pass: document.getElementById('pass').value
                };
                """) as? [String: Any]
                if (domValues?["user"] as? String) == "form-user@example.com",
                   (domValues?["pass"] as? String) == "FormPass!123"
                {
                    break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            #expect(domValues?["user"] as? String == "form-user@example.com")
            #expect(domValues?["pass"] as? String == "FormPass!123")
        }

        // 2) SPA fetch login without native <form> submit
        coordinator.dismissPendingSave()
        page.load(URLRequest(url: server.url(for: "/spa")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const u = document.getElementById('spa-user');
        const p = document.getElementById('spa-pass');
        u.focus(); u.value = 'spa-user@example.com'; u.dispatchEvent(new Event('input', { bubbles: true }));
        p.focus(); p.value = 'SpaPass!456'; p.dispatchEvent(new Event('input', { bubbles: true }));
        const btn = document.getElementById('spa-btn');
        btn.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true }));
        btn.click();
        return true;
        """)

        let capturedSPA = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "SpaPass!456"
        }
        #expect(capturedSPA)
        #expect(tab.pendingPasswordSave?.username == "spa-user@example.com")
    }

    @Test @MainActor func capturesRegistrationSubmissionsAcrossTermsCheckboxChineseSPAAndFormRemoval() async throws {
        let signupWithExtrasHTML = """
        <!doctype html>
        <html>
        <body>
            <form id="signup-form" action="/welcome" method="get">
                <input id="reg-email" name="email" type="email" autocomplete="email" />
                <input id="reg-pass" name="password" type="password" autocomplete="new-password" />
                <input id="reg-confirm" name="confirm_password" type="password" autocomplete="new-password" />
                <input id="reg-invite" name="invite_code" type="text" placeholder="Invite code" />
                <input id="reg-tos" name="agree_tos" type="checkbox" />
                <button id="reg-submit" type="submit">Create Account</button>
            </form>
        </body>
        </html>
        """

        let chineseSPASignupHTML = """
        <!doctype html>
        <html>
        <body>
            <div id="cn-signup">
                <input id="cn-email" name="email" type="email" placeholder="邮箱" />
                <input id="cn-pass" name="password" type="password" placeholder="设置密码" autocomplete="new-password" />
                <input id="cn-pass2" name="confirm" type="password" placeholder="确认密码" autocomplete="new-password" />
                <button id="cn-btn" type="button" onclick="fetch('/api/register', { method: 'POST' })">立即注册</button>
            </div>
        </body>
        </html>
        """

        let spaRemovalSignupHTML = """
        <!doctype html>
        <html>
        <body>
            <div id="modal-root">
                <form id="modal-form" onsubmit="event.preventDefault()">
                    <input id="m-email" name="email" type="email" autocomplete="email" />
                    <input id="m-pass" name="password" type="password" autocomplete="new-password" />
                    <div id="custom-cta" onclick="fetch('/api/v1/users', { method: 'POST' }).then(() => document.getElementById('modal-form').remove())">Let's go</div>
                    <button id="cancel-btn" type="button" aria-label="Close" onclick="document.getElementById('modal-form').remove()">Cancel</button>
                </form>
            </div>
        </body>
        </html>
        """

        let server = try PasswordTestLoopbackServer(routes: [
            "/signup-extras": signupWithExtrasHTML,
            "/signup-cn": chineseSPASignupHTML,
            "/signup-modal": spaRemovalSignupHTML,
            "/welcome": "<!doctype html><html><body>Welcome</body></html>",
            "/api/register": "{\"ok\":true}",
            "/api/v1/users": "{\"ok\":true}"
        ])
        defer { server.stop() }

        let service = PasswordManagerService(
            serviceName: "com.linobrowser.tests.signup.\(UUID().uuidString)",
            preload: false
        )
        defer {
            for entry in service.entries(for: nil) {
                try? service.delete(entry)
            }
        }

        let (tab, _) = try makeTestTab()
        let coordinator = PasswordAutofillCoordinator(tab: tab, passwordManager: service)
        tab.passwordCoordinator = coordinator
        let delegate = AutofillCaptureDelegate(coordinator: coordinator)

        let profileID = UUID()
        let profile = BrowserEngine.shared.makeProfile(identifier: profileID, isPrivate: false)
        defer {
            BrowserEngine.shared.releaseProfile(identifier: profileID, isPrivate: false)
            WKWebsiteDataStore.remove(forIdentifier: profileID) { _ in }
        }
        let page = BrowserPage(
            profile: profile,
            configuration: BrowserPageConfiguration.linoDefault(
                userScripts: LinoBrowserScripts.userScripts(),
                privacySettings: SpacePrivacySettings(),
                environmentSettings: SpaceEnvironmentSettings()
            ),
            delegate: delegate,
            initialURL: server.url(for: "/signup-extras")
        )
        let hostWindow = NSWindow(
            contentRect: NSRect(x: -2000, y: -2000, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        page.contentView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        hostWindow.contentView = page.contentView
        hostWindow.orderBack(nil)
        tab.browserPage = page
        defer {
            page.teardown()
            hostWindow.orderOut(nil)
        }

        let activateAutofillVisibility: () async throws -> Void = {
            _ = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                page.evaluateAutofillJavaScript("""
                (function() {
                    if (document.visibilityState !== 'visible') {
                        Object.defineProperty(document, 'visibilityState', {
                            get: function() { return 'visible'; },
                            configurable: true
                        });
                        document.dispatchEvent(new Event('visibilitychange'));
                    }
                })();
                """) { _, error in
                    if let error { cont.resume(throwing: error) } else { cont.resume(returning: ()) }
                }
            }
        }

        // 1) Registration form where invite code + ToS checkbox are touched AFTER password
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        let initialized = await waitUntil(timeoutSeconds: 4.0) {
            delegate.receivedMessageNames.contains("getRuntimeConfiguration")
        }
        #expect(initialized)
        try await Task.sleep(nanoseconds: 500_000_000)

        _ = try await page.callPageJavaScript("""
        const email = document.getElementById('reg-email');
        const pass = document.getElementById('reg-pass');
        const confirm = document.getElementById('reg-confirm');
        const invite = document.getElementById('reg-invite');
        const tos = document.getElementById('reg-tos');
        email.focus(); email.value = 'new-user@example.com'; email.dispatchEvent(new Event('input', { bubbles: true }));
        pass.focus(); pass.value = 'SignupPass!123'; pass.dispatchEvent(new Event('input', { bubbles: true }));
        confirm.focus(); confirm.value = 'SignupPass!123'; confirm.dispatchEvent(new Event('input', { bubbles: true }));
        invite.focus(); invite.value = 'INVITE-99'; invite.dispatchEvent(new Event('input', { bubbles: true }));
        tos.checked = true; tos.dispatchEvent(new Event('input', { bubbles: true }));
        document.getElementById('reg-submit').click();
        return true;
        """)

        let capturedExtras = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "SignupPass!123"
        }
        #expect(capturedExtras)
        #expect(tab.pendingPasswordSave?.username == "new-user@example.com")

        // 2) Chinese SPA registration button + /api/register fetch
        coordinator.dismissPendingSave()
        page.load(URLRequest(url: server.url(for: "/signup-cn")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const email = document.getElementById('cn-email');
        const pass = document.getElementById('cn-pass');
        const pass2 = document.getElementById('cn-pass2');
        email.focus(); email.value = 'cn-user@example.com'; email.dispatchEvent(new Event('input', { bubbles: true }));
        pass.focus(); pass.value = 'CnSignup!456'; pass.dispatchEvent(new Event('input', { bubbles: true }));
        pass2.focus(); pass2.value = 'CnSignup!456'; pass2.dispatchEvent(new Event('input', { bubbles: true }));
        const btn = document.getElementById('cn-btn');
        btn.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true }));
        btn.click();
        return true;
        """)

        let capturedCN = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "CnSignup!456"
        }
        #expect(capturedCN)
        #expect(tab.pendingPasswordSave?.username == "cn-user@example.com")

        // 3) SPA registration modal removed after non-standard CTA click + generic /api/v1/users endpoint
        coordinator.dismissPendingSave()
        page.load(URLRequest(url: server.url(for: "/signup-modal")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const email = document.getElementById('m-email');
        const pass = document.getElementById('m-pass');
        email.focus(); email.value = 'modal-user@example.com'; email.dispatchEvent(new Event('input', { bubbles: true }));
        pass.focus(); pass.value = 'ModalPass!789'; pass.dispatchEvent(new Event('input', { bubbles: true }));
        const cta = document.getElementById('custom-cta');
        cta.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true }));
        cta.click();
        return true;
        """)

        let capturedModal = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "ModalPass!789"
        }
        #expect(capturedModal)
        #expect(tab.pendingPasswordSave?.username == "modal-user@example.com")

        // 4) Negative case: cancelling/closing a modal must NOT trigger a save prompt
        coordinator.dismissPendingSave()
        page.load(URLRequest(url: server.url(for: "/signup-modal")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const email = document.getElementById('m-email');
        const pass = document.getElementById('m-pass');
        email.focus(); email.value = 'cancel-user@example.com'; email.dispatchEvent(new Event('input', { bubbles: true }));
        pass.focus(); pass.value = 'CancelPass!000'; pass.dispatchEvent(new Event('input', { bubbles: true }));
        const cancelBtn = document.getElementById('cancel-btn');
        cancelBtn.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true }));
        cancelBtn.click();
        return true;
        """)

        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(tab.pendingPasswordSave == nil)
    }

    @Test @MainActor func detectsFormlessEyeButtonChineseOTPShadowDOMAndSPATransitionsInLiveWKWebView() async throws {
        // 1) Formless React/Tailwind-style login with generic :r0:/:r1: IDs, clear/eye icon buttons inside wrappers,
        //    and a neutral button ("确定") on a neutral /auth URL.
        let formlessEyeLoginHTML = """
        <!doctype html>
        <html>
        <head><title>Workspace</title></head>
        <body>
            <div class="login-card">
                <div class="field-group">
                    <div class="input-wrapper">
                        <input id=":r0:" type="text" placeholder="账号" />
                        <button type="button" aria-label="Clear" style="width:20px;height:20px">x</button>
                    </div>
                </div>
                <div class="field-group">
                    <div class="input-wrapper">
                        <input id=":r1:" type="password" placeholder="密码" />
                        <button type="button" class="toggle-eye" aria-label="显示密码" style="width:20px;height:20px">eye</button>
                    </div>
                </div>
                <button id="eye-submit" type="button" style="width:220px;height:40px" onclick="fetch('/api/v2/session', { method: 'POST' })">确定</button>
            </div>
        </body>
        </html>
        """

        // 2) Chinese registration with generic username + SMS OTP code + two password fields (no "signup" in URL/title).
        let chineseOTPRegistrationHTML = """
        <!doctype html>
        <html>
        <head><title>账号中心</title></head>
        <body>
            <form id="cn-otp-reg" onsubmit="event.preventDefault()">
                <input id="cn-phone" type="text" placeholder="请输入手机号" />
                <input id="cn-sms" type="text" placeholder="短信验证码" />
                <input id="cn-pw1" type="password" placeholder="设置密码" />
                <input id="cn-pw2" type="password" placeholder="再次输入" />
                <div id="cn-otp-go" class="primary-btn" style="width:200px;height:40px" onclick="document.getElementById('cn-otp-reg').style.display='none'">下一步</div>
            </form>
        </body>
        </html>
        """

        // 3) Nested Shadow DOM login form (2 levels of shadow roots).
        let nestedShadowHTML = """
        <!doctype html>
        <html>
        <head><title>Shadow Login</title></head>
        <body>
            <div style="display:none"><input type="password" aria-hidden="true" /></div>
            <auth-shell id="shell"></auth-shell>
            <script>
                class AuthField extends HTMLElement {
                    connectedCallback() {
                        const sr = this.attachShadow({ mode: 'open' });
                        const input = document.createElement('input');
                        input.type = this.getAttribute('field-type') || 'text';
                        input.name = this.getAttribute('field-name') || '';
                        input.placeholder = this.getAttribute('field-placeholder') || '';
                        sr.appendChild(input);
                    }
                }
                class AuthShell extends HTMLElement {
                    connectedCallback() {
                        const sr = this.attachShadow({ mode: 'open' });
                        sr.innerHTML = '<form id="sf" onsubmit="event.preventDefault(); fetch(\\'/api/v2/session\\', { method: \\'POST\\' })"><auth-field id="sf-u" field-type="email" field-name="email" field-placeholder="Email"></auth-field><auth-field id="sf-p" field-type="password" field-name="password" field-placeholder="Password"></auth-field><button id="sf-btn" type="submit">Sign In</button></form>';
                    }
                }
                customElements.define('auth-field', AuthField);
                customElements.define('auth-shell', AuthShell);
            </script>
        </body>
        </html>
        """

        // 4) In-place 2-step SPA login + pushState route transition after generic CTA click.
        let inPlaceTwoStepHTML = """
        <!doctype html>
        <html>
        <head><title>Account Access</title></head>
        <body>
            <div style="display:none"><input type="password" aria-hidden="true" /></div>
            <div id="wizard">
                <input id="step-email" type="email" placeholder="Email" />
                <div id="step-next" onclick="
                    document.getElementById('step-email').remove();
                    const pw = document.createElement('input');
                    pw.id = 'step-pass';
                    pw.type = 'password';
                    pw.placeholder = 'Password';
                    const done = document.createElement('div');
                    done.id = 'step-done';
                    done.textContent = 'Continue';
                    done.onclick = () => { history.pushState({}, '', '/dashboard'); };
                    const w = document.getElementById('wizard');
                    w.innerHTML = '';
                    w.appendChild(pw);
                    w.appendChild(done);
                ">Next</div>
            </div>
        </body>
        </html>
        """

        // 5) Signup tab hosted under /login URL with explicit autocomplete="new-password".
        let loginUrlNewPasswordHTML = """
        <!doctype html>
        <html>
        <head><title>Sign in</title></head>
        <body>
            <form id="tab-signup" onsubmit="event.preventDefault()">
                <input id="ts-email" type="email" autocomplete="email" placeholder="Email" />
                <input id="ts-pass" type="password" autocomplete="new-password" placeholder="Password" />
                <button id="ts-btn" type="submit">Go</button>
            </form>
        </body>
        </html>
        """

        // 6) Masked text input (-webkit-text-security: disc) used as a password field.
        let maskedPasswordHTML = """
        <!doctype html>
        <html>
        <head><title>Sign in</title></head>
        <body>
            <div style="display:none"><input type="password" aria-hidden="true" /></div>
            <form id="masked-form" onsubmit="event.preventDefault(); fetch('/api/v2/session', { method: 'POST' })">
                <input id="mk-user" type="text" placeholder="用户名" />
                <input id="mk-pass" type="text" style="-webkit-text-security: disc" />
                <button id="mk-btn" type="submit">登录</button>
            </form>
        </body>
        </html>
        """

        let server = try PasswordTestLoopbackServer(routes: [
            "/auth": formlessEyeLoginHTML,
            "/cn-otp-reg": chineseOTPRegistrationHTML,
            "/shadow": nestedShadowHTML,
            "/twostep": inPlaceTwoStepHTML,
            "/login": loginUrlNewPasswordHTML,
            "/masked": maskedPasswordHTML,
            "/dashboard": "<!doctype html><html><body>Dashboard</body></html>",
            "/api/v2/session": "{\"ok\":true}"
        ])
        defer { server.stop() }

        let service = PasswordManagerService(
            serviceName: "com.linobrowser.tests.advanced.\(UUID().uuidString)",
            preload: false
        )
        defer {
            for entry in service.entries(for: nil) {
                try? service.delete(entry)
            }
        }

        let (tab, _) = try makeTestTab()
        let coordinator = PasswordAutofillCoordinator(tab: tab, passwordManager: service)
        tab.passwordCoordinator = coordinator
        let delegate = AutofillCaptureDelegate(coordinator: coordinator)

        let profileID = UUID()
        let profile = BrowserEngine.shared.makeProfile(identifier: profileID, isPrivate: false)
        defer {
            BrowserEngine.shared.releaseProfile(identifier: profileID, isPrivate: false)
            WKWebsiteDataStore.remove(forIdentifier: profileID) { _ in }
        }
        let page = BrowserPage(
            profile: profile,
            configuration: BrowserPageConfiguration.linoDefault(
                userScripts: LinoBrowserScripts.userScripts(),
                privacySettings: SpacePrivacySettings(),
                environmentSettings: SpaceEnvironmentSettings()
            ),
            delegate: delegate,
            initialURL: server.url(for: "/auth")
        )
        let hostWindow = NSWindow(
            contentRect: NSRect(x: -2000, y: -2000, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        page.contentView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        hostWindow.contentView = page.contentView
        hostWindow.orderBack(nil)
        tab.browserPage = page
        defer {
            page.teardown()
            hostWindow.orderOut(nil)
        }

        let activateAutofillVisibility: () async throws -> Void = {
            _ = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                page.evaluateAutofillJavaScript("""
                (function() {
                    if (document.visibilityState !== 'visible') {
                        Object.defineProperty(document, 'visibilityState', {
                            get: function() { return 'visible'; },
                            configurable: true
                        });
                        document.dispatchEvent(new Event('visibilitychange'));
                    }
                })();
                """) { _, error in
                    if let error { cont.resume(throwing: error) } else { cont.resume(returning: ()) }
                }
            }
        }

        // Case 1: Formless login with eye button + generic :r0:/:r1: IDs -> saves AND autofills!
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        let booted = await waitUntil(timeoutSeconds: 4.0) {
            delegate.receivedMessageNames.contains("getRuntimeConfiguration")
        }
        #expect(booted)
        try await Task.sleep(nanoseconds: 500_000_000)

        _ = try await page.callPageJavaScript("""
        const u = document.getElementById(':r0:');
        const p = document.getElementById(':r1:');
        u.focus(); u.value = 'eye-user@example.com'; u.dispatchEvent(new Event('input', { bubbles: true }));
        p.focus(); p.value = 'EyePass!123'; p.dispatchEvent(new Event('input', { bubbles: true }));
        const btn = document.getElementById('eye-submit');
        btn.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true }));
        btn.click();
        return true;
        """)

        let capturedEye = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "EyePass!123"
        }
        #expect(capturedEye)
        #expect(tab.pendingPasswordSave?.username == "eye-user@example.com")

        // Commit and verify autofill back into the neutral formless login (:r0: and :r1: must both fill!).
        _ = coordinator.commitPendingSave(username: "eye-user@example.com", password: "EyePass!123")
        page.load(URLRequest(url: server.url(for: "/auth")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const p = document.getElementById(':r1:');
        p.focus();
        p.click();
        return true;
        """)

        let eyeOverlayShown = await waitUntil(timeoutSeconds: 4.0) {
            tab.passwordOverlayState != nil
        }
        #expect(eyeOverlayShown)
        if let overlay = tab.passwordOverlayState,
           let savedEntry = overlay.savedPasswordEntries.first
        {
            #expect(overlay.focus.action == .login)
            coordinator.autofill(savedEntry, for: overlay)
            var domValues: [String: Any]?
            let fillDeadline = Date().addingTimeInterval(2.5)
            while Date() < fillDeadline {
                domValues = try await page.callPageJavaScript("""
                return {
                    user: document.getElementById(':r0:').value,
                    pass: document.getElementById(':r1:').value
                };
                """) as? [String: Any]
                if (domValues?["user"] as? String) == "eye-user@example.com",
                   (domValues?["pass"] as? String) == "EyePass!123"
                {
                    break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            #expect(domValues?["user"] as? String == "eye-user@example.com")
            #expect(domValues?["pass"] as? String == "EyePass!123")
        }

        // Case 2: Chinese registration with phone + SMS OTP + 2 passwords + CSS display:none hide on submit.
        coordinator.dismissPendingSave()
        page.load(URLRequest(url: server.url(for: "/cn-otp-reg")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        // Focus first password field: two password fields must classify as createAccount (offer generated password).
        _ = try await page.callPageJavaScript("""
        const pw1 = document.getElementById('cn-pw1');
        pw1.focus();
        pw1.click();
        return true;
        """)
        let regGenShown = await waitUntil(timeoutSeconds: 4.0) {
            tab.passwordOverlayState?.focus.action == .createAccount && tab.passwordOverlayState?.generatedPassword != nil
        }
        #expect(regGenShown)
        if let overlay = tab.passwordOverlayState,
           let expectedGenerated = overlay.generatedPassword
        {
            coordinator.fillGeneratedPassword(for: overlay)
            var genValues: [String: Any]?
            let genDeadline = Date().addingTimeInterval(2.5)
            while Date() < genDeadline {
                genValues = try await page.callPageJavaScript("""
                return {
                    pw1: document.getElementById('cn-pw1').value,
                    pw2: document.getElementById('cn-pw2').value
                };
                """) as? [String: Any]
                if (genValues?["pw1"] as? String) == expectedGenerated,
                   (genValues?["pw2"] as? String) == expectedGenerated
                {
                    break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            #expect(genValues?["pw1"] as? String == expectedGenerated)
            #expect(genValues?["pw2"] as? String == expectedGenerated)
        }

        _ = try await page.callPageJavaScript("""
        const phone = document.getElementById('cn-phone');
        const sms = document.getElementById('cn-sms');
        const pw1 = document.getElementById('cn-pw1');
        const pw2 = document.getElementById('cn-pw2');
        phone.focus(); phone.value = '13800138000'; phone.dispatchEvent(new Event('input', { bubbles: true }));
        sms.focus(); sms.value = '654321'; sms.dispatchEvent(new Event('input', { bubbles: true }));
        pw1.focus(); pw1.value = 'CnRegPass!789'; pw1.dispatchEvent(new Event('input', { bubbles: true }));
        pw2.focus(); pw2.value = 'CnRegPass!789'; pw2.dispatchEvent(new Event('input', { bubbles: true }));
        const go = document.getElementById('cn-otp-go');
        go.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true }));
        go.click();
        return true;
        """)

        let capturedCNOTP = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "CnRegPass!789"
        }
        #expect(capturedCNOTP)
        #expect(tab.pendingPasswordSave?.username == "13800138000")

        // Case 3: Nested Shadow DOM (2 levels) login capture.
        coordinator.dismissPendingSave()
        page.load(URLRequest(url: server.url(for: "/shadow")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const shell = document.getElementById('shell');
        const u = shell.shadowRoot.getElementById('sf-u').shadowRoot.querySelector('input');
        const p = shell.shadowRoot.getElementById('sf-p').shadowRoot.querySelector('input');
        const btn = shell.shadowRoot.getElementById('sf-btn');
        u.focus();
        u.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, composed: true, cancelable: true }));
        u.value = 'shadow@example.com'; u.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        p.focus();
        p.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, composed: true, cancelable: true }));
        p.value = 'ShadowPass!321'; p.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        btn.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, composed: true, cancelable: true }));
        btn.click();
        return true;
        """)

        let capturedShadow = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "ShadowPass!321"
        }
        #expect(capturedShadow)
        #expect(tab.pendingPasswordSave?.username == "shadow@example.com")

        // Case 5: Explicit autocomplete="new-password" under /login URL still offers strong password generation.
        coordinator.dismissPendingSave()
        page.load(URLRequest(url: server.url(for: "/login")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const p = document.getElementById('ts-pass');
        p.focus();
        p.click();
        return true;
        """)
        let newPassOverrideShown = await waitUntil(timeoutSeconds: 4.0) {
            tab.passwordOverlayState?.focus.action == .createAccount && tab.passwordOverlayState?.generatedPassword != nil
        }
        #expect(newPassOverrideShown)
        coordinator.dismissOverlay(notifyStop: true)

        // Case 4: In-place 2-step SPA login + history.pushState('/dashboard') route transition.
        coordinator.dismissPendingSave()
        page.load(URLRequest(url: server.url(for: "/twostep")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const e = document.getElementById('step-email');
        e.focus(); e.value = 'twostep-spa@example.com'; e.dispatchEvent(new Event('input', { bubbles: true }));
        document.getElementById('step-next').click();
        return true;
        """)
        try await Task.sleep(nanoseconds: 800_000_000)

        _ = try await page.callPageJavaScript("""
        const pw = document.getElementById('step-pass');
        pw.focus(); pw.value = 'TwoStepPass!99'; pw.dispatchEvent(new Event('input', { bubbles: true }));
        const done = document.getElementById('step-done');
        done.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true }));
        done.click();
        return true;
        """)

        let capturedTwoStepSPA = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "TwoStepPass!99"
        }
        #expect(capturedTwoStepSPA)
        #expect(tab.pendingPasswordSave?.username == "twostep-spa@example.com")

        // Case 6: Masked text input (-webkit-text-security: disc) detected & saved as password.
        coordinator.dismissPendingSave()
        page.load(URLRequest(url: server.url(for: "/masked")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const u = document.getElementById('mk-user');
        const p = document.getElementById('mk-pass');
        u.focus(); u.value = 'masked@example.com'; u.dispatchEvent(new Event('input', { bubbles: true }));
        p.focus(); p.value = 'MaskedPass!555'; p.dispatchEvent(new Event('input', { bubbles: true }));
        document.getElementById('mk-btn').click();
        return true;
        """)

        let capturedMasked = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "MaskedPass!555"
        }
        #expect(capturedMasked)
        #expect(tab.pendingPasswordSave?.username == "masked@example.com")

        // Verify coordinator falls back to pageURL when frameURL is about:srcdoc
        let srcdocURL = try #require(URL(string: "about:srcdoc"))
        let httpsPageURL = try #require(URL(string: "https://auth.example.com/signup"))
        var receivedAvailableJSON: String?
        coordinator.handleAutofillMessage(
            name: "getAvailableInputTypes",
            body: [:],
            frameURL: srcdocURL,
            pageURL: httpsPageURL,
            isMainFrame: false
        ) { reply, _ in
            receivedAvailableJSON = reply as? String
        }
        #expect(receivedAvailableJSON?.contains("\"credentials\"") == true)
    }

    @Test @MainActor func passwordSavePopoverAutoPresentsWhenButtonMountsAndAutoDismissesKeepingPendingState() async throws {
        let (tab, _) = try makeTestTab()
        let previousEnabled = SettingsStore.shared.passwordsEnabled
        SettingsStore.shared.passwordsEnabled = true
        defer { SettingsStore.shared.passwordsEnabled = previousEnabled }

        let hostingView = NSHostingView(
            rootView: URLBarPasswordButton(
                tab: tab,
                foregroundColor: .primary,
                autoDismissDelay: 0.25
            )
            .frame(width: 60, height: 40)
            .withTheme()
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.orderFront(nil)
        defer { window.close() }

        let url = try #require(URL(string: "https://login.example.com/signin"))
        tab.pendingPasswordSave = PendingPasswordSaveState(
            pageURL: url,
            normalizedHost: "login.example.com",
            username: "alice@example.com",
            password: "NewPassword!123",
            isUpdate: false,
            isInsecurePage: false,
            existingEntryID: nil
        )
        tab.isPasswordSavePopoverPresented = true

        // Popover should auto-present from a freshly mounted key button, then auto-collapse after autoDismissDelay.
        let autoDismissed = await waitUntil(timeoutSeconds: 2.0) {
            tab.isPasswordSavePopoverPresented == false
        }
        #expect(autoDismissed)
        // Pending credential must stay alive so the key icon remains visible for manual re-open.
        #expect(tab.pendingPasswordSave?.username == "alice@example.com")
    }

    @Test @MainActor func passThroughHostingViewClaimsPasswordAutofillOverlayAndTriggerHits() throws {
        let (tab, _) = try makeTestTab()
        let focus = PasswordBridgeFocusPayload(
            fieldID: "field-1",
            hostname: "example.com",
            action: .createAccount,
            fieldKind: .password,
            usernameFieldID: nil,
            passwordFieldIDs: [],
            rect: PasswordBridgeRect(originX: 120, originY: 140, width: 280, height: 40)
        )
        let overlay = PasswordAutofillOverlayState(
            focus: focus,
            savedPasswordEntries: [],
            emailSuggestions: [],
            generatedPassword: "Strong!Password123",
            selectedSuggestionIndex: 0
        )

        let root = Color.clear
            .allowsHitTesting(false)
            .overlay(alignment: .topLeading) {
                PasswordAutofillOverlayView(overlay: overlay, tab: tab)
            }
            .frame(width: 800, height: 600)

        let hosting = PassThroughHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        hosting.layoutSubtreeIfNeeded()

        // Overlay is placed at x=120..440, SwiftUI y=188..~294 (AppKit y = 600 - y ≈ 306..412).
        let insideOverlay = NSPoint(x: 200, y: 600 - 220)
        let outsideOverlay = NSPoint(x: 650, y: 600 - 450)
        #expect(hosting.hitTest(insideOverlay) != nil)
        #expect(hosting.hitTest(outsideOverlay) == nil)

        // Trigger button sits inside the right edge of the input rect: x ≈ 367..391, SwiftUI y ≈ 148..172.
        let triggerRoot = Color.clear
            .allowsHitTesting(false)
            .overlay(alignment: .topLeading) {
                PasswordAutofillTriggerView(overlay: overlay, tab: tab)
            }
            .frame(width: 800, height: 600)
        let triggerHosting = PassThroughHostingView(rootView: triggerRoot)
        window.contentView = triggerHosting
        triggerHosting.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        triggerHosting.layoutSubtreeIfNeeded()

        let insideTrigger = NSPoint(x: 379, y: 600 - 160)
        let outsideTrigger = NSPoint(x: 50, y: 600 - 50)
        #expect(triggerHosting.hitTest(insideTrigger) != nil)
        #expect(triggerHosting.hitTest(outsideTrigger) == nil)
    }

    @Test @MainActor func showAutofillParentTransitionsPendingSelectionBeforeReply() throws {
        let (tab, _) = try makeTestTab()
        let service = PasswordManagerService(
            serviceName: "com.linobrowser.tests.race.\(UUID().uuidString)",
            preload: false
        )
        let coordinator = PasswordAutofillCoordinator(tab: tab, passwordManager: service)
        let signupURL = try #require(URL(string: "https://example.com/signup"))

        let previousEnabled = SettingsStore.shared.passwordsEnabled
        let previousAutofill = SettingsStore.shared.passwordAutofillEnabled
        let previousProvider = SettingsStore.shared.passwordManagerProvider
        SettingsStore.shared.passwordsEnabled = true
        SettingsStore.shared.passwordAutofillEnabled = true
        SettingsStore.shared.passwordManagerProvider = .lino
        defer {
            SettingsStore.shared.passwordsEnabled = previousEnabled
            SettingsStore.shared.passwordAutofillEnabled = previousAutofill
            SettingsStore.shared.passwordManagerProvider = previousProvider
        }

        var pollReply: String?
        coordinator.handleAutofillMessage(
            name: "showAutofillParent",
            body: [
                "serializedInputContext": "{\"inputType\":\"credentials.password.new\"}",
                "inputLeft": 100,
                "inputTop": 100,
                "inputWidth": 240,
                "inputHeight": 36
            ],
            frameURL: signupURL,
            pageURL: signupURL,
            isMainFrame: true
        ) { _, _ in
            coordinator.handleAutofillMessage(
                name: "getSelectedCredentials",
                body: [:],
                frameURL: signupURL,
                pageURL: signupURL,
                isMainFrame: true
            ) { reply, _ in
                pollReply = reply as? String
            }
        }

        #expect(tab.passwordOverlayState?.generatedPassword != nil)
        #expect(pollReply == "{\"type\":\"none\"}")
    }

    @Test @MainActor func externalPasswordManagerModeSuppressesBuiltInAutofillAndYieldsPasskeysByDefault() {
        #expect(PasswordManagerProviderKind(persistedRawValue: "lino") == .lino)
        #expect(PasswordManagerProviderKind(persistedRawValue: "vellum") == .lino)
        #expect(PasswordManagerProviderKind(persistedRawValue: "bitwarden") == .externalExtension)
        #expect(PasswordManagerProviderKind(persistedRawValue: "onePassword") == .externalExtension)
        #expect(PasswordManagerProviderKind(persistedRawValue: "externalExtension") == .externalExtension)

        let settings = SettingsStore.shared
        let originalProvider = settings.passwordManagerProvider
        let originalPasswordsEnabled = settings.passwordsEnabled
        let originalPasskeyEnabled = settings.passkeyInterceptionEnabled
        let originalAllowPasskeyWithExternal = settings.allowBuiltInPasskeysWithExternalPasswordManager
        defer {
            settings.passwordManagerProvider = originalProvider
            settings.passwordsEnabled = originalPasswordsEnabled
            settings.passkeyInterceptionEnabled = originalPasskeyEnabled
            settings.allowBuiltInPasskeysWithExternalPasswordManager = originalAllowPasskeyWithExternal
        }

        settings.passwordsEnabled = true
        settings.passkeyInterceptionEnabled = true
        settings.allowBuiltInPasskeysWithExternalPasswordManager = false

        settings.passwordManagerProvider = .lino
        #expect(settings.effectiveBuiltInPasswordsEnabled == true)
        #expect(settings.effectivePasskeyInterceptionEnabled == true)

        settings.passwordManagerProvider = .externalExtension
        #expect(settings.effectiveBuiltInPasswordsEnabled == false)
        #expect(settings.effectivePasskeyInterceptionEnabled == false)

        settings.allowBuiltInPasskeysWithExternalPasswordManager = true
        #expect(settings.effectiveBuiltInPasswordsEnabled == false)
        #expect(settings.effectivePasskeyInterceptionEnabled == true)
    }

    @Test func externalPasswordManagerCatalogMatchesPresetsAndCommonExtensions() {
        let now = Date()
        let spaceID = UUID()

        let bitwarden = WebExtensionRecord(
            id: UUID(),
            spaceID: spaceID,
            name: "Bitwarden Password Manager",
            version: "2026.1",
            descriptionText: nil,
            manifestVersion: 3,
            permissions: ["nativeMessaging"],
            hostPatterns: ["<all_urls>"],
            sourcePath: "https://addons.mozilla.org/en-US/firefox/addon/bitwarden-password-manager/",
            sourceKind: .firefox,
            originalExtensionID: "{446900e4-71c2-419f-a6a7-df9c091e268b}",
            folderName: "bw",
            isEnabled: true,
            allowInPrivateBrowsing: false,
            installedAt: now,
            updatedAt: now
        )
        let keepass = WebExtensionRecord(
            id: UUID(),
            spaceID: spaceID,
            name: "KeePassXC-Browser",
            version: "1.9.0",
            descriptionText: nil,
            manifestVersion: 3,
            permissions: ["nativeMessaging"],
            hostPatterns: ["<all_urls>"],
            sourcePath: "oboonakemofpalcgghocfoadofidjkkk",
            sourceKind: .chrome,
            originalExtensionID: "oboonakemofpalcgghocfoadofidjkkk",
            folderName: "kp",
            isEnabled: true,
            allowInPrivateBrowsing: false,
            installedAt: now,
            updatedAt: now
        )
        let dashlane = WebExtensionRecord(
            id: UUID(),
            spaceID: spaceID,
            name: "Dashlane — Password Manager",
            version: "6.0",
            descriptionText: nil,
            manifestVersion: 3,
            permissions: [],
            hostPatterns: ["<all_urls>"],
            sourcePath: "/tmp/dashlane",
            sourceKind: .chrome,
            originalExtensionID: nil,
            folderName: "dl",
            isEnabled: true,
            allowInPrivateBrowsing: false,
            installedAt: now,
            updatedAt: now
        )
        let adBlocker = WebExtensionRecord(
            id: UUID(),
            spaceID: spaceID,
            name: "Dark Reader",
            version: "4.9",
            descriptionText: nil,
            manifestVersion: 3,
            permissions: [],
            hostPatterns: ["<all_urls>"],
            sourcePath: "/tmp/dr",
            sourceKind: .chrome,
            originalExtensionID: nil,
            folderName: "dr",
            isEnabled: true,
            allowInPrivateBrowsing: false,
            installedAt: now,
            updatedAt: now
        )

        #expect(ExternalPasswordManagerCatalog.preset(matching: bitwarden, originalExtensionID: bitwarden.originalExtensionID)?.id == "bitwarden")
        #expect(ExternalPasswordManagerCatalog.preset(matching: keepass, originalExtensionID: keepass.originalExtensionID)?.id == "keepassxc")
        #expect(ExternalPasswordManagerCatalog.isLikelyPasswordManagerExtension(dashlane, originalExtensionID: nil) == true)
        #expect(ExternalPasswordManagerCatalog.isLikelyPasswordManagerExtension(adBlocker, originalExtensionID: nil) == false)
    }

    // MARK: - Helpers

    @MainActor
    private func makeTestTab() throws -> (Lino.Tab, ModelContainer) {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)
        let tab = Lino.Tab(
            url: URL(string: "https://example.com")!,
            title: "Test",
            container: container,
            order: 0,
            tabManager: tabManager,
            isPrivate: false
        )
        return (tab, modelContainer)
    }

    @MainActor
    private func waitUntil(timeoutSeconds: Double, condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }
}
