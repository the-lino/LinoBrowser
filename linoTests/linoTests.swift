//
//  linoTests.swift
//  linoTests
//
//  Created by keni on 6/21/25.
//

import AppKit
import Combine
import FaviconFinder
import Foundation
import Network
import SwiftData
import SwiftUI
@testable import Lino
import Testing
@preconcurrency import WebKit

private final class RequestCountingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handledRequestCount = 0

    static func reset() {
        lock.lock()
        handledRequestCount = 0
        lock.unlock()
    }

    static var requestCount: Int {
        lock.lock()
        let count = handledRequestCount
        lock.unlock()
        return count
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        Self.handledRequestCount += 1
        Self.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://example.com/filter.txt")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("||ads.example^".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class LoopbackHTMLServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "lino.tests.loopback-http")
    private let routes: [String: String]
    let port: UInt16

    init(routes: [String: String], onRequest: ((String, String) -> Void)? = nil) throws {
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
            case .failed(let error):
                startError = error
                ready.signal()
            default:
                break
            }
        }

        listener.newConnectionHandler = { [routes, queue, onRequest] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let rawRequest = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let requestLine = rawRequest
                    .split(separator: "\r\n", maxSplits: 1)
                    .first
                    .map(String.init) ?? ""
                let path = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                onRequest?(path, rawRequest)
                let body = routes[path] ?? "<!doctype html><html><head><title>Not Found</title></head><body>404</body></html>"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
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

struct LinoTests {
    @Test func normalizesHostsForPasswordMatching() {
        #expect(PasswordManagerService.normalizeHost("WWW.Example.COM.") == "www.example.com")
        #expect(PasswordManagerService.normalizeHost(" login.example.com ") == "login.example.com")
    }

    @Test func normalizesOriginsForPasswordMatching() throws {
        let secureURL = try #require(URL(string: "https://WWW.Example.COM/login"))
        let defaultPortURL = try #require(URL(string: "https://example.com:443/account"))
        let customPortURL = try #require(URL(string: "https://example.com:8443/account"))
        let insecureURL = try #require(URL(string: "http://example.com/login"))
        let unsupportedURL = try #require(URL(string: "file:///tmp/index.html"))

        #expect(PasswordManagerService.normalizedOrigin(from: secureURL) == "https://www.example.com")
        #expect(PasswordManagerService.normalizedOrigin(from: defaultPortURL) == "https://example.com")
        #expect(PasswordManagerService.normalizedOrigin(from: customPortURL) == "https://example.com:8443")
        #expect(PasswordManagerService.normalizedOrigin(from: insecureURL) == "http://example.com")
        #expect(PasswordManagerService.normalizedOrigin(from: unsupportedURL) == nil)
    }

    @Test func generatesStrongPasswords() {
        let password = PasswordManagerService.generateStrongPassword()

        #expect(password.count >= 12)
        #expect(password.contains("-") || password.rangeOfCharacter(from: .decimalDigits) != nil)
    }

    @Test func warnsBeforeSavingPasswordsOnInsecurePages() throws {
        let insecureURL = try #require(URL(string: "http://example.com/login"))

        let prompt = PasswordAutofillCoordinator.savePromptDetails(
            for: insecureURL,
            username: "alice@example.com",
            normalizedHost: "example.com",
            isUpdate: false
        )

        #expect(prompt.showsSecurityWarning)
        #expect(prompt.title == L10n.string("Save Password on Insecure Page"))
        #expect(prompt.confirmButtonTitle == L10n.string("Save Anyway"))
        #expect(prompt.neverButtonTitle == L10n.string("Never on This Site"))
        #expect(prompt.message == L10n.format(
            "This page uses an insecure connection (http://), so other people on the network may be able to read the password. Do you still want to save the password for %@?",
            "alice@example.com"
        ))
    }

    @Test func keepsStandardPromptOnSecurePages() throws {
        let secureURL = try #require(URL(string: "https://example.com/login"))

        let prompt = PasswordAutofillCoordinator.savePromptDetails(
            for: secureURL,
            username: "",
            normalizedHost: "example.com",
            isUpdate: true
        )

        #expect(prompt.showsSecurityWarning == false)
        #expect(prompt.title == L10n.string("Update Password"))
        #expect(prompt.confirmButtonTitle == L10n.string("Update Password"))
        #expect(prompt.neverButtonTitle == L10n.string("Never on This Site"))
        #expect(prompt.message == L10n.format("Update the saved password for %@?", "example.com"))
    }

    @Test func recognizesEmailUsernamesForSignupSuggestions() {
        #expect(PasswordManagerService.looksLikeEmail("alice@example.com"))
        #expect(PasswordManagerService.looksLikeEmail(" alice@example.com "))
        #expect(PasswordManagerService.looksLikeEmail("alice") == false)
        #expect(PasswordManagerService.looksLikeEmail("alice@localhost") == false)
    }

    @Test func limitsSignupSuggestionsByFocusedFieldKind() {
        let entry = SavedPasswordSummary(
            metadata: SavedPasswordMetadata(
                id: "entry-1",
                origin: "https://example.com",
                host: "example.com",
                username: "saved@example.com",
                createdAt: .distantPast,
                updatedAt: .distantPast,
                lastUsedAt: nil
            ),
            persistentReference: Data()
        )
        let emailSuggestion = PasswordEmailSuggestion(
            email: "person@example.com",
            host: "another.com",
            lastUsedAt: nil,
            updatedAt: .distantPast
        )

        let passwordFocus = PasswordBridgeFocusPayload(
            fieldID: "password-field",
            hostname: "example.com",
            action: .createAccount,
            fieldKind: .password,
            usernameFieldID: "email-field",
            passwordFieldIDs: ["password-field"],
            rect: PasswordBridgeRect(originX: 0, originY: 0, width: 100, height: 20)
        )
        let passwordSuggestions = PasswordAutofillCoordinator.resolveSuggestions(
            for: passwordFocus,
            matchingEntries: [entry],
            emailSuggestions: [emailSuggestion],
            generatedPassword: "StrongPass123!"
        )

        #expect(passwordSuggestions.generatedPassword == "StrongPass123!")
        #expect(passwordSuggestions.savedPasswordEntries.isEmpty)
        #expect(passwordSuggestions.emailSuggestions.isEmpty)

        let emailFocus = PasswordBridgeFocusPayload(
            fieldID: "email-field",
            hostname: "example.com",
            action: .createAccount,
            fieldKind: .email,
            usernameFieldID: "email-field",
            passwordFieldIDs: ["password-field"],
            rect: PasswordBridgeRect(originX: 0, originY: 0, width: 100, height: 20)
        )
        let emailSuggestions = PasswordAutofillCoordinator.resolveSuggestions(
            for: emailFocus,
            matchingEntries: [entry],
            emailSuggestions: [emailSuggestion],
            generatedPassword: "StrongPass123!"
        )

        #expect(emailSuggestions.generatedPassword == nil)
        #expect(emailSuggestions.savedPasswordEntries.isEmpty)
        #expect(emailSuggestions.emailSuggestions == [emailSuggestion])
    }

    @Test @MainActor func storesPrivacySettingsPerSpaceIndependently() {
        let store = SettingsStore.shared
        let firstContainerID = UUID()
        let secondContainerID = UUID()
        let baselineSecondSettings = store.privacySettings(for: secondContainerID)

        defer {
            store.removeContainerSettings(for: firstContainerID)
            store.removeContainerSettings(for: secondContainerID)
        }

        let updatedSettings = SpacePrivacySettings(
            blockThirdPartyTrackers: true,
            blockFingerprinting: true,
            adBlocking: true,
            adBlock: SpaceAdBlockSettings(enabled: true),
            cookiesPolicy: .blockThirdParty
        )

        store.setPrivacySettings(updatedSettings, for: firstContainerID)

        #expect(store.privacySettings(for: firstContainerID) == updatedSettings)
        #expect(store.privacySettings(for: secondContainerID) == baselineSecondSettings)
    }

    @Test @MainActor func removingContainerSettingsResetsSpacePrivacyOverrides() {
        let store = SettingsStore.shared
        let containerID = UUID()
        let baselineSettings = store.privacySettings(for: containerID)

        defer {
            store.removeContainerSettings(for: containerID)
        }

        var updatedSettings = baselineSettings
        updatedSettings.cookiesPolicy = baselineSettings.cookiesPolicy == .blockAll ? .allowAll : .blockAll
        updatedSettings.adBlocking.toggle()

        store.setPrivacySettings(updatedSettings, for: containerID)
        #expect(store.privacySettings(for: containerID) == updatedSettings)

        store.removeContainerSettings(for: containerID)
        #expect(store.privacySettings(for: containerID) == baselineSettings)
    }

    @Test func spacePrivacySettingsDefaultToFingerprintingOffAndCookiesAllowed() {
        let defaults = SpacePrivacySettings()

        #expect(!defaults.blockFingerprinting)
        #expect(defaults.cookiesPolicy == .allowAll)
    }

    @Test func fingerprintingEnabledSpacesGenerateProtectionScripts() {
        let disabledScripts = BrowserPrivacyService.privacyScripts(
            for: SpacePrivacySettings(blockFingerprinting: false)
        )
        let enabledScripts = BrowserPrivacyService.privacyScripts(
            for: SpacePrivacySettings(blockFingerprinting: true)
        )

        #expect(disabledScripts.isEmpty)
        #expect(enabledScripts.count == 1)
        #expect(enabledScripts.first?.source.isEmpty == false)
    }

    @Test func fingerprintingScriptDoesNotDependOnCookiePolicy() {
        let allowAllScript = BrowserPrivacyService.privacyScripts(
            for: SpacePrivacySettings(blockFingerprinting: true, cookiesPolicy: .allowAll)
        ).first?.source
        let blockAllScript = BrowserPrivacyService.privacyScripts(
            for: SpacePrivacySettings(blockFingerprinting: true, cookiesPolicy: .blockAll)
        ).first?.source

        #expect(allowAllScript == blockAllScript)
    }

    @Test func balancedFingerprintingProfileIsInternallyCoherent() {
        let profile = FingerprintingProtectionProfile.balanced

        #expect(profile.language == profile.languages.first)
        #expect(profile.availWidth <= profile.screenWidth)
        #expect(profile.availHeight <= profile.screenHeight)
        #expect(profile.devicePixelRatio > 0)
        #expect(profile.platform == "MacIntel")
        #expect(profile.vendor == "Apple Computer, Inc.")
        #expect(profile.mediaDeviceKinds == ["audioinput", "audiooutput", "videoinput"])
    }

    @Test func fingerprintingScriptIncludesBalancedSurfaceNormalization() {
        let script = BrowserPrivacyService.fingerprintingProtectionScriptSource()

        #expect(script.contains("hardwareConcurrency"))
        #expect(script.contains("devicePixelRatio"))
        #expect(script.contains("enumerateDevices"))
        #expect(script.contains("toDataURL"))
        #expect(script.contains("OfflineAudioContext"))
        #expect(script.contains("WebGLRenderingContext"))
    }

    @Test func normalizesAndResolvesHomeShortcut() {
        #expect(HomeShortcutsStore.normalizeURLString("github.com") == "https://github.com")
        #expect(HomeShortcutsStore.normalizeURLString("https://apple.com/mac") == "https://apple.com/mac")
        #expect(HomeShortcutsStore.normalizeURLString("   ") == nil)
        #expect(HomeShortcutsStore.resolveTitle(title: "", urlString: "https://www.github.com") == "github.com")
        #expect(HomeShortcutsStore.resolveTitle(title: "GitHub", urlString: "https://github.com") == "GitHub")
    }

    @Test @MainActor func passkeyCBORAndRPIDValidationWorkCorrectly() throws {
        #expect(LinoPasskeyAuthenticator.isValidRPID("github.com", forPageHost: "github.com"))
        #expect(LinoPasskeyAuthenticator.isValidRPID("github.com", forPageHost: "gist.github.com"))
        #expect(!LinoPasskeyAuthenticator.isValidRPID("github.com", forPageHost: "evil-github.com"))
        #expect(!LinoPasskeyAuthenticator.isValidRPID("com", forPageHost: "example.com"))

        let x = Data(repeating: 0x11, count: 32)
        let y = Data(repeating: 0x22, count: 32)
        let cose = WebAuthnCBOREncoder.encodeCOSEP256PublicKey(x: x, y: y)
        // Major type 5 map with 5 entries => leading byte 0xA5
        #expect(cose.first == 0xA5)

        let attObj = WebAuthnCBOREncoder.encodeNoneAttestationObject(authData: Data(repeating: 0xAA, count: 37))
        // Major type 5 map with 3 entries => leading byte 0xA3
        #expect(attObj.first == 0xA3)
    }

    @Test @MainActor func passkeyRoundtripCreateSignAndDeleteWithProtectedFiles() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-passkey-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let metadataURL = tempDir.appendingPathComponent("passkeys-metadata.json")
        let keysDir = tempDir.appendingPathComponent("passkeys", isDirectory: true)
        let spaceID = UUID()

        let auth = LinoPasskeyAuthenticator(
            metadataURL: metadataURL,
            keysDirectoryURL: keysDir,
            forceSoftwareKeys: true
        )

        let createResult = try auth.createCredential(
            rpID: "webauthn.io",
            rpName: "webauthn.io",
            origin: "https://webauthn.io",
            crossOrigin: false,
            challengeBase64URL: "AQIDBAUG",
            userIDBase64URL: "dXNlci0x",
            userName: "alice@example.com",
            userDisplayName: "Alice",
            spaceID: spaceID
        )

        #expect(createResult["ok"] as? Bool == true)
        #expect(createResult["authenticatorAttachment"] as? String == "platform")
        let credID = try #require(createResult["id"] as? String)
        #expect(auth.passkeys.count == 1)

        let keyFile = keysDir.appendingPathComponent("\(credID).key")
        #expect(FileManager.default.fileExists(atPath: keyFile.path))
        let perms = (try FileManager.default.attributesOfItem(atPath: keyFile.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let summary = try #require(auth.passkeys.first)
        let getResult = try auth.signAssertion(
            for: summary,
            origin: "https://webauthn.io",
            crossOrigin: true,
            challengeBase64URL: "BwgJCgsM"
        )
        #expect(getResult["ok"] as? Bool == true)
        let clientDataB64 = try #require(getResult["clientDataJSON"] as? String)
        let clientData = try #require(Base64URL.decode(clientDataB64))
        let clientDataObj = try #require(JSONSerialization.jsonObject(with: clientData) as? [String: Any])
        #expect(clientDataObj["crossOrigin"] as? Bool == true)
        #expect(clientDataObj["type"] as? Bool == nil)
        #expect(clientDataObj["type"] as? String == "webauthn.get")

        auth.deletePasskey(summary)
        #expect(auth.passkeys.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: keyFile.path))
    }

    @Test func passkeyScriptShimIsLeanAndIncludesToJSON() {
        let script = PasskeyScriptBuilder.buildScriptSource(platformAvailable: true)
        #expect(script.contains("toJSON()"))
        #expect(script.contains("getClientCapabilities"))
        #expect(script.contains("isUserVerifyingPlatformAuthenticatorAvailable"))
        #expect(script.contains("AuthenticatorAssertionResponse.prototype"))
        #expect(script.contains("AuthenticatorAttestationResponse.prototype"))
        #expect(script.contains("proto !== 'https:' && proto !== 'http:'"))
        #expect(!script.contains("MutationObserver"))
        #expect(!script.contains("setInterval"))
    }

    @Test func browserScriptsAvoidPollingIntervalsAndPerElementObservers() {
        let scripts = LinoBrowserScripts.userScripts()
        let navScript = scripts.first(where: { $0.name == "lino-navigation" })

        #expect(navScript != nil)
        #expect(navScript?.source.contains("setInterval") == false)
        #expect(navScript?.source.contains("hashchange") == true)
        #expect(navScript?.source.contains("watchRemoval") == false)
        #expect(navScript?.source.contains("trackedMediaElements") == true)
        #expect(navScript?.source.contains("addEventListener('scroll'") == false)
        #expect(navScript?.source.contains("pendingReplaceStateOnly") == true)
        #expect(navScript?.source.contains("addEventListener('mouseover'") == false)
    }

    @Test @MainActor func profileCookiePolicySkipsRedundantReapplication() async {
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        await withCheckedContinuation { continuation in
            profile.applyCookiePolicyIfNeeded(.allowAll) {
                continuation.resume()
            }
        }

        var secondCompletedSynchronously = false
        profile.applyCookiePolicyIfNeeded(.allowAll) {
            secondCompletedSynchronously = true
        }

        #expect(secondCompletedSynchronously)
    }

    @Test @MainActor func browserPageSetsCustomUserAgentWithoutDoublingAndDeallocatesWithoutTeardown() {
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        weak var weakPage: BrowserPage?
        autoreleasepool {
            let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
            weakPage = page
            let ua = page.customUserAgent ?? ""
            #expect(ua == MacDevicePreset.defaultSafariUA)
            #expect(ua.contains("Safari/"))
            #expect(!ua.contains("Version/18.3"))
            #expect(ua.components(separatedBy: "Mozilla/5.0").count == 2)
        }
        // WKWebView wrapper avoids retain cycles and deallocates cleanly without teardown()
        #expect(weakPage == nil)
    }

    @Test func browserEnvironmentScriptReusesIntlFormatterAndHasNoFontHooks() {
        var settings = SpaceEnvironmentSettings(isIsolationEnabled: true, devicePresetId: "mbp16-m4max-16c")
        settings.timezoneMode = .custom("America/New_York")
        settings.languageMode = .followTimezone
        let first = BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings, fingerprintSeed: 42)
        let second = BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings, fingerprintSeed: 42)
        let otherSeed = BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings, fingerprintSeed: 99)

        #expect(first == second)
        #expect(first != otherSeed)
        #expect(first.contains("lino-space-42"))
        // Timezone and font isolation run natively in WebKit C++ (_WKProcessPoolConfiguration.setTimeZoneOverride:
        // and _setShouldAllowUserInstalledFonts:), with zero JS Date/fontFamily/setProperty/Worker Blob hooks.
        #expect(!first.contains("getOffsetFmt"))
        #expect(!first.contains("fontFamily"))
        #expect(!first.contains("setProperty"))
        #expect(!first.contains("BroadcastChannel"))
    }

    @Test func singBoxConfigEnablesDNSCacheAndPreferIPv4() throws {
        let node = ProxyNode(name: "Test", protocolType: .socks5, server: "127.0.0.1", port: 1080)
        let data = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 12349,
            binding: .node(node),
            savedProxies: [],
            physicalInterface: nil
        )
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let dns = try #require(json["dns"] as? [String: Any])
        #expect(dns["cache_capacity"] as? Int == 4096)
        #expect(dns["strategy"] as? String == "prefer_ipv4")
    }

    @Test func emojiPickerParsesCompactFormat() throws {
        let compactJSON = """
        [["Smileys", [["😀", "grinning face"], ["🔥", "fire"]]]]
        """.data(using: .utf8)!
        let parsed = try EmojiViewModel.parseEmojiData(compactJSON)
        #expect(parsed.count == 1)
        #expect(parsed[0].category == "Smileys")
        #expect(parsed[0].emojis.count == 2)
        #expect(parsed[0].emojis[1].emoji == "🔥")
        #expect(parsed[0].emojis[1].searchName == "fire")
    }

    @Test func faviconCandidateRankingPrefersRegularIconsOverAppleTouchAndSupportsSVGFallback() throws {
        let icon16 = FaviconURL(
            source: try #require(URL(string: "https://example.com/icon-16.png")),
            format: .icon,
            sourceType: .html,
            htmlSizeTag: "16x16"
        )
        let icon64 = FaviconURL(
            source: try #require(URL(string: "https://example.com/icon-64.png")),
            format: .icon,
            sourceType: .html,
            htmlSizeTag: "64x64"
        )
        let appleTouch = FaviconURL(
            source: try #require(URL(string: "https://example.com/apple-touch-icon.png")),
            format: .appleTouchIcon,
            sourceType: .html,
            htmlSizeTag: "180x180"
        )
        let svgIcon = FaviconURL(
            source: try #require(URL(string: "https://example.com/favicon.svg")),
            format: .icon,
            sourceType: .html
        )

        let ranked = FaviconService.rankedCandidateURLs(from: [appleTouch, svgIcon, icon16, icon64, icon64])
        #expect(ranked.count == 4)
        #expect(ranked.first?.source.absoluteString == "https://example.com/icon-64.png")
        #expect(ranked.last?.source.absoluteString == "https://example.com/apple-touch-icon.png")

        // Bilibili-style: shortcut icon beats apple-touch-icon video thumbnail.
        let bilibiliShortcut = FaviconURL(
            source: try #require(URL(string: "https://i0.hdslb.com/bfs/static/jinkela/long/images/favicon.ico")),
            format: .shortcutIcon,
            sourceType: .html
        )
        let bilibiliThumb = FaviconURL(
            source: try #require(URL(string: "https://i1.hdslb.com/bfs/archive/thumb.jpg")),
            format: .appleTouchIcon,
            sourceType: .html
        )
        let bilibiliRanked = FaviconService.rankedCandidateURLs(from: [bilibiliThumb, bilibiliShortcut])
        #expect(bilibiliRanked.first?.source == bilibiliShortcut.source)
    }

    @Test func faviconCacheKeyPreservesNonDefaultPortsAndDetectsSVG() throws {
        let cambly = try #require(URL(string: "https://www.cambly.com/english"))
        #expect(FaviconService.cacheKey(for: cambly) == "cambly.com")

        let defaultHTTPSPort = try #require(URL(string: "https://example.com:443/page"))
        #expect(FaviconService.cacheKey(for: defaultHTTPSPort) == "example.com")

        let local3000 = try #require(URL(string: "http://localhost:3000/app"))
        let local8080 = try #require(URL(string: "http://localhost:8080/app"))
        #expect(FaviconService.cacheKey(for: local3000) == "localhost_3000")
        #expect(FaviconService.cacheKey(for: local8080) == "localhost_8080")

        let svgURL = try #require(URL(string: "https://example.com/icon.svg"))
        let pngURL = try #require(URL(string: "https://example.com/icon"))
        let svgData = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".utf8)
        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        #expect(FaviconService.looksLikeSVG(data: Data(), url: svgURL, mimeType: nil))
        #expect(FaviconService.looksLikeSVG(data: Data(), url: pngURL, mimeType: "image/svg+xml"))
        #expect(FaviconService.looksLikeSVG(data: svgData, url: pngURL, mimeType: "application/octet-stream"))
        #expect(!FaviconService.looksLikeSVG(data: pngData, url: pngURL, mimeType: "image/png"))
    }

    @Test func faviconOriginCandidatesPreserveWWWAndCustomPorts() throws {
        let camblyPage = try #require(URL(string: "https://www.cambly.com/english"))
        let camblyOrigins = FaviconService.siteCandidateOrigins(for: "cambly.com", pageURL: camblyPage)
        #expect(camblyOrigins.first?.absoluteString == "https://www.cambly.com")
        #expect(camblyOrigins.map(\.absoluteString).contains("https://cambly.com"))

        let localPage = try #require(URL(string: "http://localhost:3000/app"))
        let localOrigins = FaviconService.siteCandidateOrigins(for: "localhost", pageURL: localPage)
        #expect(localOrigins.first?.absoluteString == "http://localhost:3000")

        let bareApexOrigins = FaviconService.siteCandidateOrigins(for: "cambly.com", pageURL: nil)
        #expect(bareApexOrigins.map(\.absoluteString) == ["https://cambly.com", "https://www.cambly.com"])
    }

    @Test func navigationScriptPrioritizesRegularRasterIconsAndObservesHeadIcons() {
        let navScript = LinoBrowserScripts.userScripts().first(where: { $0.name == "lino-navigation" })
        let source = navScript?.source ?? ""
        #expect(source.contains("const tierBase = isRegularIcon ? 1000 : 500;"))
        #expect(!source.contains("score = 260;"))
        #expect(source.contains("let cachedFaviconHref = extractFaviconHref();"))
        #expect(source.contains("pendingForce = true;"))
        #expect(source.contains("observeIconLink"))
    }

    @Test @MainActor func localFavIconCacheNotifyUpdatedClearsMissingAndNotifies() throws {
        let url = try #require(URL(string: "file:///tmp/lino-favicon-cache-test-\(UUID().uuidString).png"))
        var received: [URL] = []
        let cancellable = LocalFavIconCache.didUpdate.sink { received.append($0) }
        defer { cancellable.cancel() }

        LocalFavIconCache.markMissing(url)
        #expect(LocalFavIconCache.isKnownMissing(url))

        LocalFavIconCache.notifyUpdated(url)
        #expect(!LocalFavIconCache.isKnownMissing(url))
        #expect(received == [url])
    }

    @Test @MainActor func localFavIconCacheClearMissingPreservesCachedImage() throws {
        let url = try #require(URL(string: "file:///tmp/lino-favicon-clear-missing-\(UUID().uuidString).png"))
        let image = NSImage(size: NSSize(width: 16, height: 16))
        LocalFavIconCache.shared.setObject(image, forKey: url as NSURL, cost: 16 * 16 * 4)
        defer { LocalFavIconCache.invalidate(url) }

        LocalFavIconCache.markMissing(url)
        #expect(LocalFavIconCache.isKnownMissing(url))

        LocalFavIconCache.clearMissing(url)
        #expect(!LocalFavIconCache.isKnownMissing(url))
        #expect(LocalFavIconCache.shared.object(forKey: url as NSURL) === image)
    }

    @Test func localFavIconCacheDetectsDarkMonochromeGlyphsOnly() throws {
        func makeIcon(draw: (CGContext, CGRect) -> Void) throws -> CGImage {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let ctx = try #require(CGContext(
                data: nil,
                width: 32,
                height: 32,
                bitsPerComponent: 8,
                bytesPerRow: 32 * 4,
                space: colorSpace,
                bitmapInfo: info
            ))
            let rect = CGRect(x: 0, y: 0, width: 32, height: 32)
            ctx.clear(rect)
            draw(ctx, rect)
            return try #require(ctx.makeImage())
        }

        // GitHub-like dark circle with transparent cutout -> dark monochrome template.
        let darkGlyph = try makeIcon { ctx, rect in
            ctx.setFillColor(red: 0.14, green: 0.16, blue: 0.18, alpha: 1.0)
            ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 2))
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: rect.insetBy(dx: 10, dy: 10))
        }
        #expect(LocalFavIconCache.detectDarkMonochromeTemplate(darkGlyph) == true)

        // Bright red brand icon -> must NOT be inverted/tinted.
        let colorfulIcon = try makeIcon { ctx, rect in
            ctx.setFillColor(red: 0.95, green: 0.1, blue: 0.1, alpha: 1.0)
            ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 2))
        }
        #expect(LocalFavIconCache.detectDarkMonochromeTemplate(colorfulIcon) == false)

        // White/light monochrome glyph -> already readable on dark surfaces.
        let lightGlyph = try makeIcon { ctx, rect in
            ctx.setFillColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1.0)
            ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 2))
        }
        #expect(LocalFavIconCache.detectDarkMonochromeTemplate(lightGlyph) == false)

        // Dark badge containing a bright white inner logo -> already readable, must NOT flatten to solid white.
        let darkBadgeWithWhiteLogo = try makeIcon { ctx, rect in
            ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1.0)
            ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 2))
            ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            ctx.fillEllipse(in: rect.insetBy(dx: 9, dy: 9))
        }
        #expect(LocalFavIconCache.detectDarkMonochromeTemplate(darkBadgeWithWhiteLogo) == false)
    }

    @Test func bundledEmojiSetParsesCleanlyInCompactFormat() throws {
        let url = try #require(Bundle.main.url(forResource: "emoji-set", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let categories = try EmojiViewModel.parseEmojiData(data)
        #expect(categories.count == 7)
        let total = categories.reduce(0) { $0 + $1.emojis.count }
        #expect(total > 1500)
    }

    @Test func attachmentResponseDetectsContentDispositionAttachment() throws {
        let url = try #require(URL(string: "https://example.com/export.json"))
        let attachment = try #require(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Disposition": "attachment; filename=\"results.json\""]
        ))
        let upperAttachment = try #require(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["content-disposition": " ATTACHMENT "]
        ))
        let inline = try #require(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Disposition": "inline; filename=\"preview.pdf\""]
        ))
        let plain = URLResponse(url: url, mimeType: "application/json", expectedContentLength: 10, textEncodingName: "utf-8")

        #expect(BrowserPage.isAttachmentResponse(attachment))
        #expect(BrowserPage.isAttachmentResponse(upperAttachment))
        #expect(!BrowserPage.isAttachmentResponse(inline))
        #expect(!BrowserPage.isAttachmentResponse(plain))
    }

    @Test @MainActor func downloadManagerSanitizesAndPrefersExplicitFilename() {
        #expect(
            DownloadManager.sanitizedFilename(preferred: "results.json", suggested: "Unknown.json") == "results.json"
        )
        #expect(
            DownloadManager.sanitizedFilename(preferred: "   ", suggested: "report.csv") == "report.csv"
        )
        #expect(
            DownloadManager.sanitizedFilename(preferred: "../evil/path:name.json", suggested: "fallback.json") == "path-name.json"
        )
        #expect(
            DownloadManager.sanitizedFilename(preferred: nil, suggested: "") == "download"
        )
    }

    @Test @MainActor func toastManagerDismissAllowsReplacingDownloadToast() {
        let manager = ToastManager()
        manager.defaultDuration = 60
        let downloadingID = manager.show("Downloading file.pdf", type: .info, icon: .system("arrow.down.circle"))
        #expect(manager.toasts.count == 1)
        #expect(manager.toasts[0].id == downloadingID)

        manager.dismiss(id: downloadingID)
        manager.show("Downloaded file.pdf", icon: .system("checkmark.circle"))

        #expect(manager.toasts.count == 1)
        #expect(manager.toasts[0].message == "Downloaded file.pdf")
        #expect(manager.toasts[0].id != downloadingID)
    }

    @Test @MainActor func passThroughHostingViewDoesNotClaimEmptyHits() {
        let hosting = PassThroughHostingView(
            rootView: Color.clear
                .allowsHitTesting(false)
                .frame(width: 200, height: 200)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        hosting.layoutSubtreeIfNeeded()

        // Empty / non-interactive content must pass through so sidebar chrome stays clickable.
        #expect(hosting.hitTest(NSPoint(x: 100, y: 100)) == nil)
    }

    @Test @MainActor func passThroughHostingViewDoesNotClaimDisabledSpacerRegion() {
        // Spacer with allowsHitTesting(false) must not invent a hit target.
        // File drops themselves are owned by FileDropOverlayView, not this heuristic.
        let hosting = PassThroughHostingView(
            rootView: HStack(spacing: 0) {
                Color.clear.frame(width: 10).allowsHitTesting(false)
                Spacer().allowsHitTesting(false)
            }
            .frame(width: 400, height: 300)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        hosting.layoutSubtreeIfNeeded()

        #expect(hosting.hitTest(NSPoint(x: 200, y: 150)) == nil)
        #expect(hosting.hitTest(NSPoint(x: 5, y: 150)) == nil)
    }

    @Test @MainActor func passThroughHostingViewKeepsInteractiveScrimHits() {
        let hosting = PassThroughHostingView(
            rootView: OverlayScrimRepresentable(opacity: 0.4) {}
                .frame(width: 300, height: 200)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        hosting.layoutSubtreeIfNeeded()

        // Dialog / launcher dimmers must remain clickable — no file-drag pasteboard bypass.
        #expect(hosting.hitTest(NSPoint(x: 150, y: 100)) != nil)
        #expect(hosting.registeredDraggedTypes.isEmpty)
    }

    @Test @MainActor func passThroughHostingViewClaimsDialogButtonsWhenModalScrimPresent() {
        // Mirrors DialogsOverlay: full-bleed scrim + compact chrome on top.
        // SwiftUI often hit-tests the full-bleed ZStack for button clicks; modal mode
        // must still claim those hits so Cancel/Save are not dead.
        let hosting = PassThroughHostingView(
            rootView: ZStack {
                OverlayScrimRepresentable(opacity: 0.4) {}
                VStack {
                    Text("Create a new Space")
                    HStack {
                        LinoButton(label: "Cancel", variant: .secondary, action: {})
                        Spacer()
                        LinoButton(label: "Save", isDisabled: true, action: {})
                    }
                }
                .padding(16)
                .frame(width: 280, height: 160)
                .background(Color.gray.opacity(0.2))
            }
            .frame(width: 800, height: 600)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        hosting.layoutSubtreeIfNeeded()

        #expect(hosting.hitTest(NSPoint(x: 400, y: 300)) != nil)
        #expect(hosting.hitTest(NSPoint(x: 120, y: 120)) != nil)
        #expect(hosting.hitTest(NSPoint(x: 680, y: 120)) != nil)
    }

    @Test @MainActor func passThroughHostingViewRefusesFileDragDestination() {
        let hosting = PassThroughHostingView(
            rootView: Color.clear
                .allowsHitTesting(false)
                .frame(width: 200, height: 200)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        hosting.viewDidMoveToWindow()

        // Overlay hosts must never become Finder → page drag destinations.
        #expect(hosting.registeredDraggedTypes.isEmpty)
    }

    @Test @MainActor func fileDropOverlayPassesClicksAndRegistersFileTypes() {
        let overlay = FileDropOverlayView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        // Idle / click / scroll: never claim and never query the drag pasteboard via IPC.
        #expect(overlay.hitTest(NSPoint(x: 200, y: 150)) == nil)
        var pasteboardReads = 0
        let readPasteboard: () -> [NSPasteboard.PasteboardType]? = {
            pasteboardReads += 1
            return [.fileURL]
        }
        #expect(FileDropOverlayView.shouldClaimHitTest(eventType: .scrollWheel, pasteboardTypes: readPasteboard()) == false)
        #expect(FileDropOverlayView.shouldClaimHitTest(eventType: .mouseMoved, pasteboardTypes: readPasteboard()) == false)
        #expect(FileDropOverlayView.shouldClaimHitTest(eventType: .leftMouseDown, pasteboardTypes: readPasteboard()) == false)
        #expect(FileDropOverlayView.shouldClaimHitTest(eventType: .leftMouseUp, pasteboardTypes: readPasteboard()) == false)
        #expect(pasteboardReads == 0)
        #expect(FileDropOverlayView.shouldClaimHitTest(eventType: .leftMouseDragged, pasteboardTypes: nil) == false)
        #expect(FileDropOverlayView.shouldClaimHitTest(eventType: .leftMouseDragged, pasteboardTypes: readPasteboard()))
        #expect(pasteboardReads == 1)
        #expect(overlay.registeredDraggedTypes.contains(.fileURL))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let blocker = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView?.addSubview(webView)
        window.contentView?.addSubview(blocker)
        window.contentView?.addSubview(overlay)
        overlay.activeWebViewProvider = { webView }

        #expect(overlay.isHidden == false)
        #expect(overlay.webViewUnderPoint(NSPoint(x: 200, y: 150)) === webView)
        #expect(overlay.isHidden == false)

        // Hidden ancestor (e.g. pageHostView hidden under StatusPageView) must not receive drops.
        let hiddenHost = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        hiddenHost.isHidden = true
        let hiddenWebView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        hiddenHost.addSubview(hiddenWebView)
        window.contentView?.addSubview(hiddenHost)
        blocker.removeFromSuperview()
        webView.removeFromSuperview()
        overlay.activeWebViewProvider = { hiddenWebView }
        #expect(overlay.webViewUnderPoint(NSPoint(x: 200, y: 150)) == nil)
    }

    @Test @MainActor func fileDropOverlayRewritesWebKitNoneAndPrepareFalse() {
        // mygo: intermediary must not forward WebKit's async none/false to AppKit.
        #expect(FileDropOverlayView.operationForPageForward(webKitAnswer: [], sourceMask: .copy) == .copy)
        #expect(FileDropOverlayView.operationForPageForward(webKitAnswer: .copy, sourceMask: .generic) == .copy)
        #expect(FileDropOverlayView.acceptPrepareForPageForward(hasWebView: true))
        #expect(FileDropOverlayView.acceptPrepareForPageForward(hasWebView: false) == false)
    }

    @Test @MainActor func fileDropOverlayHitTestsFlippedContentViewWithoutDoubleFlip() {
        // Mirrors SwiftUI WindowGroup whose root contentView is a flipped NSHostingView.
        final class FlippedContentView: NSView {
            override var isFlipped: Bool { true }
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let flippedContent = FlippedContentView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = flippedContent

        // Top 100pt in flipped coordinates (y: 0..100 -> window y: 200..300) is chrome;
        // bottom 200pt in flipped coordinates (y: 100..300 -> window y: 0..200) is WKWebView.
        let topBar = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        let webView = WKWebView(frame: NSRect(x: 0, y: 100, width: 400, height: 200))
        let overlay = FileDropOverlayView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        flippedContent.addSubview(topBar)
        flippedContent.addSubview(webView)
        flippedContent.addSubview(overlay)

        // Window point (200, 50) is in the bottom WKWebView; (200, 250) is in the top bar.
        #expect(overlay.webViewUnderPoint(NSPoint(x: 200, y: 50)) === webView)
        #expect(overlay.webViewUnderPoint(NSPoint(x: 200, y: 250)) == nil)

        // Self-healing: if dragged types were ever stripped while idle, recoverIfIdle restores them.
        overlay.unregisterDraggedTypes()
        #expect(overlay.registeredDraggedTypes.isEmpty)
        overlay.recoverIfIdle()
        #expect(overlay.registeredDraggedTypes.contains(.fileURL))
    }

    @Test @MainActor func overlayScrimRemainsHitTargetInsidePassThroughHost() {
        let scrim = OverlayScrimNSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        #expect(scrim.hitTest(NSPoint(x: 10, y: 10)) === scrim)
        #expect(scrim.hitTest(NSPoint(x: -1, y: -1)) == nil)
    }

    @Test @MainActor func browserPageHandlesBlobDownloadAttributeClickAndContextMenuDownload() async throws {
        final class DownloadCaptureDelegate: BrowserPageDelegate {
            var startedTasks: [BrowserDownloadTask] = []
            var onFinishNavigation: (() -> Void)?
            var onStartDownload: ((BrowserDownloadTask) -> Void)?

            func browserPage(_ page: BrowserPage, didUpdateNavigation event: BrowserNavigationEvent) {
                if event.phase == .finished {
                    onFinishNavigation?()
                }
            }

            func browserPage(_ page: BrowserPage, didStartDownload download: BrowserDownloadTask) {
                startedTasks.append(download)
                onStartDownload?(download)
            }
        }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let capture = DownloadCaptureDelegate()
        let page = BrowserPage(profile: profile, configuration: config, delegate: capture)
        defer { page.teardown() }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-dl-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let html = """
        <!doctype html>
        <html><body style="margin:0">
        <a id="dl" download="speedometer-results.json" style="display:block;width:240px;height:120px">Download JSON</a>
        </body></html>
        """
        let dataURL = try #require(URL(string: "data:text/html;charset=utf-8," + (html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")))

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            capture.onFinishNavigation = {
                guard !resumed else { return }
                resumed = true
                continuation.resume()
            }
            page.load(URLRequest(url: dataURL))
        }

        // 1. Left-clicking an <a download="..." href="blob:..."> triggers navigationAction didBecome download
        let savedByClickURL = tempDir.appendingPathComponent("click-results.json")
        let clickResult: (String, String) = await withCheckedContinuation { continuation in
            var resumed = false
            var retainedTask: BrowserDownloadTask?
            capture.onStartDownload = { task in
                retainedTask = task
                var chosenName = ""
                task.onDestinationRequest = { _, suggested, completion in
                    chosenName = suggested
                    completion(savedByClickURL)
                }
                task.onFinish = {
                    guard !resumed else { return }
                    resumed = true
                    _ = retainedTask
                    continuation.resume(returning: (chosenName, task.originalURL.scheme ?? ""))
                }
                task.onFail = { _ in
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: ("FAILED", ""))
                }
            }

            page.evaluateJavaScript("""
                const blob = new Blob([JSON.stringify({score: 42})], {type: 'application/json'});
                const a = document.getElementById('dl');
                a.href = URL.createObjectURL(blob);
                a.click();
            """)
        }

        #expect(clickResult.0 == "speedometer-results.json")
        #expect(clickResult.1 == "blob")
        let clickContents = try String(contentsOf: savedByClickURL, encoding: .utf8)
        #expect(clickContents.contains("\"score\":42"))
    }

    @Test @MainActor func commandClickPolicyDoesNotDuplicateNewTab() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )

        let sourceURL = try #require(URL(string: "https://example.com"))
        let targetURL = try #require(URL(string: "https://accounts.google.com/signin"))
        let sourceTab = try #require(
            tabManager.openTab(
                url: sourceURL,
                historyManager: historyManager,
                downloadManager: downloadManager,
                isPrivate: true
            )
        )
        let container = try #require(tabManager.activeContainer)
        let initialCount = container.tabs.count

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let delegate = TabBrowserPageDelegate()
        delegate.tab = sourceTab
        let page = BrowserPage(profile: profile, configuration: config, delegate: delegate)
        defer { page.teardown() }

        let normalAction = BrowserNavigationAction(
            request: URLRequest(url: targetURL),
            modifierFlags: []
        )
        #expect(delegate.browserPage(page, decidePolicyFor: normalAction) == .allow)
        #expect(container.tabs.count == initialCount)

        let commandAction = BrowserNavigationAction(
            request: URLRequest(url: targetURL),
            modifierFlags: .command
        )
        #expect(delegate.browserPage(page, decidePolicyFor: commandAction) == .openInNewTab)
        #expect(container.tabs.count == initialCount)

        delegate.browserPage(page, didRequestOpenInNewTab: targetURL)
        #expect(container.tabs.count == initialCount + 1)
    }

    @Test @MainActor func webViewDidCloseClosesTab() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )

        let urlA = try #require(URL(string: "https://example.com"))
        let urlB = try #require(URL(string: "https://example.org"))
        _ = try #require(
            tabManager.openTab(
                url: urlA,
                historyManager: historyManager,
                downloadManager: downloadManager,
                isPrivate: true
            )
        )
        let popupTab = try #require(
            tabManager.openTab(
                url: urlB,
                historyManager: historyManager,
                downloadManager: downloadManager,
                isPrivate: true
            )
        )
        let container = try #require(tabManager.activeContainer)
        let countBeforeClose = container.tabs.count

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let delegate = TabBrowserPageDelegate()
        delegate.tab = popupTab
        let page = BrowserPage(profile: profile, configuration: config, delegate: delegate)
        defer { page.teardown() }

        delegate.browserPageDidRequestClose(page)
        #expect(container.tabs.count == countBeforeClose - 1)
        #expect(!container.tabs.contains(where: { $0.id == popupTab.id }))
    }

    @Test @MainActor func cefBuildPreservesWebAuthnAPIsInSecureContext() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let server = try LoopbackHTMLServer(routes: [
            "/": "<!doctype html><html><body><iframe id='child' src='/frame'></iframe></body></html>",
            "/frame": "<!doctype html><html><body>frame</body></html>"
        ])
        defer { server.stop() }

        final class NavDelegate: BrowserPageDelegate {
            var onFinish: (() -> Void)?
            func browserPage(_ page: BrowserPage, didUpdateNavigation event: BrowserNavigationEvent) {
                if event.phase == .finished {
                    onFinish?()
                }
            }
        }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: LinoBrowserScripts.userScripts(),
            privacySettings: SpacePrivacySettings()
        )
        let navDelegate = NavDelegate()
        let page = BrowserPage(profile: profile, configuration: config, delegate: navDelegate)
        defer { page.teardown() }

        let secureURL = server.url(for: "/")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            navDelegate.onFinish = {
                guard !resumed else { return }
                resumed = true
                continuation.resume()
            }
            page.load(URLRequest(url: secureURL))
        }

        let checkJS = """
        (function() {
            return JSON.stringify({
                isSecureContext: window.isSecureContext === true,
                hasPublicKeyCredential: typeof window.PublicKeyCredential !== 'undefined',
                hasCredentials: typeof navigator.credentials !== 'undefined',
                userAgent: navigator.userAgent || '',
                webdriver: navigator.webdriver === false,
                nativeToString: Function.prototype.toString.call(Function.prototype.toString).indexOf('[native code]') !== -1
            });
        })();
        """

        let json: String? = await withCheckedContinuation { continuation in
            page.evaluateJavaScript(checkJS) { val, _ in
                continuation.resume(returning: val as? String)
            }
        }

        let data = try #require(json?.data(using: .utf8))
        let dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let ua = try #require(dict["userAgent"] as? String)
        #expect(dict["isSecureContext"] as? Bool == true)
        #expect(dict["hasPublicKeyCredential"] as? Bool == true)
        #expect(dict["hasCredentials"] as? Bool == true)
        #expect(ua.contains("Version/"))
        #expect(ua.contains("Safari/605.1.15"))
        #expect(dict["webdriver"] as? Bool == true)
        #expect(dict["nativeToString"] as? Bool == true)
    }

    @Test @MainActor func isolatedSpacePreservesAcceptLanguageOnInitialLoadWithoutBreakingPopupOpener() async throws {
        var capturedHeadersByPath: [String: String] = [:]
        let lock = NSLock()
        let server = try LoopbackHTMLServer(
            routes: [
                "/": "<!doctype html><html><body><script>window.__msg = null; window.addEventListener('message', function(e) { window.__msg = e.data; });</script>host</body></html>",
                "/popup": "<!doctype html><html><body><script>if (window.opener) { window.opener.postMessage('oauth-ok', '*'); }</script>popup</body></html>"
            ],
            onRequest: { path, raw in
                lock.lock()
                capturedHeadersByPath[path] = raw
                lock.unlock()
            }
        )
        defer { server.stop() }

        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)

        var envSettings = SpaceEnvironmentSettings(isIsolationEnabled: true, devicePresetId: "mbp16-m4max-16c")
        envSettings.timezoneMode = .custom("America/Los_Angeles")
        envSettings.languageMode = .followTimezone
        SettingsStore.shared.setEnvironmentSettings(envSettings, for: container.id)

        let sourceTab = Tab(
            url: server.url(for: "/"),
            title: "Host",
            container: container,
            type: .normal,
            order: container.tabs.count + 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        modelContext.insert(sourceTab)
        container.tabs.append(sourceTab)

        let userScripts = LinoBrowserScripts.userScripts()
            + BrowserEnvironmentScriptBuilder.userScripts(for: envSettings)
        let profile = BrowserEngineProfile(identifier: container.id, isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: userScripts,
            privacySettings: SpacePrivacySettings(),
            environmentSettings: envSettings
        )
        let sourcePage = BrowserPage(profile: profile, configuration: config, delegate: nil)
        sourceTab.attachExistingBrowserPage(
            sourcePage,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        tabManager.activateTab(sourceTab)
        defer {
            for tab in container.tabs {
                tab.browserPage?.teardown()
            }
        }

        sourcePage.load(URLRequest(url: server.url(for: "/")))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        lock.lock()
        let rootRaw = capturedHeadersByPath["/"] ?? ""
        lock.unlock()
        #expect(rootRaw.lowercased().contains("accept-language: en-us,en;q=0.9"))

        let popupURL = server.url(for: "/popup")
        let opened: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript("Boolean(window.open('\(popupURL.absoluteString)', 'oauth', 'width=400,height=400'))") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(opened == true)

        var receivedMessage: String?
        for _ in 0..<40 {
            let val: String? = await withCheckedContinuation { continuation in
                sourcePage.evaluateJavaScript("window.__msg") { val, _ in
                    continuation.resume(returning: val as? String)
                }
            }
            if let val {
                receivedMessage = val
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(receivedMessage == "oauth-ok")
    }

    @Test @MainActor func initialURLPendingLoadAppliesAcceptLanguageHeader() async throws {
        var capturedHeaders = ""
        let lock = NSLock()
        let server = try LoopbackHTMLServer(
            routes: ["/": "<!doctype html><html><body>ok</body></html>"],
            onRequest: { _, raw in
                lock.lock()
                capturedHeaders = raw
                lock.unlock()
            }
        )
        defer { server.stop() }

        var envSettings = SpaceEnvironmentSettings(isIsolationEnabled: true, devicePresetId: "mbp16-m4max-16c")
        envSettings.timezoneMode = .custom("America/Los_Angeles")
        envSettings.languageMode = .followTimezone
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: BrowserEnvironmentScriptBuilder.userScripts(for: envSettings),
            privacySettings: SpacePrivacySettings(),
            environmentSettings: envSettings
        )
        let page = BrowserPage(
            profile: profile,
            configuration: config,
            delegate: nil,
            initialURL: server.url(for: "/")
        )
        defer { page.teardown() }

        _ = try await page.waitForNavigationFinish(timeoutMs: 3000)
        lock.lock()
        let raw = capturedHeaders
        lock.unlock()
        #expect(raw.lowercased().contains("accept-language: en-us,en;q=0.9"))
    }

    @Test @MainActor func windowOpenPopupReturnsRealWebViewWithoutDuplicateNavigation() async throws {
        let server = try LoopbackHTMLServer(routes: [
            "/login": "<!doctype html><html><head><title>Login</title></head><body><script>window.__receivedMessage = null; window.addEventListener('message', function(e) { window.__receivedMessage = e.data; });</script>login</body></html>",
            "/oauth": "<!doctype html><html><head><title>Sign in - Google Accounts</title></head><body>oauth</body></html>",
            "/fallback": "<!doctype html><html><head><title>Fallback</title></head><body>fallback</body></html>"
        ])
        defer { server.stop() }

        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)

        let loginURL = server.url(for: "/login")
        let oauthURL = server.url(for: "/oauth")
        let fallbackURL = server.url(for: "/fallback")

        let sourceTab = Tab(
            url: loginURL,
            title: "Login",
            container: container,
            type: .normal,
            order: container.tabs.count + 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        modelContext.insert(sourceTab)
        container.tabs.append(sourceTab)

        let profile = BrowserEngineProfile(identifier: container.id, isPrivate: true)
        let baseConfig = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let popupAllowedConfig = BrowserPageConfiguration(
            userAgent: baseConfig.userAgent,
            allowsPictureInPicture: baseConfig.allowsPictureInPicture,
            allowsJavaScript: true,
            allowsJavaScriptWindowsAutomatically: true,
            allowsAirPlayForMediaPlayback: baseConfig.allowsAirPlayForMediaPlayback,
            allowsInspectableDebugging: baseConfig.allowsInspectableDebugging,
            allowsBackForwardNavigationGestures: baseConfig.allowsBackForwardNavigationGestures,
            mediaPlaybackRequiresUserAction: baseConfig.mediaPlaybackRequiresUserAction,
            scriptMessageNames: baseConfig.scriptMessageNames,
            userScripts: baseConfig.userScripts,
            privacySettings: baseConfig.privacySettings,
            environmentSettings: baseConfig.environmentSettings
        )
        let sourcePage = BrowserPage(profile: profile, configuration: popupAllowedConfig, delegate: nil)
        sourceTab.attachExistingBrowserPage(
            sourcePage,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        tabManager.activateTab(sourceTab)
        defer {
            for tab in container.tabs {
                tab.browserPage?.teardown()
            }
        }

        sourcePage.load(URLRequest(url: loginURL))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        let initialCount = container.tabs.count
        let openJS = """
        (function() {
            window.__popupRef = window.open('\(oauthURL.absoluteString)', 'google-oauth', 'width=500,height=600');
            if (!window.__popupRef) {
                window.__fellBack = true;
                window.location.href = '\(fallbackURL.absoluteString)';
                return false;
            }
            window.__fellBack = false;
            return true;
        })();
        """

        let opened: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript(openJS) { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }

        #expect(opened == true)
        #expect(container.tabs.count == initialCount + 1)

        let popupTab = try #require(container.tabs.first(where: { $0.id != sourceTab.id }))
        #expect(tabManager.activeTab?.id == popupTab.id)
        #expect(popupTab.isWebViewReady == true)
        let popupPage = try #require(popupTab.browserPage)

        for _ in 0..<60 {
            if popupPage.title == "Sign in - Google Accounts" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(popupPage.title == "Sign in - Google Accounts")
        #expect(popupPage.currentURL == oauthURL)
        #expect(sourcePage.title == "Login")
        #expect(sourcePage.currentURL == loginURL)

        // Calling window.open again with the same target name should reuse the popup tab, not create a duplicate
        let reopened: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript("window.open('\(oauthURL.absoluteString)', 'google-oauth') !== null") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(reopened == true)
        #expect(container.tabs.count == initialCount + 1)

        // Popup can communicate back to its opener via window.opener.postMessage
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            popupPage.evaluateJavaScript("window.opener && window.opener.postMessage('oauth-complete', '*')") { _, _ in
                continuation.resume()
            }
        }
        var receivedMessage: String?
        for _ in 0..<40 {
            let msg: String? = await withCheckedContinuation { continuation in
                sourcePage.evaluateJavaScript("window.__receivedMessage") { val, _ in
                    continuation.resume(returning: val as? String)
                }
            }
            if msg != nil {
                receivedMessage = msg
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(receivedMessage == "oauth-complete")

        // Closing the popup via JS should close the popup tab and return focus to the opener
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            popupPage.evaluateJavaScript("window.close()") { _, _ in
                continuation.resume()
            }
        }
        for _ in 0..<40 {
            if !container.tabs.contains(where: { $0.id == popupTab.id }) {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(!container.tabs.contains(where: { $0.id == popupTab.id }))
        #expect(tabManager.activeTab?.id == sourceTab.id)

        let openerFellBack: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript("window.__fellBack") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(openerFellBack == false)
    }

    @Test @MainActor func windowOpenBlankPopupSupportsDeferredNavigation() async throws {
        let server = try LoopbackHTMLServer(routes: [
            "/login": "<!doctype html><html><head><title>Login</title></head><body>login</body></html>",
            "/deferred": "<!doctype html><html><head><title>Deferred OAuth</title></head><body>ok</body></html>"
        ])
        defer { server.stop() }

        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)

        let loginURL = server.url(for: "/login")
        let targetURL = server.url(for: "/deferred")
        let sourceTab = Tab(
            url: loginURL,
            title: "Login",
            container: container,
            type: .normal,
            order: container.tabs.count + 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        modelContext.insert(sourceTab)
        container.tabs.append(sourceTab)

        let profile = BrowserEngineProfile(identifier: container.id, isPrivate: true)
        let baseConfig = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let popupAllowedConfig = BrowserPageConfiguration(
            userAgent: baseConfig.userAgent,
            allowsPictureInPicture: baseConfig.allowsPictureInPicture,
            allowsJavaScript: true,
            allowsJavaScriptWindowsAutomatically: true,
            allowsAirPlayForMediaPlayback: baseConfig.allowsAirPlayForMediaPlayback,
            allowsInspectableDebugging: baseConfig.allowsInspectableDebugging,
            allowsBackForwardNavigationGestures: baseConfig.allowsBackForwardNavigationGestures,
            mediaPlaybackRequiresUserAction: baseConfig.mediaPlaybackRequiresUserAction,
            scriptMessageNames: baseConfig.scriptMessageNames,
            userScripts: baseConfig.userScripts,
            privacySettings: baseConfig.privacySettings,
            environmentSettings: baseConfig.environmentSettings
        )
        let sourcePage = BrowserPage(profile: profile, configuration: popupAllowedConfig, delegate: nil)
        sourceTab.attachExistingBrowserPage(
            sourcePage,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        tabManager.activateTab(sourceTab)
        defer {
            for tab in container.tabs {
                tab.browserPage?.teardown()
            }
        }

        sourcePage.load(URLRequest(url: loginURL))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        let initialCount = container.tabs.count

        let opened: Bool? = await withCheckedContinuation { continuation in
            let js = """
            (function() {
                var w = window.open('', 'oauth-blank', 'width=500,height=600');
                if (!w) return false;
                w.location.href = '\(targetURL.absoluteString)';
                return true;
            })();
            """
            sourcePage.evaluateJavaScript(js) { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }

        #expect(opened == true)
        #expect(container.tabs.count == initialCount + 1)

        let popupTab = try #require(container.tabs.first(where: { $0.id != sourceTab.id }))
        let popupPage = try #require(popupTab.browserPage)

        for _ in 0..<60 {
            if popupPage.title == "Deferred OAuth" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(popupPage.title == "Deferred OAuth")
        #expect(popupPage.currentURL == targetURL)
        #expect(sourcePage.title == "Login")
    }

    @Test @MainActor func popupWindowCloseDoesNotCloseHostingAppWindow() async throws {
        let server = try LoopbackHTMLServer(routes: [
            "/login": "<!doctype html><html><head><title>Login</title></head><body>login</body></html>",
            "/oauth": "<!doctype html><html><head><title>Google OAuth</title></head><body>oauth</body></html>"
        ])
        defer { server.stop() }

        final class WindowCloseObserver: NSObject, NSWindowDelegate {
            var shouldCloseCalls = 0
            var willCloseCalls = 0

            func windowShouldClose(_ sender: NSWindow) -> Bool {
                shouldCloseCalls += 1
                return true
            }

            func windowWillClose(_ notification: Notification) {
                willCloseCalls += 1
            }
        }

        let hostView = BrowserPageHostView(frame: NSRect(x: 0, y: 0, width: 900, height: 650))
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 900, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        hostWindow.contentView = hostView
        let closeObserver = WindowCloseObserver()
        hostWindow.delegate = closeObserver
        hostWindow.orderBack(nil)
        defer {
            hostWindow.delegate = nil
            hostWindow.orderOut(nil)
        }

        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)

        let loginURL = server.url(for: "/login")
        let oauthURL = server.url(for: "/oauth")
        let sourceTab = Tab(
            url: loginURL,
            title: "Login",
            container: container,
            type: .normal,
            order: container.tabs.count + 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        modelContext.insert(sourceTab)
        container.tabs.append(sourceTab)

        let profile = BrowserEngineProfile(identifier: container.id, isPrivate: true)
        let baseConfig = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let popupAllowedConfig = BrowserPageConfiguration(
            userAgent: baseConfig.userAgent,
            allowsPictureInPicture: baseConfig.allowsPictureInPicture,
            allowsJavaScript: true,
            allowsJavaScriptWindowsAutomatically: true,
            allowsAirPlayForMediaPlayback: baseConfig.allowsAirPlayForMediaPlayback,
            allowsInspectableDebugging: baseConfig.allowsInspectableDebugging,
            allowsBackForwardNavigationGestures: baseConfig.allowsBackForwardNavigationGestures,
            mediaPlaybackRequiresUserAction: baseConfig.mediaPlaybackRequiresUserAction,
            scriptMessageNames: baseConfig.scriptMessageNames,
            userScripts: baseConfig.userScripts,
            privacySettings: baseConfig.privacySettings,
            environmentSettings: baseConfig.environmentSettings
        )
        let sourcePage = BrowserPage(profile: profile, configuration: popupAllowedConfig, delegate: nil)
        sourceTab.attachExistingBrowserPage(
            sourcePage,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        hostView.host(contentView: sourcePage.contentView)
        tabManager.activateTab(sourceTab)
        defer {
            for tab in container.tabs {
                tab.browserPage?.teardown()
            }
        }

        sourcePage.load(URLRequest(url: loginURL))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        let opened: Bool? = await withCheckedContinuation { continuation in
            let js = "window.open('\(oauthURL.absoluteString)', 'google-oauth-host-test', 'width=500,height=600') !== null"
            sourcePage.evaluateJavaScript(js) { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(opened == true)

        let popupTab = try #require(container.tabs.first(where: { $0.id != sourceTab.id }))
        let popupPage = try #require(popupTab.browserPage)
        hostView.host(contentView: popupPage.contentView)
        #expect(popupPage.contentView.window === hostWindow)

        for _ in 0..<60 {
            if popupPage.title == "Google OAuth" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(popupPage.title == "Google OAuth")

        // Simulate Google OAuth completing 2-step login and closing the popup via JS window.close()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            popupPage.evaluateJavaScript("window.close()") { _, _ in
                continuation.resume()
            }
        }

        for _ in 0..<40 {
            if !container.tabs.contains(where: { $0.id == popupTab.id }),
               popupPage.contentView.superview == nil
            {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        // Allow any queued AppKit close notifications to flush
        try await Task.sleep(for: .milliseconds(250))

        #expect(!container.tabs.contains(where: { $0.id == popupTab.id }))
        #expect(tabManager.activeTab?.id == sourceTab.id)
        #expect(popupPage.contentView.superview == nil)
        #expect(closeObserver.shouldCloseCalls == 0)
        #expect(closeObserver.willCloseCalls == 0)
        #expect(hostWindow.isVisible == true)
    }

    @Test @MainActor func pageTeardownCompletesBeforeCloseWithoutClosingHostingAppWindow() async throws {
        let server = try LoopbackHTMLServer(routes: [
            "/": "<!doctype html><html><head><title>Mounted Tab</title></head><body>ok</body></html>"
        ])
        defer { server.stop() }

        final class WindowCloseObserver: NSObject, NSWindowDelegate {
            var shouldCloseCalls = 0
            var willCloseCalls = 0

            func windowShouldClose(_ sender: NSWindow) -> Bool {
                shouldCloseCalls += 1
                return true
            }

            func windowWillClose(_ notification: Notification) {
                willCloseCalls += 1
            }
        }

        let hostView = BrowserPageHostView(frame: NSRect(x: 0, y: 0, width: 900, height: 650))
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 900, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        hostWindow.contentView = hostView
        let closeObserver = WindowCloseObserver()
        hostWindow.delegate = closeObserver
        hostWindow.orderBack(nil)
        defer {
            hostWindow.delegate = nil
            hostWindow.orderOut(nil)
        }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        hostView.host(contentView: page.contentView)

        page.load(URLRequest(url: server.url(for: "/")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 3000)
        #expect(page.contentView.superview === hostView)

        page.teardown()

        for _ in 0..<40 {
            if page.contentView.superview == nil {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(page.contentView.superview == nil)
        #expect(closeObserver.shouldCloseCalls == 0)
        #expect(closeObserver.willCloseCalls == 0)
        #expect(hostWindow.isVisible == true)
    }

    @Test @MainActor func isolatedSpaceEmulationAndPrivacyScriptsPassIntegrityChecks() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let server = try LoopbackHTMLServer(routes: [
            "/": """
            <!doctype html><html><head><title>Integrity</title></head><body>ok<script>
            window.__cdpDetected = false;
            window.__cdpProbeDone = false;
            setTimeout(function() {
                try {
                    const probeErr = new Error();
                    Object.defineProperty(probeErr, 'stack', {
                        get: function() { window.__cdpDetected = true; return ''; }
                    });
                    console.debug(probeErr);
                } catch (_) {}
                window.__cdpProbeDone = true;
            }, 150);
            </script></body></html>
            """
        ])
        defer { server.stop() }

        var envSettings = SpaceEnvironmentSettings(isIsolationEnabled: true, devicePresetId: "mini-m4pro-14c")
        envSettings.timezoneMode = .custom("America/Los_Angeles")
        envSettings.languageMode = .followTimezone
        envSettings.preventWebRTCLeak = true

        let userScripts = LinoBrowserScripts.userScripts()
            + BrowserEnvironmentScriptBuilder.userScripts(for: envSettings)
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: userScripts,
            privacySettings: SpacePrivacySettings(blockFingerprinting: true),
            environmentSettings: envSettings
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        page.load(URLRequest(url: server.url(for: "/")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 3000)
        // Wait for the in-page delayed console.debug(Error) CDP Runtime.enable probe to run
        // after Emulation.* overrides have been applied.
        try await Task.sleep(for: .milliseconds(250))

        let probeJS = """
        (function() {
            const leakedGlobals = Object.keys(window).filter(function(k) { return k.indexOf('__lino') !== -1; });
            const dtf = new Intl.DateTimeFormat();
            const widthDesc = Object.getOwnPropertyDescriptor(Screen.prototype, 'width');
            const hcDesc = Object.getOwnPropertyDescriptor(Navigator.prototype, 'hardwareConcurrency');
            const langs1 = navigator.languages;
            const langs2 = navigator.languages;
            return JSON.stringify({
                platform: navigator.platform,
                leakedGlobals: leakedGlobals,
                dtfCtorMatches: dtf.constructor === Intl.DateTimeFormat,
                resolvedTZ: dtf.resolvedOptions().timeZone,
                screenWidthOnProto: !!(widthDesc && widthDesc.enumerable === true),
                screenWidthNotOwn: !Object.prototype.hasOwnProperty.call(window.screen, 'width'),
                hcNativeString: !!(hcDesc && hcDesc.get && hcDesc.get.toString().indexOf('[native code]') !== -1),
                hcEnumerable: !!(hcDesc && hcDesc.enumerable === true),
                langsStable: langs1 === langs2 && Object.isFrozen(langs1),
                hasGenerateCert: typeof RTCPeerConnection === 'undefined' || typeof RTCPeerConnection.generateCertificate === 'function',
                cdpDetected: Boolean(window.__cdpDetected)
            });
        })();
        """

        let json: String? = await withCheckedContinuation { continuation in
            page.evaluateJavaScript(probeJS) { val, _ in
                continuation.resume(returning: val as? String)
            }
        }
        let data = try #require(json?.data(using: .utf8))
        let dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(dict["platform"] as? String == "MacIntel")
        #expect((dict["leakedGlobals"] as? [String])?.isEmpty == true)
        #expect(dict["dtfCtorMatches"] as? Bool == true)
        #expect(dict["resolvedTZ"] as? String == "America/Los_Angeles")
        #expect(dict["screenWidthOnProto"] as? Bool == true)
        #expect(dict["screenWidthNotOwn"] as? Bool == true)
        #expect(dict["hcNativeString"] as? Bool == true)
        #expect(dict["hcEnumerable"] as? Bool == true)
        #expect(dict["langsStable"] as? Bool == true)
        #expect(dict["hasGenerateCert"] as? Bool == true)
        #expect(dict["cdpDetected"] as? Bool == false)
    }

    @Test @MainActor func fingerprintingProtectionScriptAvoidsLieDetectionAndBlankCanvasPoisoning() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let server = try LoopbackHTMLServer(routes: [
            "/": "<!doctype html><html><head><title>FP Check</title></head><body>ok</body></html>"
        ])
        defer { server.stop() }

        let privacySettings = SpacePrivacySettings(blockFingerprinting: true)
        let userScripts = LinoBrowserScripts.userScripts()
            + BrowserPrivacyService.privacyScripts(for: privacySettings)
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: userScripts,
            privacySettings: privacySettings
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        page.load(URLRequest(url: server.url(for: "/")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 3000)

        let probeJS = """
        (function() {
            const leakedGlobals = Object.keys(window).filter(function(k) { return k.indexOf('__lino') !== -1; });
            const hcDesc = Object.getOwnPropertyDescriptor(Navigator.prototype, 'hardwareConcurrency');
            const c = document.createElement('canvas');
            c.width = 16; c.height = 16;
            const ctx = c.getContext('2d');
            const px = ctx.getImageData(0, 0, 16, 16).data;
            let blankUntouched = true;
            for (let i = 0; i < px.length; i++) {
                if (px[i] !== 0) { blankUntouched = false; break; }
            }
            let webgl2Version = null;
            try {
                const gl2 = document.createElement('canvas').getContext('webgl2');
                if (gl2) webgl2Version = gl2.getParameter(7938);
            } catch (_) {}
            return JSON.stringify({
                leakedGlobals: leakedGlobals,
                hcNativeString: !!(hcDesc && hcDesc.get && hcDesc.get.toString().indexOf('[native code]') !== -1),
                hcEnumerable: !!(hcDesc && hcDesc.enumerable === true),
                blankUntouched: blankUntouched,
                webgl2Version: webgl2Version
            });
        })();
        """

        let json: String? = await withCheckedContinuation { continuation in
            page.evaluateJavaScript(probeJS) { val, _ in
                continuation.resume(returning: val as? String)
            }
        }
        let data = try #require(json?.data(using: .utf8))
        let dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect((dict["leakedGlobals"] as? [String])?.isEmpty == true)
        #expect(dict["hcNativeString"] as? Bool == true)
        #expect(dict["hcEnumerable"] as? Bool == true)
        #expect(dict["blankUntouched"] as? Bool == true)
        if let webgl2Version = dict["webgl2Version"] as? String {
            #expect(webgl2Version.hasPrefix("WebGL 2.0"))
        }
    }

    @Test @MainActor func crossOriginNavigationPreservesUserScriptsAndBlankTargetOpener() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let server = try LoopbackHTMLServer(routes: [
            "/origin-a": "<!doctype html><html><head><title>Origin A</title></head><body>a</body></html>",
            "/origin-b": "<!doctype html><html><head><title>Origin B</title></head><body><script>window.__msg = null; window.addEventListener('message', function(e) { window.__msg = e.data; });</script>b</body></html>",
            "/oauth": "<!doctype html><html><head><title>OAuth</title></head><body>oauth</body></html>"
        ])
        defer { server.stop() }

        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)

        let urlA = try #require(URL(string: "http://127.0.0.1:\(server.port)/origin-a"))
        let urlB = try #require(URL(string: "http://localhost:\(server.port)/origin-b"))
        let oauthURL = try #require(URL(string: "http://127.0.0.1:\(server.port)/oauth"))

        let sourceTab = Tab(
            url: urlA,
            title: "Origin A",
            container: container,
            type: .normal,
            order: container.tabs.count + 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        modelContext.insert(sourceTab)
        container.tabs.append(sourceTab)

        let profile = BrowserEngineProfile(identifier: container.id, isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: LinoBrowserScripts.userScripts(),
            privacySettings: SpacePrivacySettings()
        )
        let sourcePage = BrowserPage(profile: profile, configuration: config, delegate: nil)
        sourceTab.attachExistingBrowserPage(
            sourcePage,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        tabManager.activateTab(sourceTab)
        defer {
            for tab in container.tabs {
                tab.browserPage?.teardown()
            }
        }

        sourcePage.load(URLRequest(url: urlA))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        // Cross-origin navigation: 127.0.0.1 -> localhost (spawns new CefBrowser before destroying old)
        sourcePage.load(URLRequest(url: urlB))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        let scriptsSurvived: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript("Boolean(window.__linoBridge && typeof window.__linoBridge.postMessage === 'function')") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(scriptsSurvived == true)

        // window.open(url, '_blank') without features must preserve window.opener
        let opened: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript("window.open('\(oauthURL.absoluteString)', '_blank') !== null") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(opened == true)

        let popupTab = try #require(container.tabs.first(where: { $0.id != sourceTab.id }))
        let popupPage = try #require(popupTab.browserPage)
        for _ in 0..<60 {
            if popupPage.title == "OAuth" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(popupPage.title == "OAuth")

        let hasOpener: Bool? = await withCheckedContinuation { continuation in
            popupPage.evaluateJavaScript("Boolean(window.opener)") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(hasOpener == true)
    }

    @Test @MainActor func compilesAndAppliesBundledAdBlockAndTrackerRuleLists() async throws {
        let controller = WKUserContentController()
        let adBlockOnly = SpacePrivacySettings(
            blockThirdPartyTrackers: false,
            adBlocking: true
        )

        await withCheckedContinuation { continuation in
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: controller,
                privacySettings: adBlockOnly,
                liteMode: false
            ) {
                continuation.resume()
            }
        }

        // Core, EasyList, Regional (chn-0), and Cosmetic lists should all compile and attach.
        // We verify via a second pass with trackers enabled that an additional list is attached.
        let withTrackers = SpacePrivacySettings(
            blockThirdPartyTrackers: true,
            adBlocking: true
        )
        let controllerWithTrackers = WKUserContentController()
        await withCheckedContinuation { continuation in
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: controllerWithTrackers,
                privacySettings: withTrackers,
                liteMode: false
            ) {
                continuation.resume()
            }
        }

        // Verify disabled state clears rule lists cleanly
        await withCheckedContinuation { continuation in
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: controllerWithTrackers,
                privacySettings: SpacePrivacySettings(blockThirdPartyTrackers: false, adBlocking: false),
                liteMode: false
            ) {
                continuation.resume()
            }
        }

        let storedIdentifiers: [String] = await withCheckedContinuation { continuation in
            WKContentRuleListStore.default()?.getAvailableContentRuleListIdentifiers { ids in
                continuation.resume(returning: ids ?? [])
            } ?? continuation.resume(returning: [])
        }
        let prefix = "com.linobrowser.adblock.v\(AdBlockMetadata.currentCompilerVersion)."
        let adBlockOnlyMask = AdBlockCategoryMask(privacySettings: adBlockOnly).storageKey
        let withTrackersMask = AdBlockCategoryMask(privacySettings: withTrackers).storageKey
        #expect(storedIdentifiers.contains(where: { $0.hasPrefix("\(prefix)\(adBlockOnlyMask).") }))
        #expect(storedIdentifiers.contains(where: { $0.hasPrefix("\(prefix)\(withTrackersMask).") }))
    }

    @Test @MainActor func mediaScriptIgnoresDecorativeAutoplayVideosForPiP() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let server = try LoopbackHTMLServer(routes: [
            "/": """
            <!doctype html>
            <html><body>
              <video id="bg" autoplay loop muted playsinline aria-hidden="true" style="width:800px;height:450px"></video>
              <video id="tiny" autoplay loop muted style="width:40px;height:40px"></video>
            </body></html>
            """
        ])
        defer { server.stop() }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: LinoBrowserScripts.userScripts(),
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        page.load(URLRequest(url: server.url(for: "/")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 3000)

        let videoInfoResult: Any? = await withCheckedContinuation { continuation in
            page.evaluateJavaScript("window.__linoMedia ? window.__linoMedia.videoInfo() : 'missing'") { val, _ in
                continuation.resume(returning: val)
            }
        }
        #expect(videoInfoResult == nil || (videoInfoResult is NSNull))
    }

    @Test @MainActor func historyManagerStoresContainerIDOffMainActorAndBackfillsLegacyRows() async throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let container = TabContainer(name: "Work", emoji: "💼")
        modelContext.insert(container)

        let legacyEntry = History(
            url: URL(string: "https://legacy.example.com/guide")!,
            title: "Legacy Guide",
            faviconURL: URL(string: "https://legacy.example.com/favicon.ico")!,
            createdAt: Date().addingTimeInterval(-3600),
            lastAccessedAt: Date().addingTimeInterval(-3600),
            visitCount: 1,
            containerID: nil,
            container: container
        )
        legacyEntry.containerID = nil
        modelContext.insert(legacyEntry)
        try modelContext.save()

        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        await historyManager.waitForPendingOperations()

        historyManager.record(
            title: "Gemini App",
            url: URL(string: "https://gemini.google.com/app")!,
            container: container
        )
        await historyManager.waitForPendingOperations()

        let modernMatches = await historyManager.searchMatches("gemini", activeContainerId: container.id, limit: 10)
        #expect(modernMatches.count == 1)
        #expect(modernMatches.first?.title == "Gemini App")

        let legacyMatches = await historyManager.searchMatches("legacy", activeContainerId: container.id, limit: 10)
        #expect(legacyMatches.count == 1)
        #expect(legacyMatches.first?.urlString == "https://legacy.example.com/guide")

        let targetID: UUID? = container.id
        let persistedModern = try modelContext.fetch(
            FetchDescriptor<History>(predicate: #Predicate { $0.containerID == targetID })
        )
        #expect(persistedModern.count == 2)
        #expect(persistedModern.allSatisfy { $0.container == nil })
    }

    @Test @MainActor func tabManagerUpdatesPreviousAccessTimestampAndHonorsBudgetPolicies() async throws {
        let settings = SettingsStore.shared
        let originalTimeout = settings.tabAliveTimeout
        defer { settings.tabAliveTimeout = originalTimeout }

        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        tabManager.defaultHistoryManager = historyManager
        tabManager.defaultDownloadManager = downloadManager
        let container = try #require(tabManager.activeContainer)

        #expect(TabManager.defaultMaxLiveWebViews >= 8)

        let staleDate = Date().addingTimeInterval(-30 * 60)
        let flowTab = Tab(
            url: URL(string: "about:blank")!,
            title: "Flow",
            container: container,
            type: .normal,
            order: 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        flowTab.lastAccessedAt = staleDate
        let geminiTab = Tab(
            url: URL(string: "about:blank")!,
            title: "Gemini",
            container: container,
            type: .normal,
            order: 2,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        modelContext.insert(flowTab)
        modelContext.insert(geminiTab)
        container.tabs.append(contentsOf: [flowTab, geminiTab])
        defer { tabManager.teardownAllLiveWebViews() }

        tabManager.activateTab(flowTab)
        flowTab.lastAccessedAt = staleDate
        tabManager.activateTab(geminiTab)
        #expect((flowTab.lastAccessedAt ?? .distantPast) > staleDate.addingTimeInterval(60))

        // Recently accessed background tab survives tight normal budget due to active grace window.
        settings.tabAliveTimeout = 60 * 60
        tabManager.enforceLiveWebViewBudget(maxLiveCount: 1, containers: [container])
        #expect(flowTab.isWebViewReady == true)

        // Setting timeout to Never skips normal budget eviction even for older tabs.
        flowTab.lastAccessedAt = Date().addingTimeInterval(-3600)
        settings.tabAliveTimeout = 365 * 24 * 60 * 60
        tabManager.enforceLiveWebViewBudget(maxLiveCount: 1, containers: [container])
        #expect(flowTab.isWebViewReady == true)

        // Restoring finite timeout allows evicting an aged tab when over budget.
        settings.tabAliveTimeout = 60 * 60
        tabManager.enforceLiveWebViewBudget(maxLiveCount: 1, containers: [container])
        #expect(flowTab.isWebViewReady == false)
    }

    @Test @MainActor func memoryPressureTargetsRunawayTabsAndAvoidsMassKillingLightweightTabs() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        tabManager.defaultHistoryManager = historyManager
        tabManager.defaultDownloadManager = downloadManager
        let container = try #require(tabManager.activeContainer)
        defer { tabManager.teardownAllLiveWebViews() }

        let now = Date()
        var tabs: [Lino.Tab] = []
        for idx in 0..<9 {
            let tab = Lino.Tab(
                url: URL(string: "about:blank")!,
                title: "Tab \(idx)",
                container: container,
                type: .normal,
                order: idx + 1,
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: tabManager,
                isPrivate: true
            )
            modelContext.insert(tab)
            container.tabs.append(tab)
            tabManager.activateTab(tab)
            tabs.append(tab)
        }
        // tabs[8] is active; tabs[0..7] are background (tabs[3] is a runaway 900 MB process).
        let runawayTab = tabs[3]
        for (idx, tab) in tabs.dropLast().enumerated() {
            tab.lastAccessedAt = now.addingTimeInterval(-Double((8 - idx) * 180))
        }
        var footprints: [UUID: UInt64] = [:]
        for tab in tabs {
            footprints[tab.id] = 48 * 1024 * 1024
        }
        footprints[runawayTab.id] = 900 * 1024 * 1024

        // 1) Warning pressure evicts ONLY the single runaway heavy tab; all 7 lightweight tabs survive.
        tabManager.handleMemoryPressure(
            level: .warning,
            now: now,
            containers: [container],
            footprintProvider: { footprints[$0.id] }
        )
        #expect(runawayTab.isWebViewReady == false)
        #expect(tabs.last?.isWebViewReady == true)
        let survivingAfterWarning = tabs.dropLast().filter(\.isWebViewReady).count
        #expect(survivingAfterWarning == 7)

        // 2) Critical pressure incrementally evicts at most 3 oldest lightweight tabs, preserving >= 4.
        tabManager.handleMemoryPressure(
            level: .critical,
            now: now,
            containers: [container],
            footprintProvider: { footprints[$0.id] }
        )
        let survivingAfterCritical1 = tabs.dropLast().filter(\.isWebViewReady).count
        #expect(survivingAfterCritical1 == 4)

        // 3) Back-to-back critical pulse within cooldown (10s) is ignored; floor of 4 is preserved even after cooldown.
        tabManager.handleMemoryPressure(
            level: .critical,
            now: now.addingTimeInterval(10),
            containers: [container],
            footprintProvider: { footprints[$0.id] }
        )
        #expect(tabs.dropLast().filter(\.isWebViewReady).count == 4)

        tabManager.handleMemoryPressure(
            level: .critical,
            now: now.addingTimeInterval(45),
            containers: [container],
            footprintProvider: { footprints[$0.id] }
        )
        #expect(tabs.dropLast().filter(\.isWebViewReady).count == 4)
        #expect(tabs.last?.isWebViewReady == true)
    }

    @Test func isValidURLMatchesDomainsIPsAndRejectsNonHosts() {
        #expect(isValidURL("localhost"))
        #expect(isValidURL("localhost:3000/app"))
        #expect(isValidURL("127.0.0.1"))
        #expect(isValidURL("https://192.168.1.1/login"))
        #expect(isValidURL("example.com"))
        #expect(isValidURL("sub.domain-name.co.uk/path?q=1"))
        #expect(!isValidURL("hello world"))
        #expect(!isValidURL("search"))
        #expect(!isValidURL(".invalid"))
    }

    @Test @MainActor func tabSearchingServiceRanksInMemoryWithoutSQLiteFetch() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let container = TabContainer(name: "Main", emoji: "🌐")
        modelContext.insert(container)

        let older = Tab(
            url: URL(string: "https://docs.swift.org/guide")!,
            title: "Swift Guide",
            container: container,
            type: .normal,
            order: 0,
            isPrivate: true
        )
        older.lastAccessedAt = Date().addingTimeInterval(-300)

        let exact = Tab(
            url: URL(string: "https://swift.org")!,
            title: "Swift",
            container: container,
            type: .normal,
            order: 1,
            isPrivate: true
        )
        exact.lastAccessedAt = Date().addingTimeInterval(-600)

        let unrelated = Tab(
            url: URL(string: "https://example.com")!,
            title: "Example",
            container: container,
            type: .pinned,
            order: 2,
            isPrivate: true
        )
        container.tabs.append(contentsOf: [older, exact, unrelated])

        let service = TabSearchingService()
        let matched = service.search("swift", activeContainer: container, modelContext: modelContext)
        #expect(matched.map { $0.id } == [exact.id, older.id])

        let emptyMatched = service.search("   ", activeContainer: container, modelContext: modelContext)
        #expect(emptyMatched.map { $0.id } == [unrelated.id])
    }

    @Test @MainActor func sidebarWidthUpdatesDoNotEmitObjectWillChange() {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: "ui.sidebar.width")
        defer {
            if let original {
                defaults.set(original, forKey: "ui.sidebar.width")
            } else {
                defaults.removeObject(forKey: "ui.sidebar.width")
            }
        }

        let manager = SidebarManager()
        var changeCount = 0
        let cancellable = manager.objectWillChange.sink { _ in
            changeCount += 1
        }
        defer { cancellable.cancel() }

        manager.sidebarWidth = 312
        manager.sidebarWidth = 340
        #expect(changeCount == 0)
        #expect(manager.sidebarWidth == 340)
    }

    @Test @MainActor func launcherViewModelBatchesSuggestionsWithStableIDs() async throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let appState = AppState()
        let privacyMode = PrivacyMode(isPrivate: true)

        let vm = LauncherViewModel()
        vm.configure(
            tabManager: tabManager,
            historyManager: historyManager,
            downloadManager: downloadManager,
            appState: appState,
            privacyMode: privacyMode,
            onSubmit: { _ in }
        )

        var changeEmissions = 0
        let cancellable = vm.$suggestions.dropFirst().sink { _ in
            changeEmissions += 1
        }
        defer { cancellable.cancel() }

        vm.searchHandler("https://example.com")
        #expect(changeEmissions == 1)
        #expect(!vm.suggestions.isEmpty)
        let firstIDs = vm.suggestions.map(\.id)

        vm.searchHandler("https://example.com")
        #expect(vm.suggestions.map(\.id) == firstIDs)
    }

    @Test @MainActor func appDelegateBypassesQuitConfirmationWhenSparkleRelaunchesForUpdate() {
        let delegate = AppDelegate()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Lino"
        window.orderFront(nil)
        defer {
            UpdateService.isRelaunchingForUpdate = false
            window.close()
        }

        UpdateService.isRelaunchingForUpdate = false
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateLater)

        UpdateService.isRelaunchingForUpdate = true
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
    }

    @Test @MainActor func passThroughHostingViewClaimsFloatingMediaCardHitsAndPassesThroughOutside() {
        let hosting = PassThroughHostingView(
            rootView: ZStack(alignment: .topLeading) {
                Color.clear
                    .allowsHitTesting(false)
                VStack {
                    Button("Close") {}
                }
                .frame(width: 240, height: 80)
                .background(
                    ZStack {
                        InteractiveHitRegion()
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(.black.opacity(0.85))
                    }
                )
                .offset(x: 40, y: 480)
            }
            .frame(width: 800, height: 600)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        hosting.layoutSubtreeIfNeeded()

        // Inside the floating PiP card (flipped y=480..560 -> AppKit bottom-left y=40..120) must be claimed by NSHostingView.
        #expect(hosting.hitTest(NSPoint(x: 250, y: 100)) === hosting)
        // Outside the card must pass through to the web page underneath.
        #expect(hosting.hitTest(NSPoint(x: 500, y: 300)) == nil)
    }

    @Test @MainActor func mediaControllerDismissedTabStaysHiddenAcrossBackgroundReplayUntilReactivated() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let container = TabContainer(name: "Main", emoji: "🌐")
        modelContext.insert(container)
        let tab = Tab(
            url: URL(string: "https://x.com/home")!,
            title: "Home / X",
            container: container,
            type: .normal,
            order: 0,
            isPrivate: true
        )
        let media = MediaController()

        let playing = MediaEventPayload(
            type: "state",
            wasPlayed: true,
            state: "playing",
            volume: 1.0,
            title: "Home / X",
            hasNext: false,
            hasPrevious: false,
            hasVideo: true,
            videoWidth: 1280,
            videoHeight: 720
        )
        let paused = MediaEventPayload(
            type: "state",
            wasPlayed: true,
            state: "paused",
            volume: 1.0,
            title: "Home / X",
            hasNext: false,
            hasPrevious: false,
            hasVideo: true,
            videoWidth: 1280,
            videoHeight: 720
        )

        media.receive(event: playing, from: tab)
        #expect(media.isVisible)
        #expect(media.visibleSessions.count == 1)

        // User closes PiP via X button.
        media.closeSession(tab.id)
        #expect(!media.isVisible)
        #expect(media.visibleSessions.isEmpty)

        // Background tab fires pause (from our closeSession) then auto-replays — must stay dismissed!
        media.receive(event: paused, from: tab)
        media.receive(event: playing, from: tab)
        #expect(!media.isVisible)
        #expect(media.visibleSessions.isEmpty)

        // Once user returns to the tab, dismissal clears and new playback can show PiP again.
        media.clearDismissal(for: tab.id)
        media.receive(event: playing, from: tab)
        #expect(media.isVisible)
        #expect(media.visibleSessions.count == 1)
    }

    @Test @MainActor func passThroughHostingViewClaimsFloatingSidebarDownloadsHitsAndPassesThroughOutside() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let container = TabContainer(name: "Main", emoji: "🌐")
        modelContext.insert(container)
        try modelContext.save()

        let media = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: media
        )
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let appState = AppState()
        let privacyMode = PrivacyMode(isPrivate: false)
        let sidebarManager = SidebarManager()
        let toolbarManager = ToolbarManager()
        downloadManager.isShowingDownloadsHistory = true

        let floating = ZStack(alignment: .leading) {
            Color.clear.allowsHitTesting(false)
            FloatingSidebar()
                .frame(width: 260, height: 600)
                .environmentObject(tabManager)
                .environmentObject(historyManager)
                .environmentObject(downloadManager)
                .environmentObject(appState)
                .environmentObject(privacyMode)
                .environmentObject(media)
                .environmentObject(sidebarManager)
                .environmentObject(toolbarManager)
                .modelContainer(modelContainer)
        }
        .frame(width: 800, height: 600)

        let passThrough = PassThroughHostingView(rootView: floating)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = passThrough
        passThrough.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        passThrough.layoutSubtreeIfNeeded()

        // Bottom-left "< Spaces" button and top-right header controls in Downloads must hit
        // PassThroughHostingView itself so SwiftUI delivers clicks (not nil, not NSPageView).
        #expect(passThrough.hitTest(NSPoint(x: 45, y: 28)) === passThrough)
        #expect(passThrough.hitTest(NSPoint(x: 220, y: 575)) === passThrough)
        // Outside the floating sidebar must still pass through to the web page underneath.
        #expect(passThrough.hitTest(NSPoint(x: 500, y: 300)) == nil)

        // Docked sidebar (plain NSHostingView) must also deliver Downloads footer clicks
        // to the outer hosting view rather than NSPageView while NSPageView remains visible.
        let docked = SidebarView()
            .frame(width: 260, height: 600)
            .environmentObject(tabManager)
            .environmentObject(historyManager)
            .environmentObject(downloadManager)
            .environmentObject(appState)
            .environmentObject(privacyMode)
            .environmentObject(media)
            .environmentObject(sidebarManager)
            .environmentObject(toolbarManager)
            .modelContainer(modelContainer)
        let dockedHost = NSHostingView(rootView: docked)
        let dockedWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        dockedWindow.isReleasedWhenClosed = false
        defer { dockedWindow.close() }
        dockedWindow.contentView = dockedHost
        dockedHost.frame = NSRect(x: 0, y: 0, width: 260, height: 600)
        dockedHost.layoutSubtreeIfNeeded()

        #expect(dockedHost.hitTest(NSPoint(x: 45, y: 28)) === dockedHost)
        #expect(dockedHost.hitTest(NSPoint(x: 220, y: 575)) === dockedHost)
    }

    @Test @MainActor func evictRunawayIdleWebViewProactivelyReclaimsSingleHeavyIdleTab() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let media = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: media,
            startBackgroundMaintenance: false
        )
        tabManager.suppressesWebViewCreation = true
        let container = try #require(tabManager.activeContainer)

        let settings = SettingsStore.shared
        let originalTimeout = settings.tabAliveTimeout
        defer { settings.tabAliveTimeout = originalTimeout }
        settings.tabAliveTimeout = 60 * 60

        let now = Date()
        var tabs: [Lino.Tab] = []
        for idx in 0..<60 {
            let tab = Lino.Tab(
                url: URL(string: "https://example.com/\(idx)")!,
                title: "Tab \(idx)",
                container: container,
                type: idx == 0 ? .pinned : .normal,
                order: idx,
                isPrivate: true
            )
            tab.isWebViewReady = true
            tab.lastAccessedAt = now.addingTimeInterval(-1200)
            modelContext.insert(tab)
            container.tabs.append(tab)
            tabs.append(tab)
        }
        let activeTab = try #require(tabs.last)
        tabManager.activeTab = activeTab
        let mediaTab = tabs[1]
        mediaTab.isPlayingMedia = true
        let recentHeavyTab = tabs[2]
        recentHeavyTab.lastAccessedAt = now.addingTimeInterval(-60) // < 5m idle
        let runawayTabA = tabs[3]
        let runawayTabB = tabs[4]

        var footprints: [UUID: UInt64] = [:]
        for tab in tabs { footprints[tab.id] = 40 * 1024 * 1024 }
        footprints[tabs[0].id] = 900 * 1024 * 1024 // pinned: protected
        footprints[mediaTab.id] = 950 * 1024 * 1024 // playing media: protected
        footprints[recentHeavyTab.id] = 900 * 1024 * 1024 // idle < 5m: protected
        footprints[activeTab.id] = 1_200 * 1024 * 1024 // active: protected
        footprints[runawayTabA.id] = 700 * 1024 * 1024
        footprints[runawayTabB.id] = 980 * 1024 * 1024

        let evicted = tabManager.evictRunawayIdleWebViewIfNeeded(
            now: now,
            thresholdBytes: 512 * 1024 * 1024,
            containers: [container],
            footprintProvider: { footprints[$0.id] }
        )
        #expect(evicted == true)
        // Only the single heaviest eligible normal idle tab is reclaimed per pass.
        #expect(runawayTabB.isWebViewReady == false)
        #expect(runawayTabA.isWebViewReady == true)
        #expect(tabs[0].isWebViewReady == true)
        #expect(mediaTab.isWebViewReady == true)
        #expect(recentHeavyTab.isWebViewReady == true)
        #expect(activeTab.isWebViewReady == true)
    }

    @Test func pruneOrphanedContainerSettingsRemovesStaleUUIDsAndKeepsValidSpaces() throws {
        let suiteName = "com.linobrowser.tests.orphan-prune.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let validID = UUID()
        let orphanID1 = UUID()
        let orphanID2 = UUID()

        defaults.set(Data([1, 2, 3]), forKey: "settings.container.\(validID.uuidString).environment")
        defaults.set("google", forKey: "settings.container.\(validID.uuidString).defaultSearch")
        defaults.set(Data([4, 5, 6]), forKey: "settings.container.\(orphanID1.uuidString).environment")
        defaults.set(Data([7, 8, 9]), forKey: "settings.container.\(orphanID1.uuidString).privacy")
        defaults.set("1 Day", forKey: "settings.container.\(orphanID2.uuidString).autoClearTabsAfter")
        defaults.set(true, forKey: "settings.autoUpdateEnabled")

        let removed = SettingsStore.shared.pruneOrphanedContainerSettings(
            keeping: [validID],
            userDefaults: defaults
        )

        #expect(removed == 3)
        #expect(defaults.data(forKey: "settings.container.\(validID.uuidString).environment") != nil)
        #expect(defaults.string(forKey: "settings.container.\(validID.uuidString).defaultSearch") == "google")
        #expect(defaults.object(forKey: "settings.container.\(orphanID1.uuidString).environment") == nil)
        #expect(defaults.object(forKey: "settings.container.\(orphanID1.uuidString).privacy") == nil)
        #expect(defaults.object(forKey: "settings.container.\(orphanID2.uuidString).autoClearTabsAfter") == nil)
        #expect(defaults.bool(forKey: "settings.autoUpdateEnabled") == true)
    }

    @Test @MainActor func historyManagerPersistsCoalescedWritesAndPurgesPersistentHistory() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-history-purge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let storeURL = tmpDir.appendingPathComponent("TestLino.sqlite")
        let config = ModelConfiguration(
            "TestLino",
            schema: Schema([TabContainer.self, History.self, Download.self]),
            url: storeURL
        )
        let modelContainer = try ModelContainer(
            for: TabContainer.self, History.self, Download.self,
            configurations: config
        )
        let modelContext = ModelContext(modelContainer)
        let container = TabContainer(name: "Main", emoji: "🌐")
        modelContext.insert(container)
        try modelContext.save()

        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        for i in 0..<25 {
            historyManager.record(
                title: "Page \(i)",
                url: URL(string: "https://site\(i).example.com/p/\(i)")!,
                container: container
            )
        }
        await historyManager.waitForPendingOperations()

        let matches = await historyManager.searchMatches("example.com", activeContainerId: container.id, limit: 50)
        #expect(matches.count == 25)

        let beforeTxCount = (try? modelContext.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>()).count) ?? 0
        #expect(beforeTxCount > 0)

        let purged = await historyManager.purgePersistentHistory(before: Date().addingTimeInterval(60))
        #expect(purged == true)

        let afterTxCount = (try? modelContext.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>()).count) ?? -1
        #expect(afterTxCount == 0)

        // Data remains intact after persistent history purge.
        let afterPurge = historyManager.search("example.com", activeContainerId: container.id, limit: 50)
        #expect(afterPurge.count == 25)
    }

    @Test @MainActor func enforceBackgroundMemoryBudgetAndWarningPressureEvictHeavyModerateTabs() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController,
            startBackgroundMaintenance: false
        )
        tabManager.suppressesWebViewCreation = true
        let container = try #require(tabManager.activeContainer)

        let settings = SettingsStore.shared
        let originalTimeout = settings.tabAliveTimeout
        let originalMode = settings.tabMemoryMode
        defer {
            settings.tabAliveTimeout = originalTimeout
            settings.tabMemoryMode = originalMode
        }
        settings.tabAliveTimeout = 60 * 60
        settings.tabMemoryMode = .balanced

        let now = Date()
        let perTabBytes = max(UInt64(64 * 1024 * 1024), (TabManager.runawayTabFootprintBytes * 60) / 100)
        let bgCount = max(3, Int(TabManager.backgroundMemoryBudgetBytes / perTabBytes) + 2)
        var tabs: [Lino.Tab] = []
        var footprints: [UUID: UInt64] = [:]
        for idx in 0...(bgCount) {
            let tab = Lino.Tab(
                url: URL(string: "https://site\(idx).example.com")!,
                title: "Tab \(idx)",
                container: container,
                type: .normal,
                order: idx,
                isPrivate: true
            )
            tab.isWebViewReady = true
            tab.lastAccessedAt = now.addingTimeInterval(-1200)
            modelContext.insert(tab)
            container.tabs.append(tab)
            tabs.append(tab)
            // Make tab[0] slightly heavier than siblings (still strictly below runawayTabFootprintBytes).
            footprints[tab.id] = idx == 0 ? (perTabBytes + 8 * 1024 * 1024) : perTabBytes
        }
        tabManager.activeTab = tabs.last

        // 1) Periodic aggregate budget check evicts heaviest idle tab(s) when total > budget.
        let evicted = tabManager.enforceBackgroundMemoryBudget(
            now: now,
            budgetBytes: TabManager.backgroundMemoryBudgetBytes,
            containers: [container],
            memoryState: .tight,
            footprintProvider: { footprints[$0.id] }
        )
        #expect(evicted >= 1)
        #expect(tabs[0].isWebViewReady == false)
        #expect(tabs.last?.isWebViewReady == true)

        // 2) Re-mark all tabs live and verify warning memory pressure also trims aggregate over-budget tabs
        //    even when no single tab hits the individual runaway threshold.
        for tab in tabs { tab.isWebViewReady = true }
        tabManager.handleMemoryPressure(
            level: .warning,
            now: now,
            containers: [container],
            footprintProvider: { footprints[$0.id] }
        )
        #expect(tabs[0].isWebViewReady == false)
        #expect(tabs.last?.isWebViewReady == true)

        // 3) Verify BrowserEngine process pool cache clearing executes safely.
        BrowserEngine.shared.clearWebProcessCaches()
    }

    @Test @MainActor func memoryBudgetDeduplicatesSharedPIDsProtectsActivePIDAndFallsBackToAgedPinnedTabs() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController,
            startBackgroundMaintenance: false
        )
        tabManager.suppressesWebViewCreation = true
        let container = try #require(tabManager.activeContainer)

        let settings = SettingsStore.shared
        let originalTimeout = settings.tabAliveTimeout
        defer { settings.tabAliveTimeout = originalTimeout }
        settings.tabAliveTimeout = 60 * 60

        let now = Date()
        let activeTab = Lino.Tab(
            url: URL(string: "https://active.example.com")!,
            title: "Active",
            container: container,
            type: .normal,
            order: 0,
            isPrivate: true
        )
        let sharedWithActiveTab = Lino.Tab(
            url: URL(string: "https://active.example.com/popup")!,
            title: "Popup",
            container: container,
            type: .normal,
            order: 1,
            isPrivate: true
        )
        let sharedBgA = Lino.Tab(
            url: URL(string: "https://shared.example.com/a")!,
            title: "Shared A",
            container: container,
            type: .normal,
            order: 2,
            isPrivate: true
        )
        let sharedBgB = Lino.Tab(
            url: URL(string: "https://shared.example.com/b")!,
            title: "Shared B",
            container: container,
            type: .normal,
            order: 3,
            isPrivate: true
        )
        let recentPinned = Lino.Tab(
            url: URL(string: "https://recent-pin.example.com")!,
            title: "Recent Pinned",
            container: container,
            type: .pinned,
            order: 4,
            isPrivate: true
        )
        let agedPinned = Lino.Tab(
            url: URL(string: "https://aged-pin.example.com")!,
            title: "Aged Pinned",
            container: container,
            type: .pinned,
            order: 5,
            isPrivate: true
        )

        for tab in [activeTab, sharedWithActiveTab, sharedBgA, sharedBgB, recentPinned, agedPinned] {
            tab.isWebViewReady = true
            modelContext.insert(tab)
            container.tabs.append(tab)
        }
        tabManager.activeTab = activeTab
        sharedWithActiveTab.lastAccessedAt = now.addingTimeInterval(-600)
        sharedBgA.lastAccessedAt = now.addingTimeInterval(-600)
        sharedBgB.lastAccessedAt = now.addingTimeInterval(-600)
        recentPinned.lastAccessedAt = now.addingTimeInterval(-300) // 5m (< 15m pinned grace)
        agedPinned.lastAccessedAt = now.addingTimeInterval(-1200) // 20m (>= 15m pinned grace)

        let pids: [UUID: pid_t] = [
            activeTab.id: 1001,
            sharedWithActiveTab.id: 1001, // shares active tab's PID
            sharedBgA.id: 2002,
            sharedBgB.id: 2002,           // shares PID 2002 (must count once, not 2x)
            recentPinned.id: 3003,
            agedPinned.id: 4004
        ]
        // Total unique non-active background = 200MB (PID 2002) + 150MB (3003) + 150MB (4004) = 500MB.
        // Without PID deduplication or active-PID exclusion this would look like 1,300MB.
        let footprints: [UUID: UInt64] = [
            activeTab.id: 600 * 1024 * 1024,
            sharedWithActiveTab.id: 600 * 1024 * 1024,
            sharedBgA.id: 200 * 1024 * 1024,
            sharedBgB.id: 200 * 1024 * 1024,
            recentPinned.id: 150 * 1024 * 1024,
            agedPinned.id: 150 * 1024 * 1024
        ]

        // 1) Under 550MB budget, unique non-active total is 500MB -> 0 evictions.
        let evictedWithinBudget = tabManager.enforceBackgroundMemoryBudget(
            now: now,
            budgetBytes: 550 * 1024 * 1024,
            containers: [container],
            footprintProvider: { footprints[$0.id] },
            pidProvider: { pids[$0.id] }
        )
        #expect(evictedWithinBudget == 0)
        #expect(sharedWithActiveTab.isWebViewReady == true)

        // 2) With normal tabs gone, aged heavy pinned tab is evicted when total (300MB) > 200MB budget,
        //    while recent pinned tab (< 15m idle) and active-PID tab remain untouched.
        sharedBgA.isWebViewReady = false
        sharedBgB.isWebViewReady = false
        let evictedPinned = tabManager.enforceBackgroundMemoryBudget(
            now: now,
            budgetBytes: 200 * 1024 * 1024,
            containers: [container],
            footprintProvider: { footprints[$0.id] },
            pidProvider: { pids[$0.id] }
        )
        #expect(evictedPinned == 1)
        #expect(agedPinned.isWebViewReady == false)
        #expect(recentPinned.isWebViewReady == true)
        #expect(sharedWithActiveTab.isWebViewReady == true)
    }

    @Test @MainActor func tabInteractionStateIsBoundedAndOmittedForPinnedTabs() throws {
        let smallBlob = Data(repeating: 0xAA, count: 1024)
        let hugeBlob = Data(repeating: 0xBB, count: Lino.Tab.maxSavedInteractionStateBytes + 1)

        #expect(Lino.Tab.boundedInteractionState(smallBlob) as? Data == smallBlob)
        #expect(Lino.Tab.boundedInteractionState(hugeBlob) == nil)
        #expect(Lino.Tab.boundedInteractionState(nil) == nil)

        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let container = TabContainer(name: "Main", emoji: "🌐")
        modelContext.insert(container)

        let pinnedTab = Lino.Tab(
            url: URL(string: "https://example.com")!,
            title: "Pinned",
            container: container,
            type: .pinned,
            order: 0,
            isPrivate: true
        )
        pinnedTab.savedInteractionState = smallBlob
        pinnedTab.destroyWebView(preserveInteractionState: true)
        #expect(pinnedTab.savedInteractionState == nil)
    }

    @Test @MainActor func webContentProcessTerminationBreaksRapidReloadLoop() async throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController,
            startBackgroundMaintenance: false
        )
        tabManager.suppressesWebViewCreation = true
        let container = try #require(tabManager.activeContainer)

        let tab = Lino.Tab(
            url: URL(string: "https://heavy.example.com")!,
            title: "Heavy",
            container: container,
            type: .normal,
            order: 0,
            tabManager: tabManager,
            isPrivate: true
        )
        tab.isWebViewReady = true
        modelContext.insert(tab)
        container.tabs.append(tab)
        tabManager.activeTab = tab

        let delegate = TabBrowserPageDelegate()
        delegate.tab = tab

        let t0 = Date()
        // First crash on active tab attempts reload cleanly without error screen.
        delegate.handleWebContentProcessTermination(for: tab, now: t0)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(tab.hasNavigationError == false)

        // Second crash within 15s breaks the reload loop and surfaces a recoverable error.
        delegate.handleWebContentProcessTermination(for: tab, now: t0.addingTimeInterval(5))
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(tab.hasNavigationError == true)
    }

    @Test @MainActor func threeStateFreezeVMHeadroomGateAndAlwaysActiveWhitelistWorkCorrectly() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController,
            startBackgroundMaintenance: false
        )
        tabManager.suppressesWebViewCreation = true
        let container = try #require(tabManager.activeContainer)

        let settings = SettingsStore.shared
        let originalTimeout = settings.tabAliveTimeout
        let originalMode = settings.tabMemoryMode
        let originalDomains = settings.alwaysActiveDomains
        defer {
            settings.tabAliveTimeout = originalTimeout
            settings.tabMemoryMode = originalMode
            settings.alwaysActiveDomains = originalDomains
        }
        settings.tabAliveTimeout = 60 * 60
        settings.tabMemoryMode = .balanced
        settings.alwaysActiveDomains = []

        // 1) Memory mode scaling & domain whitelist normalization
        let lowPolicy = TabMemoryPolicy.resolve(physicalMemoryGB: 8, mode: .lowMemory)
        let balPolicy = TabMemoryPolicy.resolve(physicalMemoryGB: 8, mode: .balanced)
        let maxPolicy = TabMemoryPolicy.resolve(physicalMemoryGB: 8, mode: .maxTabs)
        #expect(lowPolicy.maxLiveNormalWebViews < balPolicy.maxLiveNormalWebViews)
        #expect(balPolicy.maxLiveNormalWebViews < maxPolicy.maxLiveNormalWebViews)
        #expect(balPolicy.maxLiveNormalWebViews >= 24)
        #expect(lowPolicy.backgroundSoftBudgetBytes < balPolicy.backgroundSoftBudgetBytes)
        #expect(balPolicy.backgroundSoftBudgetBytes < maxPolicy.backgroundSoftBudgetBytes)
        #expect(balPolicy.backgroundSoftBudgetBytes >= 900 * 1024 * 1024)
        #expect(balPolicy.backgroundHardCeilingBytes > balPolicy.backgroundSoftBudgetBytes)
        #expect(balPolicy.swapCriticalCeilingBytes > balPolicy.swapSoftCeilingBytes)

        #expect(settings.addAlwaysActiveDomain("https://WWW.ChatGPT.com/c/123") == "chatgpt.com")
        #expect(settings.isAlwaysActiveDomain(for: URL(string: "https://chatgpt.com/")) == true)
        #expect(settings.isAlwaysActiveDomain(for: URL(string: "https://app.chatgpt.com/chat")) == true)
        #expect(settings.isAlwaysActiveDomain(for: URL(string: "https://evilchatgpt.com/")) == false)

        // 2) VM headroom snapshot classification
        let abundantSnap = SystemMemorySnapshot(
            kernelPressure: nil,
            availableBytes: 2 * 1024 * 1024 * 1024,
            compressorBytes: 512 * 1024 * 1024,
            swapUsedBytes: 512 * 1024 * 1024
        )
        let tightSnap = SystemMemorySnapshot(
            kernelPressure: nil,
            availableBytes: 600 * 1024 * 1024,
            compressorBytes: 2 * 1024 * 1024 * 1024,
            swapUsedBytes: 1 * 1024 * 1024 * 1024
        )
        let criticalSnap = SystemMemorySnapshot(
            kernelPressure: .critical,
            availableBytes: 2 * 1024 * 1024 * 1024,
            compressorBytes: 0,
            swapUsedBytes: 0
        )
        let criticalSwapSnap = SystemMemorySnapshot(
            kernelPressure: .warning,
            availableBytes: 500 * 1024 * 1024,
            compressorBytes: 3 * 1024 * 1024 * 1024,
            swapUsedBytes: 4200 * 1024 * 1024
        )
        #expect(abundantSnap.pressureState(for: balPolicy) == .abundant)
        #expect(tightSnap.pressureState(for: balPolicy) == .tight)
        #expect(criticalSnap.pressureState(for: balPolicy) == .critical)
        #expect(criticalSwapSnap.pressureState(for: balPolicy) == .critical)

        // 3) Deep freeze eligibility & grace windows (3m normal, 8m pinned on 8 GB)
        let now = Date()
        let activeTab = Lino.Tab(url: URL(string: "https://active.example.com")!, title: "Active", container: container, type: .normal, order: 0, isPrivate: true)
        let warmNormal = Lino.Tab(url: URL(string: "https://warm.example.com")!, title: "Warm", container: container, type: .normal, order: 1, isPrivate: true)
        let idleNormal = Lino.Tab(url: URL(string: "https://idle.example.com")!, title: "Idle", container: container, type: .normal, order: 2, isPrivate: true)
        let loadingNormal = Lino.Tab(url: URL(string: "https://loading.example.com")!, title: "Loading", container: container, type: .normal, order: 3, isPrivate: true)
        let whitelistedTab = Lino.Tab(url: URL(string: "https://chatgpt.com/c/1")!, title: "ChatGPT", container: container, type: .normal, order: 4, isPrivate: true)
        let warmPinned = Lino.Tab(url: URL(string: "https://pin-warm.example.com")!, title: "Warm Pin", container: container, type: .pinned, order: 5, isPrivate: true)
        let idlePinned = Lino.Tab(url: URL(string: "https://pin-idle.example.com")!, title: "Idle Pin", container: container, type: .pinned, order: 6, isPrivate: true)

        for tab in [activeTab, warmNormal, idleNormal, loadingNormal, whitelistedTab, warmPinned, idlePinned] {
            tab.isWebViewReady = true
            modelContext.insert(tab)
            container.tabs.append(tab)
        }
        tabManager.activeTab = activeTab
        warmNormal.lastAccessedAt = now.addingTimeInterval(-120)    // 2m (< 3m grace)
        idleNormal.lastAccessedAt = now.addingTimeInterval(-240)    // 4m (>= 3m grace)
        loadingNormal.lastAccessedAt = now.addingTimeInterval(-600)
        loadingNormal.isLoading = true
        whitelistedTab.lastAccessedAt = now.addingTimeInterval(-1800)
        warmPinned.lastAccessedAt = now.addingTimeInterval(-300)    // 5m (< 8m 8GB pinned grace)
        idlePinned.lastAccessedAt = now.addingTimeInterval(-600)    // 10m (>= 8m 8GB pinned grace)

        var frozenIDs: Set<UUID> = []
        let frozenCount = tabManager.freezeIdleBackgroundTabs(
            now: now,
            containers: [container],
            policy: balPolicy,
            freezeAction: { tab in
                frozenIDs.insert(tab.id)
                return true
            }
        )
        #expect(frozenCount == 2)
        #expect(frozenIDs == Set([idleNormal.id, idlePinned.id]))

        // 4) Under .abundant VM headroom, 1.3 GB total (above 900 MB soft budget, below 1.4 GB hard ceiling)
        //    causes ZERO evictions; under .tight VM headroom, idleNormal is evicted while whitelistedTab survives!
        idleNormal.lastAccessedAt = now.addingTimeInterval(-1500)
        warmNormal.lastAccessedAt = now.addingTimeInterval(-1500)
        let footprints: [UUID: UInt64] = [
            activeTab.id: 200 * 1024 * 1024,
            whitelistedTab.id: 500 * 1024 * 1024,
            idleNormal.id: 450 * 1024 * 1024,
            warmNormal.id: 350 * 1024 * 1024
        ]
        let evictedAbundant = tabManager.enforceBackgroundMemoryBudget(
            now: now,
            containers: [container],
            memoryState: .abundant,
            policy: balPolicy,
            footprintProvider: { footprints[$0.id] }
        )
        #expect(evictedAbundant == 0)
        #expect(idleNormal.isWebViewReady == true)
        #expect(whitelistedTab.isWebViewReady == true)

        let evictedTight = tabManager.enforceBackgroundMemoryBudget(
            now: now,
            containers: [container],
            memoryState: .tight,
            policy: balPolicy,
            footprintProvider: { footprints[$0.id] }
        )
        #expect(evictedTight == 1)
        #expect(idleNormal.isWebViewReady == false)
        #expect(whitelistedTab.isWebViewReady == true)
    }

    @Test func dynamicThemePresetsAndCustomColorsMaintainContrastAndIdentity() {
        #expect(Theme.make(colorScheme: .light, preset: .default, customHex: "#FF0000") == Theme.light)
        #expect(Theme.make(colorScheme: .dark, preset: .default, customHex: "#FF0000") == Theme.dark)

        let oceanLight = Theme.make(colorScheme: .light, preset: .ocean, customHex: Theme.defaultCustomHex)
        let sageLight = Theme.make(colorScheme: .light, preset: .sage, customHex: Theme.defaultCustomHex)
        #expect(oceanLight != Theme.light)
        #expect(oceanLight != sageLight)

        // Normalize valid 3/6-digit hex and fall back on invalid input.
        #expect(Theme.normalizedHex("abc") == "#AABBCC")
        #expect(Theme.normalizedHex("  #3b74d8 ") == "#3B74D8")
        #expect(Theme.normalizedHex("not-a-hex", fallback: "#123456") == "#123456")

        // All presets and extreme custom seeds (bright yellow, white, black, vivid violet)
        // must keep accent luminance low enough for crisp white text on buttons & sidebar pills.
        let extremeHexes = ["#FFEE00", "#00FF88", "#FFFFFF", "#000000", "#8B5CF6", "#FF3B30"]
        for scheme in [ColorScheme.light, .dark] {
            let maxAllowedLuminance: CGFloat = (scheme == .dark) ? 0.26 : 0.22
            for preset in ThemePreset.builtInPresets where preset != .default {
                let theme = Theme.make(colorScheme: scheme, preset: preset, customHex: Theme.defaultCustomHex)
                #expect(Theme.relativeLuminance(of: NSColor(theme.accent)) <= maxAllowedLuminance)
            }
            for hex in extremeHexes {
                let theme = Theme.make(colorScheme: scheme, preset: .custom, customHex: hex)
                #expect(theme.themeKey == "custom:\(hex)")
                #expect(Theme.relativeLuminance(of: NSColor(theme.accent)) <= maxAllowedLuminance)
            }
        }
    }

    @Test func appearanceManagerPersistsAndResetsThemeSelection() {
        let suiteName = "lino.tests.appearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = AppearanceManager(userDefaults: defaults)
        #expect(manager.themePreset == .default)
        #expect(manager.lightTheme == Theme.light)
        #expect(manager.darkTheme == Theme.dark)

        manager.selectThemePreset(.lavender)
        #expect(manager.themePreset == .lavender)
        #expect(manager.lightTheme.themeKey == "lavender")
        #expect(manager.darkTheme.themeKey == "lavender")

        manager.setCustomThemeHex("#ff6600")
        #expect(manager.themePreset == .custom)
        #expect(manager.customThemeHex == "#FF6600")
        #expect(manager.lightTheme.themeKey == "custom:#FF6600")

        // Reload from persisted defaults
        let reloaded = AppearanceManager(userDefaults: defaults)
        #expect(reloaded.themePreset == .custom)
        #expect(reloaded.customThemeHex == "#FF6600")
        #expect(reloaded.lightTheme == manager.lightTheme)
        #expect(reloaded.darkTheme == manager.darkTheme)

        reloaded.resetThemeToDefault()
        #expect(reloaded.themePreset == .default)
        #expect(reloaded.lightTheme == Theme.light)
        #expect(reloaded.darkTheme == Theme.dark)
    }
}
