export type Locale = 'en' | 'zh';
export type PageKey = 'home' | 'docs' | 'agent' | 'compare' | 'changelog' | 'faq';

export interface PageMeta {
  title: string;
  description: string;
  ogAlt: string;
}

export interface FeaturePoint {
  title: string;
  body: string;
}

export interface FaqItem {
  id: string;
  question: string;
  answer: string;
}

export interface DocSection {
  id: string;
  title: string;
  paragraphs: string[];
  bullets?: string[];
  code?: {
    id: string;
    label: string;
    content: string;
  };
}

export interface CompareRow {
  feature: string;
  lino: string;
  safari: string;
  arc: string;
  orion: string;
  chrome: string;
}

export interface ChangelogEntry {
  version: string;
  tag: string;
  date: string;
  summary: string;
  items: { title: string; body: string }[];
}

export interface SiteCopy {
  lang: string;
  ogLocale: string;
  ogLocaleAlt: string;
  brandName: string;
  meta: Record<PageKey, PageMeta>;
  nav: {
    ariaLabel: string;
    docs: string;
    agent: string;
    compare: string;
    changelog: string;
    faq: string;
    download: string;
    langSwitchLabel: string;
    skipToContent: string;
    pageLabels: Record<PageKey, string>;
  };
  hero: {
    githubLabel: string;
    eyebrow: string;
    headline: string;
    subhead: string;
    primaryCta: string;
    intelLink: string;
    docsLink: string;
    requirement: string;
    screenshotAlt: string;
  };
  features: {
    heading: string;
    subheading: string;
    points: FeaturePoint[];
    gatekeeperHeading: string;
    gatekeeperNote: string;
    gatekeeperCmd: string;
    copyLabel: string;
    copiedLabel: string;
  };
  homeCompare: {
    heading: string;
    body: string;
    cta: string;
    agentCta: string;
  };
  homeFaq: {
    heading: string;
    subheading: string;
    moreLink: string;
    items: FaqItem[];
  };
  docsPage: {
    eyebrow: string;
    title: string;
    lead: string;
    tocLabel: string;
    installSteps: { title: string; body: string }[];
    sections: DocSection[];
  };
  agentPage: {
    eyebrow: string;
    title: string;
    lead: string;
    whyHeading: string;
    whyPoints: FeaturePoint[];
    setupHeading: string;
    setupLead: string;
    setupCmd: string;
    mcpHeading: string;
    mcpLead: string;
    mcpConfig: string;
    commandsHeading: string;
    commands: { cmd: string; desc: string }[];
    securityHeading: string;
    securityPoints: string[];
    skillLinkLabel: string;
    llmsLinkLabel: string;
  };
  comparePage: {
    eyebrow: string;
    title: string;
    lead: string;
    tableCaption: string;
    columns: {
      feature: string;
      lino: string;
      safari: string;
      arc: string;
      orion: string;
      chrome: string;
    };
    rows: CompareRow[];
    chooseLinoHeading: string;
    chooseLino: string[];
    chooseOtherHeading: string;
    chooseOther: string[];
  };
  changelogPage: {
    eyebrow: string;
    title: string;
    lead: string;
    githubReleasesLabel: string;
    rssLabel: string;
    entries: ChangelogEntry[];
  };
  faqPage: {
    eyebrow: string;
    title: string;
    lead: string;
    items: FaqItem[];
  };
  footer: {
    description: string;
    disambiguation: string;
    licenseLine: string;
    productLinks: { label: string; href: string }[];
    resourceLinks: { label: string; href: string; external?: boolean }[];
  };
}

export const LINKS = {
  repo: 'https://github.com/the-lino/LinoBrowser',
  releases: 'https://github.com/the-lino/LinoBrowser/releases',
  latestRelease: 'https://github.com/the-lino/LinoBrowser/releases/latest',
  org: 'https://github.com/the-lino',
  ora: 'https://github.com/the-ora/browser',
  linuxDo: 'https://linux.do/',
  license: 'https://github.com/the-lino/LinoBrowser/blob/main/LICENSE',
  notices: 'https://github.com/the-lino/LinoBrowser/blob/main/THIRD_PARTY_NOTICES.md',
};

