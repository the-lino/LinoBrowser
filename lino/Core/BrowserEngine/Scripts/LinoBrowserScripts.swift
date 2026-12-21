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
                        try {
                            const pathname = new URL(href).pathname.toLowerCase();
                            const dot = pathname.lastIndexOf('.');
                            if (dot >= 0) ext = pathname.slice(dot + 1);
                        } catch (_) {}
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

        let cachedFaviconHref = extractFaviconHref();
        let notifyTimer = null;
        let pendingForce = false;
        let pendingNotifyDelay = 0;
        let pendingReplaceStateOnly = false;
        let scrollingUntil = 0;

        function refreshFaviconIfChanged() {
            const found = extractFaviconHref();
            if (found && found !== cachedFaviconHref) {
                cachedFaviconHref = found;
                pendingReplaceStateOnly = false;
                notifyChange(true);
            }
        }

        function flushNotify() {
            notifyTimer = null;
            pendingNotifyDelay = 0;
            // Defer replaceState-only URL ticks (e.g. Discourse post-number / ChatGPT scroll updates)
            // until active scrolling pauses so we never trigger DOM queries or SwiftData churn mid-scroll.
            if (pendingReplaceStateOnly && scrollingUntil && performance.now() < scrollingUntil) {
                const waitMs = Math.max(120, Math.ceil(scrollingUntil - performance.now()) + 80);
                pendingNotifyDelay = waitMs;
                notifyTimer = setTimeout(flushNotify, waitMs);
                return;
            }
            const force = pendingForce;
            const replaceStateOnly = pendingReplaceStateOnly;
            pendingForce = false;
            pendingReplaceStateOnly = false;
            let faviconChanged = false;
            if (!replaceStateOnly) {
                const foundFavicon = extractFaviconHref();
                faviconChanged = !!(foundFavicon && foundFavicon !== cachedFaviconHref);
                if (faviconChanged) {
                    cachedFaviconHref = foundFavicon;
                }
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

        const iconAttrObserver = new MutationObserver(refreshFaviconIfChanged);
        function observeIconLink(el) {
            if (!el || el.__linoIconObserved) return;
            el.__linoIconObserved = true;
            iconAttrObserver.observe(el, { attributes: true, attributeFilter: ['href', 'rel'] });
        }
        document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"], link[rel="apple-touch-icon-precomposed"]').forEach(observeIconLink);

        const titleObserver = new MutationObserver(() => notifyChange());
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
                if (iconTouched) refreshFaviconIfChanged();
            });
            headObserver.observe(document.head, { childList: true });
        }

        window.addEventListener('popstate', () => notifyChange(true));
        window.addEventListener('hashchange', () => notifyChange(true));
        window.addEventListener('pageshow', (event) => {
            if (event && event.persisted) notifyChange(true);
        });
        const origPushState = history.pushState;
        history.pushState = function() {
            const ret = origPushState.apply(this, arguments);
            notifyChange(true);
            return ret;
        };
        const origReplaceState = history.replaceState;
        history.replaceState = function() {
            const ret = origReplaceState.apply(this, arguments);
            if (notifyTimer === null) pendingReplaceStateOnly = true;
            notifyChange(true, 250);
            return ret;
        };
        pendingForce = true;
        flushNotify();

        let lastHoveredHref = '';
        let pendingHoveredHref = '';
        let hoverShowTimer = null;
        let hoverClearTimer = null;
        let hoverProbeTimer = null;
        let pendingOverTarget = null;
        let lastOverTarget = null;

        function postHover(url) {
            const next = url || '';
            if (next) {
                if (hoverClearTimer) {
                    clearTimeout(hoverClearTimer);
                    hoverClearTimer = null;
                }
                pendingHoveredHref = next;
                if (next === lastHoveredHref && !hoverShowTimer) return;
                if (hoverShowTimer) return;
                hoverShowTimer = setTimeout(() => {
                    hoverShowTimer = null;
                    if (pendingHoveredHref && pendingHoveredHref !== lastHoveredHref) {
                        lastHoveredHref = pendingHoveredHref;
                        post('linkHover', lastHoveredHref);
                    }
                }, 50);
            } else {
                pendingHoveredHref = '';
                if (hoverShowTimer) {
                    clearTimeout(hoverShowTimer);
                    hoverShowTimer = null;
                }
                if (!lastHoveredHref || hoverClearTimer) return;
                hoverClearTimer = setTimeout(() => {
                    hoverClearTimer = null;
                    if (lastHoveredHref !== '') {
                        lastHoveredHref = '';
                        post('linkHover', '');
                    }
                }, 80);
            }
        }

        function onPassiveScroll() {
            scrollingUntil = performance.now() + 180;
            if (hoverProbeTimer) {
                clearTimeout(hoverProbeTimer);
                hoverProbeTimer = null;
            }
            pendingOverTarget = null;
            lastOverTarget = null;
            if (lastHoveredHref || pendingHoveredHref || hoverShowTimer) {
                postHover('');
            }
        }

        // Capture-phase `scroll` covers window + nested scroll containers without registering a
        // global `wheel` listener (which forces WebKit `Document::updateEventRegions` rounded-rect math every frame).
        window.addEventListener('scroll', onPassiveScroll, { capture: true, passive: true });

        function flushMouseOver() {
            hoverProbeTimer = null;
            const target = pendingOverTarget;
            pendingOverTarget = null;
            if (scrollingUntil && performance.now() < scrollingUntil) return;
            scrollingUntil = 0;
            if (target === lastOverTarget) return;
            lastOverTarget = target;
            if (!target || target.nodeType !== 1) return;
            if (target === document.body || target === document.documentElement) {
                if (lastHoveredHref || pendingHoveredHref) postHover('');
                return;
            }
            const anchor = target.closest && target.closest('a[href]');
            const href = anchor ? anchor.href : '';
            if (href || lastHoveredHref || pendingHoveredHref) {
                postHover(href);
            }
        }

        function onMouseOver(event) {
            if (!event.isTrusted) return;
            if (scrollingUntil && performance.now() < scrollingUntil) return;
            pendingOverTarget = event.target;
            if (!hoverProbeTimer) {
                hoverProbeTimer = setTimeout(flushMouseOver, 45);
            }
        }

        function onMouseOut(event) {
            if (scrollingUntil && performance.now() < scrollingUntil) return;
            lastOverTarget = null;
            pendingOverTarget = null;
            const related = event.relatedTarget;
            if (!related || !event.currentTarget.contains(related)) {
                if (hoverProbeTimer) {
                    clearTimeout(hoverProbeTimer);
                    hoverProbeTimer = null;
                }
                if (lastHoveredHref || pendingHoveredHref) {
                    postHover("");
                }
            }
        }

        document.addEventListener('mouseover', onMouseOver, { capture: true, passive: true });
        document.addEventListener('mouseout', onMouseOut, { capture: true, passive: true });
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
            for (const element of trackedMediaElements) {
                if (!element.isConnected) {
                    trackedMediaElements.delete(element);
                    post({ type: 'removed' });
                } else if (!element.paused) {
                    anyPlaying = true;
                }
            }
            return anyPlaying;
        }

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

        function attach(element) {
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
            if (!element.paused && isEligibleMediaElement(element)) {
                element.__linoWasPlayed = true;
                trackPlayedMedia(element);
                update(element.tagName === 'VIDEO');
                caps();
            }
        }

        // Lazy event-capture discovery: zero DOM-wide MutationObserver cost on pages without media
        function onCapturedMediaEvent(event) {
            const target = event.target;
            if (!target || (target.tagName !== 'VIDEO' && target.tagName !== 'AUDIO')) return;
            const wasAttached = !!target.__linoAttached;
            attach(target);
            if (!wasAttached && event.type === 'play' && isEligibleMediaElement(target)) {
                target.__linoWasPlayed = true;
                trackPlayedMedia(target);
                post(stateFrom(target, target.tagName === 'VIDEO'));
                caps();
            }
        }

        document.addEventListener('play', onCapturedMediaEvent, true);
        document.addEventListener('loadedmetadata', onCapturedMediaEvent, true);

        // One-time initial check for already-present media elements
        const initialMedia = document.querySelectorAll('video, audio');
        if (initialMedia.length > 0) {
            let anyEligible = false;
            initialMedia.forEach((el) => {
                attach(el);
                if (el.__linoWasPlayed) anyEligible = true;
            });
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

        let colorCanvas = null;
        let colorCtx = null;
        const extractThemeColorFn = function() {
            try {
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

                const metas = document.querySelectorAll('meta[name="theme-color"]');
                for (let i = 0; i < metas.length; i++) {
                    const meta = metas[i];
                    const media = meta.getAttribute('media');
                    if (media && window.matchMedia && !window.matchMedia(media).matches) continue;
                    const parsed = parseColor((meta.getAttribute('content') || '').trim());
                    if (parsed) return parsed;
                }

                const header = document.querySelector('header');
                if (header) {
                    const rect = header.getBoundingClientRect();
                    if (rect.height > 0 && rect.top <= 40) {
                        const parsed = parseColor(getComputedStyle(header).backgroundColor);
                        if (parsed) return parsed;
                    }
                }

                if (document.elementFromPoint && window.innerWidth > 0) {
                    let node = document.elementFromPoint(Math.floor(window.innerWidth / 2), 8);
                    let depth = 0;
                    while (node && node.nodeType === 1 && depth < 6) {
                        const parsed = parseColor(getComputedStyle(node).backgroundColor);
                        if (parsed) return parsed;
                        node = node.parentElement;
                        depth++;
                    }
                }

                if (document.body) {
                    const parsed = parseColor(getComputedStyle(document.body).backgroundColor);
                    if (parsed) return parsed;
                }
                if (document.documentElement) {
                    const parsed = parseColor(getComputedStyle(document.documentElement).backgroundColor);
                    if (parsed) return parsed;
                }
                return null;
            } catch (_) {
                return null;
            }
        };
        try {
            Object.defineProperty(window, '__linoExtractThemeColor', {
                value: extractThemeColorFn,
                enumerable: false,
                configurable: true
            });
        } catch (_) {}

        const postThemeColorFn = function () {
            try {
                const c = window.__linoExtractThemeColor ? window.__linoExtractThemeColor() : null;
                if (c && window.__linoBridge && typeof window.__linoBridge.postMessage === 'function') {
                    window.__linoBridge.postMessage('themeColor', c);
                }
            } catch (_) {}
        };
        try {
            Object.defineProperty(window, '__linoPostThemeColor', {
                value: postThemeColorFn,
                enumerable: false,
                configurable: true
            });
        } catch (_) {}

    })();
    """
}
