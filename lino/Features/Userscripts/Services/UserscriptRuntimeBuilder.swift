import Foundation
import WebKit

enum UserscriptRuntimeBuilder {
    static let messageHandlerName = "linoUserscript"
    static let worldName = "com.linobrowser.userscript"

    struct MatchedFingerprint {
        let fingerprint: String
        let matchedIDs: Set<UUID>
    }

    @MainActor
    private static var compiledCache: [String: [WKUserScript]] = [:]

    /// Pure in-memory O(enabled scripts) fingerprint computation with zero disk I/O or wrapper allocation,
    /// allowing `BrowserPage.applyUserScripts` to short-circuit unchanged navigations immediately.
    @MainActor
    static func matchedFingerprint(
        for targetURL: URL?,
        spaceID: UUID,
        isPrivate: Bool,
        isChallengeBypassActive: Bool,
        store: UserscriptStore = .shared
    ) -> MatchedFingerprint? {
        guard !isPrivate,
              !isChallengeBypassActive,
              let targetURL,
              UserscriptURLMatcher.isSupportedWebURL(targetURL)
        else {
            return nil
        }

        let enabled = store.enabledScripts(for: spaceID)
        guard !enabled.isEmpty else { return nil }

        var fpParts: [String] = ["rev=\(store.revision)", "space=\(spaceID.uuidString)"]
        var ids = Set<UUID>()
        for record in enabled where UserscriptURLMatcher.matches(metadata: record.metadata, url: targetURL) {
            let srev = store.storageRevision(for: spaceID, scriptID: record.id)
            fpParts.append("\(record.id.uuidString):\(srev)")
            ids.insert(record.id)
        }
        guard !ids.isEmpty else { return nil }
        return MatchedFingerprint(fingerprint: fpParts.joined(separator: "|"), matchedIDs: ids)
    }

    @MainActor
    static func buildUserScripts(
        for targetURL: URL?,
        spaceID: UUID,
        isPrivate: Bool,
        isChallengeBypassActive: Bool,
        world: WKContentWorld,
        store: UserscriptStore = .shared
    ) -> (scripts: [WKUserScript], fingerprint: String)? {
        // Zero content-tax & safety invariants:
        // - Private windows and challenge bypass never inject userscripts.
        // - Non-http(s) URLs or unmatched pages inject 0 scripts.
        guard !isPrivate,
              !isChallengeBypassActive,
              let targetURL,
              UserscriptURLMatcher.isSupportedWebURL(targetURL)
        else {
            return nil
        }

        let enabled = store.enabledScripts(for: spaceID)
        guard !enabled.isEmpty else { return nil }

        let matched = enabled.filter { UserscriptURLMatcher.matches(metadata: $0.metadata, url: targetURL) }
        guard !matched.isEmpty else { return nil }

        var fpParts: [String] = ["rev=\(store.revision)", "space=\(spaceID.uuidString)"]
        fpParts.reserveCapacity(matched.count + 2)
        for record in matched {
            let srev = store.storageRevision(for: spaceID, scriptID: record.id)
            fpParts.append("\(record.id.uuidString):\(srev)")
        }
        let fingerprint = fpParts.joined(separator: "|")
        let cacheKey = "\(ObjectIdentifier(store).hashValue)|\(ObjectIdentifier(world).hashValue)|\(fingerprint)"
        if let cached = compiledCache[cacheKey] {
            return cached.isEmpty ? nil : (cached, fingerprint)
        }

        var built: [WKUserScript] = []
        built.reserveCapacity(matched.count)

        for record in matched {
            guard let source = store.sourceCode(for: record.id) else { continue }
            let requires = record.metadata.requires.compactMap { store.cachedRequireSource(for: $0) }
            let injectionTime: WKUserScriptInjectionTime = record.metadata.runAt == .documentStart
                ? .atDocumentStart
                : .atDocumentEnd
            let targetWorld: WKContentWorld = record.metadata.isGrantNoneOnly ? .page : world

            let wrappedSource: String
            if record.metadata.isGrantNoneOnly {
                wrappedSource = buildGrantNoneWrapper(
                    record: record,
                    requires: requires,
                    source: source
                )
            } else {
                let snapshot = store.storageSnapshot(spaceID: spaceID, scriptID: record.id)
                wrappedSource = buildPrivilegedWrapper(
                    record: record,
                    requires: requires,
                    source: source,
                    initialStorage: snapshot
                )
            }

            built.append(
                WKUserScript(
                    source: wrappedSource,
                    injectionTime: injectionTime,
                    forMainFrameOnly: record.metadata.noFrames,
                    in: targetWorld
                )
            )
        }

        if compiledCache.count >= 64 {
            compiledCache.removeAll(keepingCapacity: true)
        }
        compiledCache[cacheKey] = built
        guard !built.isEmpty else { return nil }
        return (built, fingerprint)
    }

