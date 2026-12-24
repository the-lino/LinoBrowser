(function () {
    if (window.__linoAgent && window.__linoAgent.version === 5) {
        return;
    }

    const refToEl = new Map();
    const elToRef = new WeakMap();
    let refCounter = 0;

    // MARK: - Constants

    const INTERACTIVE_TAGS = new Set([
        'A', 'BUTTON', 'INPUT', 'TEXTAREA', 'SELECT', 'SUMMARY', 'OPTION'
    ]);
    const INTERACTIVE_ROLES = new Set([
        'button', 'link', 'textbox', 'searchbox', 'checkbox', 'radio',
        'combobox', 'listbox', 'option', 'tab', 'menuitem',
        'menuitemcheckbox', 'menuitemradio', 'switch', 'slider',
        'spinbutton', 'treeitem'
    ]);
    const HEADING_TAGS = new Set(['H1', 'H2', 'H3', 'H4', 'H5', 'H6']);
    const SKIP_SUBTREE_TAGS = new Set([
        'SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD', 'META', 'LINK'
    ]);
    const READ_HARD_SKIP_TAGS = new Set([
        'SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'SVG', 'NAV', 'FOOTER'
    ]);
    const POINTER_CANDIDATE_TAGS = new Set([
        'DIV', 'SPAN', 'LI', 'IMG', 'LABEL', 'TR', 'TD', 'ARTICLE', 'SECTION', 'I', 'SVG'
    ]);
    const BLOCK_TAGS = new Set([
        'ADDRESS', 'ARTICLE', 'ASIDE', 'BLOCKQUOTE', 'DD', 'DETAILS', 'DIALOG',
        'DIV', 'DL', 'DT', 'FIELDSET', 'FIGCAPTION', 'FIGURE', 'FOOTER', 'FORM',
        'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'HEADER', 'HR', 'LI', 'MAIN', 'NAV',
        'OL', 'P', 'PRE', 'SECTION', 'TABLE', 'TBODY', 'TD', 'TFOOT', 'TH',
        'THEAD', 'TR', 'UL'
    ]);
    const SOM_OVERLAY_ID = '__lino_agent_som_overlay';

    // MARK: - Stable Ref Registry

    function getOrAssignRef(el) {
        const existing = elToRef.get(el);
        if (existing) {
            refToEl.set(existing, new WeakRef(el));
            return existing;
        }
        refCounter++;
        const ref = 'e' + refCounter;
        elToRef.set(el, ref);
        refToEl.set(ref, new WeakRef(el));
        return ref;
    }

    function normalizeRef(ref) {
        if (typeof ref === 'string' && ref.startsWith('@')) {
            return ref.slice(1);
        }
        return ref;
    }

    function pruneDeadRefs() {
        if (refToEl.size <= 320) return;
        for (const [ref, weak] of refToEl) {
            const el = weak.deref();
            if (!el || !el.isConnected) {
                refToEl.delete(ref);
            }
        }
    }

    // MARK: - Text & Visibility Helpers

    function cleanText(str, maxLen) {
        if (!str) return '';
        const collapsed = String(str).replace(/\s+/g, ' ').trim();
        if (maxLen && collapsed.length > maxLen) {
            return collapsed.slice(0, maxLen - 1) + '…';
        }
        return collapsed;
    }

    function isHiddenSubtree(el) {
        if (!el || el.nodeType !== 1) return true;
        if (el.id === SOM_OVERLAY_ID) return true;
        const tag = el.tagName;
        if (SKIP_SUBTREE_TAGS.has(tag)) return true;
        if (el.hidden || el.getAttribute('aria-hidden') === 'true') return true;
        if (tag === 'DIALOG' && !el.hasAttribute('open')) return true;
        if (tag === 'SVG') {
            const role = (el.getAttribute('role') || '').toLowerCase();
            if (!INTERACTIVE_ROLES.has(role) && !el.hasAttribute('onclick')) {
                return true;
            }
        }
        const style = window.getComputedStyle(el);
        if (!style || style.display === 'none' || style.visibility === 'hidden') {
            return true;
        }
        return false;
    }

    function isClippedByOverflow(el, rect) {
        let cur = el.parentElement;
        let hops = 0;
        while (cur && cur !== document.body && cur !== document.documentElement && hops < 6) {
            const style = window.getComputedStyle(cur);
            if (style) {
                const ov = style.overflow + ' ' + style.overflowX + ' ' + style.overflowY;
                if (ov.includes('hidden') || ov.includes('clip')) {
                    const pr = cur.getBoundingClientRect();
                    if (pr.width <= 1 || pr.height <= 1) return true;
                    if (rect.right <= pr.left + 1 || rect.left >= pr.right - 1 ||
                        rect.bottom <= pr.top + 1 || rect.top >= pr.bottom - 1) {
                        return true;
                    }
                }
            }
            cur = cur.parentElement;
            hops++;
        }
        return false;
    }

    function isElementVisible(el, rect, isControl) {
        if (!rect) rect = el.getBoundingClientRect();
        const style = window.getComputedStyle(el);
        if (!style || style.display === 'none' || style.visibility === 'hidden') return false;

        // Styled custom checkboxes/radios often use opacity:0 or 1px sr-only box over a label
        const isToggleInput = el.tagName === 'INPUT' &&
            ((el.type || '').toLowerCase() === 'checkbox' || (el.type || '').toLowerCase() === 'radio');

        if (!isToggleInput) {
            if (rect.width <= 0.5 || rect.height <= 0.5) return false;
            if (parseFloat(style.opacity) === 0 && !isControl) return false;
            if (isClippedByOverflow(el, rect)) return false;
        } else if (rect.width <= 0 && rect.height <= 0 && !el.closest('label')) {
            return false;
        }
        return true;
    }

    function isInViewport(rect, vw, vh) {
        return rect.bottom > 0 && rect.top < vh && rect.right > 0 && rect.left < vw;
    }

    function visibleTextOf(el, maxLen) {
        if (!el) return '';
        const parts = [];
        function walkText(node) {
            if (!node) return;
            if (node.nodeType === 3) {
                const t = node.nodeValue;
                if (t && t.trim()) parts.push(t);
                return;
            }
            if (node.nodeType !== 1) return;
            const tag = node.tagName;
            if (SKIP_SUBTREE_TAGS.has(tag) || node.hidden || node.getAttribute('aria-hidden') === 'true') return;
            if (tag === 'SVG') return;
            if (tag === 'IMG') {
                const alt = node.getAttribute('alt');
                if (alt && alt.trim()) parts.push(alt.trim());
                return;
            }
            const style = window.getComputedStyle(node);
            if (!style || style.display === 'none' || style.visibility === 'hidden') return;
            const isBlock = BLOCK_TAGS.has(tag);
            if (isBlock && parts.length) parts.push(' ');
            for (let c = node.firstChild; c; c = c.nextSibling) {
                walkText(c);
            }
            if (node.shadowRoot) {
                for (let c = node.shadowRoot.firstChild; c; c = c.nextSibling) {
                    walkText(c);
                }
            }
            if (isBlock) parts.push(' ');
        }
        walkText(el);
        return cleanText(parts.join(' '), maxLen || 96);
    }

    function extractLabelTextWithoutControls(labelEl) {
        const parts = [];
        for (let child = labelEl.firstChild; child; child = child.nextSibling) {
            if (child.nodeType === 3) {
                if (child.nodeValue && child.nodeValue.trim()) parts.push(child.nodeValue);
            } else if (child.nodeType === 1) {
                const tag = child.tagName;
                if (tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA') continue;
                const t = visibleTextOf(child, 96);
                if (t) parts.push(t);
            }
        }
        return cleanText(parts.join(' '), 96);
    }

    function getAccessibleName(el) {
        const ariaLabel = el.getAttribute('aria-label');
        if (ariaLabel) return cleanText(ariaLabel, 96);

        const labelledBy = el.getAttribute('aria-labelledby');
        if (labelledBy) {
            const root = el.getRootNode ? el.getRootNode() : document;
            const parts = labelledBy.split(/\s+/).map(id => {
                const target = (root && root.getElementById ? root.getElementById(id) : null) || document.getElementById(id);
                return target ? visibleTextOf(target, 96) : '';
            }).filter(Boolean);
            if (parts.length) return cleanText(parts.join(' '), 96);
        }

        const tag = el.tagName;
        if (el.id && (tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA')) {
            try {
                const root = el.getRootNode ? el.getRootNode() : document;
                const label = (root.querySelector ? root.querySelector('label[for="' + CSS.escape(el.id) + '"]') : null) ||
                    document.querySelector('label[for="' + CSS.escape(el.id) + '"]');
                if (label) {
                    const txt = extractLabelTextWithoutControls(label);
                    if (txt) return txt;
                }
            } catch (_) {}
        }

        if (tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA') {
            const parentLabel = el.closest && el.closest('label');
            if (parentLabel) {
                const txt = extractLabelTextWithoutControls(parentLabel);
                if (txt) return txt;
            }
        }

        const placeholder = el.getAttribute('placeholder');
        if (placeholder) return cleanText(placeholder, 96);
        const title = el.getAttribute('title');
        if (title) return cleanText(title, 96);
        const alt = el.getAttribute('alt');
        if (alt) return cleanText(alt, 96);

        if (tag === 'INPUT') {
            const type = (el.getAttribute('type') || '').toLowerCase();
            if ((type === 'submit' || type === 'button' || type === 'reset') && el.value) {
                return cleanText(el.value, 96);
            }
            if (el.name) return cleanText(el.name, 64);
            return '';
        }

        return visibleTextOf(el, 96);
    }

    function shortHref(href, name) {
        if (!href) return null;
        const trimmed = href.trim();
        if (!trimmed || trimmed === '#' || trimmed.toLowerCase().startsWith('javascript:')) {
            return null;
        }
        let formatted;
        try {
            const u = new URL(trimmed, location.href);
            if (u.origin === location.origin) {
                formatted = cleanText(u.pathname + u.search + u.hash, 56) || '/';
            } else {
                formatted = cleanText(u.href, 56);
            }
        } catch (_) {
            formatted = cleanText(trimmed, 56);
        }
        if (name && formatted === name) return null;
        return formatted;
    }

    // MARK: - Role & Clickable Detection

    function isNativeOrAriaInteractive(el) {
        const tag = el.tagName;
        const role = (el.getAttribute('role') || '').toLowerCase();
        if (tag === 'INPUT' && (el.getAttribute('type') || '').toLowerCase() === 'hidden') return false;
        if (INTERACTIVE_TAGS.has(tag)) {
            if (tag === 'A' && !el.hasAttribute('href') && !el.hasAttribute('onclick') && !el.hasAttribute('tabindex')) {
                return false;
            }
            return true;
        }
        if (INTERACTIVE_ROLES.has(role)) return true;
        if (el.isContentEditable) return true;
        const tabIdx = el.getAttribute('tabindex');
        if (tabIdx !== null && tabIdx !== '' && Number(tabIdx) >= 0) return true;
        if (el.hasAttribute('onclick')) return true;
        return false;
    }

    function containsNativeInteractive(el) {
        try {
            return Boolean(el.querySelector(
                'a[href],button,input:not([type="hidden"]),textarea,select,summary,[contenteditable="true"],[role="button"],[role="link"],[role="textbox"],[role="checkbox"],[role="radio"],[role="tab"],[role="menuitem"],[role="switch"],[tabindex]:not([tabindex="-1"])'
            ));
        } catch (_) {
            return false;
        }
    }

    function isClickablePointerHeuristic(el, insideInteractive, vw, vh) {
        if (insideInteractive) return false;
        if (!POINTER_CANDIDATE_TAGS.has(el.tagName)) return false;
        if (el.tagName === 'LABEL' && el.control) return false;
        const style = window.getComputedStyle(el);
        if (!style || style.cursor !== 'pointer') return false;
        // Skip inherited cursor:pointer from a parent container (prevents turning text spans inside clickable cards into buttons)
        const parentStyle = el.parentElement ? window.getComputedStyle(el.parentElement) : null;
        if (parentStyle && parentStyle.cursor === 'pointer') return false;
        const rect = el.getBoundingClientRect();
        // Exclude full-screen overlay backdrops or huge containers
        if (rect.width > vw * 0.85 && rect.height > vh * 0.7) return false;
        // Avoid duplicating container wrappers that already contain real interactive controls
        if (containsNativeInteractive(el)) return false;
        const name = getAccessibleName(el);
        return name.length > 0 && name.length <= 96;
    }

    function shortRole(el, promotedPointer) {
        const tag = el.tagName;
        const role = (el.getAttribute('role') || '').toLowerCase();
        if (tag === 'A' || role === 'link') return 'lnk';
        if (tag === 'BUTTON' || role === 'button' || tag === 'SUMMARY') return 'btn';
        if (tag === 'SELECT' || role === 'combobox' || role === 'listbox') return 'sel';
        if (tag === 'TEXTAREA') return 'txta';
        if (tag === 'INPUT') {
            const type = (el.getAttribute('type') || 'text').toLowerCase();
            if (type === 'checkbox') return 'chk';
            if (type === 'radio') return 'rad';
            if (type === 'submit' || type === 'button' || type === 'reset') return 'btn';
            if (type === 'range') return 'sld';
            return 'inp';
        }
        if (role === 'checkbox' || role === 'menuitemcheckbox') return 'chk';
        if (role === 'radio' || role === 'menuitemradio') return 'rad';
        if (role === 'switch') return 'sw';
        if (role === 'tab') return 'tab';
        if (role === 'menuitem' || role === 'option' || role === 'treeitem') return 'mnu';
        if (role === 'slider' || role === 'spinbutton') return 'sld';
        if (role === 'textbox' || role === 'searchbox' || el.isContentEditable) return 'inp';
        if (HEADING_TAGS.has(tag) || role === 'heading') return 'hdg';
        if (role === 'alert' || role === 'status') return 'alrt';
        if (promotedPointer) return 'btn';
        return 'el';
    }

    function headingLevel(el) {
        if (HEADING_TAGS.has(el.tagName)) return Number(el.tagName[1]);
        const ariaLevel = Number(el.getAttribute('aria-level'));
        return ariaLevel >= 1 && ariaLevel <= 6 ? ariaLevel : 2;
    }

    function structuralContainerRole(el) {
        const tag = el.tagName;
        const role = (el.getAttribute('role') || '').toLowerCase();
        if (tag === 'DIALOG' || role === 'dialog' || role === 'alertdialog') return 'dialog';
        if (tag === 'NAV' || role === 'navigation') return 'nav';
        if (tag === 'MAIN' || role === 'main') return 'main';
        if (tag === 'FOOTER' || role === 'contentinfo') return 'footer';
        if (tag === 'FORM' || role === 'form') return 'form';
        if (tag === 'TABLE' || role === 'table' || role === 'grid') return 'table';
        if (tag === 'TR' || role === 'row') return 'row';
        if (tag === 'UL' || tag === 'OL' || role === 'list') return 'list';
        if (tag === 'ARTICLE' || role === 'article' || role === 'listitem' || role === 'region') return 'group';
        return null;
    }

    function regionForContainer(structRole, currentRegion) {
        if (structRole === 'dialog') return 'dialog';
        if (structRole === 'nav') return 'nav';
        if (structRole === 'footer') return 'footer';
        if (structRole === 'main') return 'main';
        return currentRegion;
    }

    // MARK: - Hybrid Compact Semantic Tree Snapshot

    function detectActiveModal(root, vw, vh) {
        const candidates = [];
        try {
            root.querySelectorAll('dialog[open],[role="dialog"],[role="alertdialog"],[aria-modal="true"]').forEach(el => {
                if (isHiddenSubtree(el)) return;
                const rect = el.getBoundingClientRect();
                if (isElementVisible(el, rect, false) && isInViewport(rect, vw, vh)) {
                    candidates.push(el);
                }
            });
        } catch (_) {}
        return candidates.length ? candidates[candidates.length - 1] : null;
    }

    function collectDirectOwnText(el) {
        const chunks = [];
        for (let child = el.firstChild; child; child = child.nextSibling) {
            if (child.nodeType === 3) {
                const t = cleanText(child.nodeValue, 120);
                if (t) chunks.push(t);
            }
        }
        return cleanText(chunks.join(' '), 140);
    }

    function snapshot(opts) {
        opts = opts || {};
        const detail = opts.detail || 'compact';
        const viewportOnly = opts.viewport !== false;
        const maxNodes = opts.maxNodes || (detail === 'interactive' ? 110 : (detail === 'full' ? 260 : 150));
        const maxDepth = typeof opts.maxDepth === 'number' ? Math.max(1, opts.maxDepth) : 6;

        pruneDeadRefs();

        let root = document.body || document.documentElement;
        let explicitScope = false;
        if (opts.scope) {
            explicitScope = true;
            const scopeRef = normalizeRef(opts.scope);
            if (refToEl.has(scopeRef)) {
                const scoped = refToEl.get(scopeRef).deref();
                if (scoped && scoped.isConnected) root = scoped;
            } else {
                try {
                    const found = document.querySelector(opts.scope);
                    if (found) root = found;
                } catch (_) {}
            }
        }

        const vw = window.innerWidth || document.documentElement.clientWidth || 1280;
        const vh = window.innerHeight || document.documentElement.clientHeight || 800;
        const activeModal = root ? detectActiveModal(root, vw, vh) : null;

        let aboveFoldCount = 0;
        let belowFoldCount = 0;
        const collapsedRegions = [];
        const seen = new Set();

        function makeInteractiveNode(el, depth, region, promotedPointer) {
            const role = shortRole(el, promotedPointer);
            const name = getAccessibleName(el);
            const inputType = el.tagName === 'INPUT' ? (el.getAttribute('type') || 'text').toLowerCase() : null;

            let value = null;
            if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') {
                if (inputType !== 'password') {
                    value = cleanText(el.value, 64);
                } else if (el.value) {
                    value = '***';
                }
            } else if (el.tagName === 'SELECT') {
                const selOpt = el.options && el.selectedIndex >= 0 ? el.options[el.selectedIndex] : null;
                value = cleanText((selOpt && (selOpt.text || selOpt.value)) || el.value, 48);
            } else if (el.isContentEditable) {
                value = cleanText(visibleTextOf(el, 64), 64);
            }

            const href = role === 'lnk' ? shortHref(el.getAttribute('href'), name) : null;
            const isFormControl = role === 'inp' || role === 'txta' || role === 'sel' || role === 'chk' || role === 'rad' || role === 'sw' || role === 'sld';
            if (!isFormControl && !name && !value && !href) {
                return null;
            }

            const ref = getOrAssignRef(el);
            let options = null;
            if (el.tagName === 'SELECT' && el.options) {
                options = Array.from(el.options).slice(0, 8).map(o => cleanText(o.text || o.value, 24));
            }

            const checked = (role === 'chk' || role === 'rad' || role === 'sw')
                ? Boolean(el.checked || el.getAttribute('aria-checked') === 'true')
                : null;
            const disabled = Boolean(el.disabled || el.getAttribute('aria-disabled') === 'true');
            const expandedAttr = el.getAttribute('aria-expanded');
            const expanded = expandedAttr === null ? null : (expandedAttr === 'true');
            const selectedAttr = el.getAttribute('aria-selected');
            const selected = selectedAttr === null ? null : (selectedAttr === 'true');

            return {
                ref,
                role,
                name,
                depth,
                region,
                level: null,
                type: inputType,
                value: value || null,
                checked,
                disabled,
                expanded,
                selected,
                href,
                options,
                frameID: null,
                origin: null
            };
        }

        function countInteractiveInside(el) {
            try {
                return el.querySelectorAll('a[href],button,input:not([type="hidden"]),select,textarea,[role="button"],[role="link"]').length;
            } catch (_) {
                return 0;
            }
        }

        // Build tree of raw items: { node, children, region, priority }
        function buildBranch(el, depth, region, insideInteractive) {
            if (!el || seen.has(el)) return [];
            seen.add(el);
            if (el.nodeType === 1 && isHiddenSubtree(el)) return [];

            // DocumentFragment / ShadowRoot
            if (el.nodeType !== 1) {
                const items = [];
                for (let c = el.firstChild; c; c = c.nextSibling) {
                    if (c.nodeType === 1) items.push(...buildBranch(c, depth, region, insideInteractive));
                }
                return items;
            }

            const tag = el.tagName;
            const rect = el.getBoundingClientRect();

            // Cross-origin or same-origin iframe
            if (tag === 'IFRAME') {
                if (!isElementVisible(el, rect, false)) return [];
                if (viewportOnly && !isInViewport(rect, vw, vh)) {
                    if (rect.top >= vh) belowFoldCount++; else if (rect.bottom <= 0) aboveFoldCount++;
                    return [];
                }
                try {
                    if (el.contentDocument && el.contentDocument.body) {
                        return buildBranch(el.contentDocument.body, depth, region, insideInteractive);
                    }
                } catch (_) {}
                const src = el.getAttribute('src') || '';
                let origin = '';
                try {
                    if (src) origin = new URL(src, location.href).origin;
                } catch (_) {}
                const title = cleanText(el.getAttribute('title') || el.getAttribute('aria-label') || el.getAttribute('name') || '', 64);
                return [{
                    node: {
                        ref: null,
                        role: 'iframe',
                        name: title,
                        depth,
                        region,
                        level: null,
                        type: null,
                        value: null,
                        checked: null,
                        disabled: false,
                        expanded: null,
                        selected: null,
                        href: src || null,
                        options: null,
                        frameID: null,
                        origin: origin || null
                    },
                    children: [],
                    region
                }];
            }

            // Interactive element (native, ARIA, or cursor:pointer leaf heuristic)
            const nativeInter = isNativeOrAriaInteractive(el);
            const pointerInter = !nativeInter && isClickablePointerHeuristic(el, insideInteractive, vw, vh);
            if (nativeInter || pointerInter) {
                const isCtrl = tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA';
                if (!isElementVisible(el, rect, isCtrl)) return [];
                if (viewportOnly && !isInViewport(rect, vw, vh)) {
                    if (rect.top >= vh) belowFoldCount++; else if (rect.bottom <= 0) aboveFoldCount++;
                    return [];
                }
                const node = makeInteractiveNode(el, depth, region, pointerInter);
                return node ? [{ node, children: [], region }] : [];
            }

            // Headings (H1-H6 or role=heading)
            const ariaRole = (el.getAttribute('role') || '').toLowerCase();
            if (HEADING_TAGS.has(tag) || ariaRole === 'heading') {
                if (!isElementVisible(el, rect, false)) return [];
                if (viewportOnly && !isInViewport(rect, vw, vh)) {
                    if (rect.top >= vh) belowFoldCount++; else if (rect.bottom <= 0) aboveFoldCount++;
                    return [];
                }
                const hasInnerInteractive = containsNativeInteractive(el);
                if (!hasInnerInteractive) {
                    const text = visibleTextOf(el, 96);
                    if (!text) return [];
                    return [{
                        node: {
                            ref: null,
                            role: 'hdg',
                            name: text,
                            depth,
                            region,
                            level: headingLevel(el),
                            type: null, value: null, checked: null, disabled: false,
                            expanded: null, selected: null, href: null, options: null,
                            frameID: null, origin: null
                        },
                        children: [],
                        region
                    }];
                }
            }

            // Alerts / status banners
            if (ariaRole === 'alert' || ariaRole === 'status' || el.getAttribute('aria-live') === 'assertive') {
                if (isElementVisible(el, rect, false) && (!viewportOnly || isInViewport(rect, vw, vh))) {
                    const text = visibleTextOf(el, 140);
                    if (text && !containsNativeInteractive(el)) {
                        return [{
                            node: {
                                ref: null,
                                role: 'alrt',
                                name: text,
                                depth,
                                region: region === 'dialog' ? 'dialog' : 'alert',
                                level: null, type: null, value: null, checked: null, disabled: false,
                                expanded: null, selected: null, href: null, options: null,
                                frameID: null, origin: null
                            },
                            children: [],
                            region: region === 'dialog' ? 'dialog' : 'alert'
                        }];
                    }
                }
            }

            // Structural containers & region folding
            const structRole = structuralContainerRole(el);
            const nextRegion = el === activeModal ? 'dialog' : regionForContainer(structRole, region);

            // Fold large nav/footer chrome in compact mode when not explicitly scoped
            if (detail === 'compact' && !explicitScope && (structRole === 'nav' || structRole === 'footer')) {
                const linkCount = countInteractiveInside(el);
                if (linkCount > 10 && el !== root && (!activeModal || !el.contains(activeModal))) {
                    const scopeHint = el.id ? ('#' + el.id) : structRole;
                    collapsedRegions.push({
                        region: structRole,
                        summary: linkCount + ' links',
                        scopeHint
                    });
                    return [];
                }
            }

            // Collect children (including shadowRoot)
            const nextDepth = (structRole && depth < maxDepth) ? depth + 1 : depth;
            const childBranches = [];

            // In compact/full detail, capture concise own static text on leaf or mixed blocks
            // Skip <label> bound to a form control so its text isn't duplicated alongside the control's accessible name
            const isBoundFormLabel = (tag === 'LABEL') && Boolean(el.control);
            if (detail !== 'interactive' && !isBoundFormLabel) {
                const ownText = collectDirectOwnText(el);
                if (ownText && ownText.length >= 2 && isElementVisible(el, rect, false) &&
                    (!viewportOnly || isInViewport(rect, vw, vh))) {
                    // Only attach text for meaningful content elements (skip nav/footer noise unless scoped)
                    if (explicitScope || detail === 'full' || (nextRegion !== 'nav' && nextRegion !== 'footer')) {
                        childBranches.push({
                            node: {
                                ref: null,
                                role: 'txt',
                                name: ownText,
                                depth: nextDepth,
                                region: nextRegion,
                                level: null, type: null, value: null, checked: null, disabled: false,
                                expanded: null, selected: null, href: null, options: null,
                                frameID: null, origin: null
                            },
                            children: [],
                            region: nextRegion
                        });
                    }
                }
            }

            if (el.shadowRoot) {
                childBranches.push(...buildBranch(el.shadowRoot, nextDepth, nextRegion, insideInteractive));
            }
            for (let c = el.firstChild; c; c = c.nextSibling) {
                if (c.nodeType === 1) {
                    childBranches.push(...buildBranch(c, nextDepth, nextRegion, insideInteractive));
                }
            }

            // Merge adjacent consecutive txt nodes in the same container (e.g. "Price" + "$19" -> "Price · $19")
            const merged = [];
            for (let i = 0; i < childBranches.length; i++) {
                const cur = childBranches[i];
                if (cur.node.role === 'txt' && merged.length &&
                    merged[merged.length - 1].node.role === 'txt' &&
                    merged[merged.length - 1].node.depth === cur.node.depth) {
                    const prevName = merged[merged.length - 1].node.name;
                    if (prevName !== cur.node.name && (prevName.length + cur.node.name.length + 3) <= 140) {
                        merged[merged.length - 1].node.name = prevName + ' · ' + cur.node.name;
                        continue;
                    }
                }
                merged.push(cur);
            }

            if (merged.length === 0) return [];

            // Collapse structural wrappers that don't add hierarchy value
            const keepContainer = Boolean(structRole) && (
                structRole === 'dialog' ||
                structRole === 'table' ||
                structRole === 'form' ||
                (structRole === 'main' && detail !== 'interactive') ||
                (structRole === 'row' && merged.length >= 2) ||
                ((structRole === 'list' || structRole === 'group' || structRole === 'nav') && merged.length >= 2 && detail !== 'interactive')
            );

            if (!keepContainer || depth >= maxDepth) {
                // Lift children depth back to `depth` if we dropped this wrapper
                if (structRole && depth < maxDepth) {
                    shiftDepth(merged, -1);
                }
                return merged;
            }

            const label = (structRole === 'dialog' || structRole === 'form' || structRole === 'nav' || structRole === 'table')
                ? cleanText(el.getAttribute('aria-label') || '', 48)
                : '';

            return [{
                node: {
                    ref: null,
                    role: structRole,
                    name: label,
                    depth,
                    region: nextRegion,
                    level: null, type: null, value: null, checked: null, disabled: false,
                    expanded: null, selected: null, href: null, options: null,
                    frameID: null, origin: null
                },
                children: merged,
                region: nextRegion
            }];
        }

        function shiftDepth(branches, delta) {
            for (let i = 0; i < branches.length; i++) {
                branches[i].node.depth = Math.max(0, branches[i].node.depth + delta);
                if (branches[i].children && branches[i].children.length) {
                    shiftDepth(branches[i].children, delta);
                }
            }
        }

        function flatten(branches, out) {
            for (let i = 0; i < branches.length; i++) {
                out.push(branches[i].node);
                if (branches[i].children && branches[i].children.length) {
                    flatten(branches[i].children, out);
                }
            }
        }

        const rawTree = root ? buildBranch(root, 0, 'main', false) : [];
        const allFlat = [];
        flatten(rawTree, allFlat);

        // Priority-aware budget selection: dialog/alert (0) -> main/other (1) -> nav/footer (2)
        function regionPriority(r) {
            if (r === 'dialog' || r === 'alert') return 0;
            if (r === 'nav' || r === 'footer') return 2;
            return 1;
        }

        let finalNodes = allFlat;
        if (allFlat.length > maxNodes) {
            const indexed = allFlat.map((n, idx) => ({ n, idx, pri: regionPriority(n.region) }));
            const selectedIndices = new Set();
            for (let p = 0; p <= 2 && selectedIndices.size < maxNodes; p++) {
                for (let i = 0; i < indexed.length && selectedIndices.size < maxNodes; i++) {
                    if (indexed[i].pri === p) {
                        selectedIndices.add(indexed[i].idx);
                    }
                }
            }
            finalNodes = allFlat.filter((_, idx) => selectedIndices.has(idx));
            belowFoldCount += (allFlat.length - finalNodes.length);
        }

        const scrollEl = findPrimaryScrollContainer() || document.scrollingElement || document.documentElement;
        return {
            url: location.href,
            title: document.title || '',
            width: vw,
            height: vh,
            scrollY: Math.round((scrollEl && scrollEl.scrollTop) || window.scrollY || 0),
            scrollHeight: Math.round((scrollEl && scrollEl.scrollHeight) || (document.documentElement && document.documentElement.scrollHeight) || vh),
            aboveFoldCount,
            belowFoldCount,
            hasActiveModal: Boolean(activeModal),
            nodes: finalNodes,
            collapsedRegions
        };
    }

    // MARK: - Semantic Locator (find)

    function collectAllElements(root, out, seen) {
        if (!root) return;
        if (root.nodeType === 1 && isHiddenSubtree(root)) return;
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT, {
            acceptNode(el) {
                return isHiddenSubtree(el) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
            }
        });
        let node = root.nodeType === 1 ? root : walker.nextNode();
        while (node) {
            if (!seen.has(node)) {
                seen.add(node);
                out.push(node);
                if (node.shadowRoot) collectAllElements(node.shadowRoot, out, seen);
                if (node.tagName === 'IFRAME') {
                    try {
                        if (node.contentDocument && node.contentDocument.body) {
                            collectAllElements(node.contentDocument.body, out, seen);
                        }
                    } catch (_) {}
                }
            }
            node = walker.nextNode();
        }
    }

    function matchesSemanticRole(el, targetRole) {
        const wanted = String(targetRole || '').toLowerCase();
        if (!wanted) return true;
        const ariaRole = (el.getAttribute('role') || '').toLowerCase();
        if (ariaRole === wanted) return true;
        const sr = shortRole(el, false);
        const map = {
            button: 'btn', btn: 'btn',
            link: 'lnk', lnk: 'lnk',
            textbox: 'inp', input: 'inp', inp: 'inp', searchbox: 'inp',
            textarea: 'txta', txta: 'txta',
            checkbox: 'chk', chk: 'chk',
            radio: 'rad', rad: 'rad',
            switch: 'sw', sw: 'sw',
            combobox: 'sel', select: 'sel', sel: 'sel',
            tab: 'tab',
            menuitem: 'mnu', option: 'mnu', mnu: 'mnu',
            heading: 'hdg', hdg: 'hdg',
            alert: 'alrt', alrt: 'alrt'
        };
        return map[wanted] === sr;
    }

    function findElements(query) {
        query = query || {};
        const root = document.body || document.documentElement;
        if (!root) return [];
        const vw = window.innerWidth || 1280;
        const vh = window.innerHeight || 800;

        const all = [];
        collectAllElements(root, all, new Set());
        const exact = [];
        const partial = [];

        const qRole = query.role ? String(query.role).toLowerCase() : null;
        const qName = query.name ? String(query.name).toLowerCase() : null;
        const qText = query.text ? String(query.text).toLowerCase() : null;
        const qLabel = query.label ? String(query.label).toLowerCase() : null;
        const qPlaceholder = query.placeholder ? String(query.placeholder).toLowerCase() : null;
        const qTestId = query.testid ? String(query.testid).toLowerCase() : null;

        for (let i = 0; i < all.length; i++) {
            const el = all[i];
            const rect = el.getBoundingClientRect();
            const isCtrl = el.tagName === 'INPUT' || el.tagName === 'SELECT' || el.tagName === 'TEXTAREA';
            if (!isElementVisible(el, rect, isCtrl)) continue;

            if (qTestId) {
                const tid = (el.getAttribute('data-testid') || el.getAttribute('data-test-id') || '').toLowerCase();
                if (!tid || tid !== qTestId) continue;
            }
            if (qPlaceholder) {
                const ph = (el.getAttribute('placeholder') || '').toLowerCase();
                if (!ph || !ph.includes(qPlaceholder)) continue;
            }
            if (qRole) {
                const isInteractive = isNativeOrAriaInteractive(el) || isClickablePointerHeuristic(el, false, vw, vh);
                if (!matchesSemanticRole(el, qRole)) continue;
                if (qRole !== 'heading' && qRole !== 'hdg' && qRole !== 'alert' && qRole !== 'alrt' && !isInteractive) continue;
            }
            if (qLabel) {
                if (!isCtrl && !el.isContentEditable && (el.getAttribute('role') || '') !== 'textbox') continue;
                const nm = getAccessibleName(el).toLowerCase();
                if (!nm.includes(qLabel)) continue;
            }

            const name = getAccessibleName(el);
            const nameLower = name.toLowerCase();
            if (qName && !nameLower.includes(qName)) continue;

            if (qText) {
                const vt = visibleTextOf(el, 160).toLowerCase();
                if (!vt.includes(qText)) continue;
                // Prefer leaf/smallest matching elements for text queries
                let childMatches = false;
                for (let c = el.firstElementChild; c; c = c.nextElementSibling) {
                    if (!isHiddenSubtree(c) && visibleTextOf(c, 160).toLowerCase().includes(qText)) {
                        childMatches = true;
                        break;
                    }
                }
                if (childMatches && !isNativeOrAriaInteractive(el)) continue;
            }

            const isExact = (qName && nameLower === qName) ||
                (qText && nameLower === qText) ||
                (qLabel && nameLower === qLabel) ||
                Boolean(qTestId);
            if (isExact) exact.push(el);
            else partial.push(el);
        }

        return exact.concat(partial);
    }

    function find(query) {
        const matches = findElements(query);
        const limit = Math.min(matches.length, (query && query.limit) || 12);
        const results = [];
        for (let i = 0; i < limit; i++) {
            const el = matches[i];
            const ref = getOrAssignRef(el);
            const role = shortRole(el, !isNativeOrAriaInteractive(el));
            results.push({
                ref,
                role,
                name: getAccessibleName(el),
                tag: el.tagName.toLowerCase(),
                href: role === 'lnk' ? shortHref(el.getAttribute('href'), '') : null
            });
        }
        return { total: matches.length, matches: results };
    }

    // MARK: - Action Execution Helpers

    function resolveTarget(step) {
        if (step.ref) {
            const refKey = normalizeRef(step.ref);
            const weak = refToEl.get(refKey);
            const el = weak ? weak.deref() : null;
            if (el && el.isConnected) return el;
            throw new Error('REF_STALE:' + step.ref);
        }
        if (step.find && typeof step.find === 'object') {
            const matches = findElements(step.find);
            const nth = typeof step.find.nth === 'number' ? step.find.nth : 0;
            const target = nth < 0 ? matches[matches.length + nth] : matches[nth];
            if (target) {
                getOrAssignRef(target);
                return target;
            }
            throw new Error('LOCATOR_NOT_FOUND:' + JSON.stringify(step.find));
        }
        if (step.selector) {
            const el = document.querySelector(step.selector);
            if (el) return el;
            throw new Error('SELECTOR_NOT_FOUND:' + step.selector);
        }
        throw new Error('MISSING_TARGET');
    }

    function findPrimaryScrollContainer() {
        const docScroll = document.scrollingElement || document.documentElement;
        if (docScroll && docScroll.scrollHeight > (window.innerHeight || 800) + 20) {
            const bodyStyle = document.body ? window.getComputedStyle(document.body) : null;
            if (!bodyStyle || bodyStyle.overflowY !== 'hidden') {
                return docScroll;
            }
        }
        let best = null;
        let bestArea = 0;
        const vw = window.innerWidth || 1280;
        const vh = window.innerHeight || 800;
        const all = document.querySelectorAll('main, [role="main"], div, section, article');
        const cap = Math.min(all.length, 400);
        for (let i = 0; i < cap; i++) {
            const el = all[i];
            if (el.scrollHeight <= el.clientHeight + 24) continue;
            const st = window.getComputedStyle(el);
            if (!st) continue;
            if (st.overflowY !== 'auto' && st.overflowY !== 'scroll' && st.overflowY !== 'overlay') continue;
            const r = el.getBoundingClientRect();
            if (r.width < vw * 0.25 || r.height < vh * 0.25) continue;
            const area = r.width * r.height;
            if (area > bestArea) {
                bestArea = area;
                best = el;
            }
        }
        return best || docScroll;
    }

    function setNativeValue(el, value) {
        const proto = el.tagName === 'TEXTAREA'
            ? window.HTMLTextAreaElement.prototype
            : (el.tagName === 'SELECT' ? window.HTMLSelectElement.prototype : window.HTMLInputElement.prototype);
        const desc = Object.getOwnPropertyDescriptor(proto, 'value');
        el.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, cancelable: true, inputType: 'insertText', data: value }));
        if (desc && desc.set) {
            desc.set.call(el, value);
        } else {
            el.value = value;
        }
        el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: value }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
    }

    function editContentEditable(el, text, append) {
        el.focus && el.focus({ preventScroll: true });
        try {
            const sel = window.getSelection();
            const range = document.createRange();
            range.selectNodeContents(el);
            if (append) {
                range.collapse(false);
            }
            if (sel) {
                sel.removeAllRanges();
                sel.addRange(range);
            }
        } catch (_) {}

        const beforeText = el.textContent || '';
        el.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, cancelable: true, inputType: 'insertText', data: text }));

        let inserted = false;
        try {
            if (!append) {
                document.execCommand('selectAll', false, null);
            }
            inserted = document.execCommand('insertText', false, text);
        } catch (_) {
            inserted = false;
        }

        const expected = append ? (beforeText + text) : text;
        if (!inserted || (el.textContent || '') !== expected) {
            el.textContent = expected;
            el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: text }));
        }
    }

    function dispatchPointerClick(el, isDouble) {
        el.scrollIntoView({ block: 'center', inline: 'nearest' });
        const rect = el.getBoundingClientRect();
        const cx = Math.round(rect.left + rect.width * 0.5);
        const cy = Math.round(rect.top + rect.height * 0.5);
        const common = {
            bubbles: true,
            cancelable: true,
            composed: true,
            view: window,
            clientX: cx,
            clientY: cy,
            button: 0,
            buttons: 1
        };

        if (typeof PointerEvent === 'function') {
            el.dispatchEvent(new PointerEvent('pointerover', Object.assign({ pointerId: 1, pointerType: 'mouse' }, common)));
            el.dispatchEvent(new PointerEvent('pointerenter', Object.assign({ pointerId: 1, pointerType: 'mouse', bubbles: false }, common)));
            el.dispatchEvent(new PointerEvent('pointermove', Object.assign({ pointerId: 1, pointerType: 'mouse' }, common)));
        }
        el.dispatchEvent(new MouseEvent('mouseover', common));
        el.dispatchEvent(new MouseEvent('mouseenter', Object.assign({}, common, { bubbles: false })));
        el.dispatchEvent(new MouseEvent('mousemove', common));

        if (typeof PointerEvent === 'function') {
            el.dispatchEvent(new PointerEvent('pointerdown', Object.assign({ pointerId: 1, pointerType: 'mouse' }, common)));
        }
        const mouseDownNotPrevented = el.dispatchEvent(new MouseEvent('mousedown', common));
        if (mouseDownNotPrevented && typeof el.focus === 'function') {
            el.focus({ preventScroll: true });
        }

        const upInit = Object.assign({}, common, { buttons: 0 });
        if (typeof PointerEvent === 'function') {
            el.dispatchEvent(new PointerEvent('pointerup', Object.assign({ pointerId: 1, pointerType: 'mouse' }, upInit)));
        }
        el.dispatchEvent(new MouseEvent('mouseup', upInit));

        if (isDouble) {
            el.dispatchEvent(new MouseEvent('click', Object.assign({}, upInit, { detail: 1 })));
            el.dispatchEvent(new MouseEvent('click', Object.assign({}, upInit, { detail: 2 })));
            el.dispatchEvent(new MouseEvent('dblclick', Object.assign({}, upInit, { detail: 2 })));
        } else if (typeof el.click === 'function') {
            el.click();
        } else {
            el.dispatchEvent(new MouseEvent('click', Object.assign({}, upInit, { detail: 1 })));
        }

        return { x: cx, y: cy };
    }

    function parseKeySpec(rawKey) {
        const tokens = String(rawKey || 'Enter').split('+').map(s => s.trim()).filter(Boolean);
        let metaKey = false;
        let ctrlKey = false;
        let altKey = false;
        let shiftKey = false;
        let key = 'Enter';

        for (let i = 0; i < tokens.length; i++) {
            const t = tokens[i];
            const lower = t.toLowerCase();
            if (i < tokens.length - 1) {
                if (lower === 'meta' || lower === 'cmd' || lower === 'command') { metaKey = true; continue; }
                if (lower === 'ctrl' || lower === 'control') { ctrlKey = true; continue; }
                if (lower === 'alt' || lower === 'option') { altKey = true; continue; }
                if (lower === 'shift') { shiftKey = true; continue; }
            }
            key = t;
        }

        const specialCodes = {
            Enter: 'Enter',
            Escape: 'Escape',
            Esc: 'Escape',
            Tab: 'Tab',
            Backspace: 'Backspace',
            Delete: 'Delete',
            Space: 'Space',
            ' ': 'Space',
            ArrowUp: 'ArrowUp',
            ArrowDown: 'ArrowDown',
            ArrowLeft: 'ArrowLeft',
            ArrowRight: 'ArrowRight',
            Home: 'Home',
            End: 'End',
            PageUp: 'PageUp',
            PageDown: 'PageDown'
        };
        if (key === 'Esc') key = 'Escape';
        if (key === 'Space') key = ' ';
        let code = specialCodes[key] || key;
        if (key.length === 1) {
            if (/^[a-zA-Z]$/.test(key)) code = 'Key' + key.toUpperCase();
            else if (/^[0-9]$/.test(key)) code = 'Digit' + key;
        }
        return { key, code, metaKey, ctrlKey, altKey, shiftKey };
    }

    function waitForIdle(quietMs, timeoutMs) {
        return new Promise(resolve => {
            let done = false;
            let quietTimer = null;
            let maxTimer = null;
            const finish = () => {
                if (done) return;
                done = true;
                if (quietTimer) clearTimeout(quietTimer);
                if (maxTimer) clearTimeout(maxTimer);
                observer.disconnect();
                resolve();
            };
            const bump = () => {
                if (quietTimer) clearTimeout(quietTimer);
                quietTimer = setTimeout(finish, quietMs);
            };
            const observer = new MutationObserver(bump);
            observer.observe(document.documentElement || document.body, {
                childList: true,
                subtree: true,
                attributes: true
            });
            bump();
            maxTimer = setTimeout(finish, timeoutMs);
        });
    }

    function waitForCondition(predicate, timeoutMs) {
        return new Promise((resolve, reject) => {
            if (predicate()) return resolve();
            const start = Date.now();
            const timer = setInterval(() => {
                if (predicate()) {
                    clearInterval(timer);
                    resolve();
                } else if (Date.now() - start >= timeoutMs) {
                    clearInterval(timer);
                    reject(new Error('WAIT_TIMEOUT'));
                }
            }, 35);
        });
    }

    function matchesURLPattern(href, pattern) {
        if (!pattern) return false;
        const p = String(pattern);
        if (!p.includes('*')) return href.includes(p);
        const escaped = p.replace(/[.+?^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '.*');
        try {
            return new RegExp(escaped).test(href);
        } catch (_) {
            return href.includes(p);
        }
    }

    async function typeWithDelay(el, text, delayMs) {
        const ms = Math.max(1, Math.min(Number(delayMs) || 20, 200));
        el.focus && el.focus({ preventScroll: true });
        for (let i = 0; i < text.length; i++) {
            const ch = text[i];
            const spec = parseKeySpec(ch);
            const kInit = Object.assign({ bubbles: true, cancelable: true, composed: true }, spec);
            el.dispatchEvent(new KeyboardEvent('keydown', kInit));
            el.dispatchEvent(new KeyboardEvent('keypress', kInit));
            if (el.isContentEditable) {
                editContentEditable(el, ch, true);
            } else {
                const proto = el.tagName === 'TEXTAREA'
                    ? window.HTMLTextAreaElement.prototype
                    : window.HTMLInputElement.prototype;
                const desc = Object.getOwnPropertyDescriptor(proto, 'value');
                const nextVal = (el.value || '') + ch;
                el.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, cancelable: true, inputType: 'insertText', data: ch }));
                if (desc && desc.set) desc.set.call(el, nextVal);
                else el.value = nextVal;
                el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: ch }));
            }
            el.dispatchEvent(new KeyboardEvent('keyup', kInit));
            if (i + 1 < text.length) {
                await new Promise(r => setTimeout(r, ms));
            }
        }
        el.dispatchEvent(new Event('change', { bubbles: true }));
    }

    function dispatchContextMenu(el) {
        el.scrollIntoView({ block: 'center', inline: 'nearest' });
        const rect = el.getBoundingClientRect();
        const cx = Math.round(rect.left + rect.width * 0.5);
        const cy = Math.round(rect.top + rect.height * 0.5);
        const init = {
            bubbles: true, cancelable: true, composed: true, view: window,
            clientX: cx, clientY: cy, button: 2, buttons: 2
        };
        if (typeof PointerEvent === 'function') {
            el.dispatchEvent(new PointerEvent('pointerdown', Object.assign({ pointerId: 1, pointerType: 'mouse' }, init)));
        }
        el.dispatchEvent(new MouseEvent('mousedown', init));
        el.dispatchEvent(new MouseEvent('mouseup', Object.assign({}, init, { buttons: 0 })));
        el.dispatchEvent(new MouseEvent('contextmenu', Object.assign({}, init, { buttons: 0 })));
        return { x: cx, y: cy };
    }

    async function dispatchDrag(sourceEl, step) {
        sourceEl.scrollIntoView({ block: 'center', inline: 'nearest' });
        const sr = sourceEl.getBoundingClientRect();
        const sx = Math.round(sr.left + sr.width * 0.5);
        const sy = Math.round(sr.top + sr.height * 0.5);

        let tx = sx + Number(step.dx || 0);
        let ty = sy + Number(step.dy || 0);
        let targetEl = null;

        if (step.to_ref || step.to_selector) {
            targetEl = resolveTarget({ ref: step.to_ref, selector: step.to_selector });
            targetEl.scrollIntoView({ block: 'center', inline: 'nearest' });
            const tr = targetEl.getBoundingClientRect();
            tx = Math.round(tr.left + tr.width * 0.5);
            ty = Math.round(tr.top + tr.height * 0.5);
        }

        const dt = typeof DataTransfer === 'function' ? new DataTransfer() : null;
        const downInit = { bubbles: true, cancelable: true, composed: true, view: window, clientX: sx, clientY: sy, button: 0, buttons: 1 };
        if (typeof PointerEvent === 'function') {
            sourceEl.dispatchEvent(new PointerEvent('pointerdown', Object.assign({ pointerId: 1, pointerType: 'mouse' }, downInit)));
        }
        sourceEl.dispatchEvent(new MouseEvent('mousedown', downInit));
        if (typeof DragEvent === 'function') {
            sourceEl.dispatchEvent(new DragEvent('dragstart', { bubbles: true, cancelable: true, composed: true, clientX: sx, clientY: sy, dataTransfer: dt }));
        }

        const stepsCount = 5;
        for (let k = 1; k <= stepsCount; k++) {
            const mx = Math.round(sx + ((tx - sx) * k) / stepsCount);
            const my = Math.round(sy + ((ty - sy) * k) / stepsCount);
            const moveEl = document.elementFromPoint(mx, my) || targetEl || sourceEl;
            const moveInit = { bubbles: true, cancelable: true, composed: true, view: window, clientX: mx, clientY: my, buttons: 1 };
            if (typeof PointerEvent === 'function') {
                moveEl.dispatchEvent(new PointerEvent('pointermove', Object.assign({ pointerId: 1, pointerType: 'mouse' }, moveInit)));
            }
            moveEl.dispatchEvent(new MouseEvent('mousemove', moveInit));
            if (typeof DragEvent === 'function') {
                moveEl.dispatchEvent(new DragEvent('dragover', { bubbles: true, cancelable: true, composed: true, clientX: mx, clientY: my, dataTransfer: dt }));
            }
            await new Promise(r => setTimeout(r, 12));
        }

        const dropTarget = targetEl || document.elementFromPoint(tx, ty) || sourceEl;
        const upInit = { bubbles: true, cancelable: true, composed: true, view: window, clientX: tx, clientY: ty, button: 0, buttons: 0 };
        if (typeof DragEvent === 'function') {
            dropTarget.dispatchEvent(new DragEvent('drop', { bubbles: true, cancelable: true, composed: true, clientX: tx, clientY: ty, dataTransfer: dt }));
            sourceEl.dispatchEvent(new DragEvent('dragend', { bubbles: true, cancelable: true, composed: true, clientX: tx, clientY: ty, dataTransfer: dt }));
        }
        if (typeof PointerEvent === 'function') {
            dropTarget.dispatchEvent(new PointerEvent('pointerup', Object.assign({ pointerId: 1, pointerType: 'mouse' }, upInit)));
        }
        dropTarget.dispatchEvent(new MouseEvent('mouseup', upInit));
        return { x: tx, y: ty };
    }

    function clickAtPoint(x, y) {
        const cx = Math.round(Number(x));
        const cy = Math.round(Number(y));
        const target = document.elementFromPoint(cx, cy) || document.body;
        if (!target) throw new Error('POINT_TARGET_NOT_FOUND:' + cx + ',' + cy);
        const common = {
            bubbles: true, cancelable: true, composed: true, view: window,
            clientX: cx, clientY: cy, button: 0, buttons: 1
        };
        if (typeof PointerEvent === 'function') {
            target.dispatchEvent(new PointerEvent('pointerdown', Object.assign({ pointerId: 1, pointerType: 'mouse' }, common)));
        }
        target.dispatchEvent(new MouseEvent('mousedown', common));
        target.focus && target.focus({ preventScroll: true });
        const upInit = Object.assign({}, common, { buttons: 0 });
        if (typeof PointerEvent === 'function') {
            target.dispatchEvent(new PointerEvent('pointerup', Object.assign({ pointerId: 1, pointerType: 'mouse' }, upInit)));
        }
        target.dispatchEvent(new MouseEvent('mouseup', upInit));
        target.dispatchEvent(new MouseEvent('click', Object.assign({}, upInit, { detail: 1 })));
        return { x: cx, y: cy };
    }

    // MARK: - Batch Execution

    async function execBatch(steps, batchId) {
        const start = performance.now();
        const startHref = location.href;
        let executed = 0;
        let lastPointer = null;

        for (let i = 0; i < steps.length; i++) {
            if (batchId && window.__linoAgentAbortedBatch === batchId) {
                return {
                    ok: false,
                    aborted: true,
                    executed,
                    elapsedMs: Math.round(performance.now() - start),
                    failedStep: i,
                    error: 'BATCH_ABORTED_AFTER_DIALOG',
                    urlChanged: location.href !== startHref,
                    lastPointer
                };
            }
            const step = steps[i];
            const op = step.op;
            try {
                if (op === 'wait') {
                    const timeoutMs = step.timeout_ms || 5000;
                    if (step.until === 'idle') {
                        await waitForIdle(180, timeoutMs);
                    } else if (step.until === 'selector' && step.selector) {
                        await waitForCondition(() => {
                            const found = document.querySelector(step.selector);
                            return Boolean(found) && !isHiddenSubtree(found);
                        }, timeoutMs);
                    } else if (step.until === 'hidden' && step.selector) {
                        await waitForCondition(() => {
                            const found = document.querySelector(step.selector);
                            return !found || isHiddenSubtree(found);
                        }, timeoutMs);
                    } else if (step.until === 'text' && step.text) {
                        await waitForCondition(() => (document.body && document.body.textContent || '').includes(step.text), timeoutMs);
                    } else if (step.until === 'text_gone' && step.text) {
                        await waitForCondition(() => !(document.body && document.body.textContent || '').includes(step.text), timeoutMs);
                    } else if (step.until === 'url' && (step.url || step.text)) {
                        const pat = step.url || step.text;
                        await waitForCondition(() => matchesURLPattern(location.href, pat), timeoutMs);
                    } else if (step.until === 'ms' || step.ms !== undefined) {
                        const ms = Math.max(0, Math.min(Number(step.ms || timeoutMs) || 250, 30000));
                        await new Promise(r => setTimeout(r, ms));
                    } else {
                        await new Promise(r => setTimeout(r, Math.min(timeoutMs, 250)));
                    }
                    executed++;
                    continue;
                }

                if (op === 'click_xy') {
                    if (step.x === undefined || step.y === undefined) {
                        throw new Error('MISSING_COORDINATES');
                    }
                    const pt = clickAtPoint(step.x, step.y);
                    lastPointer = { x: pt.x, y: pt.y, op };
                    executed++;
                    continue;
                }

                if (op === 'scroll') {
                    const hasExplicitDelta = step.dy !== undefined || step.dx !== undefined || Boolean(step.direction);
                    if ((step.ref || step.selector || step.find) && !hasExplicitDelta) {
                        const el = resolveTarget(step);
                        el.scrollIntoView({ block: 'center', inline: 'nearest' });
                        const r = el.getBoundingClientRect();
                        lastPointer = { x: Math.round(r.left + r.width * 0.5), y: Math.round(r.top + r.height * 0.5), op };
                    } else {
                        const container = (step.ref || step.selector || step.find)
                            ? resolveTarget(step)
                            : findPrimaryScrollContainer();
                        const amountY = step.dy !== undefined
                            ? Number(step.dy)
                            : (step.direction === 'up' ? -520 : (step.direction === 'down' || !step.direction ? 520 : 0));
                        const amountX = step.dx !== undefined
                            ? Number(step.dx)
                            : (step.direction === 'left' ? -400 : (step.direction === 'right' ? 400 : 0));

                        if (container && container !== document.scrollingElement && container !== document.documentElement && container !== document.body) {
                            container.scrollBy(amountX, amountY);
                        } else {
                            window.scrollBy(amountX, amountY);
                        }
                    }
                    executed++;
                    continue;
                }

                if (op === 'press') {
                    const target = (step.ref || step.selector || step.find)
                        ? resolveTarget(step)
                        : (document.activeElement || document.body);
                    if (target && typeof target.focus === 'function' && target !== document.activeElement) {
                        target.focus({ preventScroll: true });
                    }
                    const spec = parseKeySpec(step.key || 'Enter');
                    const init = Object.assign({ bubbles: true, cancelable: true, composed: true }, spec);
                    const keydownNotCancelled = target.dispatchEvent(new KeyboardEvent('keydown', init));
                    if (spec.key.length === 1 && !spec.metaKey && !spec.ctrlKey && !spec.altKey) {
                        target.dispatchEvent(new KeyboardEvent('keypress', init));
                    }
                    // Handle common editing shortcuts natively when not cancelled
                    if (keydownNotCancelled) {
                        if ((spec.metaKey || spec.ctrlKey) && spec.key.toLowerCase() === 'a') {
                            if (typeof target.select === 'function') {
                                target.select();
                            } else if (target.isContentEditable) {
                                try { document.execCommand('selectAll', false, null); } catch (_) {}
                            }
                        } else if (spec.key === 'Enter' && !spec.shiftKey && target.form) {
                            if (typeof target.form.requestSubmit === 'function') {
                                target.form.requestSubmit();
                            } else {
                                target.form.submit();
                            }
                        }
                    }
                    target.dispatchEvent(new KeyboardEvent('keyup', init));
                    executed++;
                    continue;
                }

                const el = resolveTarget(step);
                if (op === 'click' || op === 'dblclick') {
                    const pt = dispatchPointerClick(el, op === 'dblclick');
                    lastPointer = { x: pt.x, y: pt.y, op };
                } else if (op === 'contextmenu') {
                    const pt = dispatchContextMenu(el);
                    lastPointer = { x: pt.x, y: pt.y, op };
                } else if (op === 'drag') {
                    const pt = await dispatchDrag(el, step);
                    lastPointer = { x: pt.x, y: pt.y, op };
                } else {
                    el.scrollIntoView({ block: 'center', inline: 'nearest' });
                    const elRect = el.getBoundingClientRect();
                    lastPointer = {
                        x: Math.round(elRect.left + elRect.width * 0.5),
                        y: Math.round(elRect.top + elRect.height * 0.5),
                        op
                    };

                    if (op === 'hover') {
                        const common = {
                            bubbles: true, cancelable: true, composed: true,
                            clientX: lastPointer.x, clientY: lastPointer.y
                        };
                        if (typeof PointerEvent === 'function') {
                            el.dispatchEvent(new PointerEvent('pointerover', Object.assign({ pointerId: 1, pointerType: 'mouse' }, common)));
                            el.dispatchEvent(new PointerEvent('pointermove', Object.assign({ pointerId: 1, pointerType: 'mouse' }, common)));
                        }
                        el.dispatchEvent(new MouseEvent('mouseover', common));
                        el.dispatchEvent(new MouseEvent('mouseenter', Object.assign({}, common, { bubbles: false })));
                        el.dispatchEvent(new MouseEvent('mousemove', common));
                    } else if (op === 'fill') {
                        const txt = step.text !== undefined ? String(step.text) : '';
                        el.focus && el.focus({ preventScroll: true });
                        if (el.isContentEditable) {
                            editContentEditable(el, txt, false);
                        } else {
                            setNativeValue(el, txt);
                        }
                    } else if (op === 'type') {
                        const txt = step.text !== undefined ? String(step.text) : '';
                        if (step.delay_ms && Number(step.delay_ms) > 0) {
                            await typeWithDelay(el, txt, step.delay_ms);
                        } else {
                            el.focus && el.focus({ preventScroll: true });
                            if (el.isContentEditable) {
                                editContentEditable(el, txt, true);
                            } else {
                                setNativeValue(el, (el.value || '') + txt);
                            }
                        }
                    } else if (op === 'select') {
                        el.focus && el.focus({ preventScroll: true });
                        const val = step.value !== undefined ? String(step.value) : String(step.text || '');
                        let matched = false;
                        if (el.options) {
                            for (const opt of el.options) {
                                if (opt.value === val || cleanText(opt.text, 96) === val) {
                                    el.value = opt.value;
                                    matched = true;
                                    break;
                                }
                            }
                        }
                        if (!matched) el.value = val;
                        el.dispatchEvent(new Event('input', { bubbles: true }));
                        el.dispatchEvent(new Event('change', { bubbles: true }));
                    } else if (op === 'check') {
                        const desired = step.checked !== undefined ? Boolean(step.checked) : true;
                        const isCurrentlyChecked = Boolean(el.checked || el.getAttribute('aria-checked') === 'true');
                        if (isCurrentlyChecked !== desired) {
                            dispatchPointerClick(el, false);
                        }
                    } else {
                        throw new Error('UNKNOWN_OP:' + op);
                    }
                }

                executed++;
            } catch (err) {
                return {
                    ok: false,
                    executed,
                    elapsedMs: Math.round(performance.now() - start),
                    failedStep: i,
                    error: String(err && err.message ? err.message : err),
                    urlChanged: location.href !== startHref
                };
            }
        }

        return {
            ok: true,
            executed,
            elapsedMs: Math.round(performance.now() - start),
            urlChanged: location.href !== startHref,
            lastPointer
        };
    }

    async function execAndSnap(steps, snapOpts) {
        snapOpts = snapOpts || {};
        const batch = await execBatch(steps, snapOpts.batchId || null);
        if (snapOpts.returnMode === 'none') {
            return { batch, snap: null };
        }
        if (!batch.ok) {
            if (batch.error && batch.error.indexOf('REF_STALE:') === 0) {
                return { batch, snap: snapshot(snapOpts) };
            }
            return { batch, snap: null };
        }
        // Flush microtasks / SPA state updates without relying on rAF (which stalls in offscreen WKWebView)
        await new Promise(resolve => setTimeout(resolve, 30));
        return { batch, snap: snapshot(snapOpts) };
    }

    // MARK: - Readability-Grade Page Content Extractor

    function pickReadContainer(scope) {
        if (scope) {
            const scopeRef = normalizeRef(scope);
            if (refToEl.has(scopeRef)) {
                const scoped = refToEl.get(scopeRef).deref();
                if (scoped && scoped.isConnected) return scoped;
            }
            try {
                const found = document.querySelector(scope);
                if (found) return found;
            } catch (_) {}
        }

        const body = document.body || document.documentElement;
        if (!body) return null;

        // Only narrow to <article> when there is a SINGLE dominant article (never truncate multi-post feeds!)
        const articles = Array.from(document.querySelectorAll('article')).filter(a => !isHiddenSubtree(a));
        if (articles.length === 1) {
            const bodyLen = (body.textContent || '').trim().length;
            const artLen = (articles[0].textContent || '').trim().length;
            if (bodyLen === 0 || artLen >= bodyLen * 0.35) {
                return articles[0];
            }
        }

        const main = document.querySelector('main') || document.querySelector('[role="main"]');
        if (main && !isHiddenSubtree(main)) {
            return main;
        }
        return body;
    }

    function formatTableMarkdown(tableEl) {
        const rows = [];
        tableEl.querySelectorAll('tr').forEach(tr => {
            if (isHiddenSubtree(tr)) return;
            const cells = [];
            for (let c = tr.firstElementChild; c; c = c.nextElementSibling) {
                if (c.tagName === 'TD' || c.tagName === 'TH') {
                    cells.push(visibleTextOf(c, 120).replace(/\|/g, '\\|'));
                }
            }
            if (cells.length && cells.some(Boolean)) {
                rows.push(cells);
            }
        });
        if (!rows.length) return '';
        const colCount = Math.max(...rows.map(r => r.length));
        const normalized = rows.map(r => {
            while (r.length < colCount) r.push('');
            return '| ' + r.join(' | ') + ' |';
        });
        const sep = '| ' + Array(colCount).fill('---').join(' | ') + ' |';
        normalized.splice(1, 0, sep);
        return '\n' + normalized.join('\n') + '\n';
    }

    function read(opts) {
        opts = opts || {};
        const maxChars = opts.maxChars || 5000;
        const offset = Math.max(0, opts.offset || 0);
        const includeLinks = Boolean(opts.includeLinks);
        const container = pickReadContainer(opts.scope);

        if (!container) {
            return {
                url: location.href,
                title: document.title || '',
                text: '',
                totalChars: 0,
                offset: 0,
                nextOffset: 0,
                truncated: false
            };
        }

        const lines = [];
        let lastLine = '';

        function pushLine(line) {
            if (!line) {
                if (lines.length && lines[lines.length - 1] !== '') {
                    lines.push('');
                }
                return;
            }
            if (line === lastLine) return;
            lastLine = line;
            lines.push(line);
        }

        function walk(node, insideArticle) {
            if (!node) return;
            if (node.nodeType === 3) {
                const t = cleanText(node.nodeValue);
                if (t) pushLine(t);
                return;
            }
            if (node.nodeType !== 1) return;
            if (node.id === SOM_OVERLAY_ID) return;
            const tag = node.tagName;
            if (READ_HARD_SKIP_TAGS.has(tag) || node.hidden || node.getAttribute('aria-hidden') === 'true') return;

            const role = (node.getAttribute('role') || '').toLowerCase();
            if (role === 'navigation' || role === 'contentinfo') return;
            // Skip page-level banner/header/aside chrome, but preserve <header> inside <article>
            if (!insideArticle && !opts.scope && (tag === 'HEADER' || tag === 'ASIDE' || role === 'banner' || role === 'complementary')) {
                return;
            }

            const style = window.getComputedStyle(node);
            if (style && (style.display === 'none' || style.visibility === 'hidden')) return;

            if (HEADING_TAGS.has(tag)) {
                const level = '#'.repeat(Number(tag[1]));
                const t = visibleTextOf(node, 200);
                if (t) pushLine('\n' + level + ' ' + t + '\n');
                return;
            }
            if (tag === 'TABLE') {
                const md = formatTableMarkdown(node);
                if (md) pushLine(md);
                return;
            }
            if (tag === 'IMG') {
                const alt = cleanText(node.getAttribute('alt'), 120);
                if (alt) pushLine('![' + alt + ']');
                return;
            }
            if (tag === 'LI') {
                const t = visibleTextOf(node, 400);
                if (t) pushLine('- ' + t);
                return;
            }
            if (tag === 'DT') {
                const t = visibleTextOf(node, 160);
                if (t) pushLine('**' + t + '**');
                return;
            }
            if (tag === 'DD') {
                const t = visibleTextOf(node, 400);
                if (t) pushLine(': ' + t);
                return;
            }
            if (tag === 'PRE') {
                const t = (node.textContent || '').trim();
                if (t) pushLine('```\n' + t + '\n```');
                return;
            }
            if (tag === 'BLOCKQUOTE') {
                const t = visibleTextOf(node, 600);
                if (t) pushLine('> ' + t);
                return;
            }
            if (tag === 'A' && includeLinks && node.getAttribute('href')) {
                const t = visibleTextOf(node, 160);
                const href = shortHref(node.getAttribute('href'), t);
                if (t && href) {
                    pushLine('[' + t + '](' + href + ')');
                    return;
                }
            }

            const nextInsideArticle = insideArticle || tag === 'ARTICLE';
            const isBlock = tag === 'P' || tag === 'DIV' || tag === 'SECTION' || tag === 'ARTICLE';
            const before = lines.length;
            if (node.shadowRoot) {
                for (let c = node.shadowRoot.firstChild; c; c = c.nextSibling) walk(c, nextInsideArticle);
            }
            for (let c = node.firstChild; c; c = c.nextSibling) walk(c, nextInsideArticle);
            if (isBlock && lines.length > before) pushLine('');
        }

        walk(container, container.tagName === 'ARTICLE');
        const full = lines.join('\n').replace(/\n{3,}/g, '\n\n').trim();
        const totalChars = full.length;
        const safeOffset = Math.min(offset, totalChars);
        const slice = full.slice(safeOffset, safeOffset + maxChars);
        const nextOffset = safeOffset + slice.length;
        const truncated = nextOffset < totalChars;
        const text = truncated
            ? slice + '\n...[' + safeOffset + '..' + nextOffset + '/' + totalChars + ', use --offset ' + nextOffset + ']'
            : slice;

        return {
            url: location.href,
            title: document.title || '',
            text,
            totalChars,
            offset: safeOffset,
            nextOffset,
            truncated
        };
    }

    // MARK: - Set-of-Marks Visual Annotation Overlay

    function clearAnnotations() {
        const existing = document.getElementById(SOM_OVERLAY_ID);
        if (existing && existing.parentNode) {
            existing.parentNode.removeChild(existing);
        }
        return true;
    }

    function annotate(opts) {
        clearAnnotations();
        // Ensure viewport interactive elements have fresh refs
        const snapRes = snapshot(Object.assign({ detail: 'interactive', viewport: true }, opts || {}));
        const vw = window.innerWidth || 1280;
        const vh = window.innerHeight || 800;

        const overlay = document.createElement('div');
        overlay.id = SOM_OVERLAY_ID;
        overlay.setAttribute('aria-hidden', 'true');
        overlay.style.cssText = 'position:fixed;inset:0;pointer-events:none;z-index:2147483647;overflow:hidden;';

        const placed = [];
        let count = 0;

        for (let i = 0; i < snapRes.nodes.length; i++) {
            const n = snapRes.nodes[i];
            if (!n.ref) continue;
            const weak = refToEl.get(n.ref);
            const el = weak ? weak.deref() : null;
            if (!el || !el.isConnected) continue;
            const rect = el.getBoundingClientRect();
            if (!isInViewport(rect, vw, vh) || rect.width < 2 || rect.height < 2) continue;

            // Subtle outline around the target element
            const box = document.createElement('div');
            box.style.cssText =
                'position:fixed;box-sizing:border-box;border:1.5px solid rgba(220,38,38,0.85);' +
                'border-radius:3px;pointer-events:none;' +
                'left:' + Math.max(0, Math.round(rect.left)) + 'px;' +
                'top:' + Math.max(0, Math.round(rect.top)) + 'px;' +
                'width:' + Math.round(rect.width) + 'px;' +
                'height:' + Math.round(rect.height) + 'px;';
            overlay.appendChild(box);

            // Compact high-contrast pill tag with light overlap nudging
            let lx = Math.max(2, Math.min(vw - 38, Math.round(rect.left)));
            let ly = Math.max(2, Math.min(vh - 18, Math.round(rect.top) - 1));
            for (let p = 0; p < placed.length; p++) {
                if (Math.abs(placed[p].x - lx) < 28 && Math.abs(placed[p].y - ly) < 16) {
                    ly = Math.min(vh - 18, ly + 15);
                }
            }
            placed.push({ x: lx, y: ly });

            const badge = document.createElement('div');
            badge.textContent = n.ref;
            badge.style.cssText =
                'position:fixed;left:' + lx + 'px;top:' + ly + 'px;' +
                'background:#dc2626;color:#fff;font:700 10px/13px -apple-system,monospace;' +
                'padding:1px 4px;border-radius:3px;box-shadow:0 1px 2px rgba(0,0,0,0.45);' +
                'white-space:nowrap;pointer-events:none;';
            overlay.appendChild(badge);
            count++;
        }

        (document.documentElement || document.body).appendChild(overlay);
        return { annotated: count, snap: snapRes };
    }

    // MARK: - Precision Inspection (getInfo & getElementRect)

    function getInfo(targetSpec) {
        const el = resolveTarget(targetSpec || {});
        const ref = getOrAssignRef(el);
        const rect = el.getBoundingClientRect();
        const inputType = el.tagName === 'INPUT' ? (el.getAttribute('type') || 'text').toLowerCase() : null;
        let value = null;
        if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') {
            value = inputType === 'password' ? (el.value ? '***' : '') : String(el.value || '');
        } else if (el.tagName === 'SELECT') {
            value = String(el.value || '');
        } else if (el.isContentEditable) {
            value = visibleTextOf(el, 4000);
        }

        const attrs = {};
        const keepAttrs = ['id', 'name', 'type', 'placeholder', 'aria-label', 'aria-expanded', 'aria-selected', 'aria-checked', 'role', 'href', 'src', 'title', 'data-testid'];
        for (let i = 0; i < keepAttrs.length; i++) {
            const k = keepAttrs[i];
            const v = el.getAttribute(k);
            if (v !== null && v !== '') attrs[k] = v;
        }

        return {
            ref,
            tag: el.tagName.toLowerCase(),
            role: shortRole(el, false),
            name: getAccessibleName(el),
            text: visibleTextOf(el, 4000),
            value,
            href: el.getAttribute('href') ? new URL(el.getAttribute('href'), location.href).href : null,
            disabled: Boolean(el.disabled || el.getAttribute('aria-disabled') === 'true'),
            checked: (el.tagName === 'INPUT' && (inputType === 'checkbox' || inputType === 'radio'))
                ? Boolean(el.checked)
                : (el.getAttribute('aria-checked') === null ? null : el.getAttribute('aria-checked') === 'true'),
            visible: isElementVisible(el, rect, el.tagName === 'INPUT'),
            rect: {
                x: Math.round(rect.left),
                y: Math.round(rect.top),
                width: Math.round(rect.width),
                height: Math.round(rect.height)
            },
            attributes: attrs
        };
    }

    function getElementRect(scope) {
        const vw = window.innerWidth || 1280;
        const vh = window.innerHeight || 800;
        const doc = document.documentElement;
        const body = document.body;
        const scrollWidth = Math.max(vw, (doc && doc.scrollWidth) || 0, (body && body.scrollWidth) || 0);
        const scrollHeight = Math.max(vh, (doc && doc.scrollHeight) || 0, (body && body.scrollHeight) || 0);
        if (!scope) {
            return { x: 0, y: 0, width: vw, height: vh, scrollWidth, scrollHeight };
        }
        const normalized = normalizeRef(scope);
        let el = null;
        if (refToEl.has(normalized)) {
            el = refToEl.get(normalized).deref();
        }
        if (!el) {
            try { el = document.querySelector(scope); } catch (_) {}
        }
        if (!el || !el.isConnected) {
            throw new Error('SCOPE_NOT_FOUND:' + scope);
        }
        el.scrollIntoView({ block: 'center', inline: 'nearest' });
        const r = el.getBoundingClientRect();
        const x = Math.max(0, Math.min(vw - 1, Math.round(r.left)));
        const y = Math.max(0, Math.min(vh - 1, Math.round(r.top)));
        const w = Math.max(1, Math.min(vw - x, Math.round(r.right - x)));
        const h = Math.max(1, Math.min(vh - y, Math.round(r.bottom - y)));
        return { x, y, width: w, height: h, scrollWidth, scrollHeight };
    }

    function getScrollMetrics() {
        const vw = window.innerWidth || 1280;
        const vh = window.innerHeight || 800;
        const doc = document.documentElement;
        const body = document.body;
        const scrollHeight = Math.max(vh, (doc && doc.scrollHeight) || 0, (body && body.scrollHeight) || 0);
        const scrollY = Math.round(window.scrollY || (doc && doc.scrollTop) || 0);
        return { vw, vh, scrollY, scrollHeight };
    }

    function setScrollY(y) {
        window.scrollTo(0, Math.max(0, Number(y) || 0));
        return Math.round(window.scrollY || 0);
    }

    window.__linoAgent = {
        version: 5,
        snapshot,
        snap: snapshot,
        find,
        getInfo,
        getElementRect,
        getScrollMetrics,
        setScrollY,
        execBatch,
        execAndSnap,
        read,
        annotate,
        clearAnnotations
    };
})();
