import ContentBlockerConverter
import FilterEngine
import Foundation
import JavaScriptCore
@testable import Lino
import WebKit
import XCTest

final class AdBlockEngineTests: XCTestCase {
    func testSpaceAdBlockSettingsBackwardCompatibleDecodingAndDefaults() throws {
        let legacyJSON = #"{"enabled": true}"#
        let decoded = try JSONDecoder().decode(
            SpaceAdBlockSettings.self,
            from: Data(legacyJSON.utf8)
        )
        XCTAssertTrue(decoded.enabled)
        XCTAssertTrue(decoded.blockRegional)
        XCTAssertFalse(decoded.blockAnnoyances)
        XCTAssertTrue(decoded.allowedDomains.isEmpty)

        let privacyDefaults = SpacePrivacySettings()
        XCTAssertTrue(privacyDefaults.adBlock.enabled)
        XCTAssertTrue(privacyDefaults.blockThirdPartyTrackers)
        XCTAssertFalse(privacyDefaults.blockFingerprinting)
    }

    func testDomainAllowlistNormalizationAndSubdomainMatching() {
        var adBlock = SpaceAdBlockSettings()
        adBlock.setDomainAllowed(true, host: "https://WWW.Example.COM/path?q=1")
        XCTAssertEqual(adBlock.allowedDomains, ["example.com"])

        XCTAssertTrue(adBlock.isDomainAllowed(for: URL(string: "https://example.com/")))
        XCTAssertTrue(adBlock.isDomainAllowed(for: URL(string: "https://sub.example.com/page")))
        XCTAssertFalse(adBlock.isDomainAllowed(for: URL(string: "https://notexample.com/")))

        adBlock.setDomainAllowed(false, host: "sub.example.com")
        XCTAssertTrue(adBlock.allowedDomains.isEmpty)
    }

    func testContentBlockerConverterAndWebKitCompilation() throws {
        let rules = [
            "||doubleclick.net^",
            "||googlesyndication.com^$third-party",
            "@@||ads.example.com^$document",
            "example.org##.ad-banner",
            "example.org#%#//scriptlet('set-constant', 'adblockTest', 'true')"
        ]

        let result = ContentBlockerConverter().convertArray(
            rules: rules,
            safariVersion: SafariVersion.autodetect(),
            advancedBlocking: true
        )

        XCTAssertGreaterThan(result.safariRulesCount, 0)
        XCTAssertNotNil(result.advancedRulesText)
        XCTAssertTrue(result.advancedRulesText?.contains("set-constant") == true)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-ab-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = try XCTUnwrap(WKContentRuleListStore(url: tmpDir))
        let exp = expectation(description: "Compile WebKit content rule list")
        var compiledList: WKContentRuleList?
        var compileError: Error?

        DispatchQueue.main.async {
            store.compileContentRuleList(
                forIdentifier: "test-bucket",
                encodedContentRuleList: result.safariRulesJSON
            ) { list, error in
                compiledList = list
                compileError = error
                exp.fulfill()
            }
        }

        wait(for: [exp], timeout: 10)
        XCTAssertNil(compileError)
        XCTAssertNotNil(compiledList)
    }

    func testFilterEngineLookupAndScriptletRuntime() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-fe-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let advancedRules = """
        example.com##.sponsored-card
        example.com#?#div:contains(Sponsored)
        example.com#%#//scriptlet('set-constant', 'ytAdBlocked', 'true')
        """

        let webExt = try WebExtension(containerURL: tmpDir, version: SafariVersion.autodetect())
        _ = try webExt.buildFilterEngine(rules: advancedRules)

        let matchedURL = try XCTUnwrap(URL(string: "https://www.example.com/watch"))
        let matchedConfig = try XCTUnwrap(webExt.lookup(pageUrl: matchedURL, topUrl: nil))
        XCTAssertFalse(matchedConfig.css.isEmpty)
        XCTAssertFalse(matchedConfig.extendedCss.isEmpty)
        XCTAssertEqual(matchedConfig.scriptlets.first?.name, "set-constant")

        let scriptSource = AdBlockScriptletRuntime.shared.buildScriptSource(
            for: matchedConfig,
            pageURL: matchedURL
        )
        XCTAssertNotNil(scriptSource)
        XCTAssertTrue(scriptSource?.contains("__lino-ab-css") == true, "Missing CSS injection in: \(scriptSource ?? "nil")")
        XCTAssertTrue(scriptSource?.contains("ExtendedCss") == true, "Missing ExtendedCss in: \(scriptSource ?? "nil")")