    // MARK: - Wrapper Builders

    private static func buildGrantNoneWrapper(
        record: UserscriptRecord,
        requires: [String],
        source: String
    ) -> String {
        let matcherJSON = UserscriptURLMatcher.jsMatcherConfigJSON(for: record.metadata)
        let combinedBody = (requires + [source]).joined(separator: "\n;\n")
        let executionBlock = record.metadata.runAt == .documentIdle
            ? "setTimeout(function() {\n\(combinedBody)\n}, 0);"
            : combinedBody

        return """
        (function() {
          if (location.protocol !== 'http:' && location.protocol !== 'https:') return;
          const __cfg = \(matcherJSON);
          \(jsFrameMatcherSnippet)
          if (!__linoMatchesFrame(__cfg)) return;
          try {
            \(executionBlock)
          } catch (__err) {
            console.error('[Lino Userscript]', \(jsonStringLiteral(record.metadata.name)), __err);
          }
        })();
        """
    }

    private static func buildPrivilegedWrapper(
        record: UserscriptRecord,
        requires: [String],
        source: String,
        initialStorage: [String: UserscriptJSONValue]
    ) -> String {
        let matcherJSON = UserscriptURLMatcher.jsMatcherConfigJSON(for: record.metadata)
        let storageJSON = serializeStorageJSON(initialStorage)
        let gmInfoJSON = serializeGMInfoJSON(record: record)
        let scriptIDLiteral = jsonStringLiteral(record.id.uuidString)
        let scriptNameLiteral = jsonStringLiteral(record.metadata.name)
        let handlerLiteral = jsonStringLiteral(messageHandlerName)
        let combinedBody = (requires + [source]).joined(separator: "\n;\n")
        let executionBlock = record.metadata.runAt == .documentIdle
            ? "setTimeout(function() {\n\(combinedBody)\n}, 0);"
            : combinedBody

        return """
        (function() {
          if (location.protocol !== 'http:' && location.protocol !== 'https:') return;
          const __cfg = \(matcherJSON);
          \(jsFrameMatcherSnippet)
          if (!__linoMatchesFrame(__cfg)) return;

          const __handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[\(handlerLiteral)];
          if (!__handler || typeof __handler.postMessage !== 'function') return;

          const __scriptID = \(scriptIDLiteral);
          const __scriptName = \(scriptNameLiteral);
          const __storage = Object.assign(Object.create(null), \(storageJSON));
          const __valueListeners = new Map();
          const __menuCallbacks = new Map();
          let __listenerSeq = 0;
          let __menuSeq = 0;
          let __xhrSeq = 0;

          // Shared dispatch table inside isolated userscriptWorld only (never exposed to .page).
          const __registry = window.__linoUserscriptRegistry || (window.__linoUserscriptRegistry = Object.create(null));
          __registry[__scriptID] = {
            invokeMenuCommand: function(commandID) {
              const cb = __menuCallbacks.get(commandID);
              if (typeof cb === 'function') {
                try { cb(); } catch (e) { console.error('[Lino Userscript menu]', __scriptName, e); }
              }
            },
            onStorageChange: function(key, oldVal, newVal, remote) {
              if (newVal === undefined) {
                delete __storage[key];
              } else {
                __storage[key] = newVal;
              }
              __notifyValueListeners(key, oldVal, newVal, !!remote);
            }
          };

          function __notifyValueListeners(key, oldVal, newVal, remote) {
            __valueListeners.forEach(function(entry) {
              if (entry.key === key) {
                try { entry.cb(key, oldVal, newVal, remote); } catch (e) { console.error('[Lino Userscript listener]', e); }
              }
            });
          }

          function __postBridge(action, payload) {
            return __handler.postMessage(Object.assign({
              action: action,
              scriptID: __scriptID,
              scriptName: __scriptName
            }, payload || {}));
          }

          const GM_info = \(gmInfoJSON);
          const unsafeWindow = window;

          function GM_getValue(key, defaultValue) {
            const k = String(key);
            return Object.prototype.hasOwnProperty.call(__storage, k) ? __storage[k] : defaultValue;
          }

          function GM_setValue(key, value) {
            const k = String(key);
            const oldVal = Object.prototype.hasOwnProperty.call(__storage, k) ? __storage[k] : undefined;
            const normalized = value === undefined ? null : value;
            __storage[k] = normalized;
            __notifyValueListeners(k, oldVal, normalized, false);
            return __postBridge('storage.set', { key: k, value: normalized }).catch(function() {});
          }

          function GM_deleteValue(key) {
            const k = String(key);
            const oldVal = Object.prototype.hasOwnProperty.call(__storage, k) ? __storage[k] : undefined;
            delete __storage[k];
            __notifyValueListeners(k, oldVal, undefined, false);
            return __postBridge('storage.delete', { key: k }).catch(function() {});
          }

          function GM_listValues() {
            return Object.keys(__storage);
          }

          function GM_addValueChangeListener(key, callback) {
            const id = 'vl_' + (++__listenerSeq);
            if (typeof callback === 'function') {
              __valueListeners.set(id, { key: String(key), cb: callback });
            }
            return id;
          }

          function GM_removeValueChangeListener(listenerId) {
            __valueListeners.delete(listenerId);
          }

          function GM_addStyle(css) {
            const style = document.createElement('style');
            style.textContent = String(css || '');
            (document.head || document.documentElement || document.body).appendChild(style);
            return style;
          }

          function GM_addElement(parentOrTag, tagOrAttrs, maybeAttrs) {
            let parent = null;
            let tag = '';
            let attrs = {};
            if (typeof parentOrTag === 'string') {
              tag = parentOrTag;
              attrs = tagOrAttrs || {};
              parent = document.head || document.documentElement || document.body;
            } else {
              parent = parentOrTag || document.head || document.documentElement || document.body;
              tag = String(tagOrAttrs || '');
              attrs = maybeAttrs || {};
            }
            const el = document.createElement(tag);
            if (attrs && typeof attrs === 'object') {
              Object.keys(attrs).forEach(function(k) {
                if (k === 'textContent') {
                  el.textContent = String(attrs[k]);
                } else if (attrs[k] !== undefined && attrs[k] !== null) {
                  el.setAttribute(k, String(attrs[k]));
                }
              });
            }
            if (parent && parent.appendChild) {
              parent.appendChild(el);
            }
            return el;
          }

          function GM_registerMenuCommand(caption, callback, accessKey) {
            const commandID = 'cmd_' + (++__menuSeq);
            __menuCallbacks.set(commandID, callback);
            __postBridge('menu.register', {
              commandID: commandID,
              caption: String(caption || '')
            }).catch(function() {});
            return commandID;
          }

          function GM_unregisterMenuCommand(commandID) {
            __menuCallbacks.delete(commandID);
            __postBridge('menu.unregister', { commandID: String(commandID || '') }).catch(function() {});
          }

          function GM_openInTab(url, options) {
            __postBridge('openInTab', { url: String(url || '') }).catch(function() {});
            return { closed: false, close: function() {} };
          }

          function __base64ToArrayBuffer(b64) {
            const bin = atob(b64 || '');
            const len = bin.length;
            const bytes = new Uint8Array(len);
            for (let i = 0; i < len; i++) bytes[i] = bin.charCodeAt(i);
            return bytes.buffer;
          }

          function GM_xmlhttpRequest(details) {
            const req = details || {};
            const requestID = __scriptID + ':' + (++__xhrSeq);
            let aborted = false;
            const responseType = (req.responseType || '').toLowerCase();

            let serializedBody = null;
            let bodyIsBase64 = false;
            if (typeof req.data === 'string') {
              serializedBody = req.data;
            } else if (req.data instanceof URLSearchParams) {
              serializedBody = req.data.toString();
            } else if (req.data instanceof ArrayBuffer) {
              const bytes = new Uint8Array(req.data);
              let s = '';
              for (let i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
              serializedBody = btoa(s);
              bodyIsBase64 = true;
            } else if (ArrayBuffer.isView(req.data)) {
              const bytes = new Uint8Array(req.data.buffer, req.data.byteOffset, req.data.byteLength);
              let s = '';
              for (let i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
              serializedBody = btoa(s);
              bodyIsBase64 = true;
            } else if (req.data != null) {
              try { serializedBody = String(req.data); } catch (_) { serializedBody = null; }
            }

            const headers = {};
            if (req.headers && typeof req.headers === 'object') {
              Object.keys(req.headers).forEach(function(k) {
                if (req.headers[k] !== undefined && req.headers[k] !== null) {
                  headers[k] = String(req.headers[k]);
                }
              });
            }

            const promise = __postBridge('xhr.send', {
              requestID: requestID,
              method: String(req.method || 'GET').toUpperCase(),
              url: String(req.url || ''),
              headers: headers,
              data: serializedBody,
              dataIsBase64: bodyIsBase64,
              responseType: responseType,
              timeout: typeof req.timeout === 'number' ? req.timeout : 0,
              anonymous: !!req.anonymous
            }).then(function(res) {
              if (aborted) return;
              if (!res || res.error) {
                const errObj = {
                  readyState: 4,
                  status: (res && res.status) || 0,
                  statusText: (res && res.statusText) || '',
                  responseHeaders: '',
                  responseText: '',
                  response: null,
                  finalUrl: String(req.url || ''),
                  error: (res && res.error) || 'Network error',
                  context: req.context
                };
                if (res && res.timedOut && typeof req.ontimeout === 'function') {
                  req.ontimeout(errObj);
                } else if (typeof req.onerror === 'function') {
                  req.onerror(errObj);
                }
                return errObj;
              }

              let responseValue = res.responseText || '';
              if (responseType === 'json') {
                try { responseValue = JSON.parse(res.responseText || 'null'); } catch (_) { responseValue = null; }
              } else if (responseType === 'arraybuffer') {
                responseValue = __base64ToArrayBuffer(res.responseBase64 || '');
              } else if (responseType === 'blob') {
                const buf = __base64ToArrayBuffer(res.responseBase64 || '');
                responseValue = new Blob([buf], { type: res.contentType || 'application/octet-stream' });
              }

              const responseObj = {
                readyState: 4,
                status: res.status || 200,
                statusText: res.statusText || 'OK',
                responseHeaders: res.responseHeaders || '',
                responseText: res.responseText || '',
                response: responseValue,
                finalUrl: res.finalUrl || String(req.url || ''),
                context: req.context
              };
              if (typeof req.onreadystatechange === 'function') {
                try { req.onreadystatechange(responseObj); } catch (_) {}
              }
              if (typeof req.onload === 'function') {
                req.onload(responseObj);
              }
              if (typeof req.onloadend === 'function') {
                req.onloadend(responseObj);
              }
              return responseObj;
            }, function(err) {
              if (aborted) return;
              const errObj = {
                readyState: 4,
                status: 0,
                statusText: '',
                responseHeaders: '',
                responseText: '',
                response: null,
                finalUrl: String(req.url || ''),
                error: String(err && err.message || err || 'Bridge error'),
                context: req.context
              };
              if (typeof req.onerror === 'function') {
                req.onerror(errObj);
              }
              return errObj;
            });

            return {
              abort: function() {
                if (aborted) return;
                aborted = true;
                __postBridge('xhr.abort', { requestID: requestID }).catch(function() {});
                if (typeof req.onabort === 'function') {
                  try { req.onabort({ readyState: 4, status: 0, context: req.context }); } catch (_) {}
                }
              },
              then: promise.then.bind(promise),
              catch: promise.catch.bind(promise)
            };
          }

          const GM = {
            info: GM_info,
            getValue: function(key, def) { return Promise.resolve(GM_getValue(key, def)); },
            setValue: function(key, val) { return Promise.resolve(GM_setValue(key, val)).then(function() {}); },
            deleteValue: function(key) { return Promise.resolve(GM_deleteValue(key)).then(function() {}); },
            listValues: function() { return Promise.resolve(GM_listValues()); },
            addValueChangeListener: function(k, cb) { return Promise.resolve(GM_addValueChangeListener(k, cb)); },
            removeValueChangeListener: function(id) { GM_removeValueChangeListener(id); return Promise.resolve(); },
            addStyle: function(css) { return Promise.resolve(GM_addStyle(css)); },
            addElement: function(a, b, c) { return Promise.resolve(GM_addElement(a, b, c)); },
            registerMenuCommand: function(c, cb, k) { return Promise.resolve(GM_registerMenuCommand(c, cb, k)); },
            unregisterMenuCommand: function(id) { GM_unregisterMenuCommand(id); return Promise.resolve(); },
            xmlHttpRequest: GM_xmlhttpRequest,
            openInTab: GM_openInTab
          };

          try {
            \(executionBlock)
          } catch (__err) {
            console.error('[Lino Userscript]', __scriptName, __err);
          }
        })();
        """
    }

