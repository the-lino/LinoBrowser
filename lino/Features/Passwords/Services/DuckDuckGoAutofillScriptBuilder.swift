import Foundation

enum DuckDuckGoAutofillScriptBuilder {
    static let bundleResourceName = "duckduckgo-autofill"
    static let runtimeRequestMessageName = "linoRequestAutofillRuntime"

    static let messageHandlerNames: [String] = [
        runtimeRequestMessageName,
        "getRuntimeConfiguration",
        "getAvailableInputTypes",
        "showAutofillParent",
        "closeAutofillParent",
        "getSelectedCredentials",
        "storeFormData",
        "pmHandlerOpenManagePasswords",
        "emailHandlerCheckAppSignedInStatus",
        "getIncontextSignupDismissedAt",
        "setIncontextSignupPermanentlyDismissedAt",
        "checkCredentialsProviderStatus",
        "credentialsImportFlowPermanentlyDismissed",
        "sendJSPixel"
    ]

    private struct SplitTemplateKey: Hashable {
        let languageCode: String
        let isEnabled: Bool
        let isAutofillEnabled: Bool
        let isSaveEnabled: Bool
    }

    private struct SplitTemplate {
        let segments: [String]
    }

    private static let lock = NSLock()
    private static var cachedTemplate: String?
    private static var splitTemplateCache: [SplitTemplateKey: SplitTemplate] = [:]

    /// Preloads and caches the default autofill template off the main thread so first login field focus has zero CPU stall.
    static func prewarm() {
        _ = buildScript(
            secret: "__lino_prewarm__",
            languageCode: currentTwoLetterLanguageCode(),
            isEnabled: true,
            isAutofillEnabled: true,
            isSaveEnabled: true
        )
    }

    static func loadTemplate() -> String? {
        lock.lock()
        if let cachedTemplate {
            lock.unlock()
            return cachedTemplate
        }
        lock.unlock()

        let url = Bundle.main.url(forResource: bundleResourceName, withExtension: "js")
            ?? Bundle(for: PasswordManagerService.self).url(forResource: bundleResourceName, withExtension: "js")
        guard let url,
              let template = try? String(contentsOf: url, encoding: .utf8)
        else {
            return nil
        }

        lock.lock()
        cachedTemplate = template
        lock.unlock()
        return template
    }

    /// Tiny (~2 KB) sentinel script injected into pages and iframes at document end.
    /// Avoids transferring and parsing the 804 KB DuckDuckGo autofill bundle in JavaScriptCore on
    /// non-login pages and iframes; requests on-demand runtime injection only when a password input
    /// exists or the user interacts with an eligible input (including Shadow DOM and auto-focused fields).
    static func buildLoaderScript(secret: String) -> String {
        let payloadJSON = encodeJSONString(["messageHandling": ["secret": secret]]) ?? "{}"
        return """
        (function(){
        if(window.__linoAutofillLoaderInstalled||window.__linoAutofillRuntimeLoaded)return;
        var protocol=location.protocol;
        if(protocol !== 'http:'&&protocol !== 'https:')return;
        if(/(?:^|\\.)(?:challenges\\.cloudflare\\.com|hcaptcha\\.com|recaptcha\\.net|arkoselabs\\.com|funcaptcha\\.com|geetest\\.com|captcha-delivery\\.com|awswaf\\.com)$/i.test(location.hostname||''))return;
        window.__linoAutofillLoaderInstalled=true;
        function requestRuntime(el,fast){
        if(el&&el.tagName==='INPUT')window.__linoPendingAutofillFocus=el;
        if(fast)window.__linoFastBootAutofill=true;
        if(window.__linoAutofillRequested)return;
        window.__linoAutofillRequested=true;
        window.__linoForceBootAutofill=true;
        try{var h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.\(runtimeRequestMessageName);if(h)h.postMessage(\(payloadJSON));}catch(_){}
        }
        function resolveTarget(e){
        if(!e)return null;
        var t=e.target;
        if(t&&t.shadowRoot&&typeof e.composedPath==='function'){var p=e.composedPath();if(p&&p.length)return p[0];}
        return t;
        }
        var kw=/pass|pwd|user|usr|uid|login|logon|signin|sign[-_]?in|email|mail|account|acct|signup|sign[-_]?up|register|phone|mobile|tel|handle|identifier|member|credential|账号|帐号|账户|帐户|用户|邮箱|邮件|手机|密码|密碼|口令|登录|登陆|注册|メール|パスワード|ログイン|아이디|비밀번호/i;
        var allowStyleCheck=false;
        function isLoginishInput(el){
        if(!el||el.tagName!=='INPUT')return false;
        var tp=(el.type||'text').toLowerCase();
        if(tp==='password'||tp==='email')return true;
        if(tp!=='text'&&tp!=='tel'&&tp!=='url'&&tp!=='search'&&tp!=='number'&&tp!=='')return false;
        var a=(el.getAttribute('autocomplete')||'').toLowerCase();
        if(/username|password|email|webauthn/.test(a))return true;
        if(tp==='search'||el.getAttribute('role')==='searchbox'||(el.closest&&el.closest('[role="search"]')))return false;
        var m=(el.getAttribute('name')||'')+' '+(el.id||'')+' '+(el.getAttribute('placeholder')||'')+' '+(el.getAttribute('aria-label')||'')+' '+(el.getAttribute('title')||'');
        if(kw.test(m))return true;
        if(el.labels){for(var i=0;i<el.labels.length;i++){if(kw.test((el.labels[i].textContent||'').slice(0,80)))return true;}}
        var r=el.getRootNode&&el.getRootNode();
        var s=el.form||(el.closest&&el.closest('form,[role="dialog"],[role="tabpanel"],dialog'))||(r&&r.host?r:null);
        if(!s){var p=el.parentElement;for(var d=0;d<4&&p&&p!==document.body&&p!==document.documentElement;d++,p=p.parentElement)s=p;}
        if(s&&s.querySelector&&s.querySelector('input[type="password"],input[autocomplete*="password" i]'))return true;
        if(allowStyleCheck&&tp==='text'){try{var sec=window.getComputedStyle(el).webkitTextSecurity;if(sec&&sec!=='none')return true;}catch(_){}}
        return false;
        }
        if(document.getElementsByTagName('input').length>0&&document.querySelector('input[type="password"]')){requestRuntime(null,false);}else{
        var rejected=typeof WeakSet==='function'?new WeakSet():null;
        var onInteract=function(e){
        if(!e||!e.isTrusted)return;
        var t=resolveTarget(e);
        if(!t||t.tagName!=='INPUT')return;
        if(rejected&&rejected.has(t)&&t.type!=='password')return;
        allowStyleCheck=e.type!=='pointerdown';
        if(!isLoginishInput(t)){if(rejected&&allowStyleCheck)rejected.add(t);return;}
        document.removeEventListener('focusin',onInteract,true);
        document.removeEventListener('pointerdown',onInteract,true);
        document.removeEventListener('input',onInteract,true);
        requestRuntime(t,true);
        };
        document.addEventListener('focusin',onInteract,{capture:true,passive:true});
        document.addEventListener('pointerdown',onInteract,{capture:true,passive:true});
        document.addEventListener('input',onInteract,{capture:true,passive:true});
        }
        })();
        """
    }