export const copy: Record<Locale, SiteCopy> = {
  en: {
    lang: 'en',
    ogLocale: 'en_US',
    ogLocaleAlt: 'zh_CN',
    brandName: 'Lino Browser',
    meta: {
      home: {
        title: 'Lino Browser — Native macOS WebKit Browser',
        description:
          'Lino Browser is a free, open-source standalone macOS web browser built with Swift and WebKit — with isolated Spaces, per-space sing-box proxies & MCP.',
        ogAlt: 'Lino Browser — Native macOS WebKit browser with isolated Spaces and per-space sing-box proxies',
      },
      docs: {
        title: 'Docs & Install — Lino Browser for macOS',
        description:
          'Install Lino Browser on macOS 15+ (Apple Silicon & Intel), approve Gatekeeper first launch, configure per-space sing-box proxies, userscripts & builds.',
        ogAlt: 'Lino Browser documentation for macOS installation, Spaces, sing-box proxies, and userscripts',
      },
      agent: {
        title: 'AI Agent CLI & MCP (lino-agent) — Lino Browser',
        description:
          'Automate live macOS WebKit tabs with lino-agent v2.2 CLI and stdio MCP. Parallel tab leases, compact semantic trees, Space isolation, and human handoff.',
        ogAlt: 'lino-agent v2.2 CLI and MCP server for Lino Browser on macOS',
      },
      compare: {
        title: 'Lino Browser vs Safari, Arc, Orion & Chrome on macOS',
        description:
          'Objective comparison of Lino Browser against Safari, Arc, Orion, and Chrome across engine, Spaces, per-space sing-box proxies, userscripts, and AI MCP.',
        ogAlt: 'Lino Browser comparison with Safari, Arc, Orion, and Chrome on macOS',
      },
      changelog: {
        title: 'Changelog & Releases — Lino Browser',
        description:
          'Release notes for Lino Browser on macOS including v1.5.0 (Userscripts, Agent v2.2, Pinyin launcher), v1.4.0 (Passkeys), v1.3.0 (sing-box proxies), and v1.2.0.',
        ogAlt: 'Lino Browser macOS release notes and changelog',
      },
      faq: {
        title: 'FAQ — Lino Browser (Standalone macOS WebKit Browser)',
        description:
          'Answers about Lino Browser: standalone native macOS desktop app (distinct from Linoit & Lino AI Canvas), Gatekeeper signing, proxies, privacy & MCP.',
        ogAlt: 'Frequently asked questions about Lino Browser for macOS',
      },
    },
    nav: {
      ariaLabel: 'Primary',
      docs: 'Docs',
      agent: 'AI Agent',
      compare: 'Compare',
      changelog: 'Changelog',
      faq: 'FAQ',
      download: 'Download',
      langSwitchLabel: '中文',
      skipToContent: 'Skip to content',
      pageLabels: {
        home: 'Home',
        docs: 'Docs',
        agent: 'AI Agent & MCP',
        compare: 'Compare',
        changelog: 'Changelog',
        faq: 'FAQ',
      },
    },
    hero: {
      githubLabel: 'GitHub',
      eyebrow: 'Standalone native macOS WebKit browser · GPL-3.0',
      headline: 'Lino Browser. Where every click feels light.',
      subhead:
        'Lino Browser is a free, open-source standalone desktop browser for macOS built with SwiftUI, AppKit, and WebKit — featuring isolated Spaces, per-space sing-box proxies, built-in ad blocking, userscripts, and local AI agent MCP.',
      primaryCta: 'Download for macOS',
      intelLink: 'Intel DMG',
      docsLink: 'Read docs',
      requirement: 'macOS 15+ · Apple Silicon',
      screenshotAlt: 'Lino Browser standalone macOS WebKit browser window with sidebar Spaces and new tab launcher',
    },
    features: {
      heading: 'Built natively for macOS, engineered for multi-context work',
      subheading:
        'No bundled Chromium runtime. System WebKit performance paired with Space-level routing, privacy isolation, userscripts, and AI automation.',
      points: [
        {
          title: 'Per-space sing-box proxies',
          body: 'Bind Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, or SOCKS5 nodes and proxy chains independently to each Space, with bypass rules and one-click URL bar switching.',
        },
        {
          title: 'Isolated Spaces & environments',
          body: 'Separate tabs, cookies, storage, device presets, timezone, language, font isolation, and WebRTC IP leak protection per Space — decoupled from proxy choice.',
        },
        {
          title: 'Native WebKit, AdBlock & Passkeys',
          body: 'SwiftUI and AppKit over system WebKit with AdGuard/EasyList native content rules, Touch ID & hybrid QR passkeys, password autofill, and Picture in Picture.',
        },
        {
          title: 'Per-space Userscripts',
          body: 'Install Tampermonkey-style userscripts with per-Space activation and isolated script storage — extend sites cleanly without Chromium extension bloat.',
        },
        {
          title: 'lino-agent v2.2 CLI & stdio MCP',
          body: 'Let Claude Code, Cursor, Codex, or Antigravity drive live WebKit tabs over a local Unix socket with parallel tab leases, compact semantic trees, and human handoff.',
        },
        {
          title: 'Fast launcher & Sparkle 2 updates',
          body: 'Search favorites, pinned tabs, and Chinese titles by Pinyin right in the launcher, with RAM-scaled tab freezing and EdDSA-verified Sparkle 2 delta updates.',
        },
      ],
      gatekeeperHeading: 'First launch on macOS (ad-hoc signed)',
      gatekeeperNote:
        'Release builds are ad-hoc signed rather than Apple notarized. Approve once in Privacy & Security → Open Anyway, run the helper script inside the DMG, or execute:',
      gatekeeperCmd: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"',
      copyLabel: 'Copy',
      copiedLabel: 'Copied',
    },
    homeCompare: {
      heading: 'How Lino Browser compares on macOS',
      body: 'Want Safari-class native WebKit lightness with Arc-style Spaces, built-in per-Space sing-box proxies, userscripts, and a native MCP bridge for coding agents?',
      cta: 'Compare with Safari, Arc, Orion & Chrome',
      agentCta: 'Explore lino-agent CLI & MCP',
    },
    homeFaq: {
      heading: 'Frequently asked questions',
      subheading: 'Quick answers about what Lino Browser is, how it installs, and how it stays private.',
      moreLink: 'Read all FAQs',
      items: [
        {
          id: 'what-is-lino-browser',
          question: 'What is Lino Browser? Is it a standalone macOS browser?',
          answer:
            'Yes. Lino Browser (thelino.org) is a standalone, free, open-source native macOS desktop web browser built with SwiftUI, AppKit, and Apple WebKit. It installs as Lino.app in your Applications folder and is completely separate from Linoit web sticky notes and Lino AI Canvas.',
        },
        {
          id: 'why-gatekeeper',
          question: 'Why does macOS Gatekeeper warn on first launch, and is it safe?',
          answer:
            'Open-source GitHub release builds of Lino Browser are ad-hoc signed rather than Apple notarized. You can inspect every line of source code on GitHub (GPL-3.0) or build locally with XcodeGen. Approve Lino once via Privacy & Security → Open Anyway, the included DMG script, or xattr -dr com.apple.quarantine "/Applications/Lino.app". Subsequent Sparkle 2 updates are EdDSA-verified in-app and do not trigger Gatekeeper again.',
        },
        {
          id: 'per-space-proxy',
          question: 'How do per-space proxies work in Lino Browser?',
          answer:
            'Lino Browser embeds sing-box so each Space can route through its own Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, or SOCKS5 node or proxy chain without affecting other Spaces or system-wide network traffic. Proxy selection is decoupled from environment isolation and can be switched directly from the URL bar.',
        },
        {
          id: 'ai-agent-mcp',
          question: 'How can AI agents like Claude Code, Cursor, or Codex control Lino Browser?',
          answer:
            'Lino Browser ships with lino-agent v2.2 — a local CLI and stdio MCP server communicating over a Unix domain socket. Run "/Applications/Lino.app/Contents/Helpers/lino-agent" setup once to install ~/.local/bin/lino-agent and the lino-browser skill. Agents get parallel tab leases, low-token semantic trees, Space isolation, network logs, and explicit human handoff for CAPTCHA/2FA.',
        },
      ],
    },
    docsPage: {
      eyebrow: 'Documentation',
      title: 'Lino Browser Documentation for macOS',
      lead: 'Everything needed to install Lino Browser on macOS 15+, configure isolated Spaces and per-space sing-box proxies, run userscripts, connect AI agents, or build from source.',
      tocLabel: 'On this page',
      installSteps: [
        {
          title: 'Download the DMG for your Mac architecture',
          body: 'Download Lino-Browser-x.y.z.dmg for Apple Silicon (M1–M4) or Lino-Browser-x.y.z-intel.dmg for Intel (x86_64) Macs running macOS 15 or later.',
        },
        {
          title: 'Drag Lino.app into Applications',
          body: 'Open the downloaded disk image and drag Lino.app into your /Applications folder.',
        },
        {
          title: 'Approve first launch once (Gatekeeper)',
          body: 'Double-click the included helper script in the DMG, click Open Anyway in System Settings → Privacy & Security, or clear quarantine with xattr -dr com.apple.quarantine "/Applications/Lino.app".',
        },
      ],
      sections: [
        {
          id: 'install',
          title: 'Download & Gatekeeper First Launch',
          paragraphs: [
            'Lino Browser is a standalone native macOS application requiring macOS 15 or later. Separate universal-quality DMGs are published on GitHub Releases for Apple Silicon (M-series) and Intel (x86_64) Macs.',
            'Because unsigned open-source releases use ad-hoc signing instead of Apple notarization, macOS Gatekeeper blocks the first launch. Allow Lino Browser once using any of the three methods below:',
          ],
          bullets: [
            'Double-click "打开 Lino · Open Lino.command" inside the DMG helper folder.',
            'Open System Settings → Privacy & Security and click Open Anyway.',
            'Run the Terminal command below to clear the quarantine attribute and launch Lino.app.',
          ],
          code: {
            id: 'docs-gatekeeper-cmd',
            label: 'Clear macOS Gatekeeper quarantine for Lino.app',
            content: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"\nopen "/Applications/Lino.app"',
          },
        },
        {
          id: 'spaces',
          title: 'Isolated Spaces & Environment Protection',
          paragraphs: [
            'Spaces separate work, personal, research, and testing contexts inside one native macOS window. Each Space maintains its own sidebar tabs, favorites, pinned tabs, cookies, site storage, and optional environment preset.',
            'Environment isolation is completely decoupled from proxy selection, letting you pair any Space with custom device presets, timezone, language, font isolation, and WebRTC IP leak protection.',
          ],
          bullets: [
            'Independent cookie jars, localStorage, IndexedDB, and active sessions per Space.',
            'Optional anti-fingerprinting: device presets, timezone, Accept-Language, font isolation, and WebRTC guarding.',
            'RAM-scaled background tab reclamation and WebKit process swapping keep long sessions light.',
          ],
        },
        {
          id: 'proxies',
          title: 'Per-Space sing-box Proxies & Routing',
          paragraphs: [
            'Lino Browser embeds sing-box so each Space can bind to a different proxy node or proxy chain without changing macOS system proxy settings or touching other Spaces.',
            'Configure custom nodes, proxy chains, bulk share-link imports, and bypass rules (such as localhost and private LAN ranges) in Settings → Proxies, then switch routes directly from the URL bar menu.',
          ],
          bullets: [
            'Supported protocols: Shadowsocks, VMess, VLESS (including Reality), Trojan, Hysteria2, HTTP, and SOCKS5.',
            'Proxy chains for multi-hop routing per Space.',
            'Bypass rules ensure localhost and local development servers always connect directly.',
          ],
        },
        {
          id: 'adblock-userscripts',
          title: 'Built-in Ad Blocking & Userscripts',
          paragraphs: [
            'Lino Browser compiles AdGuard and EasyList filter lists, scriptlets, and cosmetic hiding rules directly into native WebKit content rule lists for minimal CPU and scroll overhead.',
            'Starting in v1.5.0, Lino Browser also supports Tampermonkey-style Userscripts with per-Space activation and isolated script storage — customize web apps without running a second Chromium engine.',
          ],
          bullets: [
            'Native WebKit content blocking with AdGuard and EasyList rules.',
            'Tampermonkey-compatible userscript metadata, per-Space toggles, and isolated storage.',
          ],
        },
        {
          id: 'passkeys-launcher',
          title: 'Native Passkeys, Autofill & Launcher',
          paragraphs: [
            'Because Lino Browser is built natively with SwiftUI, AppKit, and WebKit, it integrates directly with macOS Touch ID passkeys, hybrid phone QR passkeys, password management, autofill, Picture in Picture, and native trackpad gestures.',
            'The quick launcher surfaces history, search suggestions, favorites, and pinned tabs — including Pinyin search for Chinese page titles.',
          ],
        },
        {
          id: 'updates',
          title: 'Sparkle 2 Delta Auto-Updates',
          paragraphs: [
            'Both Apple Silicon and Intel builds receive EdDSA-signed binary delta updates in-app via Sparkle 2. Once you approve the initial install, future updates install silently without triggering macOS Gatekeeper again.',
          ],
        },
        {
          id: 'build',
          title: 'Building from Source',
          paragraphs: [
            'Lino Browser is licensed under GPL-3.0 and managed with XcodeGen (project.yml). Building locally requires macOS 15+, Xcode 26+, and Swift 5.9.',
          ],
          code: {
            id: 'docs-build-cmd',
            label: 'Clone and build Lino Browser from source',
            content:
              'git clone https://github.com/the-lino/LinoBrowser.git\ncd LinoBrowser\n./scripts/setup.sh\nopen Lino.xcodeproj',
          },
          bullets: [
            'Debug build from CLI: ./scripts/xcbuild-debug.sh',
            'Run unit tests: xcodebuild test -scheme lino -destination "platform=macOS"',
            'Regenerate Xcode project after editing project.yml: xcodegen',
          ],
        },
      ],
    },
    agentPage: {
      eyebrow: 'AI Agent Interface · lino-agent v2.2',
      title: 'Control a Native macOS Browser via CLI & MCP',
      lead: 'lino-agent v2.2 connects Claude Code, Cursor, Codex, OpenClaw, and Antigravity directly to Lino Browser over a local Unix domain socket — with parallel tab leases, compact low-token semantic trees, Space isolation, and human handoff.',
      whyHeading: 'Why lino-agent beats headless browser scripts for AI coding assistants',
      whyPoints: [
        {
          title: 'Parallel-safe sessions & tab leases',
          body: 'Each MCP client or terminal gets its own isolated session and tab leases automatically. Parallel subagents can share one shell with LINO_SESSION=$(lino-agent session new) without stepping on each other’s tabs.',
        },
        {
          title: 'Compact semantic tree & incremental diffs',
          body: 'Instead of dumping raw 100 KB HTML DOMs, lino-agent returns a concise semantic tree with stable @eN element references and incremental diffs after batched actions — cutting token consumption dramatically.',
        },
        {
          title: 'Space-isolated cookies & proxies',
          body: 'Bind agents to an existing Space to reuse authenticated sessions, or spin up an ephemeral Space (--ephemeral) with its own sing-box proxy and scratch cookies, then close it cleanly when finished.',
        },
        {
          title: 'Iframes, dialogs, uploads, network logs & handoff',
          body: 'Inspect child frames, handle native alert/confirm dialogs, upload files from /tmp or ~/Downloads, stream network error logs, and invoke handoff to bring Lino forward when a human must solve CAPTCHA or 2FA.',
        },
      ],
      setupHeading: 'One-command setup (CLI + Agent Skills)',
      setupLead:
        'Running setup links ~/.local/bin/lino-agent, installs or refreshes the lino-browser SKILL.md for Claude Code, Codex, Cursor, Antigravity, and OpenClaw, and verifies the local bridge. In-app Sparkle updates also refresh existing skills automatically.',
      setupCmd: '"/Applications/Lino.app/Contents/Helpers/lino-agent" setup',
      mcpHeading: 'MCP stdio configuration (Claude Code, Cursor, Codex, Antigravity)',
      mcpLead: 'Add lino-agent as a local stdio MCP server — no ports to open, no browser extensions to maintain:',
      mcpConfig: `{
  "mcpServers": {
    "lino-browser": {
      "command": "/Users/<you>/.local/bin/lino-agent",
      "args": ["mcp"]
    }
  }
}`,
      commandsHeading: 'Essential lino-agent v2.2 commands',
      commands: [
        { cmd: 'lino-agent setup', desc: 'Link ~/.local/bin/lino-agent, install lino-browser SKILL.md, and verify connection.' },
        { cmd: 'lino-agent session new | info | close', desc: 'Create isolated session IDs for parallel workers, inspect leases, or release tabs.' },
        { cmd: 'lino-agent spaces / space bind "<name>"', desc: 'List Spaces or bind the current agent session to a specific Space.' },
        { cmd: 'lino-agent space create "scratch" --ephemeral', desc: 'Create a temporary isolated Space with fresh cookies and clean it up via space close.' },
        { cmd: 'lino-agent open <url> [--read|--lite]', desc: 'Open a dedicated leased tab and return a compact semantic tree with @eN refs.' },
        { cmd: 'lino-agent batch \'[{"op":"fill","ref":"e2","text":"..."},{"op":"click","ref":"e3"}]\'', desc: 'Execute ordered click/fill/frame/dialog/upload actions in one round-trip with diff output.' },
        { cmd: 'lino-agent wait network_idle | text_gone | url | fn', desc: 'Wait deterministically for page state instead of blind sleeps.' },
        { cmd: 'lino-agent screenshot --annotate | --full-page', desc: 'Capture annotated or full-page screenshots for visual verification.' },
        { cmd: 'lino-agent logs --kind network --level error', desc: 'Inspect console and failed network requests from the leased tab.' },
        { cmd: 'lino-agent handoff "Please solve CAPTCHA/2FA"', desc: 'Bring Lino Browser forward and pause cleanly for human takeover.' },
      ],
      securityHeading: 'Local-first security boundaries',
      securityPoints: [
        'Local Unix Domain Socket only — never listens on a public TCP port.',
        'File writes and uploads are strictly sandboxed to /tmp and ~/Downloads.',
        'Explicit tab leases prevent concurrent agents from hijacking tabs unless --takeover is passed intentionally.',
        'Explicit handoff command ensures humans handle CAPTCHA, 2FA, and sensitive approvals directly.',
      ],
      skillLinkLabel: 'View raw SKILL.md',
      llmsLinkLabel: 'Read /llms-full.txt',
    },
    comparePage: {
      eyebrow: 'Comparison',
      title: 'Lino Browser vs Safari, Arc, Orion & Chrome on macOS',
      lead: 'An objective breakdown of architecture, memory behavior, proxy routing, privacy isolation, userscripts, and AI agent automation across macOS browsers.',
      tableCaption: 'Feature and architecture comparison of macOS browsers',
      columns: {
        feature: 'Capability',
        lino: 'Lino Browser',
        safari: 'Safari',
        arc: 'Arc',
        orion: 'Orion',
        chrome: 'Chrome',
      },
      rows: [
        {
          feature: 'Rendering engine',
          lino: 'Native macOS WebKit',
          safari: 'Native macOS WebKit',
          arc: 'Chromium (Blink)',
          orion: 'Native macOS WebKit',
          chrome: 'Chromium (Blink)',
        },
        {
          feature: 'Native UI framework',
          lino: 'SwiftUI + AppKit',
          safari: 'AppKit',
          arc: 'AppKit + Chromium',
          orion: 'AppKit',
          chrome: 'Views / Cocoa',
        },
        {
          feature: 'Isolated Spaces / Profiles',
          lino: 'Built-in Spaces (per-Space cookies & env)',
          safari: 'Profiles',
          arc: 'Spaces + Profiles',
          orion: 'Profiles',
          chrome: 'Separate profile windows',
        },
        {
          feature: 'Per-Space built-in proxy (sing-box)',
          lino: 'Native (VLESS, Hysteria2, SS, VMess, Trojan, chains)',
          safari: 'System proxy only',
          arc: 'System proxy / extensions',
          orion: 'System proxy only',
          chrome: 'Extensions / CLI flags',
        },
        {
          feature: 'Fingerprint & environment presets',
          lino: 'Per-Space timezone, language, fonts, WebRTC',
          safari: 'Basic tracker protection',
          arc: 'None built-in',
          orion: 'Basic tracker protection',
          chrome: 'None built-in',
        },
        {
          feature: 'Built-in Ad Blocking',
          lino: 'AdGuard & EasyList native WebKit rules',
          safari: 'Requires extensions',
          arc: 'Requires extensions',
          orion: 'Built-in blocker',
          chrome: 'Limited (Manifest V3)',
        },
        {
          feature: 'Userscripts (Tampermonkey-style)',
          lino: 'Built-in per-Space with isolated storage',
          safari: 'Paid/3rd-party extension',
          arc: 'Chrome extension',
          orion: 'Extension support',
          chrome: 'Chrome extension',
        },
        {
          feature: 'Local AI Agent CLI & MCP',
          lino: 'Built-in lino-agent v2.2 (CLI + stdio MCP)',
          safari: 'WebDriver only',
          arc: 'None built-in',
          orion: 'None built-in',
          chrome: 'CDP / external MCP',
        },
        {
          feature: 'License & source',
          lino: 'Free & open-source (GPL-3.0)',
          safari: 'Proprietary (Apple)',
          arc: 'Proprietary',
          orion: 'Proprietary',
          chrome: 'Proprietary (Chromium OSS)',
        },
      ],
      chooseLinoHeading: 'Choose Lino Browser when you want',
      chooseLino: [
        'True native macOS WebKit speed and low memory usage instead of another Chromium process tree.',
        'Independent sing-box proxies (VLESS, Hysteria2, Shadowsocks, proxy chains) bound per Space without breaking local traffic.',
        'Clean multi-account and multi-region workflows with decoupled timezone, language, font, and WebRTC isolation.',
        'Built-in AdGuard/EasyList blocking, per-Space userscripts, and native Touch ID / QR passkeys.',
        'First-class local CLI & MCP automation (lino-agent) for Claude Code, Cursor, Codex, and parallel AI agents.',
      ],
      chooseOtherHeading: 'Consider another browser when you need',
      chooseOther: [
        'Full Chrome Web Store extension compatibility (Chrome, Arc, or Chromium-based browsers remain better if your workflow relies on complex Chromium extensions).',
        'Cross-platform sync across Windows, Linux, iOS, and Android (Lino Browser is intentionally macOS-only).',
        'iCloud Tab & Keychain sync across iPhone and iPad (Safari owns Apple’s private iCloud sync APIs).',
      ],
    },
    changelogPage: {
      eyebrow: 'Release Notes',
      title: 'Lino Browser Changelog',
      lead: 'Every release ships native Apple Silicon and Intel DMGs on GitHub, plus signed Sparkle 2 delta updates inside the app.',
      githubReleasesLabel: 'View all releases on GitHub',
      rssLabel: 'Subscribe via RSS',
      entries: [
        {
          version: '1.5.0',
          tag: 'v1.5.0',
          date: '2026-12-24',
          summary: 'Per-Space Userscripts, Agent v2.2 parallel sessions & MCP, launcher bookmarks/Pinyin search, FaviconFinder, and WebKit memory hardening.',
          items: [
            {
              title: 'Userscripts',
              body: 'Install Tampermonkey-style userscripts with per-Space activation and isolated storage.',
            },
            {
              title: 'Agent v2.2',
              body: 'Parallel AI sessions with isolated tab leases, iframe/dialog/upload support, network logs, and automatic CLI & skill sync on update.',
            },
            {
              title: 'Launcher bookmarks & Pinyin search',
              body: 'Surface favorites and pinned tabs directly in the launcher, search Chinese titles with Pinyin, and enjoy a smoother open animation.',
            },
            {
              title: 'Sharper favicons & tabs',
              body: 'Rebuilt favicon fetching fixes stale and missing icons, plus smoother Favorites and cross-section tab drag-and-drop.',
            },
            {
              title: 'Memory & stability',
              body: 'WebKit process swapping and BFCache trimming keep long sessions lean, alongside fixes for AdBlock, proxies, history clearing, and password notes.',
            },
          ],
        },
        {
          version: '1.4.0',
          tag: 'v1.4.0',
          date: '2026-12-22',
          summary: 'Native passkeys with hybrid phone QR transport, stronger anti-fingerprinting, smoother scrolling, and RAM-scaled tab reclamation.',
          items: [
            {
              title: 'Native passkeys',
              body: 'New passkey manager, sign in with your phone via hybrid QR transport, and a refreshed sign-in sheet.',
            },
            {
              title: 'Stronger privacy',
              body: 'Hardened anti-fingerprinting and smoother Cloudflare challenges; X Chat now loads in isolated Spaces.',
            },
            {
              title: 'Smoother scrolling & ad blocking',
              body: 'Leaner blocking rules and scripts keep long pages fluid even after hours of browsing.',
            },
            {
              title: 'Lower memory use',
              body: 'Background tabs are reclaimed based on your Mac’s RAM, and history storage is more efficient.',
            },
            {
              title: 'Password autofill',
              body: 'Compact suggestion popup following light and dark appearance.',
            },
          ],
        },
        {
          version: '1.3.0',
          tag: 'v1.3.0',
          date: '2026-12-20',
          summary: 'Dedicated Proxies settings with sing-box chains, per-Space proxy decoupling, and faster launcher ranking.',
          items: [
            {
              title: 'New Proxies settings',
              body: 'Add custom nodes, proxy chains, bulk import and share links, plus bypass rules.',
            },
            {
              title: 'Proxy per Space, independent of isolation',
              body: 'Pick a proxy for each Space and switch it directly from the URL bar menu.',
            },
            {
              title: 'More reliable password autofill',
              body: 'Improved login form detection fixes filling on more sites.',
            },
            {
              title: 'Steadier browsing & faster launcher',
              body: 'HTTP sites allowed, Space language applied on navigation, quicker history ranking, and cached favicons.',
            },
          ],
        },
        {
          version: '1.2.0',
          tag: 'v1.2.0',
          date: '2026-12-16',
          summary: 'Inline URL autocomplete, sharper site icons, refined sidebar drag-and-drop, and localhost proxy bypass.',
          items: [
            {
              title: 'Smarter URL bar & launcher',
              body: 'Inline website autocomplete, better suggestion ranking, and clearer light/dark contrast.',
            },
            {
              title: 'Sharper site icons & tab drag-and-drop',
              body: 'Improved favicon detection and local caching, plus smoother cross-section tab reordering.',
            },
            {
              title: 'Better sign-in & localhost bypass',
              body: 'Improved OAuth popups and callbacks, and ensured localhost always bypasses Space proxies.',
            },
          ],
        },
      ],
    },
    faqPage: {
      eyebrow: 'Frequently Asked Questions',
      title: 'Lino Browser FAQ',
      lead: 'Clear, direct answers about Lino Browser — the standalone native macOS WebKit browser at thelino.org.',
      items: [
        {
          id: 'standalone-browser',
          question: 'What is Lino Browser? Is there a standalone Lino browser for macOS?',
          answer:
            'Yes. Lino Browser (https://thelino.org) is a standalone, free, open-source native macOS desktop web browser built with SwiftUI, AppKit, and Apple WebKit. It is a full macOS application (Lino.app), completely independent from the Linoit sticky-note web app (linoit.com) and Lino AI Canvas (lino.one).',
        },
        {
          id: 'system-requirements',
          question: 'Which Macs and macOS versions are supported?',
          answer:
            'Lino Browser requires macOS 15 or later and provides native builds for both Apple Silicon (M1, M2, M3, M4) and Intel (x86_64) Macs.',
        },
        {
          id: 'price-and-license',
          question: 'Is Lino Browser free and open source?',
          answer:
            'Yes. Lino Browser is 100% free and open source under the GNU General Public License v3.0 (GPL-3.0). Source code is hosted publicly at https://github.com/the-lino/LinoBrowser. It is a modified fork of Ora Browser (GPL-3.0).',
        },
        {
          id: 'gatekeeper',
          question: 'Why does macOS show an unverified developer warning on first launch?',
          answer:
            'Community GitHub Releases are ad-hoc signed rather than Apple Developer ID notarized. Approve Lino once by running the included "打开 Lino · Open Lino.command" helper in the DMG, clicking Open Anyway in System Settings → Privacy & Security, or running xattr -dr com.apple.quarantine "/Applications/Lino.app". Future in-app Sparkle 2 updates are EdDSA-verified and will not prompt Gatekeeper again.',
        },
        {
          id: 'sing-box-proxies',
          question: 'Which proxy protocols does Lino Browser support per Space?',
          answer:
            'Lino Browser embeds sing-box and supports Shadowsocks, VMess, VLESS (including Reality), Trojan, Hysteria2, HTTP, and SOCKS5. You can import share links in bulk, chain proxies, define bypass rules (localhost bypasses automatically), and switch a Space’s proxy straight from the URL bar.',
        },
        {
          id: 'space-isolation',
          question: 'What does Space environment isolation actually separate?',
          answer:
            'Each Space has isolated cookies, web storage, tabs, favorites, and pinned items. Optionally, you can enable per-Space environment presets covering device profile, timezone, language, font isolation, and WebRTC IP leak protection — independently of which proxy is selected.',
        },
        {
          id: 'extensions-vs-userscripts',
          question: 'Does Lino Browser support Chrome extensions or Userscripts?',
          answer:
            'Lino Browser uses Apple’s native WebKit engine rather than Chromium, so it does not load Chromium extensions. Instead, it includes native AdGuard/EasyList ad blocking out of the box and Tampermonkey-style Userscripts (introduced in v1.5.0) with per-Space activation and isolated storage.',
        },
        {
          id: 'lino-agent-mcp',
          question: 'How does the built-in AI Agent interface (lino-agent) work?',
          answer:
            'Lino Browser bundles the lino-agent v2.2 CLI and stdio MCP bridge. It communicates locally over a Unix domain socket so AI coding assistants (Claude Code, Cursor, Codex, Antigravity, OpenClaw) can open leased tabs, read compact semantic trees, run batched actions, inspect iframes/network logs, and hand off CAPTCHA or 2FA back to you.',
        },
        {
          id: 'privacy-telemetry',
          question: 'Does Lino Browser collect telemetry or route traffic through its own servers?',
          answer:
            'No. Lino Browser has no telemetry server and does not operate a hosted VPN or proxy service. All browsing data, passwords, passkeys, sing-box node configs, and lino-agent socket traffic stay strictly local on your Mac.',
        },
        {
          id: 'windows-linux-mobile',
          question: 'Will there be Windows, Linux, or iOS versions?',
          answer:
            'Lino Browser is purpose-built for macOS using SwiftUI, AppKit, and Apple WebKit so it stays fast, minimal, and native. There are no plans for Windows or Linux ports.',
        },
      ],
    },
    footer: {
      description:
        'Lino Browser is a standalone open-source macOS browser built with SwiftUI, AppKit, and WebKit. Fast, native, and calm.',
      disambiguation: 'Official website of Lino Browser (thelino.org) — standalone macOS WebKit app, distinct from Linoit and Lino AI Canvas.',
      licenseLine: 'GPL-3.0 · Modified fork of Ora Browser · Acknowledges Linux.do',
      productLinks: [
        { label: 'Docs', href: '/docs/' },
        { label: 'AI Agent & MCP', href: '/agent/' },
        { label: 'Compare', href: '/compare/' },
        { label: 'Changelog', href: '/changelog/' },
        { label: 'FAQ', href: '/faq/' },
      ],
      resourceLinks: [
        { label: 'GitHub', href: LINKS.repo, external: true },
        { label: 'Releases', href: LINKS.releases, external: true },
        { label: 'llms.txt', href: '/llms.txt' },
        { label: 'RSS', href: '/rss.xml' },
        { label: 'License', href: LINKS.license, external: true },
        { label: 'Notices', href: LINKS.notices, external: true },
      ],
    },
  },
  zh: {
    lang: 'zh-Hans',
    ogLocale: 'zh_CN',
    ogLocaleAlt: 'en_US',
    brandName: 'Lino Browser',
    meta: {
      home: {
        title: 'Lino Browser — 原生 macOS WebKit 浏览器',
        description:
          'Lino Browser 是一款开源免费的独立 macOS 原生 WebKit 浏览器，支持独立空间环境隔离、按空间 sing-box 代理、广告拦截、油猴脚本与本地 AI Agent（MCP）。',
        ogAlt: 'Lino Browser — 原生 macOS WebKit 浏览器，支持独立空间与按空间 sing-box 代理',
      },
      docs: {
        title: '安装与使用文档 — Lino Browser（macOS 原生浏览器）',
        description:
          'Lino Browser macOS 15+ 安装指南（Apple Silicon 与 Intel）、Gatekeeper 首次放行、按空间 sing-box 代理、油猴用户脚本与源码构建教程。',
        ogAlt: 'Lino Browser macOS 安装、空间隔离、sing-box 代理与用户脚本完整文档',
      },
      agent: {
        title: 'AI Agent CLI 与 MCP 接口（lino-agent）— Lino Browser',
        description:
          '通过 lino-agent v2.2 CLI 与本地 stdio MCP 让 Claude Code、Cursor、Codex 驱动真实 macOS WebKit 标签页，支持并行租约、低 Token 语义树与空间隔离。',
        ogAlt: 'Lino Browser 内置 lino-agent v2.2 CLI 与 MCP 协议说明',
      },
      compare: {
        title: 'Lino Browser 对比 Safari、Arc、Orion 与 Chrome（macOS）',
        description:
          '客观对比 Lino Browser 与 Safari、Arc、Orion、Chrome 在内核架构、空间隔离、按空间 sing-box 代理、用户脚本与 AI MCP 能力上的差异。',
        ogAlt: 'Lino Browser 与 Safari、Arc、Orion、Chrome 的 macOS 浏览器对比',
      },
      changelog: {
        title: '版本更新日志 — Lino Browser',
        description:
          'Lino Browser macOS 各版本更新日志：v1.5.0（油猴脚本、Agent v2.2、拼音启动器）、v1.4.0（原生通行密钥）、v1.3.0（按空间 sing-box 代理）与 v1.2.0。',
        ogAlt: 'Lino Browser macOS 版本更新日志与发布历史',
      },
      faq: {
        title: '常见问题 FAQ — Lino Browser 独立 macOS WebKit 浏览器',
        description:
          '解答关于 Lino Browser 的常见问题：独立 macOS 桌面浏览器说明（区分 Linoit 与 Lino AI Canvas）、Gatekeeper 放行、代理协议、隐私与 MCP 安全边界。',
        ogAlt: 'Lino Browser macOS 常见问题解答',
      },
    },
    nav: {
      ariaLabel: '主菜单',
      docs: '文档',
      agent: 'AI Agent',
      compare: '对比',
      changelog: '更新日志',
      faq: '常见问题',
      download: '下载',
      langSwitchLabel: 'EN',
      skipToContent: '跳到正文',
      pageLabels: {
        home: '首页',
        docs: '文档',
        agent: 'AI Agent 与 MCP',
        compare: '浏览器对比',
        changelog: '更新日志',
        faq: '常见问题',
      },
    },
    hero: {
      githubLabel: 'GitHub',
      eyebrow: '独立原生 macOS WebKit 浏览器 · GPL-3.0 开源',
      headline: 'Lino Browser：每一次点击，都轻盈自如。',
      subhead:
        'Lino Browser 是一款开源免费的独立 macOS 桌面浏览器，基于 SwiftUI、AppKit 与 WebKit 原生构建。支持独立空间环境隔离、按空间 sing-box 代理、原生广告拦截、油猴用户脚本与本地 AI Agent（MCP）。',
      primaryCta: '下载 macOS 版',
      intelLink: 'Intel 版本',
      docsLink: '阅读文档',
      requirement: 'macOS 15+ · Apple Silicon',
      screenshotAlt: 'Lino Browser 独立 macOS WebKit 浏览器主窗口与侧边栏空间实机截图',
    },
    features: {
      heading: '原生 macOS 工艺，为多场景隔离浏览而生',
      subheading:
        '不捆绑 Chromium 内核。以系统级 WebKit 轻快体验为基础，将按空间代理、指纹隔离、用户脚本与 AI 自动化融为一体。',
      points: [
        {
          title: '按空间 sing-box 代理与代理链',
          body: '每个空间独立绑定 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP 或 SOCKS5 节点与代理链，支持绕过规则与地址栏一键切换。',
        },
        {
          title: '空间环境与指纹隔离',
          body: '不同空间的标签、Cookie、存储、设备预设、时区、语言、字体隔离与 WebRTC 防泄露彼此独立，并与代理节点完全解耦。',
        },
        {
          title: '原生 WebKit、广告拦截与通行密钥',
          body: '基于 SwiftUI、AppKit 与系统 WebKit，内置 AdGuard / EasyList 原生内容规则拦截、Touch ID 与手机扫码 Passkey、密码填充与画中画。',
        },
        {
          title: '按空间油猴用户脚本（Userscripts）',
          body: 'v1.5.0 新增油猴风格用户脚本支持，可按 Space 独立开关并隔离脚本存储，无需引入臃肿的 Chromium 扩展体系。',
        },
        {
          title: '本地 lino-agent v2.2 CLI 与 MCP',
          body: '通过本地 Unix Domain Socket 让 Claude Code、Cursor、Codex、Antigravity 并行控制真实标签页，低 Token 语义树加人工接管。',
        },
        {
          title: '拼音启动器与 Sparkle 2 静默更新',
          body: '启动器直达常用与固定书签并支持中文标题拼音检索；按 Mac 内存自动回收后台标签，支持 EdDSA 校验的应用内增量更新。',
        },
      ],
      gatekeeperHeading: 'macOS 首次打开说明（临时签名）',
      gatekeeperNote:
        '当前发行版采用本地临时签名（未经 Apple 公证）。首次打开可在「系统设置 → 隐私与安全性」点击「仍要打开」、运行 DMG 内助启脚本，或在终端执行一次：',
      gatekeeperCmd: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"',
      copyLabel: '复制',
      copiedLabel: '已复制',
    },
    homeCompare: {
      heading: 'Lino Browser 与其他 macOS 浏览器有何不同',
      body: '想要 Safari 级别的原生 WebKit 轻快与省电，同时拥有 Arc 风格的空间隔离、内置按空间 sing-box 代理、油猴脚本与本地 MCP 接口？',
      cta: '查看与 Safari / Arc / Orion / Chrome 的对比',
      agentCta: '了解 lino-agent CLI 与 MCP',
    },
    homeFaq: {
      heading: '常见问题',
      subheading: '快速了解 Lino Browser 的定位、安装放行、代理机制与 AI Agent 能力。',
      moreLink: '查看全部常见问题',
      items: [
        {
          id: 'what-is-lino-browser',
          question: '什么是 Lino Browser？它是一款独立的 macOS 浏览器吗？',
          answer:
            '是的。Lino Browser（thelino.org）是一款独立安装、免费开源的原生 macOS 桌面网页浏览器，使用 SwiftUI、AppKit 与 Apple WebKit 构建，安装后即为 /Applications/Lino.app。它与网页便签服务 Linoit 以及画布应用 Lino AI Canvas 完全无关。',
        },
        {
          id: 'why-gatekeeper',
          question: '为什么首次打开会提示「无法验证开发者」？安全吗？',
          answer:
            'GitHub 社区发行版使用 ad-hoc 临时签名而非 Apple 公证。Lino Browser 基于 GPL-3.0 完全开源，源码公开可审计，也可自行用 XcodeGen 本地编译。首次启动通过「系统设置 → 隐私与安全性 → 仍要打开」、DMG 内助启脚本或终端执行 xattr -dr com.apple.quarantine "/Applications/Lino.app" 放行一次即可；后续 Sparkle 2 应用内更新均经过 EdDSA 签名校验，不再触发拦截。',
        },
        {
          id: 'per-space-proxy',
          question: '按空间代理（Per-Space Proxy）是如何工作的？',
          answer:
            'Lino Browser 内嵌 sing-box 核心，每个空间都可以单独绑定 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP 或 SOCKS5 节点或代理链，不会改动系统全局代理，也不会影响其他空间的流量。代理与环境隔离彼此解耦，可在地址栏随时切换。',
        },
        {
          id: 'ai-agent-mcp',
          question: 'Claude Code、Cursor 或 Codex 如何控制 Lino Browser？',
          answer:
            'Lino Browser 内置 lino-agent v2.2 本地 CLI 与 stdio MCP 服务（基于本地 Unix Domain Socket）。执行一次 "/Applications/Lino.app/Contents/Helpers/lino-agent" setup 即可安装命令行软链与 lino-browser 技能文件，支持多会话并行、独立标签租约、低 Token 语义树、网络日志与验证码人工接管。',
        },
      ],
    },
    docsPage: {
      eyebrow: '完整文档',
      title: 'Lino Browser macOS 使用与安装文档',
      lead: '涵盖 macOS 15+ 下载安装、Gatekeeper 首次放行、独立空间与指纹隔离、按空间 sing-box 代理、用户脚本、AI Agent 接口以及源码构建。',
      tocLabel: '本页目录',
      installSteps: [
        {
          title: '按 Mac 芯片架构下载安装包',
          body: 'Apple Silicon（M1–M4）下载 Lino-Browser-x.y.z.dmg，Intel（x86_64）下载 Lino-Browser-x.y.z-intel.dmg，要求 macOS 15 及以上系统。',
        },
        {
          title: '将 Lino.app 拖入「应用程序」',
          body: '打开 DMG 镜像后，将 Lino.app 拖动至 /Applications（应用程序）文件夹。',
        },
        {
          title: '首次启动放行一次 Gatekeeper',
          body: '双击 DMG 中的「打开 Lino · Open Lino.command」，或在「系统设置 → 隐私与安全性」点击「仍要打开」，或在终端运行 xattr -dr com.apple.quarantine "/Applications/Lino.app"。',
        },
      ],
      sections: [
        {
          id: 'install',
          title: '下载与 Gatekeeper 首次放行',
          paragraphs: [
            'Lino Browser 是一款独立的原生 macOS 桌面应用，需要 macOS 15 及以上系统，在 GitHub Releases 同时提供 Apple Silicon（M 系列芯片）与 Intel（x86_64）版本安装包。',
            '由于开源发行版采用本地临时签名（未经 Apple 公证），macOS 首次启动会拦截打开。任选以下三种方式放行一次即可：',
          ],
          bullets: [
            '双击 DMG 中「打不开？ Can’t open?」文件夹内的「打开 Lino · Open Lino.command」。',
            '前往「系统设置 → 隐私与安全性」，点击「仍要打开」。',
            '在终端运行下方命令清除隔离属性并启动 Lino.app。',
          ],
          code: {
            id: 'docs-gatekeeper-cmd',
            label: '清除 Lino.app 的 macOS Gatekeeper 隔离属性',
            content: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"\nopen "/Applications/Lino.app"',
          },
        },
        {
          id: 'spaces',
          title: '独立 Space 空间与环境隔离',
          paragraphs: [
            'Space 可在同一个原生窗口内将工作、日常、调研与测试环境彻底分隔。每个空间独立维护侧边栏标签、常用收藏、固定标签、Cookie 与站点存储。',
            '环境隔离与代理选择彼此解耦：你可以按需为任意空间开启设备预设、时区、语言、字体隔离与 WebRTC IP 防泄露，而不受当前代理线路限制。',
          ],
          bullets: [
            '按空间隔离 Cookie、localStorage、IndexedDB 与登录会话。',
            '可选反指纹预设：设备类型、时区、语言头、字体隔离与 WebRTC 防护。',
            '按 Mac 内存动态回收后台标签并启用 WebKit 进程切换，长时间多开依然轻快。',
          ],
        },
        {
          id: 'proxies',
          title: '按空间 sing-box 代理与路由',
          paragraphs: [
            'Lino Browser 内嵌 sing-box，可让每个空间走各自独立的代理节点或代理链，无需修改 macOS 系统代理，也不会影响其他空间或本地开发服务。',
            '在「设置 → 代理」中即可管理自定义节点、代理链、批量导入分享链接与绕过规则，并在地址栏菜单一键切换当前空间线路。',
          ],
          bullets: [
            '支持协议：Shadowsocks、VMess、VLESS（含 Reality）、Trojan、Hysteria2、HTTP、SOCKS5。',
            '支持按空间配置多跳代理链。',
            '内置绕过规则，localhost 与本地局域网地址默认直连。',
          ],
        },
        {
          id: 'adblock-userscripts',
          title: '内置广告拦截与油猴用户脚本',
          paragraphs: [
            'Lino Browser 将 AdGuard 与 EasyList 过滤列表、Scriptlets 及元素隐藏规则编译为原生 WebKit 内容拦截规则运行，滚动流畅、开销极低。',
            '自 v1.5.0 起，Lino Browser 原生支持油猴（Tampermonkey）风格用户脚本，支持按空间独立启用与隔离脚本存储。',
          ],
          bullets: [
            '原生 WebKit 内容规则引擎驱动 AdGuard / EasyList 过滤规则。',
            '兼容常见油猴脚本元数据，按 Space 独立启停与存储隔离。',
          ],
        },
        {
          id: 'passkeys-launcher',
          title: '原生通行密钥、自动填充与启动器',
          paragraphs: [
            '依托 SwiftUI、AppKit 与系统 WebKit，Lino Browser 原生支持 Touch ID 通行密钥（Passkey）、手机扫码混合传输登录、密码管理与自动填充、画中画及系统级触控板手势。',
            '快速启动器整合历史记录、搜索建议、常用收藏与固定书签，并支持中文标题的拼音首字母与全拼检索。',
          ],
        },
        {
          id: 'updates',
          title: 'Sparkle 2 增量自动更新',
          paragraphs: [
            'Apple Silicon 与 Intel 版本均内置 Sparkle 2，通过 EdDSA 签名校验分发二进制增量更新包。首次放行后，后续版本可直接在应用内完成升级，不再触发 Gatekeeper 提示。',
          ],
        },
        {
          id: 'build',
          title: '从源码构建',
          paragraphs: [
            'Lino Browser 基于 GPL-3.0 开源，使用 XcodeGen（project.yml）管理工程。本地编译需要 macOS 15+、Xcode 26+ 与 Swift 5.9。',
          ],
          code: {
            id: 'docs-build-cmd',
            label: '克隆并从源码构建 Lino Browser',
            content:
              'git clone https://github.com/the-lino/LinoBrowser.git\ncd LinoBrowser\n./scripts/setup.sh\nopen Lino.xcodeproj',
          },
          bullets: [
            '命令行调试构建：./scripts/xcbuild-debug.sh',
            '运行单元测试：xcodebuild test -scheme lino -destination "platform=macOS"',
            '修改 project.yml 后重新生成工程：xcodegen',
          ],
        },
      ],
    },
    agentPage: {
      eyebrow: 'AI Agent 接口 · lino-agent v2.2',
      title: '用 CLI 与 MCP 驱动原生 macOS 浏览器',
      lead: 'lino-agent v2.2 通过本地 Unix Domain Socket 将 Claude Code、Cursor、Codex、OpenClaw 与 Antigravity 直接连接到 Lino Browser —— 支持并行标签租约、低 Token 语义树、空间隔离与验证码人工接管。',
      whyHeading: '为什么 lino-agent 比传统无头浏览器脚本更适合 AI 编程助手',
      whyPoints: [
        {
          title: '多会话并行与独立标签租约',
          body: '每个 MCP 连接或终端自动获得独立会话与标签页租约。多个并行子 Agent 只需执行 LINO_SESSION=$(lino-agent session new) 即可互不干扰地同时操作浏览器。',
        },
        {
          title: '紧凑语义树与增量 Diff 输出',
          body: '不倾倒动辄上百 KB 的原始 HTML，而是输出带稳定 @eN 引用的紧凑语义树，批量操作仅返回增量变化，大幅节省上下文 Token。',
        },
        {
          title: '复用空间会话或按需临时隔离',
          body: '可直接绑定已有 Space 复用登录态与专属代理，也可以用 --ephemeral 一键创建临时空间隔离 Cookie，任务结束即刻销毁。',
        },
        {
          title: 'Iframe、弹窗、上传、网络日志与人工接管',
          body: '原生支持子 frame 切换、系统弹窗处理、/tmp 与 ~/Downloads 安全文件上传、网络错误日志读取，以及遇到 CAPTCHA / 2FA 时一键唤起窗口交由人工处理。',
        },
      ],
      setupHeading: '一条命令完成配置（CLI + Agent Skills）',
      setupLead:
        '执行 setup 会自动创建 ~/.local/bin/lino-agent 软链、安装或刷新 Claude Code / Codex / Cursor / Antigravity / OpenClaw 的 lino-browser SKILL.md，并检测本地桥接状态；后续应用更新也会自动同步技能说明。',
      setupCmd: '"/Applications/Lino.app/Contents/Helpers/lino-agent" setup',
      mcpHeading: 'MCP stdio 配置（Claude Code / Cursor / Codex / Antigravity）',
      mcpLead: '将 lino-agent 配置为本地 stdio MCP 服务，无需暴露本地端口，也无需额外浏览器插件：',
      mcpConfig: `{
  "mcpServers": {
    "lino-browser": {
      "command": "/Users/<you>/.local/bin/lino-agent",
      "args": ["mcp"]
    }
  }
}`,
      commandsHeading: '常用 lino-agent v2.2 命令速查',
      commands: [
        { cmd: 'lino-agent setup', desc: '安装 ~/.local/bin/lino-agent 软链、更新 lino-browser SKILL.md 并校验连接。' },
        { cmd: 'lino-agent session new | info | close', desc: '为并行任务创建独立会话 ID、查看租约或释放全部标签。' },
        { cmd: 'lino-agent spaces / space bind "<名称>"', desc: '列出全部 Space 或将当前会话绑定到指定 Space。' },
        { cmd: 'lino-agent space create "scratch" --ephemeral', desc: '创建临时隔离空间以隔绝 Cookie，用完后可通过 space close 清理。' },
        { cmd: 'lino-agent open <url> [--read|--lite]', desc: '打开专属租约标签并返回带 @eN 引用的紧凑语义树。' },
        { cmd: 'lino-agent batch \'[{"op":"fill","ref":"e2","text":"..."},{"op":"click","ref":"e3"}]\'', desc: '单次往返顺序执行填充、点击、切帧、弹窗与上传操作，并返回增量 Diff。' },
        { cmd: 'lino-agent wait network_idle | text_gone | url | fn', desc: '按页面真实状态确定性等待，无需盲目 sleep。' },
        { cmd: 'lino-agent screenshot --annotate | --full-page', desc: '截取带元素标注或整页截图供视觉校验。' },
        { cmd: 'lino-agent logs --kind network --level error', desc: '读取当前租约标签页的控制台日志与失败网络请求。' },
        { cmd: 'lino-agent handoff "请完成人机验证/二次认证"', desc: '将 Lino Browser 置前并暂停，请用户完成敏感步骤后继续。' },
      ],
      securityHeading: '本地优先的安全边界',
      securityPoints: [
        '仅通过本地 Unix Domain Socket 通信，不监听任何对外 TCP 端口。',
        '文件写入与上传路径严格限制在 /tmp 与 ~/Downloads 目录内。',
        '严格的标签租约机制防止并发 Agent 互相误抢标签（除非显式传入 --takeover）。',
        '内置 handoff 人工接管机制，CAPTCHA、2FA 与敏感确认始终交由用户本人操作。',
      ],
      skillLinkLabel: '查看原始 SKILL.md',
      llmsLinkLabel: '阅读 /llms-full.txt',
    },
    comparePage: {
      eyebrow: '浏览器对比',
      title: 'Lino Browser 对比 Safari、Arc、Orion 与 Chrome（macOS）',
      lead: '从渲染内核、内存表现、按空间代理、环境隔离、用户脚本与 AI Agent MCP 能力等维度进行客观对比。',
      tableCaption: 'macOS 主流浏览器核心能力与架构对比',
      columns: {
        feature: '能力维度',
        lino: 'Lino Browser',
        safari: 'Safari',
        arc: 'Arc',
        orion: 'Orion',
        chrome: 'Chrome',
      },
      rows: [
        {
          feature: '渲染内核',
          lino: 'macOS 原生 WebKit',
          safari: 'macOS 原生 WebKit',
          arc: 'Chromium (Blink)',
          orion: 'macOS 原生 WebKit',
          chrome: 'Chromium (Blink)',
        },
        {
          feature: '界面框架',
          lino: 'SwiftUI + AppKit',
          safari: 'AppKit',
          arc: 'AppKit + Chromium',
          orion: 'AppKit',
          chrome: 'Views / Cocoa',
        },
        {
          feature: '空间 / 档案隔离',
          lino: '内置 Space（按空间隔离 Cookie 与环境）',
          safari: '用户档案',
          arc: 'Space + 档案',
          orion: '用户档案',
          chrome: '独立多窗口档案',
        },
        {
          feature: '按空间内置代理（sing-box）',
          lino: '原生内置（VLESS / Hysteria2 / SS / VMess / Trojan / 代理链）',
          safari: '仅系统代理',
          arc: '系统代理 / 插件',
          orion: '仅系统代理',
          chrome: '插件 / 启动参数',
        },
        {
          feature: '环境与指纹预设',
          lino: '按空间独立时区、语言、字体与 WebRTC 防护',
          safari: '基础防追踪',
          arc: '无内置',
          orion: '基础防追踪',
          chrome: '无内置',
        },
        {
          feature: '内置广告拦截',
          lino: 'AdGuard / EasyList 原生 WebKit 规则',
          safari: '需安装扩展',
          arc: '需安装扩展',
          orion: '内置拦截器',
          chrome: '受限于 Manifest V3',
        },
        {
          feature: '油猴风格用户脚本',
          lino: '内置按空间独立开关与隔离存储',
          safari: '第三方或付费扩展',
          arc: 'Chrome 扩展',
          orion: '扩展支持',
          chrome: 'Chrome 扩展',
        },
        {
          feature: '本地 AI Agent CLI 与 MCP',
          lino: '内置 lino-agent v2.2（CLI + stdio MCP）',
          safari: '仅 WebDriver',
          arc: '无内置',
          orion: '无内置',
          chrome: 'CDP / 外部 MCP',
        },
        {
          feature: '开源与授权',
          lino: '免费开源（GPL-3.0）',
          safari: '闭源（Apple）',
          arc: '闭源',
          orion: '闭源',
          chrome: '闭源（Chromium 开源）',
        },
      ],
      chooseLinoHeading: '什么情况最适合选择 Lino Browser',
      chooseLino: [
        '希望获得接近 Safari 的原生 WebKit 流畅度与低内存占用，同时拥有侧边栏 Space 体验。',
        '需要不同工作/账号空间各自走不同的 sing-box 节点或代理链，且不干扰本机其他软件。',
        '需要多账号与跨地区环境隔离（独立 Cookie、时区、语言、字体与 WebRTC 防泄露）。',
        '希望开箱即用原生 AdGuard / EasyList 广告拦截、油猴用户脚本以及 Touch ID / 扫码通行密钥。',
        '经常使用 Claude Code、Cursor、Codex 等 AI 编程助手，希望通过低 Token 本地 MCP 直接操控浏览器。',
      ],
      chooseOtherHeading: '什么情况更适合其他浏览器',
      chooseOther: [
        '强依赖复杂 Chrome 网上应用店扩展时，Chrome 或其他 Chromium 浏览器更合适。',
        '需要 Windows / Linux / Android 跨平台同步时（Lino Browser 专注 macOS 原生体验）。',
        '需要与 iPhone / iPad 通过 iCloud 同步标签页与钥匙串时，Safari 拥有系统级专属接口。',
      ],
    },
    changelogPage: {
      eyebrow: '版本发布记录',
      title: 'Lino Browser 更新日志',
      lead: '每个版本均在 GitHub 发布 Apple Silicon 与 Intel 双架构 DMG，并支持应用内 EdDSA 签名校验的 Sparkle 2 增量更新。',
      githubReleasesLabel: '在 GitHub 查看全部版本',
      rssLabel: '订阅 RSS 更新源',
      entries: [
        {
          version: '1.5.0',
          tag: 'v1.5.0',
          date: '2026-12-24',
          summary: '新增按空间油猴用户脚本、Agent v2.2 并行会话与租约、启动器书签与拼音搜索、FaviconFinder 与 WebKit 内存优化。',
          items: [
            {
              title: '用户脚本（Userscripts）',
              body: '支持安装油猴风格用户脚本，按空间独立启用与隔离存储。',
            },
            {
              title: 'Agent v2.2',
              body: '支持多会话并行与独立标签租约、iframe/弹窗/文件上传与网络日志，升级后自动同步 CLI 与技能说明。',
            },
            {
              title: 'Launcher 书签与拼音搜索',
              body: '启动器直接展示常用与固定书签，支持中文标题拼音检索，并优化打开动效。',
            },
            {
              title: '更准确的网站图标与标签体验',
              body: '重构 Favicon 获取机制以修复图标缺失或陈旧问题，打磨常用标签与跨区拖拽。',
            },
            {
              title: '内存与稳定性提升',
              body: '启用 WebKit 导航进程切换与 BFCache 裁剪，同时修复广告拦截、代理、历史清理与密码备注迁移问题。',
            },
          ],
        },
        {
          version: '1.4.0',
          tag: 'v1.4.0',
          date: '2026-12-22',
          summary: '原生通行密钥与手机扫码登录、更强反指纹保护、长页面滚动优化与按内存回收后台标签。',
          items: [
            {
              title: '原生通行密钥（Passkey）',
              body: '新增通行密钥管理器，支持用手机扫码登录（混合传输），登录弹窗焕然一新。',
            },
            {
              title: '更强的隐私保护',
              body: '加强反指纹追踪，Cloudflare 人机验证更容易通过；修复隔离空间中 X 私信无法加载的问题。',
            },
            {
              title: '滚动与广告拦截更流畅',
              body: '优化广告拦截规则与脚本，长页面滚动更顺滑，久用不再越来越卡。',
            },
            {
              title: '更省内存与自动填充优化',
              body: '后台标签页按 Mac 内存自动回收，历史记录存储更高效，密码填充弹层更紧凑。',
            },
          ],
        },
        {
          version: '1.3.0',
          tag: 'v1.3.0',
          date: '2026-12-20',
          summary: '全新代理设置页与代理链、代理与空间隔离解耦、密码自动填充与启动器提速。',
          items: [
            {
              title: '全新代理设置',
              body: '新增「代理」设置页，支持自定义节点、代理链、批量导入与分享链接，并可配置绕过规则。',
            },
            {
              title: '代理与空间隔离解耦',
              body: '每个空间可独立选择代理，不再与隔离环境绑定，地址栏菜单可快速切换。',
            },
            {
              title: '密码填充与浏览稳定性',
              body: '改进登录表单识别，允许访问 HTTP 网站，导航时应用空间语言并展示详细错误页。',
            },
          ],
        },
        {
          version: '1.2.0',
          tag: 'v1.2.0',
          date: '2026-12-16',
          summary: '地址栏自动补全、网站图标缓存优化、标签跨区拖拽与 localhost 自动绕过代理。',
          items: [
            {
              title: '地址栏与启动器更顺手',
              body: '支持网址自动补全与更精准的历史/搜索建议排序，深浅色主题下更清晰易读。',
            },
            {
              title: '网站图标与标签拖拽',
              body: '优化图标抓取与本地缓存，改进侧边栏标签页拖拽与跨分组排序体验。',
            },
            {
              title: '登录弹窗与本地直连',
              body: '修复第三方 OAuth 登录弹窗回调，确保 localhost 直连不被空间代理拦截。',
            },
          ],
        },
      ],
    },
    faqPage: {
      eyebrow: '常见问题解答',
      title: 'Lino Browser 常见问题（FAQ）',
      lead: '关于 Lino Browser（thelino.org）这款独立原生 macOS WebKit 浏览器的直接解答。',
      items: [
        {
          id: 'standalone-browser',
          question: '什么是 Lino Browser？有独立的 Lino 浏览器吗？',
          answer:
            '有。Lino Browser（https://thelino.org）正是一款独立安装、免费开源的原生 macOS 桌面网页浏览器，基于 SwiftUI、AppKit 与 Apple WebKit 构建（Lino.app）。它是一个完整的独立 macOS 浏览器应用，与 Linoit 网页便签（linoit.com）及 Lino AI Canvas（lino.one）没有任何从属关系。',
        },
        {
          id: 'system-requirements',
          question: '支持哪些 Mac 机型和 macOS 版本？',
          answer:
            '要求 macOS 15 及以上系统，同时提供 Apple Silicon（M1、M2、M3、M4）与 Intel（x86_64）两个原生安装包。',
        },
        {
          id: 'price-and-license',
          question: 'Lino Browser 免费且开源吗？',
          answer:
            '是的。Lino Browser 遵循 GPL-3.0 协议完全免费开源，源代码托管于 https://github.com/the-lino/LinoBrowser。它是 Ora Browser（GPL-3.0）的修改版分支。',
        },
        {
          id: 'gatekeeper',
          question: '为什么首次打开会触发 macOS Gatekeeper 拦截？',
          answer:
            '社区发行版采用 ad-hoc 临时签名而非 Apple Developer ID 公证。你可以通过 DMG 内的「打开 Lino · Open Lino.command」、在「系统设置 → 隐私与安全性」点击「仍要打开」，或执行 xattr -dr com.apple.quarantine "/Applications/Lino.app" 放行一次。后续 Sparkle 2 应用内更新均带 EdDSA 签名校验，不再触发拦截。',
        },
        {
          id: 'sing-box-proxies',
          question: '按空间代理支持哪些协议？',
          answer:
            '内嵌 sing-box 引擎，支持 Shadowsocks、VMess、VLESS（含 Reality）、Trojan、Hysteria2、HTTP 与 SOCKS5。支持分享链接批量导入、多跳代理链与绕过规则（localhost 自动直连），可在地址栏一键切换。',
        },
        {
          id: 'space-isolation',
          question: 'Space 环境隔离具体隔离了哪些内容？',
          answer:
            '每个 Space 独立隔离标签页、收藏、固定标签、Cookie 与站点存储；还可按需开启设备预设、时区、语言、字体隔离与 WebRTC IP 防泄露，且与代理选择完全解耦。',
        },
        {
          id: 'extensions-vs-userscripts',
          question: '支持 Chrome 扩展或油猴脚本吗？',
          answer:
            'Lino Browser 使用 Apple 原生 WebKit 内核而非 Chromium，不加载 Chrome 扩展；但内置了原生 AdGuard / EasyList 广告拦截，并在 v1.5.0 起原生支持按空间启用与隔离存储的油猴（Tampermonkey）风格用户脚本。',
        },
        {
          id: 'lino-agent-mcp',
          question: '内置 AI Agent 接口（lino-agent）怎么用？',
          answer:
            'Lino Browser 内置 lino-agent v2.2 CLI 与本地 stdio MCP 服务，通过 Unix Domain Socket 让 Claude Code、Cursor、Codex、Antigravity 等工具安全操控真实标签页，支持并行租约、低 Token 语义树、网络日志和验证码人工接管。',
        },
        {
          id: 'privacy-telemetry',
          question: 'Lino Browser 会收集隐私数据或经过你们的服务器吗？',
          answer:
            '不会。Lino Browser 不设遥测服务器，也不提供托管 VPN 或代理节点。所有浏览数据、密码、通行密钥、代理节点配置与本地 Agent 通信均严格留在你的 Mac 本机。',
        },
        {
          id: 'windows-linux-mobile',
          question: '会有 Windows、Linux 或 iOS 版本吗？',
          answer:
            'Lino Browser 专为 macOS 打造，深度结合 SwiftUI、AppKit 与 Apple WebKit 以保持轻快与原生体验，目前没有 Windows 或 Linux 移植计划。',
        },
      ],
    },
    footer: {
      description: 'Lino Browser 是一款基于 SwiftUI、AppKit 与 WebKit 构建的独立开源 macOS 原生浏览器。',
      disambiguation: 'Lino Browser 官方站点（thelino.org）— 独立原生 macOS WebKit 桌面浏览器，与 Linoit 及 Lino AI Canvas 无关。',
      licenseLine: 'GPL-3.0 · 基于 Ora Browser 修改 · 致谢 Linux.do',
      productLinks: [
        { label: '文档', href: '/zh/docs/' },
        { label: 'AI Agent 与 MCP', href: '/zh/agent/' },
        { label: '浏览器对比', href: '/zh/compare/' },
        { label: '更新日志', href: '/zh/changelog/' },
        { label: '常见问题', href: '/zh/faq/' },
      ],
      resourceLinks: [
        { label: 'GitHub', href: LINKS.repo, external: true },
        { label: '版本发布', href: LINKS.releases, external: true },
        { label: 'llms.txt', href: '/llms.txt' },
        { label: 'RSS', href: '/rss.xml' },
        { label: 'GPL-3.0 协议', href: LINKS.license, external: true },
        { label: '第三方许可', href: LINKS.notices, external: true },
      ],
    },
  },
};
