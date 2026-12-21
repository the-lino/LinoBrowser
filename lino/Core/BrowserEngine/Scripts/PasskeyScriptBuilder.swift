import Foundation
import WebKit

/// Builds Lino's ultra-lean WebAuthn / Passkey page-world JS shim.
///
/// Design & performance invariants (`.agents/rules/webkit-content-perf.md`):
/// - Runs at `atDocumentStart` in all `http(s):` frames (including cross-origin iframes).
/// - Early-returns immediately on non-`http(s):` documents (`about:`, `data:`, `blob:`, etc.).
/// - Zero DOM observers, zero timers, zero `CSSStyleDeclaration` patches.
/// - Never mutates caller `options` objects; recursively encodes binary fields to Base64URL.
/// - Implements spec-compliant `PublicKeyCredential` responses including `toJSON()`,
///   `getTransports()`, `getAuthenticatorData()`, `getPublicKey()`, `getPublicKeyAlgorithm()`,
///   `getClientExtensionResults()`, `getClientCapabilities()`, and `AbortSignal` cancellation.
enum PasskeyScriptBuilder {
    static let messageHandlerName = "linoPasskey"

    static func userScript(platformAvailable: Bool) -> WKUserScript {
        WKUserScript(
            source: buildScriptSource(platformAvailable: platformAvailable),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        )
    }