        let cleanURL = try XCTUnwrap(URL(string: "https://unrelated.org/"))
        let cleanConfig = webExt.lookup(pageUrl: cleanURL, topUrl: nil)
        if let cleanConfig {
            XCTAssertNil(
                AdBlockScriptletRuntime.shared.buildScriptSource(for: cleanConfig, pageURL: cleanURL)
            )
        }
    }

    func testBundledBaselineResourcesLoadAndDecompress() {
        for sourceId in ["2_optimized", "204_optimized", "3_optimized", "118_optimized", "224_optimized", "14_optimized"] {
            let text = AdBlockStorage.shared.loadSourceText(for: sourceId)
            XCTAssertNotNil(text, "Missing bundled baseline filter: \(sourceId)")
            XCTAssertFalse(text?.isEmpty ?? true)
        }
        XCTAssertNotNil(AdBlockScriptletRuntime.shared.lookupScriptlet(named: "set-constant"))
        XCTAssertNotNil(AdBlockScriptletRuntime.shared.lookupScriptlet(named: "ubo-set-constant.js"))
    }

    func testCNAMEBloatFilterAndUnscopedExtendedCSSSanitization() {
        // Prunes bare 3+-label merchant CNAME-cloaking rules
        XCTAssertTrue(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||sst.randomshop.com^"))
        XCTAssertTrue(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||load.example-store.de^"))
        XCTAssertTrue(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||a.b.example.co.uk^"))

        // Preserves 2-label domains, 2-level ccTLD domains, optioned rules, path rules, and exceptions
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||doubleclick.net^"))
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||tracker.co.uk^"))
        // Simple $third-party / $script merchant CNAME rows are also pruned (DFA bloat).
        XCTAssertTrue(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||sst.randomshop.com^$third-party"))
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||doubleclick.net^$third-party"))
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||analytics.google.com/g/collect"))
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("@@||sst.randomshop.com^"))

        // Strips unscoped extended-CSS / scriptlets / CSS-inject while preserving domain-scoped rules
        let raw = """
        #?##adbd.overdiv
        #$?#html > div[style="position: fixed;"] { remove: true; }
        #%#//scriptlet('set-constant', 'globalAd', 'true')
        #$#div[class*=" "][style^="width: 1px"] { display: block !important; }
        example.com#?#div:contains(Sponsored)
        example.com##.ad-slot
        example.com#%#//scriptlet('set-constant', 'x', '1')
        example.com#$#.ad { display: none !important; }
        """
        let sanitized = AdBlockFilterUpdater.sanitizeAdvancedRules(raw) ?? ""
        XCTAssertFalse(sanitized.contains("#?##adbd.overdiv"))
        XCTAssertFalse(sanitized.contains("#$?#html"))
        XCTAssertFalse(sanitized.contains("globalAd"))
        XCTAssertFalse(sanitized.contains(#"[class*=" "]"#))
        XCTAssertTrue(sanitized.contains("example.com#?#div:contains(Sponsored)"))
        XCTAssertTrue(sanitized.contains("example.com##.ad-slot"))
        XCTAssertTrue(sanitized.contains("set-constant"))
        XCTAssertTrue(sanitized.contains("example.com#$#.ad"))
    }

    func testExtendedCSSEventTrackerReusePatchPreventsListenerLeak() throws {
        guard let data = AdBlockStorage.loadBundledAdBlockResource(named: "extended-css.min", extension: "js"),
              let raw = String(data: data, encoding: .utf8)
        else {
            return XCTFail("Missing bundled extended-css.min.js")
        }

        // Source-built @adguard/extended-css v2.3.0 needs zero runtime string patching in Swift.
        let patched = AdBlockScriptletRuntime.applyExtendedCSSPerformancePatches(to: raw)
        XCTAssertEqual(patched, raw, "Source-built extended-css.min.js must not require runtime Swift string patching")
        XCTAssertTrue(patched.contains("v2.3.0"), "Bundled extended-css.min.js should be built from @adguard/extended-css v2.3.0")
        XCTAssertTrue(patched.contains("1200"), "THROTTLE_DELAY_MS must be 1200ms in source-built bundle")
        XCTAssertTrue(patched.contains("__linoAbScrollUntil"), "Scroll-gating must be compiled into source-built bundle")
        XCTAssertTrue(patched.contains("requestIdleCallback"))
        XCTAssertTrue(patched.contains("_linoNextAt"), "Adaptive execution-time backoff must be compiled into source-built bundle")
        XCTAssertTrue(patched.contains("isConnected"), "Disconnected node pruning must be compiled into source-built bundle")
        XCTAssertTrue(patched.contains("_linoAffectedMap"), "O(1) WeakMap affectedElements lookup must be compiled into source-built bundle")
        XCTAssertTrue(patched.contains("document.hidden"), "Hidden tabs must skip ExtendedCss rescans")
        XCTAssertTrue(patched.contains("_linoVisHooked"), "Hidden-tab skip must resume via one-shot visibilitychange listener")
        XCTAssertTrue(patched.contains("passive:!0"), "EventTracker listeners must be passive")
        XCTAssertTrue(patched.contains("remove-attr") && patched.contains("remove-class"), "v2.3.0 action pseudo-classes must be present")
        XCTAssertFalse(patched.contains("pointerlockchange"), "High-frequency EventTracker events must stay trimmed")

        let jsCtx = try XCTUnwrap(JSContext())
        var parseErr: String?
        jsCtx.exceptionHandler = { _, exc in parseErr = exc?.toString() }
        let encodedPatched = try XCTUnwrap(String(data: JSONEncoder().encode(patched), encoding: .utf8))
        _ = jsCtx.evaluateScript("new Function(\(encodedPatched))")
        XCTAssertNil(parseErr, "Source-built extended-css.min.js must parse cleanly in JSC: \(parseErr ?? "")")
        XCTAssertFalse(patched.contains("__linoAbInteractUntil"))
        XCTAssertTrue(
            AdBlockScriptletRuntime.isPathologicalCSSSelectorRule(
                #"div[class*=" "][style^="width: 1px; height: 1px"] { display: block !important; }"#
            )
        )
        XCTAssertFalse(AdBlockScriptletRuntime.isPathologicalCSSSelectorRule(".ad-banner { display: none !important; }"))

        // Verify bundled scriptlets (remove-class, trusted-click-element) get scroll-gated & throttled.
        if let removeClass = AdBlockScriptletRuntime.shared.lookupScriptlet(named: "remove-class") {
            XCTAssertFalse(removeClass.contains("disconnect(),t(),connect()}),20)"))
            XCTAssertTrue(removeClass.contains("window.__linoAbScrollUntil"))
            XCTAssertTrue(removeClass.contains("600)"))
        }
        if let trustedClick = AdBlockScriptletRuntime.shared.lookupScriptlet(named: "trusted-click-element") {
            XCTAssertTrue(trustedClick.contains("window.__linoAbScrollUntil"))
        }
    }

    func testExtendedCSSRunsOnlyInMainFrameAtDocumentEnd() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-fe-split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let advancedRules = """
        example.com##.sponsored-card
        example.com#?#div:contains(Sponsored)
        """
        let webExt = try WebExtension(containerURL: tmpDir, version: SafariVersion.autodetect())
        _ = try webExt.buildFilterEngine(rules: advancedRules)

        let url = try XCTUnwrap(URL(string: "https://example.com/feed"))
        let config = try XCTUnwrap(webExt.lookup(pageUrl: url, topUrl: nil))
        let built = try XCTUnwrap(AdBlockScriptletRuntime.shared.buildUserScripts(for: config, pageURL: url))

        XCTAssertEqual(built.scripts.count, 2)
        XCTAssertEqual(built.scripts[0].injectionTime, .atDocumentStart)
        XCTAssertFalse(built.scripts[0].isForMainFrameOnly)
        XCTAssertEqual(built.scripts[1].injectionTime, .atDocumentEnd)
        XCTAssertTrue(built.scripts[1].isForMainFrameOnly)
        XCTAssertFalse(built.fingerprint.isEmpty)
        XCTAssertTrue(built.scripts[1].source.contains("THROTTLE_DELAY_MS = 1200") || built.scripts[1].source.contains("1200"))
        XCTAssertTrue(built.scripts[1].source.contains("__linoAbScrollUntil"))
        XCTAssertTrue(built.scripts[1].source.contains("_linoAffectedMap"))
        XCTAssertFalse(built.scripts[1].source.contains(#"attributeFilter:["id","class"]"#))
        XCTAssertFalse(built.scripts[1].source.contains(#""mousemove""#))

        // Pure native CSS `:has()` rules are promoted to static `<style>` without loading extended-css.min.js
        XCTAssertTrue(AdBlockScriptletRuntime.isNativeCompatibleCSS(#"div[data-testid="inlinePrompt"]:has(> div > a[href="/i/premium_sign_up"])"#))
        XCTAssertFalse(AdBlockScriptletRuntime.isNativeCompatibleCSS(#"h2[role="heading"]:contains(/Promoted/)"#))
        XCTAssertFalse(AdBlockScriptletRuntime.isNativeCompatibleCSS(#"#layers a[href$="/cookies"]:upward(2)"#))
        XCTAssertEqual(
            AdBlockScriptletRuntime.rewriteSimpleUpwardSelector(
                "ytd-rich-grid-renderer ytd-rich-item-renderer div > ytd-display-ad-renderer:upward(2)"
            ),
            "ytd-rich-grid-renderer ytd-rich-item-renderer:has(> div > ytd-display-ad-renderer)"
        )
        XCTAssertTrue(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||sst.randomshop.com^$third-party"))
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||doubleclick.net^$third-party"))
    }

    func testPruneStaleRuleListsRemovesLegacyAndOrphanedLists() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = try XCTUnwrap(WKContentRuleListStore(url: tmpDir))
        let minimalJSON = #"[{"trigger":{"url-filter":".*example\\.invalid"},"action":{"type":"block"}}]"#

        var meta = AdBlockMetadata()
        meta.compilerVersion = AdBlockMetadata.currentCompilerVersion
        meta.bucketHashes[AdBlockBucket.ads.rawValue] = "keephash1234"
        let validID = meta.ruleListIdentifier(for: .ads)
        let legacyV1ID = "com.linobrowser.adblock.privacy.oldv1hash"
        let orphanedV2ID = "com.linobrowser.adblock.v2.ads.oldhash9999"
        let unrelatedID = "com.linobrowser.other.list"

        for id in [validID, legacyV1ID, orphanedV2ID, unrelatedID] {
            let exp = expectation(description: "compile \(id)")
            DispatchQueue.main.async {
                store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: minimalJSON) { list, error in
                    XCTAssertNil(error)
                    XCTAssertNotNil(list)
                    exp.fulfill()
                }
            }
            wait(for: [exp], timeout: 5)
        }

        let engine = AdBlockEngine(storage: AdBlockStorage(rootURL: tmpDir), ruleListStore: store)
        let pruneExp = expectation(description: "prune stale rule lists")
        engine.pruneStaleRuleLists(keeping: meta) {
            pruneExp.fulfill()
        }
        wait(for: [pruneExp], timeout: 5)

        let checkExp = expectation(description: "check remaining identifiers")
        var remaining: Set<String> = []
        DispatchQueue.main.async {
            store.getAvailableContentRuleListIdentifiers { ids in
                remaining = Set(ids ?? [])
                checkExp.fulfill()
            }
        }
        wait(for: [checkExp], timeout: 5)

        XCTAssertTrue(remaining.contains(validID))
        XCTAssertTrue(remaining.contains(unrelatedID))
        XCTAssertFalse(remaining.contains(legacyV1ID))
        XCTAssertFalse(remaining.contains(orphanedV2ID))
    }

    func testPruneStaleRuleListsRemovesRedundantPerBucketListsAndOrphanTempFiles() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-prune-masks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = try XCTUnwrap(WKContentRuleListStore(url: tmpDir))
        let minimalJSON = #"[{"trigger":{"url-filter":".*example\\.invalid"},"action":{"type":"block"}}]"#

        let mask = AdBlockCategoryMask([.ads, .privacy])
        var meta = AdBlockMetadata()
        meta.compilerVersion = AdBlockMetadata.currentCompilerVersion
        meta.bucketHashes[AdBlockBucket.ads.rawValue] = "adshash12345"
        meta.bucketHashes[AdBlockBucket.privacy.rawValue] = "privhash1234"
        meta.bucketHashes[AdBlockBucket.regional.rawValue] = "reghash12345"
        meta.maskHashes[mask.storageKey] = "maskhash1234"

        let maskID = meta.ruleListIdentifier(forMask: mask)
        let coveredAdsID = meta.ruleListIdentifier(for: .ads)
        let uncoveredRegionalID = meta.ruleListIdentifier(for: .regional)

        for id in [maskID, coveredAdsID, uncoveredRegionalID] {
            let exp = expectation(description: "compile \(id)")
            DispatchQueue.main.async {
                store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: minimalJSON) { list, error in
                    XCTAssertNil(error)
                    XCTAssertNotNil(list)
                    exp.fulfill()
                }
            }
            wait(for: [exp], timeout: 5)
        }

        let engine = AdBlockEngine(storage: AdBlockStorage(rootURL: tmpDir), ruleListStore: store)
        let pruneExp = expectation(description: "prune redundant per-bucket list")
        engine.pruneStaleRuleLists(keeping: meta) {
            pruneExp.fulfill()
        }
        wait(for: [pruneExp], timeout: 5)

        var remaining: Set<String> = []
        let checkExp = expectation(description: "check remaining after mask prune")
        DispatchQueue.main.async {
            store.getAvailableContentRuleListIdentifiers { ids in
                remaining = Set(ids ?? [])
                checkExp.fulfill()
            }
        }
        wait(for: [checkExp], timeout: 5)

        XCTAssertTrue(remaining.contains(maskID))
        XCTAssertTrue(remaining.contains(uncoveredRegionalID))
        XCTAssertFalse(remaining.contains(coveredAdsID))

        // Verify orphaned mkstemp file sweep removes aged ContentRuleListXXXXXX files only.
        let oldTemp = tmpDir.appendingPathComponent("ContentRuleListOtwGGa")
        let freshTemp = tmpDir.appendingPathComponent("ContentRuleListAb12Cd")
        let activeList = tmpDir.appendingPathComponent("ContentRuleList-com.linobrowser.adblock.v14.mask-15.abc")
        try Data([1]).write(to: oldTemp)
        try Data([1]).write(to: freshTemp)
        try Data([1]).write(to: activeList)
        let oldDate = Date().addingTimeInterval(-3600)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldTemp.path)

        let swept = AdBlockEngine.cleanupOrphanedContentRuleListTempFiles(in: tmpDir, minAgeSeconds: 600)
        XCTAssertEqual(swept, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldTemp.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshTemp.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeList.path))
    }

    func testOptimizeSafariRulesJSONScopesCSSAndCoalescesExceptions() throws {
        let inputRules: [[String: Any]] = [
            // Global CSS mixing fast #id/.class with pathological [style*=] / combinators
            [
                "trigger": ["url-filter": ".*"],
                "action": [
                    "type": "css-display-none",
                    "selector": "#ad-top, .banner-ad, [style*=\"position: fixed\"], div > a[href^=\"https://ads.\"]"
                ]
            ],
            // Global CSS with ONLY expensive selectors -> dropped completely
            [
                "trigger": ["url-filter": ".*"],
                "action": [
                    "type": "css-display-none",
                    "selector": "[style*=\"left: -43px\"], body > div.popup + div[id]"
                ]
            ],
            // Domain-scoped CSS -> preserved in full AND scoped to document
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*example.com"]],
                "action": [
                    "type": "css-display-none",
                    "selector": "div[data-ad=\"1\"] > span.promo"
                ]
            ],
            // Pre-block $elemhide exceptions -> scoped to document AND coalesced into 1 rule
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*site-a.com"]],
                "action": ["type": "ignore-previous-rules"]
            ],
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*site-b.com"]],
                "action": ["type": "ignore-previous-rules"]
            ],
            // URL block rule -> NOT restricted to document
            [
                "trigger": ["url-filter": "^[^:]+://+([^:/]+\\.)?doubleclick\\.net[/:]"],
                "action": ["type": "block"]
            ],
            // Post-block URL allowlist exceptions -> NOT restricted to document, still coalesced
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*allow-a.com"]],
                "action": ["type": "ignore-previous-rules"]
            ],
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*allow-b.com"]],
                "action": ["type": "ignore-previous-rules"]
            ],
            // Specific-URL allowlist exceptions sharing identical url-filter -> coalesced across if-domain
            [
                "trigger": ["url-filter": "^[^:]+://+([^:/]+\\.)?googletagmanager\\.com\\/gtm\\.js", "if-domain": ["*site1.com"]],
                "action": ["type": "ignore-previous-rules"]
            ],
            [
                "trigger": ["url-filter": "^[^:]+://+([^:/]+\\.)?googletagmanager\\.com\\/gtm\\.js", "if-domain": ["*site2.com", "*site1.com"]],
                "action": ["type": "ignore-previous-rules"]
            ]
        ]

        let inputData = try JSONSerialization.data(withJSONObject: inputRules)
        let inputJSON = try XCTUnwrap(String(data: inputData, encoding: .utf8))
        let result = AdBlockFilterUpdater.optimizeSafariRulesJSON(inputJSON)

        let outData = try XCTUnwrap(result.json.data(using: .utf8))
        let outRules = try XCTUnwrap(JSONSerialization.jsonObject(with: outData) as? [[String: Any]])
        XCTAssertEqual(result.ruleCount, outRules.count)
        XCTAssertEqual(outRules.count, 5)

        // 0: unscoped global CSS dropped; domain-scoped non-:has() CSS converted to URL-trie prefix & scoped to ["document"]
        XCTAssertEqual((outRules[0]["action"] as? [String: Any])?["selector"] as? String, "div[data-ad=\"1\"] > span.promo")
        XCTAssertEqual(
            (outRules[0]["trigger"] as? [String: Any])?["url-filter"] as? String,
            #"^[^:]+://+([^:/]+\.)?example\.com[/:]"#
        )
        XCTAssertNil((outRules[0]["trigger"] as? [String: Any])?["if-domain"])
        XCTAssertEqual((outRules[0]["trigger"] as? [String: Any])?["resource-type"] as? [String], ["document"])
        XCTAssertNil((outRules[0]["trigger"] as? [String: Any])?["load-context"])

        // 1: pre-block $elemhide exceptions coalesced + scoped to ["document"]
        XCTAssertEqual((outRules[1]["trigger"] as? [String: Any])?["resource-type"] as? [String], ["document"])
        XCTAssertEqual((outRules[1]["trigger"] as? [String: Any])?["if-domain"] as? [String], ["*site-a.com", "*site-b.com"])

        // 2: block rule has no resource-type forced
        XCTAssertEqual((outRules[2]["action"] as? [String: Any])?["type"] as? String, "block")
        XCTAssertNil((outRules[2]["trigger"] as? [String: Any])?["resource-type"])

        // 3: post-block allowlist exceptions coalesced without restricting resource-type
        XCTAssertNil((outRules[3]["trigger"] as? [String: Any])?["resource-type"])
        XCTAssertEqual((outRules[3]["trigger"] as? [String: Any])?["if-domain"] as? [String], ["*allow-a.com", "*allow-b.com"])

        // 4: specific-URL allowlist exceptions sharing identical url-filter coalesced & deduplicated
        XCTAssertEqual((outRules[4]["trigger"] as? [String: Any])?["if-domain"] as? [String], ["*site1.com", "*site2.com"])

        // All `:has(...)` and unbucketed attribute-substring selectors are pruned while normal domain selectors stay intact.
        XCTAssertTrue(AdBlockFilterUpdater.isPathologicalDomainCSSSelector(
            #"article[data-testid="tweet"]:has(path[d$="10H8.996V8h7v7z"])"#
        ))
        XCTAssertTrue(AdBlockFilterUpdater.isPathologicalDomainCSSSelector(
            #"div[data-testid="trend"]:has(> div[class]:only-child svg + span)"#
        ))
        XCTAssertTrue(AdBlockFilterUpdater.isPathologicalDomainCSSSelector(
            #"div[data-testid="primaryColumn"] > div[class^="css-"][class*=" r-"][style^="background-color: rgb("]"#
        ))
        XCTAssertTrue(AdBlockFilterUpdater.isPathologicalDomainCSSSelector(
            #"a[href*="src=promoted_trend_click"]"#
        ))
        XCTAssertTrue(AdBlockFilterUpdater.isPathologicalDomainCSSSelector(
            #"div[data-testid="eventHero"]:first-child + div:last-child"#
        ))
        XCTAssertFalse(AdBlockFilterUpdater.isPathologicalDomainCSSSelector(
            #"div[data-testid="cellInnerDiv"] > div > div[class] > div[class][data-testid="placementTracking"]"#
        ))

        // Verify advancedBlocking defaults to false (zero JS injection by default).
        let defaultPrivacy = SpacePrivacySettings()
        XCTAssertFalse(defaultPrivacy.adBlock.advancedBlocking)
        if case let .hit(scripts) = AdBlockEngine.shared.cachedAdvancedUserScriptsIfReady(
            for: URL(string: "https://example.com")!,
            privacySettings: defaultPrivacy
        ) {
            XCTAssertNil(scripts)
        } else {
            XCTFail("Expected immediate .hit(nil) when advancedBlocking is disabled")
        }
    }

    func testScriptletRuntimePrewarmAndSinglePassUpwardRewrite() throws {
        AdBlockScriptletRuntime.shared.prewarm()

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-upward-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let advancedRules = """
        example.com#?#ytd-rich-item-renderer > #content:upward(1)
        example.com#?#div:contains(Sponsored)
        """
        let webExt = try WebExtension(containerURL: tmpDir, version: SafariVersion.autodetect())
        _ = try webExt.buildFilterEngine(rules: advancedRules)

        let url = try XCTUnwrap(URL(string: "https://example.com/"))
        let config = try XCTUnwrap(webExt.lookup(pageUrl: url, topUrl: nil))
        let built = try XCTUnwrap(AdBlockScriptletRuntime.shared.buildUserScripts(for: config, pageURL: url))
        XCTAssertEqual(built.scripts.count, 2)
        XCTAssertTrue(built.scripts[0].source.contains(":has("))
        XCTAssertTrue(built.scripts[1].source.contains("ExtendedCss"))
        XCTAssertTrue(built.scripts[1].source.contains("__linoAbScrollUntil"))
        XCTAssertFalse(built.scripts[1].source.contains("pointermove"))
        XCTAssertFalse(built.scripts[1].source.contains("__linoAbInteractUntil"))
    }

    func testPromoteSimpleRemoveRulePromotesVisualSelectorsOnly() throws {
        XCTAssertEqual(
            AdBlockScriptletRuntime.promoteSimpleRemoveRule(".bili-feed-card:has(> .ad-tag) { remove: true; }"),
            ".bili-feed-card:has(> .ad-tag) { display: none !important; }"
        )
        XCTAssertNil(AdBlockScriptletRuntime.promoteSimpleRemoveRule(#"style[id="anti-ad"] { remove: true; }"#))
        XCTAssertNil(AdBlockScriptletRuntime.promoteSimpleRemoveRule("div:contains(Ad) { remove: true; }"))

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-remove-promote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let advancedRules = """
        example.com#$?#.ad-slot:has(> .badge) { remove: true; }
        """
        let webExt = try WebExtension(containerURL: tmpDir, version: SafariVersion.autodetect())
        _ = try webExt.buildFilterEngine(rules: advancedRules)

        let url = try XCTUnwrap(URL(string: "https://example.com/"))
        let config = try XCTUnwrap(webExt.lookup(pageUrl: url, topUrl: nil))
        let built = try XCTUnwrap(AdBlockScriptletRuntime.shared.buildUserScripts(for: config, pageURL: url))
        // `partitionExtendedCSS` intentionally keeps `remove: true` rules on the main-frame
        // extended-css path rather than promoting them into every-iframe document_start CSS.
        XCTAssertEqual(built.scripts.count, 1)
        XCTAssertTrue(built.scripts[0].isForMainFrameOnly)
        XCTAssertTrue(built.scripts[0].source.contains("ExtendedCss"))
    }

    func testHotPrototypeProxyScriptletsPrunedAndOutboundTextRegexHoisted() throws {
        let raw = """
        chatgpt.com#%#//scriptlet('trusted-json-set', 'WeakMap.prototype.set', '$[?(@.ads_response_id)].*', '$remove$', '', 'arg:1')
        chatgpt.com#%#(()=>{window.Element.prototype.replaceChildren=new Proxy(window.Element.prototype.replaceChildren,{});})();
        example.com#%#//scriptlet('prevent-requestAnimationFrame', 'ad')
        chatgpt.com#%#//scriptlet('trusted-replace-outbound-text', 'TextDecoder.prototype.decode', '"type":"ads"', '"type":"hidden"')
        chatgpt.com###cookie-consent
        """
        let sanitized = AdBlockFilterUpdater.sanitizeAdvancedRules(raw) ?? ""
        XCTAssertFalse(sanitized.contains("WeakMap.prototype.set"))
        XCTAssertFalse(sanitized.contains("replaceChildren"))
        XCTAssertFalse(sanitized.contains("prevent-requestAnimationFrame"))
        XCTAssertTrue(sanitized.contains("trusted-replace-outbound-text"))
        XCTAssertTrue(sanitized.contains("chatgpt.com###cookie-consent"))

        XCTAssertTrue(AdBlockScriptletRuntime.isPathologicalScriptletCall(
            name: "trusted-json-set",
            args: ["WeakMap.prototype.set", "$[?(@.ads)].*"]
        ))
        XCTAssertTrue(AdBlockScriptletRuntime.isPathologicalScriptletCall(
            name: "prevent-requestAnimationFrame",
            args: ["ad"]
        ))
        XCTAssertFalse(AdBlockScriptletRuntime.isPathologicalScriptletCall(
            name: "trusted-replace-outbound-text",
            args: ["TextDecoder.prototype.decode", "foo", "bar"]
        ))

        let outbound = try XCTUnwrap(AdBlockScriptletRuntime.shared.lookupScriptlet(named: "trusted-replace-outbound-text"))
        XCTAssertTrue(outbound.contains("_linoCompiledRe"), "trusted-replace-outbound-text should hoist RegExp compilation")

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-dedup-scriptlet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let repeatedRules = """
        chatgpt.com#%#//scriptlet('trusted-replace-outbound-text', 'TextDecoder.prototype.decode', 'aaa', 'bbb')
        chatgpt.com#%#//scriptlet('trusted-replace-outbound-text', 'TextDecoder.prototype.decode', 'ccc', 'ddd')
        chatgpt.com#%#//scriptlet('trusted-json-set', 'WeakMap.prototype.set', '$[?(@.ads)].*', '$remove$')
        """
        let webExt = try WebExtension(containerURL: tmpDir, version: SafariVersion.autodetect())
        _ = try webExt.buildFilterEngine(rules: repeatedRules)
        let url = try XCTUnwrap(URL(string: "https://chatgpt.com/c/123"))
        let config = try XCTUnwrap(webExt.lookup(pageUrl: url, topUrl: nil))
        let built = try XCTUnwrap(AdBlockScriptletRuntime.shared.buildUserScripts(for: config, pageURL: url))
        let early = built.scripts[0].source
        XCTAssertFalse(early.contains("WeakMap.prototype.set"))
        // Function body for trustedReplaceOutboundText must be declared once and called twice via __linoS0.
        let declCount = early.components(separatedBy: "function trustedReplaceOutboundText(").count - 1
        XCTAssertEqual(declCount, 1)
        XCTAssertTrue(early.contains("var __linoS0=("))
        XCTAssertEqual(early.components(separatedBy: "__linoS0(").count - 1, 2)
    }

    func testOptimizeSafariRulesJSONStripsTrailingDotStarPrunesMidDotStarAndUsesCSSTrie() throws {
        let inputRules: [[String: Any]] = [
            // Multiple CSS rules for the same domain coalesce into one URL-trie rule (exact vs wildcard subdomain preserved)
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*news.example.com", "exact.example.org"]],
                "action": ["type": "css-display-none", "selector": ".ad-slot-a"]
            ],
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*news.example.com"]],
                "action": ["type": "css-display-none", "selector": ".ad-slot-b"]
            ],
            // Trailing `.*` / `.*$` is stripped losslessly
            [
                "trigger": ["url-filter": #"\/wp-content\/plugins\/anti-adblock\/.*"#],
                "action": ["type": "block"]
            ],
            [
                "trigger": ["url-filter": #"^[^:]+://+([^:/]+\.)?tracker\.test\/beacon\/.*$"#],
                "action": ["type": "block"]
            ],
            // Mid-`.*` rule is pruned to avoid WebKit DFACheckpoint linear sub-DFAs
            [
                "trigger": ["url-filter": #"^[^:]+://+([^:/]+\.)?cdn\.example\.net\/a\/.*\/ad\.js"#],
                "action": ["type": "block"]
            ],
            [
                "trigger": ["url-filter": #"^[^:]+://+([^:/]+\.)?ads\.example\.net\/.*\/allow\.js"#],
                "action": ["type": "ignore-previous-rules"]
            ],
            // Exact `.*` domain allowlist is preserved
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*safe.example.com"]],
                "action": ["type": "ignore-previous-rules"]
            ]
        ]

        let inputData = try JSONSerialization.data(withJSONObject: inputRules)
        let inputJSON = try XCTUnwrap(String(data: inputData, encoding: .utf8))
        let result = AdBlockFilterUpdater.optimizeSafariRulesJSON(inputJSON)
        let outData = try XCTUnwrap(result.json.data(using: .utf8))
        let outRules = try XCTUnwrap(JSONSerialization.jsonObject(with: outData) as? [[String: Any]])

        XCTAssertEqual(result.ruleCount, 5)
        XCTAssertEqual(outRules.count, 5)

        // Coalesced wildcard-subdomain CSS trie rule
        XCTAssertEqual(
            (outRules[0]["trigger"] as? [String: Any])?["url-filter"] as? String,
            #"^[^:]+://+([^:/]+\.)?news\.example\.com[/:]"#
        )
        XCTAssertEqual((outRules[0]["action"] as? [String: Any])?["selector"] as? String, ".ad-slot-a, .ad-slot-b")
        // Exact-domain CSS trie rule (no optional subdomain prefix)
        XCTAssertEqual(
            (outRules[1]["trigger"] as? [String: Any])?["url-filter"] as? String,
            #"^[^:]+://+exact\.example\.org[/:]"#
        )
        // Lossless trailing `.*` / `.*$` stripping
        XCTAssertEqual((outRules[2]["trigger"] as? [String: Any])?["url-filter"] as? String, #"\/wp-content\/plugins\/anti-adblock\/"#)
        XCTAssertEqual((outRules[3]["trigger"] as? [String: Any])?["url-filter"] as? String, #"^[^:]+://+([^:/]+\.)?tracker\.test\/beacon\/"#)
        // Exact `.*` allowlist preserved; mid-`.*` rules pruned
        XCTAssertEqual((outRules[4]["trigger"] as? [String: Any])?["url-filter"] as? String, ".*")
        XCTAssertEqual((outRules[4]["action"] as? [String: Any])?["type"] as? String, "ignore-previous-rules")

        // Pathological `.+` and repeated character-class DFA bombs are pruned while normal filters remain intact.
        XCTAssertTrue(AdBlockFilterUpdater.isPathologicalDFAURLFilter(#"^https:\/\/[a-z0-9][a-z0-9][a-z0-9][a-z0-9][a-z0-9]+\.[a-z]+\/.+\.js"#))
        XCTAssertTrue(AdBlockFilterUpdater.isPathologicalDFAURLFilter(#"\/[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]\.js$"#))
        XCTAssertFalse(AdBlockFilterUpdater.isPathologicalDFAURLFilter(#"^[^:]+://+([^:/]+\.)?doubleclick\.net[/:]"#))
        XCTAssertFalse(AdBlockFilterUpdater.isPathologicalDFAURLFilter(".*"))

        // Verify the optimized JSON compiles cleanly in WebKit's WKContentRuleListStore
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-ab-opt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = try XCTUnwrap(WKContentRuleListStore(url: tmpDir))
        let exp = expectation(description: "Compile optimized Safari content rule list")
        var compiledList: WKContentRuleList?
        var compileError: Error?
        DispatchQueue.main.async {
            store.compileContentRuleList(forIdentifier: "opt-test", encodedContentRuleList: result.json) { list, error in
                compiledList = list
                compileError = error
                exp.fulfill()
            }
        }
        wait(for: [exp], timeout: 10)
        XCTAssertNil(compileError)
        XCTAssertNotNil(compiledList)
    }

    func testScriptletScrollHookOnlyAttachedWhenObserverPresentAndNodeTextPatched() throws {
        let engineDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-ab-scroll-hook-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: engineDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: engineDir) }

        // 1. One-shot scriptlet (set-constant) must NOT attach a capture-phase scroll listener.
        let oneShotRules = "one-shot.example#%#//scriptlet('set-constant', 'foo', 'true')"
        let oneShotExt = try WebExtension(
            containerURL: engineDir.appendingPathComponent("oneshot"),
            version: SafariVersion.autodetect()
        )
        _ = try oneShotExt.buildFilterEngine(rules: oneShotRules)
        let oneShotURL = try XCTUnwrap(URL(string: "https://one-shot.example/"))
        let oneShotConfig = try XCTUnwrap(oneShotExt.lookup(pageUrl: oneShotURL, topUrl: nil))
        let oneShotSource = try XCTUnwrap(AdBlockScriptletRuntime.shared.buildScriptSource(for: oneShotConfig, pageURL: oneShotURL))
        XCTAssertFalse(oneShotSource.contains("addEventListener('scroll'"))

        // 2. Node-text MutationObserver scriptlet (`remove-node-text`) must be scroll-gated and attach the scroll hook.
        let observerRules = "obs.example#%#//scriptlet('remove-node-text', 'script', 'ads')"
        let obsExt = try WebExtension(
            containerURL: engineDir.appendingPathComponent("obs"),
            version: SafariVersion.autodetect()
        )
        _ = try obsExt.buildFilterEngine(rules: observerRules)
        let obsURL = try XCTUnwrap(URL(string: "https://obs.example/"))
        let obsConfig = try XCTUnwrap(obsExt.lookup(pageUrl: obsURL, topUrl: nil))
        let obsSource = try XCTUnwrap(AdBlockScriptletRuntime.shared.buildScriptSource(for: obsConfig, pageURL: obsURL))
        XCTAssertTrue(obsSource.contains("window.__linoAbScrollUntil"))
        XCTAssertTrue(obsSource.contains("addEventListener('scroll'"))
        XCTAssertTrue(obsSource.contains("_linoNRecs"), "Node-text MutationObserver scriptlets must coalesce DOM mutation batches")
        XCTAssertTrue(obsSource.contains("_linoNStop"), "Node-text MutationObserver scriptlets must honor disconnect/timeout without leaking")

        let obsCtx = try XCTUnwrap(JSContext())
        var obsParseErr: String?
        obsCtx.exceptionHandler = { _, exc in obsParseErr = exc?.toString() }
        let encodedObsSource = try XCTUnwrap(String(data: JSONEncoder().encode(obsSource), encoding: .utf8))
        _ = obsCtx.evaluateScript("new Function(\(encodedObsSource))")
        XCTAssertNil(obsParseErr, "Patched node-text scriptlet bundle must parse cleanly without SyntaxError: \(obsParseErr ?? "")")

        // 3. Verify patched extended-css.min.js parses and executes cleanly in live WKWebView,
        // including recycled SPA DOM nodes (hide -> revert -> re-hide -> re-revert via _linoAffectedMap).
        let extRules = "ext-live.example#?#div.card:contains(Sponsored)"
        let extObj = try WebExtension(
            containerURL: engineDir.appendingPathComponent("ext-live"),
            version: SafariVersion.autodetect()
        )
        _ = try extObj.buildFilterEngine(rules: extRules)
        let extURL = try XCTUnwrap(URL(string: "https://ext-live.example/"))
        let extConfig = try XCTUnwrap(extObj.lookup(pageUrl: extURL, topUrl: nil))
        let extBuilt = try XCTUnwrap(AdBlockScriptletRuntime.shared.buildUserScripts(for: extConfig, pageURL: extURL))
        let extScript = try XCTUnwrap(extBuilt.scripts.first(where: { $0.injectionTime == .atDocumentEnd }))

        let exp = expectation(description: "live extended-css execution")
        var hiddenDisplay: String?
        var evalError: Error?
        DispatchQueue.main.async {
            let cfg = WKWebViewConfiguration()
            cfg.userContentController.addUserScript(extScript)
            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: cfg)
            wv.loadHTMLString(
                "<!doctype html><html><body><div class='card' id='ad'>Sponsored Post</div><div class='card' id='ok'>Real Post</div></body></html>",
                baseURL: extURL
            )
            func poll(_ remaining: Int) {
                wv.evaluateJavaScript(
                    "(function(){var a=document.getElementById('ad'),b=document.getElementById('ok');if(!a||!b)return 'WAIT';return getComputedStyle(a).display+'|'+getComputedStyle(b).display;})()"
                ) { val, err in
                    let str = val as? String
                    if str == "none|block" || remaining <= 0 {
                        hiddenDisplay = str
                        evalError = err
                        exp.fulfill()
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            poll(remaining - 1)
                        }
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                poll(35)
            }
        }
        wait(for: [exp], timeout: 6)
        XCTAssertNil(evalError)
        XCTAssertEqual(hiddenDisplay, "none|block")
    }

    func testAllPatchedCoreLibsScriptletsParseCleanlyInJavaScriptCore() throws {
        struct CoreLibsPayload: Decodable {
            struct Entry: Decodable {
                let names: [String]
                let scriptlet: String
            }
            let scriptlets: [Entry]
        }

        let gzData = try XCTUnwrap(AdBlockStorage.loadBundledAdBlockResource(named: "scriptlets.corelibs", extension: "json.gz"))
        let jsonData = try XCTUnwrap(AdBlockStorage.gunzip(gzData))
        let payload = try JSONDecoder().decode(CoreLibsPayload.self, from: jsonData)
        XCTAssertFalse(payload.scriptlets.isEmpty)

        let ctx = try XCTUnwrap(JSContext())
        for entry in payload.scriptlets {
            let patched = AdBlockScriptletRuntime.applyScriptletPerformancePatches(to: entry.scriptlet)
            var syntaxErr: String?
            ctx.exceptionHandler = { _, exc in syntaxErr = exc?.toString() }
            let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(patched), encoding: .utf8))
            _ = ctx.evaluateScript("new Function(\(encoded))")
            XCTAssertNil(syntaxErr, "Scriptlet \(entry.names.first ?? "?") failed JS parse: \(syntaxErr ?? "")")
        }
    }

    func testPrewarmSkipsAdvancedFilterEngineWhenAdvancedBlockingDisabled() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-adblock-prewarm-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = try XCTUnwrap(WKContentRuleListStore(url: tmpDir.appendingPathComponent("RuleLists", isDirectory: true)))
        let engine = AdBlockEngine(storage: AdBlockStorage(rootURL: tmpDir), ruleListStore: store)

        var settings = SpacePrivacySettings()
        settings.adBlock.enabled = true
        settings.adBlock.advancedBlocking = false
        let mask = AdBlockCategoryMask(privacySettings: settings)

        engine.prewarm(for: [settings])
        let exp = expectation(description: "wait for prewarm settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { exp.fulfill() }
        wait(for: [exp], timeout: 2.0)

        XCTAssertFalse(
            engine.hasCachedWebExtension(for: mask),
            "AdBlockEngine.prewarm must not eagerly build/cache WebExtension FilterEngine when advancedBlocking is false"
        )
    }

    func testOptimizeSafariRulesJSONIsDeterministicAndActiveMasksSkipsStaleMetadata() throws {
        let raw = """
        [
          {"action":{"type":"block"},"trigger":{"url-filter":"^https?://ads\\\\.example\\\\.com/"}},
          {"action":{"type":"css-display-none","selector":".banner"},"trigger":{"url-filter":".*","if-domain":["*example.org"]}}
        ]
        """
        let first = AdBlockFilterUpdater.optimizeSafariRulesJSON(raw)
        let second = AdBlockFilterUpdater.optimizeSafariRulesJSON(raw)
        XCTAssertEqual(first.json, second.json)
        XCTAssertEqual(AdBlockStorage.shortHash(of: first.json), AdBlockStorage.shortHash(of: second.json))

        var spaceA = SpacePrivacySettings()
        spaceA.adBlock.enabled = true
        spaceA.adBlock.blockRegional = true
        spaceA.adBlock.blockAnnoyances = false
        let expectedMask = AdBlockCategoryMask(privacySettings: spaceA)

        let staleMeta = AdBlockMetadata(
            compilerVersion: AdBlockMetadata.currentCompilerVersion,
            maskHashes: ["mask-15": "stalehash", expectedMask.storageKey: "livehash"]
        )
        let masks = AdBlockEngine.activeMasks(from: [spaceA], fallbackMetadata: staleMeta)
        XCTAssertEqual(Set(masks), Set([expectedMask]))
        XCTAssertFalse(masks.contains(AdBlockCategoryMask(rawValue: 15)))
    }

    func testTrackerRadarAndLeanAdCoreCompileCompactDFAs() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-phase1-dfa-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let ruleStoreDir = tmpDir.appendingPathComponent("RuleLists", isDirectory: true)
        let store = try XCTUnwrap(WKContentRuleListStore(url: ruleStoreDir))

        // 1. DuckDuckGo TrackerRadarKit compiles bundled macos-tds.json.gz into a compact DFA
        let tdsGZ = try XCTUnwrap(AdBlockStorage.loadBundledAdBlockResource(named: "macos-tds.json", extension: "gz"))
        let tdsData = try XCTUnwrap(AdBlockStorage.gunzip(tdsGZ))
        let builtTDS = try TrackerRadarEngine.buildSafariRulesJSON(from: tdsData)
        XCTAssertGreaterThan(builtTDS.ruleCount, 1000)

        let trackerEngine = TrackerRadarEngine(rootURL: tmpDir.appendingPathComponent("tr", isDirectory: true), ruleListStore: store)
        let tdsExp = expectation(description: "Compile TrackerRadar rule list")
        var tdsList: WKContentRuleList?
        trackerEngine.ruleList { list in
            tdsList = list
            tdsExp.fulfill()
        }
        wait(for: [tdsExp], timeout: 30)
        XCTAssertNotNil(tdsList)

        // 2. Lean network-first AdBlock default mask ([.ads, .regional]) excludes heavy CSS triggers
        let storage = AdBlockStorage(rootURL: tmpDir.appendingPathComponent("ab", isDirectory: true))
        let updater = AdBlockFilterUpdater(storage: storage)
        let compiledAds = try XCTUnwrap(updater.ensureCombinedMaskCompiledIfNeeded(.default))
        XCTAssertFalse(compiledAds.json.contains("\"css-display-none\""), "Default fast combined mask must be network-first")

        let adsExp = expectation(description: "Compile lean AdBlock default mask")
        var adsList: WKContentRuleList?
        DispatchQueue.main.async {
            store.compileContentRuleList(
                forIdentifier: "lean-ads-default",
                encodedContentRuleList: compiledAds.json
            ) { list, _ in
                adsList = list
                adsExp.fulfill()
            }
        }
        wait(for: [adsExp], timeout: 30)
        XCTAssertNotNil(adsList)

        // Measure total compiled DFA bytecode size on disk (target: drastically below old 40-56 MB!)
        let files = (try? FileManager.default.contentsOfDirectory(at: ruleStoreDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var totalBytes: Int64 = 0
        for file in files {
            let sz = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            totalBytes += sz
            print("[Phase1 DFA] \(file.lastPathComponent): \(String(format: "%.2f", Double(sz) / (1024 * 1024))) MB")
        }
        let totalMB = Double(totalBytes) / (1024 * 1024)
        print("[Phase1 DFA] TOTAL default TrackerRadar + Lean Ads DFA: \(String(format: "%.2f", totalMB)) MB (was 40.1-55.9 MB)")
        XCTAssertLessThan(totalMB, 25.0, "Combined TrackerRadar + lean AdCore DFA must be far smaller than legacy 40-56 MB")
    }
}
