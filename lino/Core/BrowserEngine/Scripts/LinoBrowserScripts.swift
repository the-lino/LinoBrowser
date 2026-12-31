import Foundation

enum LinoBrowserScripts {
    private static let cachedUserScripts: [BrowserUserScript] = [
        BrowserUserScript(
            name: "lino-bridge",
            source: bridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ),
        BrowserUserScript(
            name: "lino-navigation",
            source: navigationAndMediaScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
    ]

    static func userScripts() -> [BrowserUserScript] {
        cachedUserScripts
    }

    private static let bridgeScript = """
    (function () {
        if (window.__linoBridge && typeof window.__linoBridge.postMessage === 'function') {
            return;
        }

        try {
            Object.defineProperty(window, '__linoBridge', {
                enumerable: false,
                configurable: true,
                value: Object.freeze({
                    postMessage: function(name, payload) {
                        try {
                            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[name]) {
                                window.webkit.messageHandlers[name].postMessage(payload);
                                return true;
                            }
                        } catch (error) {}
                        return false;
                    }
                })
            });
        } catch (error) {}

        // Lightweight main-frame-only tracker for open WebSocket / EventSource connections so
        // Deep Freeze (`_suspendPage:`) never snipes live chat/AI/realtime tabs. Zero iframe tax.
        try {
            const proto = location.protocol;
            if (window !== window.top || (proto !== 'http:' && proto !== 'https:')) {
                return;
            }
            const host = (location.hostname || '').toLowerCase();
            const path = (location.pathname || '').toLowerCase();
            if (/(?:^|\\.)(?:challenges\\.cloudflare\\.com|hcaptcha\\.com|recaptcha\\.net|arkoselabs\\.com|funcaptcha\\.com|geetest\\.com|captcha-delivery\\.com|awswaf\\.com)$/.test(host)
                || (host === 'www.google.com' && path.indexOf('/recaptcha/') === 0)) {
                return;
            }
            const liveSockets = new Set();
            const liveSources = new Set();
            let lastActive = false;

            function syncActive() {
                let active = false;
                for (const ref of liveSockets) {
                    const ws = ref.deref();
                    if (!ws || ws.readyState >= 2) {
                        liveSockets.delete(ref);
                    } else {
                        active = true;
                    }
                }
                for (const ref of liveSources) {
                    const es = ref.deref();
                    if (!es || es.readyState === 2) {
                        liveSources.delete(ref);
                    } else {
                        active = true;
                    }
                }
                if (active !== lastActive) {
                    lastActive = active;
                    window.__linoBridge && window.__linoBridge.postMessage('networkActivity', { active: active });
                }
            }

            if (typeof window.WebSocket === 'function' && typeof WeakRef === 'function') {
                const OrigWS = window.WebSocket;
                const WSProxy = new Proxy(OrigWS, {
                    construct(target, args, newTarget) {
                        const ws = Reflect.construct(target, args, newTarget === WSProxy ? target : newTarget);
                        try {
                            const ref = new WeakRef(ws);
                            liveSockets.add(ref);
                            ws.addEventListener('close', function () {
                                liveSockets.delete(ref);
                                syncActive();
                            }, { once: true });
                            syncActive();
                        } catch (_) {}
                        return ws;
                    }
                });
                try {
                    Object.defineProperty(window, 'WebSocket', {
                        value: WSProxy,
                        writable: true,
                        enumerable: false,
                        configurable: true
                    });
                } catch (_) {}
            }

            if (typeof window.EventSource === 'function' && typeof WeakRef === 'function') {
                const OrigES = window.EventSource;
                const origESClose = OrigES.prototype && OrigES.prototype.close;
                if (typeof origESClose === 'function') {
                    try {
                        Object.defineProperty(OrigES.prototype, 'close', {
                            value: function () {
                                const ret = origESClose.apply(this, arguments);
                                try { syncActive(); } catch (_) {}
                                return ret;
                            },
                            writable: true,
                            enumerable: true,
                            configurable: true
                        });
                    } catch (_) {}
                }
                const ESProxy = new Proxy(OrigES, {
                    construct(target, args, newTarget) {
                        const es = Reflect.construct(target, args, newTarget === ESProxy ? target : newTarget);
                        try {
                            const ref = new WeakRef(es);
                            liveSources.add(ref);
                            es.addEventListener('error', function () {
                                if (es.readyState === 2) {
                                    liveSources.delete(ref);
                                    syncActive();
                                }
                            });
                            syncActive();
                        } catch (_) {}
                        return es;
                    }
                });
                try {
                    Object.defineProperty(window, 'EventSource', {
                        value: ESProxy,
                        writable: true,
                        enumerable: false,
                        configurable: true
                    });
                } catch (_) {}
            }

            window.addEventListener('pagehide', function () {
                liveSockets.clear();
                liveSources.clear();
                if (lastActive) {
                    lastActive = false;
                    window.__linoBridge && window.__linoBridge.postMessage('networkActivity', { active: false });
                }
            });

            // Reap GC'd WebSocket/EventSource WeakRefs when tab goes hidden so dropped sockets
            // that never fired `close` cannot pin `hasActiveRealtimeConnections` true forever.
            document.addEventListener('visibilitychange', function () {
                if (document.hidden && lastActive) {
                    try { syncActive(); } catch (_) {}
                }
            });
        } catch (error) {}
    })();
    """

    private static let navigationAndMediaScript = """
    (function () {
        let lastHref = location.href;
        let lastTitle = document.title;

        function post(name, payload) {
            try {
                window.__linoBridge && window.__linoBridge.postMessage(name, payload);
            } catch (error) {}
        }

        function extractFaviconHref() {
            try {
                const links = document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"], link[rel="apple-touch-icon-precomposed"]');
                let bestHref = null;
                let bestScore = -1;
                for (let i = 0; i < links.length; i++) {
                    const link = links[i];
                    observeIconLink(link);
                    const href = link.href;
                    if (!href || (!/^https?:/i.test(href) && !/^data:image\\//i.test(href))) continue;
                    const relTokens = (link.rel || '').toLowerCase().trim().split(/\\s+/);
                    if (relTokens.includes('mask-icon')) continue;
                    const isRegularIcon = relTokens.includes('icon');
                    const isAppleTouch = !isRegularIcon && (
                        relTokens.includes('apple-touch-icon') || relTokens.includes('apple-touch-icon-precomposed')
                    );
                    if (!isRegularIcon && !isAppleTouch) continue;

                    const typeAttr = (link.getAttribute('type') || '').toLowerCase();
                    let ext = '';
                    if (/^https?:/i.test(href)) {
                        const q = href.search(/[?#]/);
                        const clean = q >= 0 ? href.slice(0, q) : href;
                        const slash = clean.lastIndexOf('/');
                        const dot = clean.lastIndexOf('.');
                        if (dot > slash) ext = clean.slice(dot + 1).toLowerCase();
                    }
                    const isSVG = ext === 'svg' || typeAttr.includes('svg') || /^data:image\\/svg/i.test(href);

                    let score;
                    if (isSVG) {
                        score = isRegularIcon ? 10 : 5;
                    } else {
                        const tierBase = isRegularIcon ? 1000 : 500;
                        const sizes = link.getAttribute('sizes') || '';
                        const m = sizes.match(/(\\d+)x(\\d+)/i);
                        let quality;
                        if (m) {
                            const sz = parseInt(m[1], 10) || 0;
                            quality = sz >= 32 && sz <= 128 ? 200 + sz : (sz > 128 ? 150 - Math.min(sz - 128, 100) : sz);
                        } else if (ext === 'png' || ext === 'webp') {
                            quality = 70;
                        } else if (ext === 'ico' || ext === 'jpg' || ext === 'jpeg') {
                            quality = 60;
                        } else {
                            quality = 50;
                        }
                        score = tierBase + quality;
                    }
                    if (score > bestScore) {
                        bestScore = score;
                        bestHref = href;
                    }
                }
                return bestHref;
            } catch (_) {
                return null;
            }
        }

        const iconAttrObserver = new MutationObserver(scheduleFaviconRefresh);
        function observeIconLink(el) {
            if (!el || el.__linoIconObserved) return;
            el.__linoIconObserved = true;
            iconAttrObserver.observe(el, { attributes: true, attributeFilter: ['href', 'rel'] });
        }
        let cachedFaviconHref = extractFaviconHref();
        let faviconDirty = false;
        let faviconRefreshTimer = null;
        let lastDataFaviconSentAt = -3000;
        let notifyTimer = null;
        let pendingForce = false;
        let pendingNotifyDelay = 0;
        let pendingReplaceStateOnly = false;
        let hasSentInitialTitle = false;

        function acceptFaviconCandidate(found) {
            if (!found || found === cachedFaviconHref) return false;
            if (/^data:image\\//i.test(found)) {
                const now = performance.now();
                if (now - lastDataFaviconSentAt < 3000) {
                    faviconDirty = true;
                    if (faviconRefreshTimer === null) {
                        faviconRefreshTimer = setTimeout(refreshFaviconIfChanged, Math.ceil(3000 - (now - lastDataFaviconSentAt)));
                    }
                    return false;
                }
                lastDataFaviconSentAt = now;
            }
            if (faviconRefreshTimer !== null) {
                clearTimeout(faviconRefreshTimer);
                faviconRefreshTimer = null;
            }
            cachedFaviconHref = found;
            return true;
        }

        function refreshFaviconIfChanged() {
            faviconRefreshTimer = null;
            faviconDirty = false;
            if (acceptFaviconCandidate(extractFaviconHref())) {
                pendingReplaceStateOnly = false;
                notifyChange(true, 150);
            }
        }

        function scheduleFaviconRefresh() {
            faviconDirty = true;
            if (faviconRefreshTimer !== null) return;
            faviconRefreshTimer = setTimeout(refreshFaviconIfChanged, 300);
        }

        function flushNotify() {
            notifyTimer = null;
            pendingNotifyDelay = 0;
            const force = pendingForce;
            const replaceStateOnly = pendingReplaceStateOnly;
            pendingForce = false;
            pendingReplaceStateOnly = false;
            let faviconChanged = false;
            if (!replaceStateOnly && faviconDirty) {
                faviconDirty = false;
                faviconChanged = acceptFaviconCandidate(extractFaviconHref());
            }
            if (force || faviconChanged || location.href !== lastHref || document.title !== lastTitle) {
                lastHref = location.href;
                lastTitle = document.title;
                const payload = cachedFaviconHref
                    ? { href: lastHref, title: lastTitle, favicon: cachedFaviconHref }
                    : { href: lastHref, title: lastTitle };
                post('listener', payload);
            }
        }

        function notifyChange(force = false, delayMs = 50) {
            if (force) pendingForce = true;
            if (delayMs < 250) pendingReplaceStateOnly = false;
            if (notifyTimer !== null) {
                if (delayMs >= pendingNotifyDelay) return;
                clearTimeout(notifyTimer);
            }
            pendingNotifyDelay = delayMs;
            notifyTimer = setTimeout(flushNotify, delayMs);
        }

        const titleObserver = new MutationObserver(() => {
            const delay = hasSentInitialTitle ? 250 : 50;
            hasSentInitialTitle = true;
            notifyChange(false, delay);
        });
        function observeTitleElement(el) {
            titleObserver.observe(el, { childList: true });
        }
        const titleElement = document.querySelector('title');
        if (titleElement) {
            observeTitleElement(titleElement);
        }
        if (document.head) {
            let titleObserved = !!titleElement;
            const headObserver = new MutationObserver((mutations) => {
                let iconTouched = false;
                for (let i = 0; i < mutations.length; i++) {
                    const added = mutations[i].addedNodes;
                    for (let j = 0; j < added.length; j++) {
                        const node = added[j];
                        if (!node || node.nodeType !== 1) continue;
                        if (node.tagName === 'LINK') {
                            const rel = (node.getAttribute('rel') || '').toLowerCase();
                            if (rel.includes('icon')) {
                                observeIconLink(node);
                                iconTouched = true;
                            }
                        } else if (!titleObserved && node.tagName === 'TITLE') {
                            titleObserved = true;
                            observeTitleElement(node);
                            notifyChange();
                        }
                    }
                }
                if (iconTouched) scheduleFaviconRefresh();
            });
            headObserver.observe(document.head, { childList: true });
        }

        function clearScrollGuard() {
            if (window.__linoScrollGuard && typeof window.__linoScrollGuard.clear === 'function') {
                window.__linoScrollGuard.clear();
            }
        }

        window.addEventListener('popstate', () => { clearScrollGuard(); notifyChange(true); });
        window.addEventListener('hashchange', () => { clearScrollGuard(); notifyChange(true); });
        window.addEventListener('pageshow', (event) => {
            if (event && event.persisted) {
                faviconDirty = true;
                notifyChange(true);
            }
        });
        const origPushState = history.pushState;
        history.pushState = function() {
            const ret = origPushState.apply(this, arguments);
            clearScrollGuard();
            notifyChange(true);
            return ret;
        };
        // Zero JS scroll listeners: `BrowserPage` natively defers incoming `listener` messages while
        // `LinoWKWebView.isActivelyScrolling` is true, so Discourse/X/ChatGPT `history.replaceState`
        // scroll streams never attach a capture-phase JS scroll listener or fire JS callbacks per frame.
        const origReplaceState = history.replaceState;
        history.replaceState = function() {
            const ret = origReplaceState.apply(this, arguments);
            if (notifyTimer === null) pendingReplaceStateOnly = true;
            notifyChange(false, 350);
            return ret;
        };
        pendingForce = true;
        flushNotify();
    })();

    (function () {
        if (window.__linoMediaInstalled) {
            return;
        }
        try {
            Object.defineProperty(window, '__linoMediaInstalled', {
                value: true,
                enumerable: false,
                configurable: true
            });
        } catch (_) {}

        function post(payload) {
            try {
                window.__linoBridge && window.__linoBridge.postMessage('mediaEvent', JSON.stringify(payload));
            } catch (error) {}
        }

        const NEXT_SELECTOR = '.ytp-next-button, button[aria-label*="Next" i], button[title*="Next" i], [data-testid="control-button-skip-forward"]';
        const PREV_SELECTOR = '.ytp-prev-button, button[aria-label*="Previous" i], button[title*="Previous" i], [data-testid="control-button-skip-backward"]';

        function findNextButton() {
            return document.querySelector(NEXT_SELECTOR);
        }

        function findPrevButton() {
            return document.querySelector(PREV_SELECTOR);
        }

        let lastCapsKey = '';
        let capsTimer = null;
        function runCaps() {
            capsTimer = null;
            const hasNext = !!findNextButton();
            const hasPrevious = !!findPrevButton();
            const key = hasNext + ':' + hasPrevious;
            if (key === lastCapsKey) return;
            lastCapsKey = key;
            post({
                type: 'caps',
                hasNext: hasNext,
                hasPrevious: hasPrevious
            });
        }
        function caps() {
            if (capsTimer !== null) return;
            if (typeof window.requestIdleCallback === 'function') {
                capsTimer = window.requestIdleCallback(runCaps, { timeout: 1000 });
            } else {
                capsTimer = setTimeout(runCaps, 250);
            }
        }

        const isDecorativeVideo = (element) => {
            if (!element || element.tagName !== 'VIDEO') return false;
            if (element.videoWidth <= 0 || element.videoHeight <= 0) return true;
            if (element.videoWidth < 120 || element.videoHeight < 90) return true;

            const isMuted = element.muted || element.volume === 0;
            if (isMuted && !element.controls) {
                // Muted custom-player videos (e.g. X/Reddit/Instagram feed previews)
                // should not spawn PiP until the user unmutes them (handled by volumechange).
                return true;
            }

            // Avoid sync layout unless cheap muted/size checks were inconclusive.
            if (!(isMuted && !element.controls)) {
                const rect = element.getBoundingClientRect();
                if (rect.width < 80 || rect.height < 60) return true;
                const style = window.getComputedStyle ? window.getComputedStyle(element) : null;
                if (style && (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0)) {
                    return true;
                }
            }
            return false;
        };

        const isVideoElement = (element) =>
            !!element && element.tagName === 'VIDEO' && !isDecorativeVideo(element);

        const isEligibleMediaElement = (element) => {
            if (!element) return false;
            if (element.tagName === 'AUDIO') return !(element.muted || element.volume === 0);
            if (element.tagName === 'VIDEO') return !isDecorativeVideo(element);
            return false;
        };

        const stateFrom = (element, knownHasVideo) => {
            const hasVideo = knownHasVideo !== undefined ? knownHasVideo : isVideoElement(element);
            return {
                type: 'state',
                wasPlayed: element && element.__linoWasPlayed,
                state: element && !element.paused ? 'playing' : 'paused',
                volume: element ? (element.muted ? 0 : element.volume) : undefined,
                title: document.title,
                hasVideo: hasVideo,
                videoWidth: hasVideo ? element.videoWidth : undefined,
                videoHeight: hasVideo ? element.videoHeight : undefined
            };
        };

        const trackedMediaElements = new Set();
        let removalCheckTimer = null;

        function stopRemovalCheck() {
            if (removalCheckTimer !== null) {
                clearTimeout(removalCheckTimer);
                removalCheckTimer = null;
            }
        }

        function hasAnyPlayingTrackedMedia() {
            for (const el of trackedMediaElements) {
                if (el.isConnected && !el.paused) return true;
            }
            return false;
        }

        function scheduleRemovalCheck(allowWhenPaused = false) {
            if (removalCheckTimer !== null) return;
            if (!allowWhenPaused && !hasAnyPlayingTrackedMedia()) return;
            if (trackedMediaElements.size === 0) return;
            removalCheckTimer = setTimeout(checkRemovedMedia, 2000);
        }

        function pruneDisconnectedMedia() {
            let anyPlaying = false;
            let removedAny = false;
            for (const element of trackedMediaElements) {
                if (!element.isConnected) {
                    trackedMediaElements.delete(element);
                    removedAny = true;
                } else if (!element.paused) {
                    anyPlaying = true;
                }
            }
            if (removedAny && trackedMediaElements.size === 0) {
                post({ type: 'removed' });
            }
            return anyPlaying;
        }

        document.addEventListener('visibilitychange', () => {
            if (document.hidden && trackedMediaElements.size > 0) {
                pruneDisconnectedMedia();
            }
        });
        window.addEventListener('pagehide', () => {
            stopRemovalCheck();
            trackedMediaElements.clear();
        });

        function checkRemovedMedia() {
            removalCheckTimer = null;
            if (trackedMediaElements.size === 0) {
                return;
            }
            const anyPlaying = pruneDisconnectedMedia();
            if (anyPlaying) {
                scheduleRemovalCheck();
            }
        }

        function trackPlayedMedia(element) {
            if (!element) return;
            pruneDisconnectedMedia();
            trackedMediaElements.add(element);
            scheduleRemovalCheck();
        }

        function attach(element, skipImmediatePlayEmit = false) {
            if (!element || element.__linoAttached) return;
            element.__linoAttached = true;
            const update = (knownHasVideo) => post(stateFrom(element, knownHasVideo));
            element.addEventListener('play', () => {
                const isVideo = element.tagName === 'VIDEO';
                const eligible = isVideo ? !isDecorativeVideo(element) : isEligibleMediaElement(element);
                if (!eligible) return;
                element.__linoWasPlayed = true;
                trackPlayedMedia(element);
                update(isVideo);
                caps();
            });
            element.addEventListener('pause', () => {
                if (!element.__linoWasPlayed) return;
                update();
                const anyPlaying = pruneDisconnectedMedia();
                if (!anyPlaying) {
                    stopRemovalCheck();
                    // One-shot deferred sweep so virtualized feeds (e.g. X) that pause then detach <video> don't leak it.
                    if (trackedMediaElements.size > 0) scheduleRemovalCheck(true);
                }
            });
            element.addEventListener('ended', () => {
                if (!element.__linoWasPlayed) return;
                post({ type: 'ended' });
                const anyPlaying = pruneDisconnectedMedia();
                if (!anyPlaying) {
                    stopRemovalCheck();
                    if (trackedMediaElements.size > 0) scheduleRemovalCheck(true);
                }
            });
            element.addEventListener('loadedmetadata', () => {
                const isVideo = element.tagName === 'VIDEO';
                const eligiblePlaying = !element.paused && (isVideo ? !isDecorativeVideo(element) : isEligibleMediaElement(element));
                if (!element.__linoWasPlayed && !eligiblePlaying) return;
                if (eligiblePlaying) {
                    element.__linoWasPlayed = true;
                    trackPlayedMedia(element);
                }
                update(eligiblePlaying ? isVideo : undefined);
            });
            element.addEventListener('resize', () => {
                const isVideo = element.tagName === 'VIDEO';
                const eligiblePlaying = !element.paused && (isVideo ? !isDecorativeVideo(element) : isEligibleMediaElement(element));
                if (!element.__linoWasPlayed && !eligiblePlaying) return;
                if (eligiblePlaying) {
                    element.__linoWasPlayed = true;
                    trackPlayedMedia(element);
                }
                update(eligiblePlaying ? isVideo : undefined);
            });
            element.addEventListener('volumechange', () => {
                const isVideo = element.tagName === 'VIDEO';
                if (!element.__linoWasPlayed && !element.muted && element.volume > 0 && !element.paused && (isVideo ? !isDecorativeVideo(element) : isEligibleMediaElement(element))) {
                    element.__linoWasPlayed = true;
                    trackPlayedMedia(element);
                    update(isVideo);
                    caps();
                    return;
                }
                if (!element.__linoWasPlayed) return;
                post({ type: 'volume', volume: element.muted ? 0 : element.volume });
            });
            if (!skipImmediatePlayEmit && !element.paused && isEligibleMediaElement(element)) {
                element.__linoWasPlayed = true;
                trackPlayedMedia(element);
                update(element.tagName === 'VIDEO');
                caps();
            }
        }

        // Lazy event-capture discovery: zero DOM-wide MutationObserver cost on pages without media
        // and zero per-element listeners or forced layouts on muted autoplay feed preview videos.
        function onCapturedMediaEvent(event) {
            const target = event.target;
            if (!target || (target.tagName !== 'VIDEO' && target.tagName !== 'AUDIO')) return;
            if (target.__linoAttached) return;
            if (target.tagName === 'VIDEO' && (target.muted || target.volume === 0) && !target.controls) {
                return;
            }
            if (event.type === 'volumechange' && target.paused) {
                return;
            }
            // When triggered from capture-phase `play`, let the target-phase `play` listener emit once.
            attach(target, event.type === 'play');
        }

        document.addEventListener('play', onCapturedMediaEvent, true);
        document.addEventListener('volumechange', onCapturedMediaEvent, true);

        // One-time initial check via O(1) live tag collections (avoids full DOM selector walk on media-free pages
        // and skips paused or muted autoplay feed previews until the user plays or unmutes them).
        const initVideos = document.getElementsByTagName('video');
        const initAudios = document.getElementsByTagName('audio');
        if (initVideos.length > 0 || initAudios.length > 0) {
            let anyEligible = false;
            for (let i = 0; i < initVideos.length; i++) {
                const v = initVideos[i];
                if (!v.paused && !((v.muted || v.volume === 0) && !v.controls)) {
                    attach(v);
                    if (v.__linoWasPlayed) anyEligible = true;
                }
            }
            for (let i = 0; i < initAudios.length; i++) {
                const a = initAudios[i];
                if (!a.paused && !(a.muted || a.volume === 0)) {
                    attach(a);
                    if (a.__linoWasPlayed) anyEligible = true;
                }
            }
            if (anyEligible) caps();
        }

        const linoMediaAPI = {
            active: null,
            _pick() {
                const elements = Array.from(document.querySelectorAll('video, audio')).filter(isEligibleMediaElement);
                const playing = elements.find((element) => !element.paused);
                this.active = playing || elements[0] || null;
                return this.active;
            },
            play() {
                try { (this._pick() || {}).play(); return true; } catch (error) { return false; }
            },
            pause() {
                try {
                    document.querySelectorAll('video, audio').forEach((el) => {
                        if (!el.paused) el.pause();
                    });
                    return true;
                } catch (error) {
                    return false;
                }
            },
            toggle() {
                const element = this._pick();
                if (!element) return false;
                if (element.paused) {
                    element.play();
                } else {
                    element.pause();
                }
                return true;
            },
            setVolume(value) {
                const element = this._pick();
                if (!element) return false;
                element.muted = false;
                element.volume = Math.max(0, Math.min(1, value));
                post({ type: 'volume', volume: element.volume });
                return true;
            },
            deltaVolume(delta) {
                const element = this._pick();
                if (!element) return false;
                element.muted = false;
                element.volume = Math.max(0, Math.min(1, (element.volume || 0) + delta));
                post({ type: 'volume', volume: element.volume });
                return true;
            },
            next() {
                const element = findNextButton();
                if (!element) return false;
                element.click();
                caps();
                return true;
            },
            previous() {
                const element = findPrevButton();
                if (!element) return false;
                element.click();
                caps();
                return true;
            },
            title() {
                return document.title;
            },
            videoInfo() {
                const videos = Array.from(document.querySelectorAll('video'));
                const playing = videos.find((el) => !el.paused && isVideoElement(el));
                const video = playing || videos.find((el) => isVideoElement(el));
                if (!video) return null;
                const r = video.getBoundingClientRect();
                const vw = window.innerWidth;
                const vh = window.innerHeight;
                const left = Math.max(0, r.left);
                const top = Math.max(0, r.top);
                const right = Math.min(vw, r.right);
                const bottom = Math.min(vh, r.bottom);
                const visibleWidth = right - left;
                const visibleHeight = bottom - top;
                return {
                    hasRect: visibleWidth >= 20 && visibleHeight >= 20,
                    x: left,
                    y: top,
                    width: Math.max(0, visibleWidth),
                    height: Math.max(0, visibleHeight),
                    videoWidth: video.videoWidth,
                    videoHeight: video.videoHeight
                };
            },
            captureFrame(maxWidth = 360) {
                try {
                    const videos = Array.from(document.querySelectorAll('video'));
                    const playing = videos.find((el) => !el.paused && isVideoElement(el));
                    const video = playing || videos.find((el) => isVideoElement(el));
                    if (!video) return null;
                    const aspect = video.videoHeight / video.videoWidth;
                    const w = Math.min(maxWidth, video.videoWidth);
                    const h = Math.max(1, Math.round(w * aspect));
                    if (!this._pipCanvas) {
                        this._pipCanvas = document.createElement('canvas');
                    }
                    const canvas = this._pipCanvas;
                    if (canvas.width !== w || canvas.height !== h) {
                        canvas.width = w;
                        canvas.height = h;
                    }
                    const ctx = canvas.getContext('2d');
                    if (!ctx) return null;
                    ctx.drawImage(video, 0, 0, w, h);
                    return canvas.toDataURL('image/jpeg', 0.72);
                } catch (error) {
                    return null;
                }
            }
        };
        try {
            Object.defineProperty(window, '__linoMedia', {
                value: linoMediaAPI,
                enumerable: false,
                configurable: true
            });
        } catch (_) {}

    })();

    (function () {
        if (window.__linoScrollGuard && typeof window.__linoScrollGuard.capture === 'function') {
            return;
        }

        const SKIP_TAGS = new Set([
            'SCRIPT', 'STYLE', 'LINK', 'META', 'HEAD', 'TITLE', 'NOSCRIPT', 'TEMPLATE',
            'BR', 'HR', 'IMG', 'SVG', 'PATH', 'G', 'CIRCLE', 'RECT', 'LINE', 'POLYGON',
            'POLYLINE', 'ELLIPSE', 'USE', 'DEFS', 'SYMBOL', 'CLIPPATH', 'MASK', 'STOP',
            'LINEARGRADIENT', 'RADIALGRADIENT', 'SPAN', 'A', 'B', 'I', 'U', 'S', 'EM',
            'STRONG', 'SMALL', 'SUB', 'SUP', 'MARK', 'ABBR', 'TIME', 'CODE', 'KBD', 'VAR',
            'SAMP', 'LABEL', 'INPUT', 'BUTTON', 'OPTION', 'OPTGROUP', 'SOURCE', 'TRACK',
            'WBR', 'COL', 'COLGROUP', 'P', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'DT', 'DD',
            'LI', 'TD', 'TH', 'TR', 'THEAD', 'TBODY', 'TFOOT', 'VIDEO', 'AUDIO', 'CANVAS',
            'IFRAME', 'FIGURE', 'FIGCAPTION', 'BLOCKQUOTE', 'HEADER', 'FOOTER'
        ]);
        const MIN_OFFSET = 20;
        const MAX_CONTAINERS = 16;
        const MAX_NODES = 6000;
        const MAX_SCAN_MS = 6;
        const MAX_SHADOW_DEPTH = 8;

        let captured = null;
        let restoreToken = 0;
        let restoreStartedAt = 0;
        let raf1 = 0;
        let raf2 = 0;
        let timer1 = null;
        let timer2 = null;

        function cancelRestoreTimers() {
            restoreToken += 1;
            if (raf1) { cancelAnimationFrame(raf1); raf1 = 0; }
            if (raf2) { cancelAnimationFrame(raf2); raf2 = 0; }
            if (timer1 !== null) { clearTimeout(timer1); timer1 = null; }
            if (timer2 !== null) { clearTimeout(timer2); timer2 = null; }
        }

        function clear() {
            cancelRestoreTimers();
            captured = null;
            restoreStartedAt = 0;
        }

        function wrapRef(el) {
            return typeof WeakRef === 'function' ? new WeakRef(el) : el;
        }

        function unwrapRef(ref) {
            if (!ref) return null;
            return typeof ref.deref === 'function' ? ref.deref() : ref;
        }

        function collectScrolledContainers() {
            const root = document.scrollingElement || document.documentElement || document.body;
            const items = [];
            const seen = new Set();
            let visited = 0;
            const scanStart = performance.now();
            let timedOut = false;

            function record(el, isRoot) {
                if (!el || seen.has(el)) return;
                seen.add(el);
                const top = el.scrollTop;
                const left = el.scrollLeft;
                if (Math.abs(top) <= MIN_OFFSET && Math.abs(left) <= MIN_OFFSET) return;
                items.push({
                    ref: wrapRef(el),
                    top: top,
                    left: left,
                    isRoot: isRoot,
                    id: !isRoot && el.id ? String(el.id) : '',
                    testId: !isRoot && el.getAttribute ? (el.getAttribute('data-testid') || '') : ''
                });
            }

            if (root) {
                record(root, true);
            }

            // Re-check previously captured containers in O(k) before walking the DOM so deep SPAs
            // never lose known scroll containers even when the time/node cap triggers.
            if (captured && captured.href === location.href && captured.items) {
                for (let i = 0; i < captured.items.length; i++) {
                    const prev = unwrapRef(captured.items[i].ref);
                    if (prev && prev.isConnected) {
                        record(prev, !!captured.items[i].isRoot);
                    }
                }
            }

            function scanRoot(nodeRoot, depth) {
                if (!nodeRoot || depth > MAX_SHADOW_DEPTH || visited >= MAX_NODES || timedOut) return;
                const list = nodeRoot.getElementsByTagName
                    ? nodeRoot.getElementsByTagName('*')
                    : nodeRoot.querySelectorAll('*');
                for (let i = 0; i < list.length && visited < MAX_NODES; i++) {
                    if ((visited & 127) === 127 && (performance.now() - scanStart) >= MAX_SCAN_MS) {
                        timedOut = true;
                        break;
                    }
                    visited += 1;
                    const el = list[i];
                    if (el.shadowRoot) {
                        scanRoot(el.shadowRoot, depth + 1);
                        if (timedOut) break;
                    }
                    if (el === root || !el.firstChild || SKIP_TAGS.has(el.tagName)) continue;
                    record(el, false);
                }
            }

            scanRoot(document, 0);

            if (items.length > MAX_CONTAINERS) {
                items.sort((a, b) => {
                    if (a.isRoot !== b.isRoot) return a.isRoot ? -1 : 1;
                    return Math.max(Math.abs(b.top), Math.abs(b.left))
                        - Math.max(Math.abs(a.top), Math.abs(a.left));
                });
                items.length = MAX_CONTAINERS;
            }
            return items;
        }

        function capture() {
            try {
                if (!document.documentElement) return;
                const now = performance.now();
                const href = location.href;
                if (captured && captured.href === href && (now - captured.ts) < 400) {
                    return;
                }
                const hadPendingRestore = captured && captured.href === href && restoreStartedAt > 0 && (now - restoreStartedAt) < 350;
                const previousItems = hadPendingRestore ? captured.items : null;
                cancelRestoreTimers();
                const items = collectScrolledContainers();
                if (items.length > 0) {
                    captured = { href: href, ts: now, items: items };
                } else if (previousItems && previousItems.length > 0) {
                    // Rapid tab flip away before a collapsed container finished restoring: keep prior snapshot.
                    captured = { href: href, ts: now, items: previousItems };
                } else {
                    captured = null;
                }
            } catch (_) {}
        }

        function resolveElement(item) {
            let el = unwrapRef(item.ref);
            if (el && el.isConnected) return el;
            if (item.isRoot) {
                el = document.scrollingElement || document.documentElement || document.body;
                if (el && el.isConnected) return el;
            }
            if (item.id) {
                el = document.getElementById(item.id);
                if (el && el.isConnected) return el;
            }
            if (item.testId && typeof CSS !== 'undefined' && typeof CSS.escape === 'function') {
                el = document.querySelector('[data-testid="' + CSS.escape(item.testId) + '"]');
                if (el && el.isConnected) return el;
            }
            return null;
        }

        function applyOnce(force) {
            try {
                if (!captured || captured.href !== location.href) {
                    clear();
                    return;
                }
                if (!force && document.hidden) return;
                for (let i = 0; i < captured.items.length; i++) {
                    const item = captured.items[i];
                    const el = resolveElement(item);
                    if (!el) continue;
                    const wantY = Math.abs(item.top) > MIN_OFFSET;
                    const wantX = Math.abs(item.left) > MIN_OFFSET;
                    const collapsedY = wantY && Math.abs(el.scrollTop) <= 2 && (el.scrollHeight - el.clientHeight) > MIN_OFFSET;
                    const collapsedX = wantX && Math.abs(el.scrollLeft) <= 2 && (el.scrollWidth - el.clientWidth) > MIN_OFFSET;
                    if (!collapsedY && !collapsedX) continue;
                    const nextTop = collapsedY ? item.top : el.scrollTop;
                    const nextLeft = collapsedX ? item.left : el.scrollLeft;
                    try {
                        if (typeof el.scrollTo === 'function') {
                            el.scrollTo({ top: nextTop, left: nextLeft, behavior: 'instant' });
                        } else {
                            if (collapsedY) el.scrollTop = nextTop;
                            if (collapsedX) el.scrollLeft = nextLeft;
                        }
                    } catch (_) {
                        if (collapsedY) el.scrollTop = nextTop;
                        if (collapsedX) el.scrollLeft = nextLeft;
                    }
                }
            } catch (_) {}
        }

        function restore(force) {
            try {
                if (!captured || captured.items.length === 0) return;
                if (captured.href !== location.href) {
                    clear();
                    return;
                }
                if (!force && document.hidden) return;
                cancelRestoreTimers();
                const token = restoreToken;
                restoreStartedAt = performance.now();
                applyOnce(!!force);
                raf1 = requestAnimationFrame(() => {
                    raf1 = 0;
                    if (token !== restoreToken) return;
                    applyOnce(!!force);
                    raf2 = requestAnimationFrame(() => {
                        raf2 = 0;
                        if (token !== restoreToken) return;
                        applyOnce(!!force);
                    });
                });
                timer1 = setTimeout(() => {
                    timer1 = null;
                    if (token !== restoreToken) return;
                    applyOnce(!!force);
                }, 120);
                timer2 = setTimeout(() => {
                    timer2 = null;
                    if (token !== restoreToken) return;
                    applyOnce(!!force);
                    captured = null;
                    restoreStartedAt = 0;
                }, 280);
            } catch (_) {}
        }

        document.addEventListener('visibilitychange', () => {
            if (document.hidden) {
                capture();
            } else {
                restore(false);
            }
        });
        window.addEventListener('pagehide', clear);

        try {
            Object.defineProperty(window, '__linoScrollGuard', {
                value: Object.freeze({ capture: capture, restore: restore, clear: clear }),
                enumerable: false,
                configurable: true
            });
        } catch (_) {}

        // Guard against WebKit's O(N) full-document style invalidation when SPA frameworks
        // (e.g. Angular Material SharedStylesHost) repeatedly remove & re-insert transient
        // component <style> tags (such as tooltips with @keyframes) on large DOMs (>2500 nodes).
        // Never touches Node.prototype or Element.prototype (zero Speedometer/DOM-benchmark tax).
        (function () {
            try {
                const head = document.head;
                if (!head || typeof HTMLStyleElement === 'undefined') return;
                const origStyleRemove = HTMLStyleElement.prototype.remove;
                const origHeadRemoveChild = head.removeChild;
                const origHeadAppendChild = head.appendChild;
                const origHeadInsertBefore = head.insertBefore;
                const origHeadAppend = head.append;
                if (typeof origStyleRemove !== 'function'
                    || typeof origHeadRemoveChild !== 'function'
                    || typeof origHeadAppendChild !== 'function'
                    || typeof origHeadInsertBefore !== 'function') {
                    return;
                }

                const parked = new Map();
                const detachedPool = document.createDocumentFragment();
                const rejectedStyles = typeof WeakSet === 'function' ? new WeakSet() : null;
                const MAX_PARKED = 12;
                const MIN_DOM_NODES = 2500;
                const MAX_CSS_LEN = 16384;
                const MAX_RULES = 40;
                const MAX_CHECK_MS = 8;
                let domLargeEnough = false;
                let lastDomCountCheckAt = 0;

                function isDomLargeEnough() {
                    const now = performance.now();
                    if (domLargeEnough && lastDomCountCheckAt && (now - lastDomCountCheckAt) < 5000) {
                        return true;
                    }
                    lastDomCountCheckAt = now;
                    domLargeEnough = document.getElementsByTagName('*').length >= MIN_DOM_NODES;
                    return domLargeEnough;
                }

                // O(1) / fast-path check for top-level #id or .class requirements outside () / []
                // so unused scoped component rules skip full-DOM querySelector scans.
                function definitelyUnmatchedByFastToken(sel) {
                    let depth = 0;
                    let quote = '';
                    for (let i = 0; i < sel.length; i++) {
                        const ch = sel[i];
                        if (quote) {
                            if (ch === '\\\\') { i++; continue; }
                            if (ch === quote) quote = '';
                            continue;
                        }
                        if (ch === '"' || ch === "'") { quote = ch; continue; }
                        if (ch === '(' || ch === '[') { depth++; continue; }
                        if (ch === ')' || ch === ']') { depth = Math.max(0, depth - 1); continue; }
                        if (depth !== 0) continue;
                        if (ch === '#' || ch === '.') {
                            let j = i + 1;
                            while (j < sel.length && /[a-zA-Z0-9_-]/.test(sel[j])) j++;
                            if (j > i + 1 && (j === sel.length || (sel[j] !== '\\\\' && sel.charCodeAt(j) < 128))) {
                                const token = sel.slice(i + 1, j);
                                if (ch === '#') {
                                    if (document.getElementById(token) === null) return true;
                                } else {
                                    if (document.getElementsByClassName(token).length === 0) return true;
                                }
                            }
                            i = j - 1;
                        }
                    }
                    return false;
                }

                function splitTopLevelSelectors(raw) {
                    const parts = [];
                    let depth = 0;
                    let quote = '';
                    let start = 0;
                    for (let i = 0; i < raw.length; i++) {
                        const ch = raw[i];
                        if (quote) {
                            if (ch === '\\\\') { i++; continue; }
                            if (ch === quote) quote = '';
                            continue;
                        }
                        if (ch === '"' || ch === "'") { quote = ch; continue; }
                        if (ch === '(' || ch === '[') depth++;
                        else if (ch === ')' || ch === ']') depth = Math.max(0, depth - 1);
                        else if (ch === ',' && depth === 0) {
                            parts.push(raw.slice(start, i));
                            start = i + 1;
                        }
                    }
                    parts.push(raw.slice(start));
                    return parts;
                }

                function stripPseudoForMatch(sel) {
                    return sel
                        .replace(/::[a-zA-Z0-9_-]+(?:\\([^)]*\\))?/g, '')
                        .replace(/:(?:before|after|first-line|first-letter|hover|active|focus|focus-visible|focus-within|visited|target|checked)\\b/g, '')
                        .trim();
                }

                function hasScopedRightmostSubject(sel) {
                    let depth = 0;
                    let quote = '';
                    let lastSep = -1;
                    for (let i = 0; i < sel.length; i++) {
                        const ch = sel[i];
                        if (quote) {
                            if (ch === '\\\\') { i++; continue; }
                            if (ch === quote) quote = '';
                            continue;
                        }
                        if (ch === '"' || ch === "'") { quote = ch; continue; }
                        if (ch === '(' || ch === '[') depth++;
                        else if (ch === ')' || ch === ']') depth = Math.max(0, depth - 1);
                        else if (depth === 0 && (ch === ' ' || ch === '>' || ch === '+' || ch === '~')) {
                            lastSep = i;
                        }
                    }
                    const right = sel.slice(lastSep + 1);
                    return right.includes('.')
                        || right.includes('[')
                        || right.includes('#')
                        || /^[a-z][a-z0-9]*-[a-z0-9-]+$/i.test(right);
                }

                function canParkStyle(el, deadline) {
                    if (!el || el.nodeType !== 1 || el.tagName !== 'STYLE') return false;
                    if (el.parentNode !== head) return false;
                    if (el.id || el.disabled || el.hasAttribute('data-vite-dev-id')) return false;
                    const media = (el.media || '').trim().toLowerCase();
                    if (media && media !== 'all' && media !== 'screen') return false;
                    const css = el.textContent || '';
                    if (!css || css.length > MAX_CSS_LEN) return false;
                    if (!isDomLargeEnough()) return false;
                    const sheet = el.sheet;
                    if (!sheet) return false;
                    let rules;
                    try {
                        rules = sheet.cssRules;
                    } catch (_) {
                        return false;
                    }
                    if (!rules || rules.length === 0 || rules.length > MAX_RULES) return false;

                    const checkDeadline = deadline || (performance.now() + MAX_CHECK_MS);
                    let styleRuleCount = 0;
                    function checkRules(list) {
                        for (let i = 0; i < list.length; i++) {
                            if (performance.now() > checkDeadline) return false;
                            const r = list[i];
                            const t = r.type;
                            if (t === 1) {
                                styleRuleCount++;
                                const rawSel = r.selectorText || '';
                                if (!rawSel) return false;
                                const parts = splitTopLevelSelectors(rawSel);
                                for (let j = 0; j < parts.length; j++) {
                                    if (performance.now() > checkDeadline) return false;
                                    const cleaned = stripPseudoForMatch(parts[j]);
                                    if (!cleaned || !hasScopedRightmostSubject(cleaned)) return false;
                                    if (definitelyUnmatchedByFastToken(cleaned)) continue;
                                    try {
                                        if (document.querySelector(cleaned) !== null) return false;
                                    } catch (_) {
                                        return false;
                                    }
                                }
                            } else if (t === 7 || t === 2) {
                                continue;
                            } else if ((t === 4 || t === 12 || (typeof CSSContainerRule !== 'undefined' && r instanceof CSSContainerRule)) && r.cssRules) {
                                if (!checkRules(r.cssRules)) return false;
                            } else {
                                return false;
                            }
                        }
                        return true;
                    }
                    return checkRules(rules) && styleRuleCount > 0;
                }

                function tryPark(el) {
                    if (rejectedStyles && rejectedStyles.has(el)) return false;
                    const deadline = performance.now() + MAX_CHECK_MS;
                    if (!canParkStyle(el, deadline)) {
                        if (rejectedStyles && el && el.nodeType === 1) rejectedStyles.add(el);
                        return false;
                    }
                    const css = el.textContent;
                    const existing = parked.get(css);
                    if (existing && existing.parentNode === head && existing.textContent === css) {
                        if (existing === el) {
                            parked.delete(css);
                            parked.set(css, el);
                            return true;
                        }
                        // Another identical <style> is already parked; allow this duplicate to be removed.
                        return false;
                    }
                    if (existing) parked.delete(css);
                    if (parked.size >= MAX_PARKED) {
                        let evicted = false;
                        const evictDeadline = performance.now() + MAX_CHECK_MS;
                        for (const [oldKey, oldEl] of parked) {
                            if (!oldEl || oldEl.parentNode !== head || oldEl.textContent !== oldKey) {
                                parked.delete(oldKey);
                                evicted = true;
                                break;
                            }
                            if (performance.now() > evictDeadline) break;
                            if (canParkStyle(oldEl, evictDeadline)) {
                                parked.delete(oldKey);
                                origHeadRemoveChild.call(head, oldEl);
                                evicted = true;
                                break;
                            }
                        }
                        if (!evicted) return false;
                    }
                    parked.set(css, el);
                    installInsertHooksIfNeeded();
                    return true;
                }

                let insertHooksInstalled = false;
                function installInsertHooksIfNeeded() {
                    if (insertHooksInstalled) return;
                    insertHooksInstalled = true;
                    head.appendChild = function (child) {
                        if (parked.size > 0 && tryReuseParked(child)) return child;
                        return origHeadAppendChild.call(this, child);
                    };
                    head.insertBefore = function (child, ref) {
                        if (parked.size > 0 && tryReuseParked(child)) return child;
                        return origHeadInsertBefore.call(this, child, ref);
                    };
                    if (typeof origHeadAppend === 'function') {
                        head.append = function (...nodes) {
                            if (parked.size === 0) return origHeadAppend.apply(this, nodes);
                            const forward = [];
                            for (let i = 0; i < nodes.length; i++) {
                                if (!tryReuseParked(nodes[i])) forward.push(nodes[i]);
                            }
                            if (forward.length > 0) return origHeadAppend.apply(this, forward);
                        };
                    }
                }

                function tryReuseParked(child) {
                    if (!child || child.nodeType !== 1 || child.tagName !== 'STYLE') return false;
                    if (child.id || child.disabled || child.hasAttribute('data-vite-dev-id')) return false;
                    const css = child.textContent;
                    if (!css) return false;
                    const existing = parked.get(css);
                    if (existing && existing.parentNode === head && existing.textContent === css) {
                        parked.delete(css);
                        parked.set(css, existing);
                        if (child === existing) {
                            return true;
                        }
                        if (detachedPool.childNodes.length >= MAX_PARKED && detachedPool.firstChild) {
                            detachedPool.removeChild(detachedPool.firstChild);
                        }
                        // Keep a benign detached parentNode so legacy `el.parentNode.removeChild(el)` never throws.
                        detachedPool.appendChild(child);
                        return true;
                    }
                    if (existing) parked.delete(css);
                    return false;
                }

                HTMLStyleElement.prototype.remove = function () {
                    if (tryPark(this)) return;
                    return origStyleRemove.call(this);
                };
                head.removeChild = function (child) {
                    if (tryPark(child)) return child;
                    return origHeadRemoveChild.call(this, child);
                };
            } catch (_) {}
        })();
    })();
    """

    /// On-demand fallback header/body color probe evaluated only when WebKit's native
    /// `webView.themeColor` (`<meta name="theme-color">`) is nil, keeping ~3 KB off every page load.
    static let themeColorFallbackScript = """
    (function () {
        try {
            let colorCanvas = null;
            let colorCtx = null;
            function parseColor(raw) {
                if (!raw || raw === 'transparent') return null;
                if (raw.charCodeAt(0) === 35) {
                    const hex = raw.slice(1);
                    if (hex.length === 3 || hex.length === 4) {
                        const r = parseInt(hex[0] + hex[0], 16);
                        const g = parseInt(hex[1] + hex[1], 16);
                        const b = parseInt(hex[2] + hex[2], 16);
                        const a = hex.length === 4 ? parseInt(hex[3] + hex[3], 16) : 255;
                        if (!isNaN(r) && !isNaN(g) && !isNaN(b) && a >= 25) return { r, g, b };
                    } else if (hex.length === 6 || hex.length === 8) {
                        const r = parseInt(hex.slice(0, 2), 16);
                        const g = parseInt(hex.slice(2, 4), 16);
                        const b = parseInt(hex.slice(4, 6), 16);
                        const a = hex.length === 8 ? parseInt(hex.slice(6, 8), 16) : 255;
                        if (!isNaN(r) && !isNaN(g) && !isNaN(b) && a >= 25) return { r, g, b };
                    }
                }
                const m = raw.match(/^rgba?\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)(?:\\s*,\\s*([0-9.]+))?\\s*\\)$/i);
                if (m) {
                    const a = m[4] !== undefined ? parseFloat(m[4]) : 1;
                    if (isNaN(a) || a < 0.1) return null;
                    return { r: parseInt(m[1], 10), g: parseInt(m[2], 10), b: parseInt(m[3], 10) };
                }
                if (!colorCanvas) {
                    colorCanvas = document.createElement('canvas');
                    colorCanvas.width = 1;
                    colorCanvas.height = 1;
                    colorCtx = colorCanvas.getContext('2d', { willReadFrequently: true });
                }
                const ctx = colorCtx;
                if (!ctx) return null;
                ctx.clearRect(0, 0, 1, 1);
                ctx.fillStyle = 'rgba(0,0,0,0)';
                ctx.fillStyle = raw;
                ctx.fillRect(0, 0, 1, 1);
                const d = ctx.getImageData(0, 0, 1, 1).data;
                if (d[3] < 25) return null;
                return { r: d[0], g: d[1], b: d[2] };
            }

            let found = null;
            const header = document.querySelector('header');
            if (header) {
                const rect = header.getBoundingClientRect();
                if (rect.height > 0 && rect.top <= 40) {
                    found = parseColor(getComputedStyle(header).backgroundColor);
                }
            }
            if (!found && document.elementFromPoint && window.innerWidth > 0) {
                let node = document.elementFromPoint(Math.floor(window.innerWidth / 2), 8);
                let depth = 0;
                while (node && node.nodeType === 1 && depth < 6) {
                    found = parseColor(getComputedStyle(node).backgroundColor);
                    if (found) break;
                    node = node.parentElement;
                    depth++;
                }
            }
            if (!found && document.body) {
                found = parseColor(getComputedStyle(document.body).backgroundColor);
            }
            if (!found && document.documentElement) {
                found = parseColor(getComputedStyle(document.documentElement).backgroundColor);
            }
            if (found && window.__linoBridge && typeof window.__linoBridge.postMessage === 'function') {
                window.__linoBridge.postMessage('themeColor', found);
            }
        } catch (_) {}
    })();
    """
}
