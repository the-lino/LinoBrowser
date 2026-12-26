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
              let rawTemplate = try? String(contentsOf: url, encoding: .utf8)
        else {
            return nil
        }
        let template = applyPerformancePatches(to: rawTemplate)

        lock.lock()
        cachedTemplate = template
        lock.unlock()
        return template
    }

    /// Applies lightweight runtime patches to the vendored DuckDuckGo autofill script once at load time:
    /// 1. Suppresses unconditional `closeAutofillParent` XPC messages on every webpage click when no overlay is open.
    /// 2. Fast-filters `MutationObserver` DOM additions that contain no `<input>` or shadow root so infinite-scroll
    ///    pages never trigger full-document `querySelectorAll` rescans.
    /// 3. Gives the `requestIdleCallback` fallback a 120ms breathing window so initial scanning never stalls first paint.
    static func applyPerformancePatches(to rawTemplate: String) -> String {
        var patched = rawTemplate

        // 1. Avoid sending `closeAutofillParent` IPC on every click when no autofill popup is shown.
        let clickTarget = """
              if (trigger !== "pointerdown") {
                if (__privateGet(this, _state) !== "parentShown") {
                  return;
                }
              }
        """
        let clickReplacement = """
              if (__privateGet(this, _state) !== "parentShown") {
                return;
              }
        """
        patched = patched.replacingOccurrences(of: clickTarget, with: clickReplacement)

        // 2. Skip non-text-input DOM subtrees (and active-scroll churn) in MutationObserver so scrolling feeds never rescan,
        // and hoist removed-node form checks out of the per-MutationRecord loop so large React/Ember batches are O(F) not O(M*F).
        let mutObsScrollGateTarget = """
              __publicField(this, "mutObs", new MutationObserver((mutationList) => {
                if (this.rescanAll) {
        """
        let mutObsScrollGateReplacement = """
              __publicField(this, "mutObs", new MutationObserver((mutationList) => {
                if (__linoAfScrollUntil && performance.now() < __linoAfScrollUntil && (!__linoLastSubmitLikeAt || Date.now() - __linoLastSubmitLikeAt >= 10000)) return;
                if (this.rescanAll) {
        """
        patched = patched.replacingOccurrences(of: mutObsScrollGateTarget, with: mutObsScrollGateReplacement)

        let mutObsTarget = """
                const outgoing = [];
                for (const mutationRecord of mutationList) {
                  if (mutationRecord.type === "childList") {
                    for (const addedNode of mutationRecord.addedNodes) {
                      if (!(addedNode instanceof HTMLElement)) continue;
                      if (addedNode.nodeName === "DDG-AUTOFILL") continue;
                      outgoing.push(addedNode);
                    }
                  }
                }
                this.enqueue(outgoing);
        """
        let mutObsReplacement = """
                const outgoing = [];
                let anyRemoved = false;
                const hasInputsInDoc = document.getElementsByTagName("input").length > 0;
                for (let mIdx = 0; mIdx < mutationList.length; mIdx++) {
                  const mutationRecord = mutationList[mIdx];
                  if (mutationRecord.type === "childList") {
                    if (mutationRecord.removedNodes.length > 0) anyRemoved = true;
                    const addedNodes = mutationRecord.addedNodes;
                    if (!addedNodes.length) continue;
                    for (let aIdx = 0; aIdx < addedNodes.length; aIdx++) {
                      const addedNode = addedNodes[aIdx];
                      if (!(addedNode instanceof HTMLElement)) continue;
                      if (addedNode.nodeName === "DDG-AUTOFILL") continue;
                      if (addedNode.tagName === "INPUT") {
                        const tp = (addedNode.type || "text").toLowerCase();
                        if (tp === "checkbox" || tp === "radio" || tp === "hidden" || tp === "button" || tp === "submit" || tp === "range") continue;
                      } else if (!addedNode.shadowRoot) {
                        if (!hasInputsInDoc) continue;
                        const ins = addedNode.getElementsByTagName("input");
                        if (ins.length === 0) continue;
                        let hasEligible = false;
                        for (let i = 0; i < ins.length; i++) {
                          const tp = (ins[i].type || "text").toLowerCase();
                          if (tp !== "checkbox" && tp !== "radio" && tp !== "hidden" && tp !== "button" && tp !== "submit" && tp !== "range") {
                            hasEligible = true;
                            break;
                          }
                        }
                        if (!hasEligible) continue;
                      }
                      outgoing.push(addedNode);
                    }
                  }
                }
                if (anyRemoved && this.forms.size > 0) {
                  const recentSubmit = Boolean(__linoLastSubmitLikeAt && Date.now() - __linoLastSubmitLikeAt < 10000);
                  for (const trackedForm of [...this.forms.values()]) {
                    let pwRemoved = false;
                    let userRemoved = false;
                    for (const trackedInput of trackedForm.inputs.credentials) {
                      if (!trackedInput.isConnected && trackedInput instanceof HTMLInputElement) {
                        const sub = getInputSubtype(trackedInput);
                        if (sub === "password") {
                          pwRemoved = true;
                        } else if (sub === "username" || sub === "emailAddress" || sub === "phone") {
                          userRemoved = true;
                          if (trackedInput.value) {
                            const trimmedVal = trackedInput.value.trim();
                            if (trimmedVal.length > 0 && trimmedVal.length < 120) {
                              window.__linoPageStagedUsername = trimmedVal;
                              window.__linoPageStagedUsernameAt = Date.now();
                            }
                          }
                        }
                      }
                    }
                    for (const trackedInput of trackedForm.inputs.identities) {
                      if (!trackedInput.isConnected && trackedInput instanceof HTMLInputElement && trackedInput.type !== "password") {
                        const sub = getInputSubtype(trackedInput);
                        if (sub === "username" || sub === "emailAddress" || sub === "phone") {
                          userRemoved = true;
                          if (trackedInput.value) {
                            const trimmedVal = trackedInput.value.trim();
                            if (trimmedVal.length > 0 && trimmedVal.length < 120) {
                              window.__linoPageStagedUsername = trimmedVal;
                              window.__linoPageStagedUsernameAt = Date.now();
                            }
                          }
                        }
                      }
                    }
                    const formDisconnected = !trackedForm.form.isConnected;
                    if (recentSubmit && !trackedForm.submitHandlerExecuted && trackedForm.shouldPromptToStoreData && (formDisconnected || pwRemoved || userRemoved)) {
                      const pendingValues = trackedForm.getValuesReadyForStorage();
                      if (pendingValues?.credentials?.password) {
                        trackedForm.submitHandler("form removed after interaction");
                      } else if (pendingValues?.credentials?.username && trackedForm.device.settings.featureToggles.partial_form_saves) {
                        window.__linoPageStagedUsername = pendingValues.credentials.username;
                        window.__linoPageStagedUsernameAt = Date.now();
                        trackedForm.submitHandler("username step removed after interaction");
                      }
                    }
                    if (formDisconnected) {
                      trackedForm.destroy();
                    }
                  }
                }
                if (this.forms.size > 0 && __linoLastSubmitLikeAt && Date.now() - __linoLastSubmitLikeAt < 10000 && __linoLastHref && location.href !== __linoLastHref) {
                  __linoCheckPendingSubmissions("spa route change after interaction");
                  __linoLastHref = location.href;
                }
                if (outgoing.length > 0) this.enqueue(outgoing);
        """
        patched = patched.replacingOccurrences(of: mutObsTarget, with: mutObsReplacement)

        // 2b. Raise scanner bufferSize from 50 -> 250 and defer processChangedElements during active scroll
        // so dynamic SPA feeds never flip into full-document `rescanAll` querySelectorAll sweeps.
        let scannerBufferTarget = """
            bufferSize: 50,
        """
        let scannerBufferReplacement = """
            bufferSize: 250,
        """
        patched = patched.replacingOccurrences(of: scannerBufferTarget, with: scannerBufferReplacement)

        let enqueueTimerTarget = """
              clearTimeout(this.debounceTimer);
              this.debounceTimer = setTimeout(() => {
                window.performance?.mark?.("scanner:init:start");
                this.processChangedElements();
                this.changedElements.clear();
                this.rescanAll = false;
                window.performance?.mark?.("scanner:init:end");
                logPerformance("scanner");
              }, this.options.debounceTimePeriod);
        """
        let enqueueTimerReplacement = """
              clearTimeout(this.debounceTimer);
              const runDeferredScan = () => {
                if (__linoAfScrollUntil && performance.now() < __linoAfScrollUntil && (!__linoLastSubmitLikeAt || Date.now() - __linoLastSubmitLikeAt >= 10000)) {
                  clearTimeout(this.debounceTimer);
                  this.debounceTimer = setTimeout(runDeferredScan, Math.max(250, Math.ceil(__linoAfScrollUntil - performance.now()) + 80));
                  return;
                }
                window.performance?.mark?.("scanner:init:start");
                this.processChangedElements();
                this.changedElements.clear();
                this.rescanAll = false;
                window.performance?.mark?.("scanner:init:end");
                logPerformance("scanner");
              };
              this.debounceTimer = setTimeout(runDeferredScan, this.options.debounceTimePeriod);
        """
        patched = patched.replacingOccurrences(of: enqueueTimerTarget, with: enqueueTimerReplacement)

        let processChangedTarget = """
            processChangedElements() {
              if (this.rescanAll) {
                this.findEligibleInputs(document);
                return;
              }
        """
        let processChangedReplacement = """
            processChangedElements() {
              if (this.rescanAll) {
                if (document.getElementsByTagName("input").length === 0) return;
                this.findEligibleInputs(document);
                return;
              }
        """
        patched = patched.replacingOccurrences(of: processChangedTarget, with: processChangedReplacement)

        // 2c. Eliminate OverlayController._mutObs leak + O(N) `el.contains(input)` per removed node,
        // make tooltip scroll listeners passive, and disconnect HTMLTooltip's PerformanceObserver on remove().
        let overlayMutObsTarget = """
              this._mutObs = new MutationObserver((mutationList) => {
                for (const mutationRecord of mutationList) {
                  mutationRecord.removedNodes.forEach((el) => {
                    if (el.contains(input)) {
                      this.removeTooltip("mutation observer");
                    }
                  });
                }
              });
              this._mutObs.observe(document.body, { childList: true, subtree: true });
        """
        let overlayMutObsReplacement = """
              this._mutObs?.disconnect();
              this._mutObs = new MutationObserver(() => {
                if (!input.isConnected) {
                  this.removeTooltip("mutation observer");
                }
              });
              this._mutObs.observe(document.body, { childList: true, subtree: true });
        """
        patched = patched.replacingOccurrences(of: overlayMutObsTarget, with: overlayMutObsReplacement)

        let overlayScrollTarget = """
            _attachListeners() {
              window.addEventListener("scroll", this);
              window.addEventListener("keydown", this, true);
              window.addEventListener("input", this);
            }
            _removeListeners() {
              window.removeEventListener("scroll", this);
              window.removeEventListener("keydown", this, true);
              window.removeEventListener("input", this);
            }
        """
        let overlayScrollReplacement = """
            _attachListeners() {
              window.addEventListener("scroll", this, { passive: true });
              window.addEventListener("keydown", this, true);
              window.addEventListener("input", this);
            }
            _removeListeners() {
              window.removeEventListener("scroll", this, { passive: true });
              window.removeEventListener("keydown", this, true);
              window.removeEventListener("input", this);
            }
        """
        patched = patched.replacingOccurrences(of: overlayScrollTarget, with: overlayScrollReplacement)

        let htmlTooltipPerfObsTarget = """
            setupSizeListener() {
              const observer = new PerformanceObserver(() => {
                this.setSize();
              });
              observer.observe({ entryTypes: ["layout-shift", "paint"] });
            }
        """
        let htmlTooltipPerfObsReplacement = """
            setupSizeListener() {
              this._sizePerfObs?.disconnect();
              const observer = new PerformanceObserver(() => {
                this.setSize();
              });
              observer.observe({ entryTypes: ["layout-shift", "paint"] });
              this._sizePerfObs = observer;
            }
        """
        patched = patched.replacingOccurrences(of: htmlTooltipPerfObsTarget, with: htmlTooltipPerfObsReplacement)

        let htmlTooltipRemoveTarget = """
              window.removeEventListener("scroll", this, { capture: true });
              this.resObs.disconnect();
              this.mutObs.disconnect();
        """
        let htmlTooltipRemoveReplacement = """
              window.removeEventListener("scroll", this, { capture: true, passive: true });
              this.resObs.disconnect();
              this.mutObs.disconnect();
              this._sizePerfObs?.disconnect();
              this._sizePerfObs = null;
        """
        patched = patched.replacingOccurrences(of: htmlTooltipRemoveTarget, with: htmlTooltipRemoveReplacement)

        let htmlTooltipScrollAddTarget = """
              window.addEventListener("scroll", this, { capture: true });
        """
        let htmlTooltipScrollAddReplacement = """
              window.addEventListener("scroll", this, { capture: true, passive: true });
        """
        patched = patched.replacingOccurrences(of: htmlTooltipScrollAddTarget, with: htmlTooltipScrollAddReplacement)

        // 3. Yield initial scan slightly past first paint / hydration instead of 1ms timeout.
        let idleTarget = """
                timeRemaining: function() {
                  return Math.max(0, 50 - (Date.now() - start));
                }
              });
            }, 1);
        """
        let idleReplacement = """
                timeRemaining: function() {
                  return Math.max(0, 50 - (Date.now() - start));
                }
              });
            }, 120);
        """
        patched = patched.replacingOccurrences(of: idleTarget, with: idleReplacement)

        // 4. Short-circuit global pointerdown submit-button matcher when no password/login forms exist on the page,
        // and track the last non-cancel submit-like interaction for SPA form-removal / hide / route-change / pagehide heuristics.
        let globalKeydownTarget = """
            window.addEventListener(
              "keydown",
              (e) => {
                if (e.key === "Enter") {
        """
        let globalKeydownReplacement = """
            __linoFormsRef = forms;
            window.addEventListener(
              "keydown",
              (e) => {
                if (e.key === "Enter") {
                  __linoLastHref = location.href;
                  __linoLastSubmitLikeAt = Date.now();
                  __linoSchedulePostSubmitCheck();
        """
        patched = patched.replacingOccurrences(of: globalKeydownTarget, with: globalKeydownReplacement)

        let globalPointerTarget = """
            window.addEventListener(
              "pointerdown",
              (event) => {
                const realTarget = pierceShadowTree(event);
        """
        let globalPointerReplacement = """
            window.addEventListener(
              "pointerdown",
              (event) => {
                if (forms.size === 0) return;
                let anyValuedForm = false;
                for (const f of forms.values()) {
                  if (!f.submitHandlerExecuted && f.shouldPromptToStoreData && f.hasValues()) {
                    anyValuedForm = true;
                    break;
                  }
                }
                if (!anyValuedForm) return;
                const realTarget = pierceShadowTree(event);
                if (realTarget instanceof Element) {
                  const clickable = realTarget.closest('button, a, [role="button"], input[type="submit"], input[type="button"], input[type="image"], [onclick], [class*="btn" i], [class*="button" i]') || realTarget;
                  const tag = clickable.tagName;
                  const isFieldClick = (tag === "INPUT" && !["submit", "button", "image"].includes((clickable.type || "").toLowerCase())) || tag === "TEXTAREA" || tag === "SELECT" || tag === "LABEL";
                  const isExternalNavLink = tag === "A" && clickable.getAttribute("href") && !clickable.getAttribute("href").startsWith("#") && !clickable.getAttribute("href").toLowerCase().startsWith("javascript:") && ![...forms.values()].some((f) => f.form.contains(clickable));
                  if (!isFieldClick && !isExternalNavLink) {
                    const labelText = (getTextShallow(clickable) || "") + " " + (clickable.getAttribute("aria-label") || "") + " " + (clickable.getAttribute("title") || "");
                    if (safeRegexTest(/cancel|close|dismiss|back|already|show|hide|reveal|toggle|取消|关闭|返回|已有账号|显示|隐藏/i, labelText)) {
                      __linoLastSubmitLikeAt = 0;
                    } else {
                      __linoLastHref = location.href;
                      __linoLastSubmitLikeAt = Date.now();
                      __linoSchedulePostSubmitCheck();
                    }
                  }
                }
        """
        patched = patched.replacingOccurrences(of: globalPointerTarget, with: globalPointerReplacement)

        let globalBtnSelectorTarget = """
                  const selector = matching.cssSelector("submitButtonSelector") + ', a[href="#"], a[href^=javascript], *[onclick], [class*=button i]';
        """
        let globalBtnSelectorReplacement = """
                  const selector = matching.cssSelector("submitButtonSelector") + ', a[href="#"], a[href^=javascript], *[onclick], [class*=button i], [class*=btn i]';
        """
        patched = patched.replacingOccurrences(of: globalBtnSelectorTarget, with: globalBtnSelectorReplacement)

        // 5. Short-circuit resource PerformanceObserver when no forms exist on the page,
        // include signup/registration + post-click auth API endpoints, and avoid dropping when submit button holds focus.
        let perfObsTarget = """
            const observer = new PerformanceObserver((list) => {
              const formsArray = [...forms.values()];
              const entries = list.getEntries().filter(
                (entry) => (
                  // @ts-ignore why does TS not know about `entry.initiatorType`?
                  ["fetch", "xmlhttprequest"].includes(entry.initiatorType) && safeRegexTest(/login|sign-in|signin/, entry.name)
                )
              );
              if (!entries.length) return;
              const filledForm = formsArray.find((form) => form.hasValues());
              const focusedForm = formsArray.find((form) => form.hasFocus());
              if (focusedForm) return;
              filledForm?.submitHandler("performance observer");
            });
            observer.observe({ entryTypes: ["resource"] });
        """
        let perfObsReplacement = """
            const observer = new PerformanceObserver((list) => {
              if (forms.size === 0) return;
              let filledForm = null;
              for (const f of forms.values()) {
                if (!f.submitHandlerExecuted && f.shouldPromptToStoreData && f.hasValues()) {
                  filledForm = f;
                  break;
                }
              }
              if (!filledForm) return;
              const recentSubmit = Boolean(__linoLastSubmitLikeAt && Date.now() - __linoLastSubmitLikeAt < 6000);
              const entries = list.getEntries().filter(
                (entry) => {
                  if (!["fetch", "xmlhttprequest"].includes(entry.initiatorType)) return false;
                  if (safeRegexTest(/login|sign[-_]?in|sign[-_]?up|register|registration|create[-_]?account|account[-_]?create|\\bjoin\\b/i, entry.name)) return true;
                  return recentSubmit && safeRegexTest(/auth|oauth|session|token|password|passwd|credential|account|users?(?:\\/|$|\\?)/i, entry.name);
                }
              );
              if (!entries.length) return;
              const activeEl = getActiveElement();
              const isTypingInInput = activeEl instanceof HTMLInputElement && !["submit", "button", "image"].includes((activeEl.type || "").toLowerCase());
              if (isTypingInInput && !recentSubmit) return;
              filledForm.submitHandler("performance observer");
            });
            observer.observe({ entryTypes: ["resource"] });
            window.addEventListener("pagehide", () => __linoCheckPendingSubmissions("pagehide after interaction"));
            window.addEventListener("popstate", () => __linoCheckPendingSubmissions("popstate after interaction"));
            window.addEventListener("hashchange", () => __linoCheckPendingSubmissions("hashchange after interaction"));
        """
        patched = patched.replacingOccurrences(of: perfObsTarget, with: perfObsReplacement)

        // 5b. Registration / signup & login detection improvements (Chromium FormTracker/FormParser,
        // Firefox LoginManagerChild, Bitwarden & Proton Pass heuristics):
        // - Keep `shouldPromptToStoreData` enabled when the user interacts with Terms checkboxes,
        //   invite/verification codes, or other unknown fields after filling a password.
        // - Preserve staged username when in-place 2-step SPA replaces username input with password input.
        // - Support HTTP intranet/LAN sites (safe with exact-origin matching + insecure-page warning in Swift).
        // - Recursive Shadow DOM traversal, formless container grouping past show/hide eye buttons,
        //   masked `-webkit-text-security` password fields, explicit `autocomplete="new-password"`/`current-password`,
        //   2-password signup & neutral single-password hybrid scoring, preceding-username categorization for
        //   login/hybrid/signup, and CJK field/CTA matchers.
        let secureContextTarget = """
            if (!window.isSecureContext) return false;
        """
        let secureContextReplacement = """
            if (!window.isSecureContext && location.protocol !== "http:") return false;
        """
        patched = patched.replacingOccurrences(of: secureContextTarget, with: secureContextReplacement)

        let shadowTreeTarget = """
          function findElementsInShadowTree(root, selector) {
            const shadowElements = [];
            runWithTreeWalker(root, (node) => {
              if (node instanceof HTMLElement && node.shadowRoot) {
                shadowElements.push(...node.shadowRoot.querySelectorAll(selector));
              }
            });
            return shadowElements;
          }
        """
        let shadowTreeReplacement = """
          function findElementsInShadowTree(root, selector, depth = 0) {
            if (depth > 6) return [];
            const shadowElements = [];
            runWithTreeWalker(root, (node) => {
              if (node instanceof HTMLElement && node.shadowRoot) {
                shadowElements.push(...node.shadowRoot.querySelectorAll(selector));
                shadowElements.push(...findElementsInShadowTree(node.shadowRoot, selector, depth + 1));
              }
            });
            return shadowElements;
          }
        """
        patched = patched.replacingOccurrences(of: shadowTreeTarget, with: shadowTreeReplacement)

        let maskedPasswordTarget = """
              if (input instanceof HTMLInputElement) {
                if (this.subtypeFromMatchers("password", input)) {
                  if ((input.type === "password" || // Some sites might not use the password type, but a placeholder should catch those cases
                  // See test-forms/playpiknik_login.html
                  safeRegexTest(/password/i, input.placeholder)) && input.name !== "email" && // pcsretirement.com, improper use of the for attribute
                  input.name !== "Username") {
                    return this.inferPasswordVariant(input, opts);
                  }
                }
        """
        let maskedPasswordReplacement = """
              if (input instanceof HTMLInputElement) {
                const isMaskedTextPassword = input.type !== "password" && (input.type === "text" || input.type === "") && (() => {
                  try {
                    const sec = window.getComputedStyle(input).webkitTextSecurity;
                    return Boolean(sec && sec !== "none");
                  } catch (_) {
                    return false;
                  }
                })();
                if (isMaskedTextPassword || this.subtypeFromMatchers("password", input)) {
                  if ((input.type === "password" || isMaskedTextPassword || // Some sites might not use the password type, but a placeholder should catch those cases
                  // See test-forms/playpiknik_login.html
                  safeRegexTest(/password|密码|密碼|口令|パスワード|비밀번호/i, input.placeholder)) && input.name !== "email" && // pcsretirement.com, improper use of the for attribute
                  input.name !== "Username") {
                    return this.inferPasswordVariant(input, opts);
                  }
                }
        """
        patched = patched.replacingOccurrences(of: maskedPasswordTarget, with: maskedPasswordReplacement)

        let inferPasswordVariantTarget = """
            inferPasswordVariant(input, opts) {
              const attrsToCheck = [input.autocomplete, input.name, input.id];
              if (opts.isSignup && attrsToCheck.some((str) => safeRegexTest(/new.?password|password.?new/i, str))) {
                return "credentials.password.new";
              }
              if ((opts.isLogin || opts.isHybrid) && attrsToCheck.some((str) => safeRegexTest(/(current|old|previous).?password|password.?(current|old|previous)/i, str))) {
                return "credentials.password.current";
              }
        """
        let inferPasswordVariantReplacement = """
            inferPasswordVariant(input, opts) {
              const autoVal = (input.autocomplete || "").trim().toLowerCase();
              if (autoVal === "new-password") {
                return "credentials.password.new";
              }
              if (autoVal === "current-password") {
                return "credentials.password.current";
              }
              const attrsToCheck = [input.autocomplete, input.name, input.id];
              if (opts.isSignup && attrsToCheck.some((str) => safeRegexTest(/new.?password|password.?new/i, str))) {
                return "credentials.password.new";
              }
              if ((opts.isLogin || opts.isHybrid) && attrsToCheck.some((str) => safeRegexTest(/(current|old|previous).?password|password.?(current|old|previous)/i, str))) {
                return "credentials.password.current";
              }
        """
        patched = patched.replacingOccurrences(of: inferPasswordVariantTarget, with: inferPasswordVariantReplacement)

        let addInputOptsTarget = """
              const opts = {
                isLogin: this.isLogin,
                isHybrid: this.isHybrid,
                isCCForm: this.isCCForm,
        """
        let addInputOptsReplacement = """
              const opts = {
                isLogin: this.isLogin,
                isHybrid: this.isHybrid,
                isSignup: this.isSignup,
                isCCForm: this.isCCForm,
        """
        patched = patched.replacingOccurrences(of: addInputOptsTarget, with: addInputOptsReplacement)

        let formAnalyzerTailTarget = """
              const relevantFields = this.form.querySelectorAll(this.matching.cssSelector("genericTextInputField"));
              if (relevantFields.length >= 4) {
                this.increaseSignalBy(relevantFields.length * 1.5, "many fields: it is probably not a login");
              }
              if (this.areLoginOrSignupSignalsWeak()) {
                this.evaluatePasswordHints();
              }
              if (this.autofillSignal === 0) {
                this.evaluatePageHeadings();
              }
              return this;
        """
        let formAnalyzerTailReplacement = """
              const relevantFields = queryElementsWithShadow(this.form, this.matching.cssSelector("genericTextInputField"));
              const visiblePasswords = relevantFields.filter((el) => {
                if (!(el instanceof HTMLInputElement)) return false;
                const isPw = el.type === "password" || (() => {
                  try {
                    const sec = window.getComputedStyle(el).webkitTextSecurity;
                    return Boolean(sec && sec !== "none");
                  } catch (_) {
                    return false;
                  }
                })();
                return isPw && window.getComputedStyle(el).display !== "none";
              });
              if (visiblePasswords.length === 2 && !visiblePasswords.some((el) => (el.autocomplete || "").trim().toLowerCase() === "current-password")) {
                this.increaseSignalBy(8, "two password fields");
              }
              if (relevantFields.length >= 4) {
                this.increaseSignalBy(relevantFields.length * 1.5, "many fields: it is probably not a login");
              }
              if (this.areLoginOrSignupSignalsWeak()) {
                this.evaluatePasswordHints();
              }
              if (this.autofillSignal === 0) {
                this.evaluatePageHeadings();
              }
              if (this.autofillSignal === 0 && visiblePasswords.length === 1 && relevantFields.length <= 2) {
                this.increaseHybridSignal(1, "neutral single-password form");
              }
              return this;
        """
        patched = patched.replacingOccurrences(of: formAnalyzerTailTarget, with: formAnalyzerTailReplacement)

        let buttonMatchesTarget = """
          var buttonMatchesFormType = (el, formObj) => {
            if (formObj.isLogin) {
              return !safeRegexTest(/sign.?up|register|join/i, el.textContent || "");
            } else if (formObj.isSignup) {
              return !safeRegexTest(/(log|sign).?([io])n/i, el.textContent || "");
            } else {
              return true;
            }
          };
        """
        let buttonMatchesReplacement = """
          var buttonMatchesFormType = (el, formObj) => {
            const txt = el.textContent || "";
            if (formObj.isLogin) {
              if (safeRegexTest(/(log|sign).?([io])n|登录|登陆/i, txt)) return true;
              return !safeRegexTest(/sign.?up|register|join|注册/i, txt);
            } else if (formObj.isSignup) {
              if (safeRegexTest(/sign.?up|register|join|create|注册/i, txt)) return true;
              return !safeRegexTest(/(log|sign).?([io])n|登录|登陆/i, txt);
            } else {
              return true;
            }
          };
        """
        patched = patched.replacingOccurrences(of: buttonMatchesTarget, with: buttonMatchesReplacement)

        let formMutObsTarget = """
              this.mutObs = new MutationObserver((records) => {
                const anythingRemoved = records.some((record) => record.removedNodes.length > 0);
                if (anythingRemoved) {
                  if (!this.form.isConnected) {
                    this.destroy();
                    return;
                  }
                  if ([...this.inputs.all].some((input2) => !input2.isConnected)) {
                    this.mutObs.disconnect();
                    window.requestIdleCallback(() => {
                      this.formAnalyzer = new FormAnalyzer_default(this.form, this.device.settings.siteSpecificFeature, input, this.matching);
                      this.recategorizeAllInputs();
                    });
                  }
                }
              });
        """
        let formMutObsReplacement = """
              this.mutObs = new MutationObserver((records) => {
                if (__linoAfScrollUntil && performance.now() < __linoAfScrollUntil && (!__linoLastSubmitLikeAt || Date.now() - __linoLastSubmitLikeAt >= 10000)) return;
                let anythingRemoved = false;
                for (let i = 0; i < records.length; i++) {
                  if (records[i].removedNodes.length > 0) { anythingRemoved = true; break; }
                }
                if (anythingRemoved) {
                  let anyInputDisconnected = false;
                  for (const trackedInput of this.inputs.all) {
                    if (!trackedInput.isConnected) {
                      anyInputDisconnected = true;
                      if (trackedInput instanceof HTMLInputElement && trackedInput.value && trackedInput.type !== "password") {
                        const sub = getInputSubtype(trackedInput);
                        if (sub === "username" || sub === "emailAddress" || sub === "phone" || (sub === "unknown" && !safeRegexTest(/captcha|otp|code|invite|referral|coupon|search|验证码|校验码|动态码|邀请码/i, (trackedInput.name || "") + " " + (trackedInput.id || "") + " " + (trackedInput.placeholder || "")))) {
                          const trimmedVal = trackedInput.value.trim();
                          if (trimmedVal.length > 0 && trimmedVal.length < 120) {
                            this._linoStagedUsername = trimmedVal;
                            window.__linoPageStagedUsername = trimmedVal;
                            window.__linoPageStagedUsernameAt = Date.now();
                          }
                        }
                      }
                    }
                  }
                  if (!this.form.isConnected) {
                    this.destroy();
                    return;
                  }
                  if (anyInputDisconnected) {
                    this.mutObs.disconnect();
                    window.requestIdleCallback(() => {
                      this.formAnalyzer = new FormAnalyzer_default(this.form, this.device.settings.siteSpecificFeature, input, this.matching);
                      this.recategorizeAllInputs();
                    });
                  }
                }
              });
        """
        patched = patched.replacingOccurrences(of: formMutObsTarget, with: formMutObsReplacement)

        let rawValuesPhoneFallbackTarget = """
                if (probableField?.value) {
                  formValues.credentials.username = probableField.value;
                } else if (
                  // If a form has phone + password(s) fields, save the phone as username
                  formValues.identities.phone && this.inputs.all.size - this.inputs.unknown.size < 4
                ) {
                  formValues.credentials.username = formValues.identities.phone;
                } else {
        """
        let rawValuesPhoneFallbackReplacement = """
                if (probableField?.value) {
                  formValues.credentials.username = probableField.value;
                } else if (formValues.identities.phone) {
                  formValues.credentials.username = formValues.identities.phone;
                } else {
                  const firstPw = [...this.inputs.credentials].find((el) => getInputSubtype(el) === "password");
                  const unknownCandidates = [...this.inputs.unknown].filter((el) => {
                    if (!(el instanceof HTMLInputElement) || !el.value || !el.value.trim()) return false;
                    const tp = (el.type || "text").toLowerCase();
                    if (!["text", "email", "tel", "url", ""].includes(tp)) return false;
                    const meta = (el.name || "") + " " + (el.id || "") + " " + (el.placeholder || "") + " " + (el.getAttribute("aria-label") || "");
                    if (safeRegexTest(/captcha|otp|totp|code|invite|referral|coupon|promo|search|filter|验证码|校验码|动态码|邀请码|推荐码|搜索/i, meta)) return false;
                    if (firstPw && (el.compareDocumentPosition(firstPw) & Node.DOCUMENT_POSITION_FOLLOWING) === 0) return false;
                    return true;
                  });
                  if (unknownCandidates.length > 0) {
                    formValues.credentials.username = unknownCandidates[unknownCandidates.length - 1].value.trim();
                  } else if (this._linoStagedUsername) {
                    formValues.credentials.username = this._linoStagedUsername;
                  } else if (window.__linoPageStagedUsername && window.__linoPageStagedUsernameAt && Date.now() - window.__linoPageStagedUsernameAt < 180000) {
                    formValues.credentials.username = window.__linoPageStagedUsername;
                  }
                }
                if (!formValues.credentials.username) {
        """
        patched = patched.replacingOccurrences(of: rawValuesPhoneFallbackTarget, with: rawValuesPhoneFallbackReplacement)

        let ambiguousTarget = """
            canCategorizeAmbiguousInput() {
              return this.device.settings.featureToggles.unknown_username_categorization && this.isLogin && this.ambiguousInputs?.length === 1;
            }
        """
        let ambiguousReplacement = """
            canCategorizeAmbiguousInput() {
              return this.device.settings.featureToggles.unknown_username_categorization && (this.isLogin || this.isHybrid || this.isSignup) && this.ambiguousInputs?.length === 1;
            }
        """
        patched = patched.replacingOccurrences(of: ambiguousTarget, with: ambiguousReplacement)

        let ambiguousInputsGetterTarget = """
            get ambiguousInputs() {
              const hasUsernameInput = [...this.inputs.credentials].some((input) => getInputSubtype(input) === "username");
              if (hasUsernameInput) return null;
              const hasPasswordInputs = [...this.inputs.credentials].filter((input) => getInputSubtype(input) === "password").length > 0;
              if (!hasPasswordInputs) return null;
              const phoneInputs = [...this.inputs.identities].filter((input) => getInputSubtype(input) === "phone");
              const cardNumberInputs = [...this.inputs.creditCards].filter((input) => getInputSubtype(input) === "cardNumber");
              return [...this.inputs.unknown, ...phoneInputs, ...cardNumberInputs];
            }
        """
        let ambiguousInputsGetterReplacement = """
            get ambiguousInputs() {
              const hasUsernameInput = [...this.inputs.credentials].some((input) => getInputSubtype(input) === "username");
              if (hasUsernameInput) return null;
              const hasEmailInput = [...this.inputs.identities].some((input) => getInputSubtype(input) === "emailAddress");
              if (hasEmailInput) return null;
              const passwordInputs = [...this.inputs.credentials].filter((input) => getInputSubtype(input) === "password");
              if (passwordInputs.length === 0) return null;
              const firstPw = passwordInputs[0];
              const phoneInputs = [...this.inputs.identities].filter((input) => getInputSubtype(input) === "phone");
              const cardNumberInputs = [...this.inputs.creditCards].filter((input) => getInputSubtype(input) === "cardNumber");
              const nonNoiseUnknown = [...this.inputs.unknown].filter((el) => {
                if (!(el instanceof HTMLInputElement)) return false;
                const tp = (el.type || "text").toLowerCase();
                if (!["text", "email", "tel", "url", ""].includes(tp)) return false;
                const meta = (el.name || "") + " " + (el.id || "") + " " + (el.placeholder || "") + " " + (el.getAttribute("aria-label") || "");
                return !safeRegexTest(/captcha|otp|totp|code|invite|referral|coupon|promo|search|filter|验证码|校验码|动态码|邀请码|推荐码|搜索/i, meta);
              });
              const candidates = [...nonNoiseUnknown, ...phoneInputs, ...cardNumberInputs];
              if (candidates.length <= 1) return candidates;
              const preceding = candidates.filter((el) => (el.compareDocumentPosition(firstPw) & Node.DOCUMENT_POSITION_FOLLOWING) !== 0 && isPotentiallyViewable(el));
              if (preceding.length > 0) return [preceding[preceding.length - 1]];
              return this.isSignup ? null : candidates;
            }
        """
        patched = patched.replacingOccurrences(of: ambiguousInputsGetterTarget, with: ambiguousInputsGetterReplacement)

        let getParentFormLoopTarget = """
              let traversalLayerCount = 0;
              let element = input;
              while (traversalLayerCount <= 5 && element.parentElement !== document.documentElement) {
                const siblingForm = [...element.parentElement?.querySelectorAll("form") || []].find(
                  (form) => form !== element && !isFormWithoutInteractiveControls(form)
                );
                if (siblingForm) {
                  return element;
                }
                if (element instanceof HTMLFormElement) {
                  return element;
                }
                if (element.parentElement) {
                  element = element.parentElement;
                  if (element.childElementCount > 1) {
                    const inputs = element.querySelectorAll(this.matching.cssSelector("formInputsSelector"));
                    const buttons = element.querySelectorAll(this.matching.cssSelector("submitButtonSelector"));
                    if (inputs.length > 1 || buttons.length) {
                      return element;
                    }
                    traversalLayerCount++;
                  }
                } else {
                  const root = element.getRootNode();
                  if (root instanceof ShadowRoot && root.host) {
                    element = root.host;
                  } else {
                    break;
                  }
                }
              }
              return input;
        """
        let getParentFormLoopReplacement = """
              let traversalLayerCount = 0;
              let element = input;
              let bestMultiInputContainer = null;
              while (traversalLayerCount <= 10 && element.parentElement !== document.documentElement) {
                const siblingForm = [...element.parentElement?.querySelectorAll("form") || []].find(
                  (form) => form !== element && !isFormWithoutInteractiveControls(form)
                );
                if (siblingForm) {
                  return bestMultiInputContainer || element;
                }
                if (element instanceof HTMLFormElement) {
                  return element;
                }
                if (element.parentElement) {
                  element = element.parentElement;
                  if (element === document.body || element.childElementCount > 40) {
                    return bestMultiInputContainer || input;
                  }
                  if (element.childElementCount > 1) {
                    const inputs = element.querySelectorAll(this.matching.cssSelector("formInputsSelector"));
                    const buttons = [...element.querySelectorAll(this.matching.cssSelector("submitButtonSelector"))];
                    const hasLikelySubmit = buttons.some((btn) => isLikelyASubmitButton(btn, this.matching));
                    if (inputs.length > 1 && hasLikelySubmit) {
                      return element;
                    }
                    if (inputs.length > 1 && !bestMultiInputContainer) {
                      bestMultiInputContainer = element;
                    } else if (hasLikelySubmit && !bestMultiInputContainer) {
                      return element;
                    }
                    if (bestMultiInputContainer && inputs.length > 15) {
                      return bestMultiInputContainer;
                    }
                    traversalLayerCount++;
                  }
                } else {
                  const root = element.getRootNode();
                  if (root instanceof ShadowRoot && root.host) {
                    element = root.host;
                  } else {
                    break;
                  }
                }
              }
              return bestMultiInputContainer || input;
        """
        patched = patched.replacingOccurrences(of: getParentFormLoopTarget, with: getParentFormLoopReplacement)

        let scannerInitFastBootTarget = """
              if (delay === 0) {
                window.requestIdleCallback(() => this.scanAndObserve());
              } else {
                setTimeout(() => this.scanAndObserve(), delay);
              }
        """
        let scannerInitFastBootReplacement = """
              if (delay === 0) {
                if (window.__linoFastBootAutofill) {
                  this.scanAndObserve();
                } else {
                  window.requestIdleCallback(() => this.scanAndObserve());
                }
              } else {
                setTimeout(() => this.scanAndObserve(), delay);
              }
        """
        patched = patched.replacingOccurrences(of: scannerInitFastBootTarget, with: scannerInitFastBootReplacement)

        let scanAndObserveTarget = """
            scanAndObserve() {
              window.performance?.mark?.("initial_scanner:init:start");
              this.findEligibleInputs(document);
              window.performance?.mark?.("initial_scanner:init:end");
              logPerformance("initial_scanner");
              this.mutObs.observe(document.documentElement, { childList: true, subtree: true });
            }
        """
        let scanAndObserveReplacement = """
            scanAndObserve() {
              window.performance?.mark?.("initial_scanner:init:start");
              this.findEligibleInputs(document);
              const pendingEl = window.__linoPendingAutofillFocus;
              if (pendingEl instanceof HTMLInputElement && pendingEl.isConnected && !this.inputExistsInForms(pendingEl)) {
                const parentForm = this.getParentForm(pendingEl);
                const hasShadowTree = pendingEl.getRootNode() instanceof ShadowRoot;
                if (hasShadowTree && !this.forms.has(parentForm)) {
                  this.forms.set(parentForm, new Form(parentForm, pendingEl, this.device, this.matching, this.shouldAutoprompt, true));
                } else {
                  this.addInput(pendingEl);
                }
              }
              window.performance?.mark?.("initial_scanner:init:end");
              logPerformance("initial_scanner");
              this.mutObs.observe(document.documentElement, { childList: true, subtree: true });
            }
        """
        patched = patched.replacingOccurrences(of: scanAndObserveTarget, with: scanAndObserveReplacement)

        let decorateReplayTarget = """
                input.labels?.forEach((label) => {
                  this.addListener(label, "pointerdown", isMobileApp ? handlerSelect : handlerLabel);
                });
              }
              return this;
        """
        let decorateReplayReplacement = """
                input.labels?.forEach((label) => {
                  this.addListener(label, "pointerdown", isMobileApp ? handlerSelect : handlerLabel);
                });
              }
              if (window.__linoPendingAutofillFocus === input) {
                window.__linoPendingAutofillFocus = null;
                if (getActiveElement() === input && !this.isAutofilling && !this.device.isTooltipActive() && canBeInteractedWith(input) && input.value === "" && this.shouldOpenTooltip({ type: "focus", clientX: -1, clientY: -1 }, input)) {
                  this.touched.add(input);
                  this.device.attachTooltip({
                    form: this,
                    input,
                    click: null,
                    trigger: "userInitiated",
                    triggerMetaData: { type: "implicit-opt-in" }
                  });
                }
              }
              return this;
        """
        patched = patched.replacingOccurrences(of: decorateReplayTarget, with: decorateReplayReplacement)

        let formHasFocusTarget = """
            hasFocus(e) {
              return this.form.contains(getActiveElement()) || this.form.contains(
                /** @type HTMLElement */
                e?.target
              );
            }
        """
        let formHasFocusReplacement = """
            hasFocus(e) {
              const active = getActiveElement();
              const target = e ? pierceShadowTree(e) : null;
              return Boolean((active && containsShadowedTarget(this.form, active)) || (target instanceof Node && containsShadowedTarget(this.form, target)));
            }
        """
        patched = patched.replacingOccurrences(of: formHasFocusTarget, with: formHasFocusReplacement)

        let formInputListenerTarget = """
                  const inputType = e.target.getAttribute(ATTR_INPUT_TYPE2);
                  if (inputType && inputType !== "unknown") {
                    this.resetShouldPromptToStoreData();
                  } else {
                    this.shouldPromptToStoreData = false;
                  }
        """
        let formInputListenerReplacement = """
                  const targetEl = pierceShadowTree(e, HTMLInputElement);
                  const inputType = targetEl instanceof Element ? targetEl.getAttribute(ATTR_INPUT_TYPE2) : null;
                  if (inputType && inputType !== "unknown") {
                    this.resetShouldPromptToStoreData();
                  } else {
                    const hasFilledPassword = [...this.inputs.credentials].some((el) => getInputSubtype(el) === "password" && el.value.length > 3);
                    if (hasFilledPassword) {
                      this.resetShouldPromptToStoreData();
                    } else {
                      this.shouldPromptToStoreData = false;
                    }
                  }
        """
        patched = patched.replacingOccurrences(of: formInputListenerTarget, with: formInputListenerReplacement)

        let totpRegexTarget = "match: /mfa|2fa|(two|2).?factor|one-time|otp|totp/iu,"
        let totpRegexReplacement = "match: /mfa|2fa|(two|2).?factor|one-time|otp|totp|verif(y|ication).?code|sms.?code|auth.?code|captcha|验证码|校验码|动态码|短信码|安全码|認証コード|인증번호/iu,"
        patched = patched.replacingOccurrences(of: totpRegexTarget, with: totpRegexReplacement)

        let emailRegexTarget = "e.?postadress/iu,"
        let emailRegexReplacement = "e.?postadress|邮箱|电子邮箱|邮件地址|電郵|メール/iu,"
        patched = patched.replacingOccurrences(of: emailRegexTarget, with: emailRegexReplacement)

        let passwordRegexTarget = "contraseña|lösenord/iu,"
        let passwordRegexReplacement = "contraseña|lösenord|密码|密碼|口令|パスワード|비밀번호/iu,"
        patched = patched.replacingOccurrences(of: passwordRegexTarget, with: passwordRegexReplacement)

        let newPasswordRegexTarget = "newPassword: { match: /new|confirm|re.?(enter|type)|repeat|update\\b/iu },"
        let newPasswordRegexReplacement = "newPassword: { match: /new|confirm|re.?(enter|type)|repeat|update\\b|create|set.?password|新密码|设置密码|创建密码|确认密码|重复密码|再次输入|新しいパスワード|確認用|새.?비밀번호|비밀번호.?확인/iu },"
        patched = patched.replacingOccurrences(of: newPasswordRegexTarget, with: newPasswordRegexReplacement)

        let currentPasswordRegexTarget = "currentPassword: { match: /current|old|previous|expired|existing/iu },"
        let currentPasswordRegexReplacement = "currentPassword: { match: /current|old|previous|expired|existing|当前密码|原密码|旧密码|現在のパスワード|현재.?비밀번호/iu },"
        patched = patched.replacingOccurrences(of: currentPasswordRegexTarget, with: currentPasswordRegexReplacement)

        let usernameRegexTarget = "kontonamn|användar-id/iu,"
        let usernameRegexReplacement = "kontonamn|användar-id|用户名|账号|帐号|账户|帐户|登录名|登陆名|会员名|昵称|ユーザー名|アカウント|ログインid|아이디|계정/iu,"
        patched = patched.replacingOccurrences(of: usernameRegexTarget, with: usernameRegexReplacement)

        let phoneRegexTarget = "match: /phone|mobile|telefono|cellulare/iu,"
        let phoneRegexReplacement = "match: /phone|mobile|telefono|cellulare|手机|手机号|手机号码|电话号码|携帯/iu,"
        patched = patched.replacingOccurrences(of: phoneRegexTarget, with: phoneRegexReplacement)

        let vendorTelTarget = "|电话|"
        let vendorTelReplacement = "|电话|手机|手机号|"
        patched = patched.replacingOccurrences(of: vendorTelTarget, with: vendorTelReplacement)

        let passwordHintsTarget = "must be between (\\d+) and (\\d+) characters/iu"
        let passwordHintsReplacement = "must be between (\\d+) and (\\d+) characters|至少\\s*\\d+\\s*位|包含字母和数字|密码长度|密码强度|大小写字母/iu"
        patched = patched.replacingOccurrences(of: passwordHintsTarget, with: passwordHintsReplacement)

        let loginRegexTarget = "glömt lösenord|återställ lösenord/iu"
        let loginRegexReplacement = "glömt lösenord|återställ lösenord|登录|登陆|忘记密码|找回密码|ログイン|로그인/iu"
        patched = patched.replacingOccurrences(of: loginRegexTarget, with: loginRegexReplacement)

        let signupRegexTarget = "(repetera|bekräfta) lösenord/iu"
        let signupRegexReplacement = "(repetera|bekräfta) lösenord|注册|创建账号|新建账号|确认密码|重复密码|登録|新規登録|가입|회원가입/iu"
        patched = patched.replacingOccurrences(of: signupRegexTarget, with: signupRegexReplacement)

        let conservativeSignupRegexTarget = "min (sida|kundvagn)|uppdatera/iu"
        let conservativeSignupRegexReplacement = "min (sida|kundvagn)|uppdatera|注册|创建账号|新建账号|登録|新規登録|가입|회원가입/iu"
        patched = patched.replacingOccurrences(of: conservativeSignupRegexTarget, with: conservativeSignupRegexReplacement)

        let submitButtonRegexTarget = "till kassan|registrera|donera/iu"
        let submitButtonRegexReplacement = "till kassan|registrera|donera|create|register|join|get started|complete|finish|agree|注册|创建|登录|登陆|提交|确认|确定|下一步|继续|完成|保存|开始|同意|登録|ログイン|サインアップ|가입|로그인/iu"
        patched = patched.replacingOccurrences(of: submitButtonRegexTarget, with: submitButtonRegexReplacement)

        let submitButtonUnlikelyTarget = "skirv ut|tillbaka|redan/iu"
        let submitButtonUnlikelyReplacement = "skirv ut|tillbaka|redan|取消|关闭|返回|已有账号|显示|隐藏/iu"
        patched = patched.replacingOccurrences(of: submitButtonUnlikelyTarget, with: submitButtonUnlikelyReplacement)

        // 6. Fast-path scanOnClick when clicked/focused element is neither an <input> nor a shadow host,
        // while allowing dynamic `type="text"` -> `type="password"` flips and standalone credential/shadow inputs.
        let scanOnClickTarget = """
            scanOnClick(event) {
              if (this.isStopped || !(event.target instanceof Element)) return;
              window.performance?.mark?.("scan_shadow:init:start");
              const realTarget = pierceShadowTree(event, HTMLInputElement);
              if (realTarget instanceof HTMLInputElement && realTarget.matches(this.matching.cssSelector("genericTextInputField")) && !realTarget.hasAttribute(ATTR_INPUT_TYPE3)) {
                if (shouldLog()) console.log("scanOnClick executing for target", realTarget);
                const parentForm = this.getParentForm(realTarget);
                if (parentForm instanceof HTMLInputElement) return;
                const hasShadowTree = event.target?.shadowRoot != null;
        """
        let scanOnClickReplacement = """
            scanOnClick(event) {
              if (this.isStopped || !(event.target instanceof Element)) return;
              if (!(event.target instanceof HTMLInputElement) && !event.target.shadowRoot) return;
              window.performance?.mark?.("scan_shadow:init:start");
              const realTarget = pierceShadowTree(event, HTMLInputElement);
              if (realTarget instanceof HTMLInputElement && realTarget.getAttribute(ATTR_INPUT_TYPE3) === "unknown") {
                const isNowPassword = realTarget.type === "password" || (() => {
                  try {
                    const sec = window.getComputedStyle(realTarget).webkitTextSecurity;
                    return Boolean(sec && sec !== "none");
                  } catch (_) {
                    return false;
                  }
                })();
                if (isNowPassword) {
                  realTarget.removeAttribute(ATTR_INPUT_TYPE3);
                }
              }
              if (realTarget instanceof HTMLInputElement && realTarget.matches(this.matching.cssSelector("genericTextInputField")) && !realTarget.hasAttribute(ATTR_INPUT_TYPE3)) {
                if (shouldLog()) console.log("scanOnClick executing for target", realTarget);
                const parentForm = this.getParentForm(realTarget);
                const isStandaloneCredential = realTarget.type === "password" || realTarget.type === "email" || realTarget.matches('[autocomplete*="user" i], [autocomplete*="pass" i], [autocomplete*="email" i]');
                if (parentForm instanceof HTMLInputElement && !isStandaloneCredential) return;
                const hasShadowTree = event.target?.shadowRoot != null || realTarget.getRootNode() instanceof ShadowRoot;
        """
        patched = patched.replacingOccurrences(of: scanOnClickTarget, with: scanOnClickReplacement)

        // 6b. Make global mousemove listener passive and short-circuit when no autofill tooltip is shown.
        let mouseMoveTarget = """
              window.addEventListener("mousemove", (event) => {
                if (!this.previousScreenX && !this.previousScreenY || // if no previous coords
                this.previousScreenX === event.screenX && this.previousScreenY === event.screenY) {
                  this.previousScreenX = event.screenX;
                  this.previousScreenY = event.screenY;
                  return;
                }
                const activeTooltip = this.uiController?.getActiveTooltip?.();
                activeTooltip?.focus(event.x, event.y);
                this.previousScreenX = event.screenX;
                this.previousScreenY = event.screenY;
              });
        """
        let mouseMoveReplacement = """
              window.addEventListener("mousemove", (event) => {
                const activeTooltip = this.uiController?.getActiveTooltip?.();
                if (!activeTooltip) return;
                if (!this.previousScreenX && !this.previousScreenY ||
                this.previousScreenX === event.screenX && this.previousScreenY === event.screenY) {
                  this.previousScreenX = event.screenX;
                  this.previousScreenY = event.screenY;
                  return;
                }
                activeTooltip.focus(event.x, event.y);
                this.previousScreenX = event.screenX;
                this.previousScreenY = event.screenY;
              }, { passive: true });
        """
        patched = patched.replacingOccurrences(of: mouseMoveTarget, with: mouseMoveReplacement)

        // 7. Lazy-boot gate: avoid executing 804 KB of autofill initialization, DOM observers, and XPC IPC
        // on pages and iframes with no password/email/login inputs until a real user interacts with an eligible input.
        return """
        (function() {
          if (window.__linoAutofillRuntimeLoaded) return;
          window.__linoAutofillRuntimeLoaded = true;
          var __linoAutofillBooted = false;
          var __linoAfScrollUntil = 0;
          var __linoLastSubmitLikeAt = 0;
          var __linoLastHref = location.href;
          var __linoFormsRef = null;
          var __linoPostSubmitTimers = [];
          function __linoIsElVisible(el) {
            if (!el || !el.isConnected) return false;
            try {
              var cs = window.getComputedStyle(el);
              if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity || '1') <= 0.1) return false;
              var rect = el.getBoundingClientRect();
              return rect.width > 0 && rect.height > 0;
            } catch (_) {
              return true;
            }
          }
          function __linoCheckPendingSubmissions(reason) {
            if (!__linoFormsRef || __linoFormsRef.size === 0) return;
            if (!__linoLastSubmitLikeAt || Date.now() - __linoLastSubmitLikeAt >= 10000) return;
            var routeChanged = Boolean(__linoLastHref && location.href !== __linoLastHref);
            var isUnload = reason === 'pagehide after interaction';
            for (var trackedForm of [...__linoFormsRef.values()]) {
              if (trackedForm.submitHandlerExecuted || !trackedForm.shouldPromptToStoreData) continue;
              var pwInputs = [...trackedForm.inputs.credentials].filter(function(el) { return el.type === 'password' || (el.getAttribute('data-ddg-inputtype') || '').indexOf('password') !== -1; });
              var formGoneOrHidden = !trackedForm.form.isConnected || !__linoIsElVisible(trackedForm.form) || (pwInputs.length > 0 && pwInputs.every(function(el) { return !__linoIsElVisible(el); }));
              if (!isUnload && !routeChanged && !formGoneOrHidden) continue;
              var pendingValues = trackedForm.getValuesReadyForStorage();
              if (pendingValues && pendingValues.credentials && pendingValues.credentials.password) {
                trackedForm.submitHandler(reason);
              } else if (pendingValues && pendingValues.credentials && pendingValues.credentials.username && trackedForm.device.settings.featureToggles.partial_form_saves) {
                window.__linoPageStagedUsername = pendingValues.credentials.username;
                window.__linoPageStagedUsernameAt = Date.now();
                trackedForm.submitHandler(reason);
              }
            }
          }
          function __linoSchedulePostSubmitCheck() {
            while (__linoPostSubmitTimers.length) clearTimeout(__linoPostSubmitTimers.pop());
            if (!__linoFormsRef || __linoFormsRef.size === 0) return;
            var hasFilled = [...__linoFormsRef.values()].some(function(f) { return !f.submitHandlerExecuted && f.shouldPromptToStoreData && f.hasValues(); });
            if (!hasFilled) return;
            __linoPostSubmitTimers.push(setTimeout(function() { __linoCheckPendingSubmissions('form hidden or navigated after interaction'); }, 450));
            __linoPostSubmitTimers.push(setTimeout(function() { __linoCheckPendingSubmissions('form hidden or navigated after interaction'); }, 1200));
          }
          function __linoBootAutofill() {
            if (__linoAutofillBooted) return;
            __linoAutofillBooted = true;
            var __linoMarkAfScroll = function() { var _n = performance.now(); if (_n + 300 > __linoAfScrollUntil) __linoAfScrollUntil = _n + 500; };
            window.addEventListener('scroll', __linoMarkAfScroll, { capture: true, passive: true });
        \(patched)
          }
          var __linoLoginKeywordRe = /pass|pwd|user|usr|uid|login|logon|signin|sign[-_]?in|email|mail|account|acct|signup|sign[-_]?up|register|phone|mobile|tel|handle|identifier|member|credential|账号|帐号|账户|帐户|用户|邮箱|邮件|手机|密码|密碼|口令|登录|登陆|注册|メール|パスワード|ログイン|아이디|비밀번호/i;
          function __linoResolveTarget(e) {
            if (!e) return null;
            if (typeof e.composedPath === 'function') {
              var path = e.composedPath();
              if (path && path.length > 0) return path[0];
            }
            return e.target;
          }
          function __linoIsLoginishInput(el) {
            if (!el || el.tagName !== 'INPUT') return false;
            var tp = (el.type || 'text').toLowerCase();
            if (tp === 'password' || tp === 'email') return true;
            if (tp !== 'text' && tp !== 'tel' && tp !== 'url' && tp !== 'search' && tp !== 'number' && tp !== '') return false;
            var auto = (el.getAttribute('autocomplete') || '').toLowerCase();
            if (auto.indexOf('username') !== -1 || auto.indexOf('password') !== -1 || auto.indexOf('email') !== -1 || auto.indexOf('current-password') !== -1 || auto.indexOf('new-password') !== -1 || auto.indexOf('webauthn') !== -1) return true;
            var meta = (el.getAttribute('name') || '') + ' ' + (el.id || '') + ' ' + (el.getAttribute('placeholder') || '') + ' ' + (el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || '');
            if (__linoLoginKeywordRe.test(meta)) return true;
            if (el.labels && el.labels.length > 0) {
              for (var i = 0; i < el.labels.length; i++) {
                if (__linoLoginKeywordRe.test((el.labels[i].textContent || '').slice(0, 80))) return true;
              }
            }
            var root = el.getRootNode && el.getRootNode();
            var scope = el.form || (el.closest && el.closest('form, [role="dialog"], [role="tabpanel"], dialog, main, section')) || (root && root.host ? root : null);
            if (!scope) {
              var p = el.parentElement;
              for (var d = 0; d < 4 && p && p !== document.body && p !== document.documentElement; d++, p = p.parentElement) {
                scope = p;
              }
            }
            if (scope && scope.querySelector && scope.querySelector('input[type="password"], input[autocomplete*="password" i]')) return true;
            try {
              var sec = window.getComputedStyle(el).webkitTextSecurity;
              if (sec && sec !== 'none') return true;
            } catch (_) {}
            return false;
          }
          if (window.__linoForceBootAutofill || document.querySelector('input[type="password"]')) {
            __linoBootAutofill();
          } else {
            var __linoRejectedInput = null;
            var __linoOnInteract = function(e) {
              if (!e || !e.isTrusted) return;
              var target = __linoResolveTarget(e);
              // Skip re-running getComputedStyle/querySelector on every keystroke in a field already judged non-login.
              if (e.type === 'input' && target && target === __linoRejectedInput && target.type !== 'password') return;
              if (!__linoIsLoginishInput(target)) { __linoRejectedInput = target; return; }
              document.removeEventListener('focusin', __linoOnInteract, true);
              document.removeEventListener('pointerdown', __linoOnInteract, true);
              document.removeEventListener('input', __linoOnInteract, true);
              window.__linoPendingAutofillFocus = target;
              window.__linoFastBootAutofill = true;
              __linoBootAutofill();
            };
            document.addEventListener('focusin', __linoOnInteract, { capture: true, passive: true });
            document.addEventListener('pointerdown', __linoOnInteract, { capture: true, passive: true });
            document.addEventListener('input', __linoOnInteract, { capture: true, passive: true });
          }
        })();
        """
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
        if(tp==='text'){try{var sec=window.getComputedStyle(el).webkitTextSecurity;if(sec&&sec!=='none')return true;}catch(_){}}
        return false;
        }
        if(document.getElementsByTagName('input').length>0&&document.querySelector('input[type="password"]')){requestRuntime(null,false);}else{
        var rejected=null;
        var onInteract=function(e){
        if(!e||!e.isTrusted)return;
        var t=resolveTarget(e);
        if(!t||t.tagName!=='INPUT')return;
        if(e.type==='input'&&t===rejected&&t.type!=='password')return;
        if(!isLoginishInput(t)){rejected=t;return;}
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