    static func buildScriptSource(platformAvailable: Bool) -> String {
        let platformLiteral = platformAvailable ? "true" : "false"
        return """
        (() => {
          'use strict';
          const proto = location && location.protocol;
          if (proto !== 'https:' && proto !== 'http:') return;
          try {
            const __h = (location.hostname || '').toLowerCase();
            const __p = (location.pathname || '').toLowerCase();
            if (/(?:^|\\.)(?:challenges\\.cloudflare\\.com|hcaptcha\\.com|recaptcha\\.net|arkoselabs\\.com|funcaptcha\\.com|geetest\\.com|captcha-delivery\\.com|awswaf\\.com)$/.test(__h)
                || (__h === 'www.google.com' && __p.indexOf('/recaptcha/') === 0)) {
              return;
            }
          } catch (_) {}
          const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageHandlerName);
          if (!handler || typeof handler.postMessage !== 'function') return;

          const creds = navigator.credentials;
          if (!creds) return;
          const credsProto = Object.getPrototypeOf(creds) || creds;
          const origCreate = typeof credsProto.create === 'function' ? credsProto.create : (typeof creds.create === 'function' ? creds.create : null);
          const origGet = typeof credsProto.get === 'function' ? credsProto.get : (typeof creds.get === 'function' ? creds.get : null);
          const platformAvailable = \(platformLiteral);
          let reqSeq = 0;

          // Patch prototypes with native-looking toString and zero window.__* markers so anti-bot checks stay clean.
          const nativeSources = new WeakMap();
          const fnProto = Function.prototype;
          const prevToString = fnProto.toString;
          const wrapFn = (orig, fallbackName, impl) => {
            const name = (orig && orig.name) || fallbackName;
            const fn = ({ [name]() { return impl.apply(this, arguments); } })[name];
            if (orig && typeof orig.length === 'number') {
              try { Object.defineProperty(fn, 'length', { value: orig.length, configurable: true }); } catch (_) {}
            }
            try { Object.setPrototypeOf(fn, fnProto); } catch (_) {}
            try {
              const src = typeof orig === 'function'
                ? prevToString.call(orig)
                : ('function ' + name + '() {\\n    [native code]\\n}');
              nativeSources.set(fn, src);
            } catch (_) {}
            return fn;
          };
          const passkeyToString = ({ toString() {
            const src = nativeSources.get(this);
            if (src !== undefined) return src;
            return prevToString.call(this);
          } }).toString;
          try {
            nativeSources.set(passkeyToString, prevToString.call(prevToString));
            Object.setPrototypeOf(passkeyToString, fnProto);
            Object.defineProperty(fnProto, 'toString', {
              value: passkeyToString,
              writable: true,
              enumerable: false,
              configurable: true
            });
          } catch (_) {}
          const defineMethod = (target, prop, orig, impl) => {
            const d = Object.getOwnPropertyDescriptor(target, prop);
            try {
              Object.defineProperty(target, prop, {
                value: wrapFn(orig, prop, impl),
                writable: d ? d.writable : true,
                enumerable: d ? d.enumerable : true,
                configurable: true
              });
            } catch (_) {}
          };

          function toBytes(input) {
            if (!input) return null;
            if (input instanceof ArrayBuffer) return new Uint8Array(input);
            if (ArrayBuffer.isView(input)) return new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
            return null;
          }

          function toB64Url(input) {
            const bytes = toBytes(input);
            if (!bytes) return '';
            let bin = '';
            for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
            return btoa(bin).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/g, '');
          }

          function fromB64Url(str) {
            if (!str || typeof str !== 'string') return new ArrayBuffer(0);
            let b64 = str.replace(/-/g, '+').replace(/_/g, '/');
            const pad = b64.length % 4;
            if (pad) b64 += '='.repeat(4 - pad);
            const bin = atob(b64);
            const out = new Uint8Array(bin.length);
            for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
            return out.buffer;
          }

          function domErr(name, message) {
            try { return new DOMException(message || name, name || 'NotAllowedError'); }
            catch (_) { const e = new Error(message || name); e.name = name || 'NotAllowedError'; return e; }
          }

          function extractCredIds(list) {
            if (!Array.isArray(list)) return [];
            const out = [];
            for (let i = 0; i < list.length; i++) {
              const item = list[i];
              if (item && item.id) {
                const encoded = toB64Url(item.id);
                if (encoded) out.push(encoded);
              }
            }
            return out;
          }

          function buildAttestationCredential(res, requestedCredProps) {
            const rawId = fromB64Url(res.rawId || res.id);
            const clientDataJSON = fromB64Url(res.clientDataJSON);
            const attestationObject = fromB64Url(res.attestationObject);
            const authenticatorData = res.authenticatorData ? fromB64Url(res.authenticatorData) : null;
            const publicKey = res.publicKey ? fromB64Url(res.publicKey) : null;
            const publicKeyAlgorithm = typeof res.publicKeyAlgorithm === 'number' ? res.publicKeyAlgorithm : -7;
            const transports = Array.isArray(res.transports) ? res.transports.slice() : ['internal'];
            const attachment = res.authenticatorAttachment || 'platform';
            const id = res.id || toB64Url(rawId);
            const extResults = requestedCredProps ? { credProps: { rk: true } } : {};

            const response = {
              clientDataJSON,
              attestationObject,
              getTransports() { return transports.slice(); },
              getAuthenticatorData() { return authenticatorData; },
              getPublicKey() { return publicKey; },
              getPublicKeyAlgorithm() { return publicKeyAlgorithm; }
            };
            if (typeof AuthenticatorAttestationResponse === 'function') {
              try { Object.setPrototypeOf(response, AuthenticatorAttestationResponse.prototype); } catch (_) {}
            }

            const cred = {
              id,
              rawId,
              type: 'public-key',
              authenticatorAttachment: attachment,
              response,
              getClientExtensionResults() { return requestedCredProps ? { credProps: { rk: true } } : {}; },
              toJSON() {
                const respJson = {
                  clientDataJSON: res.clientDataJSON,
                  attestationObject: res.attestationObject,
                  transports: transports.slice()
                };
                if (res.authenticatorData) respJson.authenticatorData = res.authenticatorData;
                if (res.publicKey) respJson.publicKey = res.publicKey;
                respJson.publicKeyAlgorithm = publicKeyAlgorithm;
                return {
                  id,
                  rawId: res.rawId || id,
                  type: 'public-key',
                  authenticatorAttachment: attachment,
                  response: respJson,
                  clientExtensionResults: extResults
                };
              }
            };
            if (typeof PublicKeyCredential === 'function') {
              try { Object.setPrototypeOf(cred, PublicKeyCredential.prototype); } catch (_) {}
            }
            return cred;
          }

          function buildAssertionCredential(res) {
            const rawId = fromB64Url(res.rawId || res.id);
            const clientDataJSON = fromB64Url(res.clientDataJSON);
            const authenticatorData = fromB64Url(res.authenticatorData);
            const signature = fromB64Url(res.signature);
            const userHandle = res.userHandle ? fromB64Url(res.userHandle) : null;
            const attachment = res.authenticatorAttachment || 'platform';
            const id = res.id || toB64Url(rawId);

            const response = {
              clientDataJSON,
              authenticatorData,
              signature,
              userHandle
            };
            if (typeof AuthenticatorAssertionResponse === 'function') {
              try { Object.setPrototypeOf(response, AuthenticatorAssertionResponse.prototype); } catch (_) {}
            }

            const cred = {
              id,
              rawId,
              type: 'public-key',
              authenticatorAttachment: attachment,
              response,
              getClientExtensionResults() { return {}; },
              toJSON() {
                const respJson = {
                  clientDataJSON: res.clientDataJSON,
                  authenticatorData: res.authenticatorData,
                  signature: res.signature
                };
                if (res.userHandle) respJson.userHandle = res.userHandle;
                return {
                  id,
                  rawId: res.rawId || id,
                  type: 'public-key',
                  authenticatorAttachment: attachment,
                  response: respJson,
                  clientExtensionResults: {}
                };
              }
            };
            if (typeof PublicKeyCredential === 'function') {
              try { Object.setPrototypeOf(cred, PublicKeyCredential.prototype); } catch (_) {}
            }
            return cred;
          }

          function postWithAbort(payload, signal) {
            if (signal && signal.aborted) {
              return Promise.reject(domErr('AbortError', 'The operation was aborted.'));
            }
            const requestId = 'pk_' + (++reqSeq) + '_' + Date.now();
            payload.requestId = requestId;

            let onAbort = null;
            let settled = false;
            return new Promise((resolve, reject) => {
              if (signal && typeof signal.addEventListener === 'function') {
                onAbort = () => {
                  if (settled) return;
                  settled = true;
                  try { handler.postMessage({ action: 'cancel', requestId }); } catch (_) {}
                  reject(domErr('AbortError', 'The operation was aborted.'));
                };
                signal.addEventListener('abort', onAbort, { once: true });
              }

              Promise.resolve(handler.postMessage(payload)).then((reply) => {
                if (settled) return;
                settled = true;
                if (signal && onAbort) signal.removeEventListener('abort', onAbort);
                if (!reply || typeof reply !== 'object') {
                  reject(domErr('NotAllowedError', 'Empty passkey response.'));
                  return;
                }
                if (reply.error) {
                  reject(domErr(reply.error, reply.message || reply.error));
                  return;
                }
                resolve(reply);
              }).catch((err) => {
                if (settled) return;
                settled = true;
                if (signal && onAbort) signal.removeEventListener('abort', onAbort);
                reject(domErr('NotAllowedError', err && err.message ? err.message : 'Passkey bridge failed.'));
              });
            });
          }

          defineMethod(credsProto, 'create', origCreate, function(options) {
            if (!options || !options.publicKey) {
              return origCreate ? origCreate.apply(this, arguments) : Promise.reject(domErr('NotSupportedError', 'Unsupported credential request.'));
            }
            const pk = options.publicKey;
            const rp = pk.rp || {};
            const user = pk.user || {};
            const sel = pk.authenticatorSelection || {};
            const algs = Array.isArray(pk.pubKeyCredParams)
              ? pk.pubKeyCredParams.map((p) => p && typeof p.alg === 'number' ? p.alg : null).filter((a) => a !== null)
              : [];

            const payload = {
              action: 'create',
              rpId: typeof rp.id === 'string' ? rp.id : '',
              rpName: typeof rp.name === 'string' ? rp.name : '',
              challenge: toB64Url(pk.challenge),
              userId: toB64Url(user.id),
              userName: typeof user.name === 'string' ? user.name : '',
              userDisplayName: typeof user.displayName === 'string' ? user.displayName : '',
              pubKeyCredParams: algs,
              excludeCredentialIds: extractCredIds(pk.excludeCredentials),
              authenticatorAttachment: typeof sel.authenticatorAttachment === 'string' ? sel.authenticatorAttachment : '',
              residentKey: typeof sel.residentKey === 'string' ? sel.residentKey : (sel.requireResidentKey ? 'required' : 'preferred'),
              userVerification: typeof sel.userVerification === 'string' ? sel.userVerification : 'preferred',
              attestation: typeof pk.attestation === 'string' ? pk.attestation : 'none',
              timeout: typeof pk.timeout === 'number' ? pk.timeout : 120000
            };

            const requestedCredProps = !!(pk.extensions && pk.extensions.credProps);
            return postWithAbort(payload, options.signal).then((res) => buildAttestationCredential(res, requestedCredProps));
          });

          defineMethod(credsProto, 'get', origGet, function(options) {
            if (!options || !options.publicKey) {
              return origGet ? origGet.apply(this, arguments) : Promise.reject(domErr('NotSupportedError', 'Unsupported credential request.'));
            }
            if (options.mediation === 'conditional') {
              return Promise.reject(domErr('NotSupportedError', 'Conditional mediation is not supported.'));
            }
            const pk = options.publicKey;
            const payload = {
              action: 'get',
              rpId: typeof pk.rpId === 'string' ? pk.rpId : '',
              challenge: toB64Url(pk.challenge),
              allowCredentialIds: extractCredIds(pk.allowCredentials),
              userVerification: typeof pk.userVerification === 'string' ? pk.userVerification : 'preferred',
              timeout: typeof pk.timeout === 'number' ? pk.timeout : 120000
            };

            return postWithAbort(payload, options.signal).then(buildAssertionCredential);
          });

          if (typeof PublicKeyCredential === 'function') {
            defineMethod(
              PublicKeyCredential,
              'isUserVerifyingPlatformAuthenticatorAvailable',
              PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable,
              function() { return Promise.resolve(platformAvailable); }
            );
            defineMethod(
              PublicKeyCredential,
              'isConditionalMediationAvailable',
              PublicKeyCredential.isConditionalMediationAvailable,
              function() { return Promise.resolve(false); }
            );
            defineMethod(
              PublicKeyCredential,
              'getClientCapabilities',
              PublicKeyCredential.getClientCapabilities,
              function() {
                return Promise.resolve({
                  conditionalCreate: false,
                  conditionalGet: false,
                  hybridTransport: true,
                  passkeyPlatformAuthenticator: platformAvailable,
                  userVerifyingPlatformAuthenticator: platformAvailable,
                  relatedOrigins: false,
                  signalAllAcceptedCredentials: false,
                  signalCurrentUserDetails: false,
                  signalUnknownCredential: false
                });
              }
            );
          }
        })();
        """
    }
}