    // MARK: - Helpers

    private static let jsFrameMatcherSnippet: String = """
    function __linoGlobToRegExp(glob, flags) {
      const escaped = glob.replace(/[.+?^${}()|[\\]\\\\]/g, '\\\\$&').replace(/\\*/g, '.*');
      return new RegExp('^' + escaped + '$', flags || '');
    }
    function __linoMatchPattern(pattern, href) {
      if (!pattern) return false;
      const p = pattern.trim();
      if (p === '<all_urls>' || p === '*') return true;
      const idx = p.indexOf('://');
      if (idx === -1) return false;
      const schemePat = p.slice(0, idx).toLowerCase();
      const urlScheme = location.protocol.replace(':', '').toLowerCase();
      if (schemePat !== '*' && schemePat !== 'http*' && schemePat !== urlScheme) return false;
      const rest = p.slice(idx + 3);
      const slashIdx = rest.indexOf('/');
      const hostPat = (slashIdx === -1 ? rest : rest.slice(0, slashIdx)).toLowerCase();
      const pathPat = slashIdx === -1 ? '/*' : rest.slice(slashIdx);
      const host = (location.hostname || '').toLowerCase();
      if (hostPat !== '*' && hostPat !== '*:*') {
        const cleanHostPat = hostPat.replace(/:[^/]+$/, '');
        if (cleanHostPat.startsWith('*.')) {
          const base = cleanHostPat.slice(2);
          if (host !== base && !host.endsWith('.' + base)) return false;
        } else if (cleanHostPat.indexOf('*') !== -1) {
          if (!__linoGlobToRegExp(cleanHostPat, 'i').test(host)) return false;
        } else if (host !== cleanHostPat) {
          return false;
        }
      }
      const actualPath = (location.pathname || '/') + (location.search || '');
      return __linoGlobToRegExp(pathPat, '').test(actualPath);
    }
    function __linoIncludePattern(pattern, href) {
      if (!pattern) return false;
      const p = pattern.trim();
      if (p === '*' || p === '<all_urls>') return true;
      if (p.startsWith('/')) {
        const last = p.lastIndexOf('/');
        if (last > 0) {
          const flags = p.slice(last + 1);
          if (/^[gimsuy]*$/.test(flags)) {
            try { return new RegExp(p.slice(1, last), flags).test(href); } catch (_) { return false; }
          }
        }
      }
      if (p.indexOf('://') !== -1 && __linoMatchPattern(p, href)) return true;
      return __linoGlobToRegExp(p, 'i').test(href);
    }
    function __linoMatchesFrame(cfg) {
      if (cfg.noFrames && window.top !== window.self) return false;
      const href = location.href;
      for (let i = 0; i < cfg.excludes.length; i++) {
        if (__linoIncludePattern(cfg.excludes[i], href)) return false;
      }
      if (cfg.matches.length === 0 && cfg.includes.length === 0) return false;
      for (let i = 0; i < cfg.matches.length; i++) {
        if (__linoMatchPattern(cfg.matches[i], href)) return true;
      }
      for (let i = 0; i < cfg.includes.length; i++) {
        if (__linoIncludePattern(cfg.includes[i], href)) return true;
      }
      return false;
    }
    """

    private static func serializeStorageJSON(_ snapshot: [String: UserscriptJSONValue]) -> String {
        guard !snapshot.isEmpty,
              let data = try? JSONEncoder().encode(snapshot),
              let str = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return str
    }

    private static func serializeGMInfoJSON(record: UserscriptRecord) -> String {
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let info: [String: Any] = [
            "scriptHandler": "Lino",
            "version": appVersion,
            "script": [
                "name": record.metadata.name,
                "namespace": record.metadata.namespace ?? "",
                "version": record.metadata.version,
                "description": record.metadata.description ?? "",
                "author": record.metadata.author ?? "",
                "matches": record.metadata.matches,
                "includes": record.metadata.includes,
                "excludes": record.metadata.excludes,
                "grant": record.metadata.grants,
                "run-at": record.metadata.runAt.rawValue
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: info, options: []),
              let str = String(data: data, encoding: .utf8)
        else {
            return "{\"scriptHandler\":\"Lino\",\"version\":\"1.0\",\"script\":{}}"
        }
        return str
    }

    private static func jsonStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
              let arr = String(data: data, encoding: .utf8),
              arr.count >= 2
        else {
            return "\"\""
        }
        return String(arr.dropFirst().dropLast())
    }
}