    static func buildScript(
        secret: String,
        languageCode: String = currentTwoLetterLanguageCode(),
        isEnabled: Bool = true,
        isAutofillEnabled: Bool = true,
        isSaveEnabled: Bool = true
    ) -> String? {
        let key = SplitTemplateKey(
            languageCode: languageCode,
            isEnabled: isEnabled,
            isAutofillEnabled: isAutofillEnabled,
            isSaveEnabled: isSaveEnabled
        )
        lock.lock()
        let cachedSplit = splitTemplateCache[key]
        lock.unlock()

        if let cachedSplit {
            return cachedSplit.segments.joined(separator: secret)
        }

        guard let template = loadTemplate() else {
            return nil
        }
        let configuredWithPlaceholder = injectConfiguration(
            into: template,
            secret: "PLACEHOLDER_SECRET",
            languageCode: languageCode,
            isEnabled: isEnabled,
            isAutofillEnabled: isAutofillEnabled,
            isSaveEnabled: isSaveEnabled
        )
        let segments = configuredWithPlaceholder.components(separatedBy: "PLACEHOLDER_SECRET")
        lock.lock()
        if splitTemplateCache.count >= 8 {
            splitTemplateCache.removeAll()
        }
        splitTemplateCache[key] = SplitTemplate(segments: segments)
        lock.unlock()
        return segments.joined(separator: secret)
    }

    static func injectConfiguration(
        into template: String,
        secret: String,
        languageCode: String = "en",
        isEnabled: Bool = true,
        isAutofillEnabled: Bool = true,
        isSaveEnabled: Bool = true
    ) -> String {
        let handlerNamesJSON = encodeJSONString(messageHandlerNames) ?? "[]"
        let contentScopeJSON = encodeJSONString(makeContentScopeObject(isEnabled: isEnabled)) ?? "{}"
        let userPreferencesJSON = encodeJSONString(
            makeUserPreferencesObject(
                languageCode: languageCode,
                isAutofillEnabled: isEnabled && isAutofillEnabled,
                isSaveEnabled: isEnabled && isSaveEnabled
            )
        ) ?? "{}"
        let availableInputTypesJSON = encodeJSONString(makeAvailableInputTypesObject(hasCredentials: false)) ?? "{}"

        var output = template
        let replacements: [(String, String)] = [
            ("// INJECT isApp HERE", "isApp = true;"),
            ("// INJECT isTopFrame HERE", "isTopFrame = false;"),
            ("// INJECT supportsTopFrame HERE", "supportsTopFrame = true;"),
            ("// INJECT hasModernWebkitAPI HERE", "hasModernWebkitAPI = true;"),
            ("// INJECT isWindows HERE", "isWindows = false;"),
            ("// INJECT webkitMessageHandlerNames HERE", "webkitMessageHandlerNames = \(handlerNamesJSON);"),
            ("// INJECT isDDGTestMode HERE", "isDDGTestMode = false;"),
            ("// INJECT contentScope HERE", "contentScope = \(contentScopeJSON);"),
            ("// INJECT userUnprotectedDomains HERE", "userUnprotectedDomains = [];"),
            ("// INJECT userPreferences HERE", "userPreferences = \(userPreferencesJSON);"),
            ("// INJECT availableInputTypes HERE", "availableInputTypes = \(availableInputTypesJSON);"),
            ("PLACEHOLDER_SECRET", secret)
        ]

        for (placeholder, replacement) in replacements {
            output = output.replacingOccurrences(of: placeholder, with: replacement)
        }
        return output
    }

    static func makeRuntimeConfigurationJSON(
        isEnabled: Bool,
        isAutofillEnabled: Bool,
        isSaveEnabled: Bool,
        languageCode: String = currentTwoLetterLanguageCode()
    ) -> String {
        let payload: [String: Any] = [
            "success": [
                "contentScope": makeContentScopeObject(isEnabled: isEnabled),
                "userPreferences": makeUserPreferencesObject(
                    languageCode: languageCode,
                    isAutofillEnabled: isEnabled && isAutofillEnabled,
                    isSaveEnabled: isEnabled && isSaveEnabled
                ),
                "userUnprotectedDomains": []
            ]
        ]
        return encodeJSONString(payload) ?? "{\"success\":{}}"
    }

    static func makeAvailableInputTypesJSON(hasCredentials: Bool) -> String {
        let payload: [String: Any] = [
            "success": makeAvailableInputTypesObject(hasCredentials: hasCredentials)
        ]
        return encodeJSONString(payload) ?? "{\"success\":{}}"
    }

    static func verifySecret(in body: Any, expectedSecret: String) -> Bool {
        guard !expectedSecret.isEmpty,
              let dict = body as? [String: Any],
              let handling = dict["messageHandling"] as? [String: Any],
              let receivedSecret = handling["secret"] as? String
        else {
            return false
        }
        return receivedSecret == expectedSecret
    }

    static func currentTwoLetterLanguageCode() -> String {
        let identifier = LocalizationManager.shared.locale.identifier
        let prefix = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)?.lowercased() ?? "en"
        return prefix.count == 2 ? prefix : "en"
    }

    private static func makeContentScopeObject(isEnabled: Bool) -> [String: Any] {
        [
            "features": [
                "autofill": [
                    "state": isEnabled ? "enabled" : "disabled",
                    "exceptions": []
                ]
            ],
            "unprotectedTemporary": []
        ]
    }

    private static func makeUserPreferencesObject(
        languageCode: String,
        isAutofillEnabled: Bool,
        isSaveEnabled: Bool
    ) -> [String: Any] {
        let lang = languageCode.count == 2 ? languageCode : "en"
        let featureToggles: [String: Any] = [
            "autocomplete_attribute_support": true,
            "credentials_saving": isSaveEnabled,
            "password_generation": isAutofillEnabled,
            "emailProtection": false,
            "emailProtection_incontext_signup": false,
            "inputType_identities": false,
            "inputType_credentials": isAutofillEnabled,
            "inputType_creditCards": false,
            "input_focus_api": false,
            "inlineIcon_credentials": isAutofillEnabled,
            "unknown_username_categorization": true,
            "password_variant_categorization": true,
            "partial_form_saves": isSaveEnabled
        ]

        return [
            "platform": [
                "name": "macos"
            ],
            "language": lang,
            "features": [
                "autofill": [
                    "settings": [
                        "featureToggles": featureToggles
                    ]
                ]
            ]
        ]
    }

    private static func makeAvailableInputTypesObject(hasCredentials: Bool) -> [String: Any] {
        [
            "credentials": [
                "username": hasCredentials,
                "password": hasCredentials
            ],
            "identities": [
                "firstName": false,
                "middleName": false,
                "lastName": false,
                "birthdayDay": false,
                "birthdayMonth": false,
                "birthdayYear": false,
                "addressStreet": false,
                "addressStreet2": false,
                "addressCity": false,
                "addressProvince": false,
                "addressPostalCode": false,
                "addressCountryCode": false,
                "phone": false,
                "emailAddress": false
            ],
            "creditCards": [
                "cardName": false,
                "cardSecurityCode": false,
                "expirationMonth": false,
                "expirationYear": false,
                "cardNumber": false
            ],
            "email": false
        ]
    }

    static func encodeJSONString(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let string = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return string
    }
}
