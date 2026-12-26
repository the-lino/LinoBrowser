export type Locale = 'en' | 'zh';
export type PageKey = 'home' | 'docs' | 'proxy' | 'extensions' | 'agent' | 'compare' | 'changelog' | 'faq';

export interface PageMeta {
  title: string;
  description: string;
  ogAlt: string;
}

export interface FeaturePoint {
  title: string;
  body: string;
  href?: PageKey;
  linkLabel?: string;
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
  link?: {
    page: PageKey;
    label: string;
  };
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
    proxy: string;
    extensions: string;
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
    headline: string;
    subhead: string;
    primaryCta: string;
    intelLink: string;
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
  proxyPage: {
    eyebrow: string;
    title: string;
    lead: string;
    pillarsHeading: string;
    pillars: FeaturePoint[];
    protocolsHeading: string;
    protocolsLead: string;
    protocolCols: { protocol: string; support: string; notes: string };
    protocols: { protocol: string; support: string; notes: string }[];
    stepsHeading: string;
    steps: { title: string; body: string }[];
    isolationHeading: string;
    isolationCards: FeaturePoint[];
    faqHeading: string;
    faq: FaqItem[];
  };
  extensionsPage: {
    eyebrow: string;
    title: string;
    lead: string;
    pillarsHeading: string;
    pillars: FeaturePoint[];
    guidesHeading: string;
    guides: { id: string; title: string; body: string; bullets?: string[] }[];
    perfHeading: string;
    perfBody: string;
    perfPoints: string[];
    faqHeading: string;
    faq: FaqItem[];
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
    vsHeading: string;
    vsBody: string;
    proxyLinkLabel: string;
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
    headToHeadHeading: string;
    headToHead: { title: string; body: string }[];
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
    productLinks: { label: string; href: string; external?: boolean }[];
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
        title: 'Lino Browser — Open-Source Native macOS WebKit Browser',
        description:
          'Free, open-source native macOS WebKit browser — an Arc & Safari alternative with isolated Spaces, per-space sing-box proxies, extensions, and AI MCP.',
        ogAlt: 'Lino Browser — Open-source native macOS WebKit browser with isolated Spaces and per-space sing-box proxies',
      },
      docs: {
        title: 'Docs & Install — Lino Browser for macOS',
        description:
          'Install Lino Browser on macOS 15+ (Apple Silicon & Intel), approve Gatekeeper first launch, set up per-space sing-box proxies, extensions & builds.',
        ogAlt: 'Lino Browser documentation for macOS installation, Spaces, sing-box proxies, extensions, and userscripts',
      },
      proxy: {
        title: 'Per-Space Proxy Browser for macOS (sing-box) — Lino',
        description:
          'Bind Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, or SOCKS5 proxies per Space on macOS with embedded sing-box, chains & WebRTC isolation.',
        ogAlt: 'Per-space sing-box proxy routing and environment isolation in Lino Browser for macOS',
      },
      extensions: {
        title: 'Chrome, Firefox & Safari Extensions on WebKit — Lino',
        description:
          'Install Chrome, Firefox & Safari Web Extensions per Space on macOS 15.4+, run Tampermonkey userscripts, and block ads natively with AdGuard rules.',
        ogAlt: 'Chrome, Firefox, and Safari extensions, Tampermonkey userscripts, and native AdGuard ad blocking in Lino Browser',
      },
      agent: {
        title: 'AI Agent Browser MCP & CLI (lino-agent) — Lino Browser',
        description:
          'Automate live macOS WebKit tabs from Claude Code, Cursor, or Codex with lino-agent v2.2 CLI and stdio MCP. Parallel leases, low-token trees & Spaces.',
        ogAlt: 'lino-agent v2.2 CLI and MCP server for Lino Browser on macOS',
      },
      compare: {
        title: 'Arc & Safari Alternative for macOS — Lino vs Orion & Chrome',
        description:
          'Compare Lino Browser vs Safari, Arc, Orion, and Chrome on macOS across native WebKit, Spaces, per-space sing-box proxies, extensions, and local MCP.',
        ogAlt: 'Lino Browser comparison with Safari, Arc, Orion, and Chrome on macOS',
      },
      changelog: {
        title: 'Changelog & Releases — Lino Browser for macOS',
        description:
          'Lino Browser macOS release notes: v1.6.0 (Web Extensions, pinned folders, tab freezing), v1.5.0 (Userscripts, Agent v2.2), v1.4.0, and v1.3.0.',
        ogAlt: 'Lino Browser macOS release notes and changelog',
      },
      faq: {
        title: 'FAQ — Lino Browser (Standalone macOS WebKit Browser)',
        description:
          'Answers about Lino Browser: standalone native macOS desktop app (distinct from Linoit & Lino AI Canvas), Gatekeeper, sing-box proxies, extensions & MCP.',
        ogAlt: 'Frequently asked questions about Lino Browser for macOS',
      },
    },
    nav: {
      ariaLabel: 'Primary',
      docs: 'Docs',
      proxy: 'Per-Space Proxy',
      extensions: 'Extensions',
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
        proxy: 'Per-Space Proxy',
        extensions: 'Extensions & Userscripts',
        agent: 'AI Agent & MCP',
        compare: 'Compare',
        changelog: 'Changelog',
        faq: 'FAQ',
      },
    },
    hero: {
      githubLabel: 'GitHub',
      headline: 'Lino Browser. Native WebKit for macOS.',
      subhead:
        'Where every click feels light. A free, open-source macOS web browser with isolated Spaces, per-space sing-box proxies, Chrome & Firefox extensions, ad blocking, and local AI Agent MCP.',
      primaryCta: 'Download for macOS',
      intelLink: 'Intel DMG',
      requirement: 'macOS 15+',
      screenshotAlt: 'Lino Browser standalone macOS WebKit browser window with sidebar Spaces and new tab launcher',
    },
    features: {
      heading: 'Built natively for macOS',
      subheading:
        'System WebKit speed paired with Space-level sing-box routing, Chrome/Firefox extensions, userscripts, and local AI automation.',
      points: [
        {
          title: 'Per-space sing-box proxies',
          body: 'Bind Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, or SOCKS5 nodes and proxy chains per Space and switch routes from the URL bar.',
          href: 'proxy',
          linkLabel: 'Per-space proxy guide →',
        },
        {
          title: 'Isolated Spaces & privacy',
          body: 'Keep tabs, cookies, device presets, timezone, language, font isolation, and WebRTC IP leak protection separated per Space.',
          href: 'proxy',
          linkLabel: 'Environment isolation →',
        },
        {
          title: 'Chrome, Firefox & Safari extensions',
          body: 'Install Web Extensions per Space on macOS 15.4+, run Tampermonkey-style userscripts from Greasy Fork, and block ads with native AdGuard rules.',
          href: 'extensions',
          linkLabel: 'Extensions & userscripts →',
        },
        {
          title: 'Native SwiftUI & WebKit speed',
          body: 'No bundled Chromium runtime. System WebKit rendering, 3-state idle tab freezing, Touch ID & QR passkeys, and Pinyin launcher search.',
          href: 'compare',
          linkLabel: 'Compare with Safari, Arc & Chrome →',
        },
        {
          title: 'Local AI Agent (CLI & MCP)',
          body: 'Let Claude Code, Cursor, or Codex drive live macOS WebKit tabs over a local Unix socket with parallel tab leases and human handoff.',
          href: 'agent',
          linkLabel: 'lino-agent MCP setup →',
        },
        {
          title: 'Open source & zero telemetry',
          body: 'Licensed under GPL-3.0 with Sparkle 2 EdDSA-verified delta updates for Apple Silicon and Intel Macs — no account, no cloud tracking.',
          href: 'docs',
          linkLabel: 'Install & build docs →',
        },
      ],
      gatekeeperHeading: 'First launch on macOS (ad-hoc signed)',
      gatekeeperNote:
        'First launch (ad-hoc signed) — approve in Privacy & Security, use the DMG script, or run:',
      gatekeeperCmd: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"',
      copyLabel: 'Copy',
      copiedLabel: 'Copied',
    },
    homeCompare: {
      heading: 'How Lino Browser compares on macOS',
      body: 'Want Safari-class native WebKit lightness with Arc-style Spaces, built-in per-Space sing-box proxies, Chrome/Firefox extensions, userscripts, and a local MCP bridge?',
      cta: 'Compare Lino vs Safari, Arc, Orion & Chrome',
      agentCta: 'Explore lino-agent CLI & MCP',
    },
    homeFaq: {
      heading: 'Frequently asked questions',
      subheading: 'Quick answers on what Lino Browser is, how it compares to Arc & Safari, and how proxies and Gatekeeper work.',
      moreLink: 'Read all FAQs',
      items: [
        {
          id: 'what-is-lino-browser',
          question: 'What is Lino Browser? Is it a standalone macOS browser?',
          answer:
            'Yes. Lino Browser (thelino.org) is a standalone, free, open-source native macOS desktop web browser built with SwiftUI, AppKit, and Apple WebKit. It installs as Lino.app in Applications and is completely separate from Linoit web sticky notes (linoit.com), Lino AI Canvas (lino.one), and Lilo Browser.',
        },
        {
          id: 'why-gatekeeper',
          question: 'Why does macOS Gatekeeper warn on first launch, and is it safe?',
          answer:
            'Open-source GitHub release builds of Lino Browser are ad-hoc signed rather than Apple notarized. You can inspect every line of source code on GitHub (GPL-3.0) or build locally with XcodeGen. Approve Lino once via Privacy & Security → Open Anyway, the DMG helper script, or xattr -dr com.apple.quarantine "/Applications/Lino.app". Subsequent Sparkle 2 updates are EdDSA-verified in-app and never prompt again.',
        },
        {
          id: 'per-space-proxy',
          question: 'How do per-space sing-box proxies work in Lino Browser?',
          answer:
            'Lino Browser embeds sing-box so each Space can route through its own Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, or SOCKS5 node or proxy chain without affecting other Spaces or system-wide traffic. Proxy choice is decoupled from environment isolation and switches directly from the URL bar.',
        },
        {
          id: 'extensions-and-mcp',
          question: 'Does Lino support Chrome extensions, userscripts, and AI Agent MCP?',
          answer:
            'Yes. On macOS 15.4+, you can install Chrome, Firefox, and Safari Web Extensions per Space alongside Tampermonkey-style userscripts and built-in AdGuard/EasyList ad blocking. For AI workflows, Lino bundles lino-agent v2.2 (CLI + stdio MCP) for Claude Code, Cursor, and Codex.',
        },
      ],
    },
    docsPage: {
      eyebrow: 'Docs',
      title: 'Lino Browser Documentation & Install Guide for macOS',
      lead: 'Install Lino Browser on macOS 15+ (Apple Silicon & Intel), configure isolated Spaces, per-space sing-box proxies, extensions, userscripts, or build from source.',
      tocLabel: 'Overview',
      installSteps: [
        {
          title: 'Download',
          body: 'Choose Apple Silicon (M1–M4) DMG or Intel (x86_64) DMG for macOS 15+.',
        },
        {
          title: 'Install',
          body: 'Open the DMG disk image and drag Lino.app into Applications.',
        },
        {
          title: 'First launch',
          body: 'Approve once in Privacy & Security, double-click the DMG helper, or run the command below.',
        },
      ],
      sections: [
        {
          id: 'install',
          title: 'macOS Gatekeeper first-launch approval',
          paragraphs: [
            'Open-source GitHub releases are ad-hoc signed rather than Apple notarized, so macOS prompts once on first launch. Use any method below; future Sparkle 2 EdDSA delta updates install in-app without prompting again:',
          ],
          bullets: [
            'Double-click "打开 Lino · Open Lino.command" inside the DMG helper folder.',
            'Open System Settings → Privacy & Security and click Open Anyway.',
            'Or clear the quarantine flag in Terminal:',
          ],
          code: {
            id: 'docs-gatekeeper-cmd',
            label: 'Allow Lino to open on macOS',
            content: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"\nopen "/Applications/Lino.app"',
          },
        },
        {
          id: 'spaces',
          title: 'Isolated Spaces & environment presets',
          paragraphs: [
            'Separate work, personal, and research contexts inside one native macOS window. Each Space isolates tabs, cookies, site storage, logins, and bookmarks — plus optional device presets, timezone, language, font isolation, and WebRTC IP leak protection.',
          ],
          link: {
            page: 'proxy',
            label: 'Explore Space isolation & proxies →',
          },
        },
        {
          id: 'proxies',
          title: 'Per-Space sing-box proxies',
          paragraphs: [
            'Add Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, or SOCKS5 nodes in Settings → Proxies and bind a route or proxy chain per Space directly from the URL bar. Includes bulk share-link import, Clash API concurrent latency checks, and automatic localhost/LAN bypass without modifying system proxy settings.',
          ],
          link: {
            page: 'proxy',
            label: 'Read the full Per-Space Proxy guide →',
          },
        },
        {
          id: 'extensions',
          title: 'Web Extensions, Userscripts & Ad Blocking',
          paragraphs: [
            'Native WebKit AdGuard and EasyList ad blocking works out of the box. On macOS 15.4+, install Chrome, Firefox, and Safari Web Extensions per Space from store URLs, archives, or installed browsers, and install Tampermonkey-style .user.js scripts with one click on Greasy Fork, GitHub, and OpenUserJS.',
          ],
          link: {
            page: 'extensions',
            label: 'Extensions & Userscripts guide →',
          },
        },
        {
          id: 'everyday',
          title: 'Performance, Passkeys & Launcher',
          paragraphs: [
            'Built with SwiftUI, AppKit, and system WebKit — featuring 3-state idle tab freezing, RAM-scaled background reclamation, collapsible pinned tab folders, Touch ID & hybrid QR passkeys, bookmark import from Chrome/Safari/Firefox, Chinese Pinyin launcher search, and Sparkle 2 updates.',
          ],
          link: {
            page: 'compare',
            label: 'Compare with Safari, Arc, Orion & Chrome →',
          },
        },
        {
          id: 'build',
          title: 'Build from source (XcodeGen)',
          paragraphs: [
            'Lino Browser is open source under GPL-3.0 and managed with XcodeGen (project.yml). Local builds require macOS 15+ and Xcode:',
          ],
          code: {
            id: 'docs-build-cmd',
            label: 'Clone and build Lino Browser from source',
            content:
              'git clone https://github.com/the-lino/LinoBrowser.git\ncd LinoBrowser\n./scripts/setup.sh\nopen Lino.xcodeproj',
          },
        },
      ],
    },
    proxyPage: {
      eyebrow: 'Per-Space Proxy',
      title: 'Per-Space Proxy & Environment Isolation Browser for macOS',
      lead: 'Route each Space through its own embedded sing-box proxy node or chain — without changing your macOS system proxy or leaking cookies, timezone, fonts, or WebRTC IPs across accounts.',
      pillarsHeading: 'Why per-space routing',
      pillars: [
        {
          title: 'Embedded sing-box core',
          body: 'No external proxy app or TUN takeover required. Assign different outbound nodes to Work, Personal, and Testing Spaces simultaneously.',
        },
        {
          title: 'URL bar route switching',
          body: 'Switch any Space between Direct, a single node, or a multi-hop proxy chain right from the address bar with concurrent latency testing.',
        },
        {
          title: 'Decoupled isolation',
          body: 'Cookies, storage, device presets, timezone, Accept-Language, fonts, and WebRTC IP guard stay isolated per Space — independent of proxy selection.',
        },
      ],
      protocolsHeading: 'Supported sing-box protocols & routing features',
      protocolsLead: 'Import share links in bulk, inspect latency via embedded Clash API, and keep localhost and LAN hosts direct via bypass rules.',
      protocolCols: {
        protocol: 'Protocol / Feature',
        support: 'Lino Support',
        notes: 'Details',
      },
      protocols: [
        { protocol: 'VLESS (Reality / Vision)', support: 'Built-in', notes: 'Share-link import, TLS/Reality fingerprints, per-Space binding' },
        { protocol: 'Hysteria2', support: 'Built-in', notes: 'QUIC-based low-latency transport with concurrent speed check' },
        { protocol: 'Shadowsocks (SS)', support: 'Built-in', notes: 'AEAD & modern ciphers, URI bulk import' },
        { protocol: 'Trojan & VMess', support: 'Built-in', notes: 'TLS/WS/gRPC transports imported directly from subscription links' },
        { protocol: 'SOCKS5 & HTTP(S)', support: 'Built-in', notes: 'Connect to local proxy tools, SSH tunnels, or corporate gateways' },
        { protocol: 'Proxy chains & bypass', support: 'Built-in', notes: 'Multi-hop chains + automatic localhost/LAN and custom host bypass' },
      ],
      stepsHeading: 'How to configure per-space proxies',
      steps: [
        {
          title: 'Import or add nodes',
          body: 'Open Settings → Proxies to paste share links in bulk, add custom sing-box nodes, or assemble multi-hop proxy chains.',
        },
        {
          title: 'Test latency concurrently',
          body: 'Run built-in single-process concurrent latency checks to see real round-trip time across every configured outbound.',
        },
        {
          title: 'Bind per Space in the URL bar',
          body: 'Click the route selector in any Space’s URL bar to pick Direct or a proxy node — other Spaces keep their own routes untouched.',
        },
      ],
      isolationHeading: 'Browser environment isolation',
      isolationCards: [
        {
          title: 'Independent cookie jars & storage',
          body: 'Each Space owns a dedicated WebKit data store for cookies, localStorage, IndexedDB, and active logins — ideal for multi-account workflows on macOS.',
        },
        {
          title: 'Timezone, language, fonts & WebRTC guard',
          body: 'Optionally match a Space’s timezone, browser language, device preset, and font list to your target region while preventing WebRTC local IP leaks.',
        },
      ],
      faqHeading: 'Per-space proxy FAQ',
      faq: [
        {
          id: 'proxy-system-settings',
          question: 'Does Lino Browser change my macOS system proxy or VPN settings?',
          answer:
            'No. Lino’s embedded sing-box engine scopes proxy traffic strictly to the Space you configure. Other Spaces and every other macOS app keep using your normal network connection.',
        },
        {
          id: 'proxy-multi-account',
          question: 'Can two Spaces use different proxies and logins on the same website at once?',
          answer:
            'Yes. Because cookies, storage, and proxy routes are isolated per Space, you can stay signed into two accounts on the same site through two different regions side by side inside one window.',
        },
        {
          id: 'proxy-localhost',
          question: 'Will localhost and local development servers break when a Space uses a proxy?',
          answer:
            'No. Localhost and private LAN addresses bypass the proxy automatically, and you can add custom bypass domains or IP rules in Settings → Proxies.',
        },
      ],
    },
    extensionsPage: {
      eyebrow: 'Extensions & Privacy',
      title: 'Chrome, Firefox & Safari Extensions + Userscripts on Native WebKit',
      lead: 'Keep native macOS WebKit speed and low memory usage while running per-Space browser extensions, Tampermonkey-style userscripts, and built-in AdGuard/EasyList ad blocking.',
      pillarsHeading: 'Extension & privacy pillars',
      pillars: [
        {
          title: 'Per-Space Web Extensions',
          body: 'On macOS 15.4+, install Chrome, Firefox, and Safari extensions independently per Space — with popups, options pages, and shortcuts.',
        },
        {
          title: 'Tampermonkey-style Userscripts',
          body: 'Auto-detects .user.js scripts on Greasy Fork, GitHub, and OpenUserJS for one-click install and isolated per-Space script storage.',
        },
        {
          title: 'Native WebKit Ad Blocking',
          body: 'AdGuard and EasyList filter lists, scriptlets, and extended CSS cosmetic rules compile directly into WebKit content rules.',
        },
      ],
      guidesHeading: 'How extensions, scripts, and ad blocking work',
      guides: [
        {
          id: 'web-extensions',
          title: 'Install from stores, archives, or existing browsers',
          body: 'Bring your essential browser extensions onto native WebKit without switching back to a heavy Chromium runtime:',
          bullets: [
            'Install directly from Chrome Web Store or Firefox Add-ons URLs on macOS 15.4+.',
            'Load unpacked or packaged .crx, .xpi, and .zip archives, or import from installed browsers.',
            'Enable extensions selectively per Space so work tools never clutter personal browsing.',
          ],
        },
        {
          id: 'userscripts',
          title: 'Userscripts with isolated per-Space storage',
          body: 'Customize websites cleanly with lightweight .user.js scripts instead of bloated background extensions:',
          bullets: [
            'Automatic script detection and one-click install/update on Greasy Fork, GitHub, and OpenUserJS.',
            'Supports standard Tampermonkey metadata headers and isolated GM storage per Space.',
            'Toggle individual scripts on or off per Space without reloading unrelated sessions.',
          ],
        },
      ],
      perfHeading: 'Engineered to stay light: 3-state tab freezing & native content rules',
      perfBody:
        'Unlike Chromium browsers that spin up heavy extension runtimes across duplicate processes, Lino compiles ad-block rules into WebKit’s native C++ rule engine and freezes idle background tabs automatically.',
      perfPoints: [
        '3-state tab freezing suspends idle tabs at 0% CPU and wakes them smoothly on click, with an Always-Active site whitelist.',
        'RAM-scaled memory reclamation adapts automatically to your Mac’s installed memory.',
        'Built-in ad blocking runs out of the box with zero third-party extension overhead.',
      ],
      faqHeading: 'Extensions & userscripts FAQ',
      faq: [
        {
          id: 'ext-macos-version',
          question: 'Which macOS version is required for Chrome and Firefox extensions in Lino?',
          answer:
            'Lino Browser runs on macOS 15.0+, while per-Space Chrome, Firefox, and Safari Web Extensions leverage Apple’s WKWebExtension API introduced in macOS 15.4 and later.',
        },
        {
          id: 'ext-adblock-needed',
          question: 'Do I need to install uBlock Origin or AdGuard separately?',
          answer:
            'No. Lino includes native AdGuard and EasyList content blocking, scriptlets, and cosmetic filtering enabled out of the box.',
        },
        {
          id: 'ext-userscripts',
          question: 'Can I use Greasy Fork and Tampermonkey scripts without installing a script manager extension?',
          answer:
            'Yes. Lino has native userscript support built directly into the browser — just visit any .user.js link on Greasy Fork, GitHub, or OpenUserJS to install and scope it per Space.',
        },
      ],
    },
    agentPage: {
      eyebrow: 'AI Agent',
      title: 'AI Agent Browser Automation (CLI & MCP) for macOS',
      lead: 'Connect Claude Code, Cursor, Codex, Antigravity, or OpenClaw to live macOS WebKit tabs via lino-agent v2.2 CLI and stdio MCP — with parallel tab leases, low-token semantic trees, and Space isolation.',
      whyHeading: 'Highlights',
      whyPoints: [
        {
          title: 'Parallel session & tab leases',
          body: 'Each MCP client and terminal gets its own leased tab so concurrent coding agents never clobber each other’s pages.',
        },
        {
          title: 'Space & cookie isolation',
          body: 'Bind to an existing Space to reuse authenticated sessions and its sing-box proxy, or spin up an ephemeral scratch Space.',
        },
        {
          title: 'Local UDS & human handoff',
          body: 'Communicates strictly over a local Unix domain socket and brings Lino forward whenever login, 2FA, or CAPTCHA needs you.',
        },
      ],
      setupHeading: 'Run setup',
      setupLead: 'Run once in Terminal to link ~/.local/bin/lino-agent and install the lino-browser agent skill:',
      setupCmd: '"/Applications/Lino.app/Contents/Helpers/lino-agent" setup',
      mcpHeading: 'Configure stdio MCP',
      mcpLead: 'Add this server entry to Claude Code, Cursor, Codex, or any MCP-compatible client:',
      mcpConfig: `{
  "mcpServers": {
    "lino-browser": {
      "command": "/Users/<you>/.local/bin/lino-agent",
      "args": ["mcp"]
    }
  }
}`,
      vsHeading: 'Why lino-agent instead of headless Chromium or Playwright MCP?',
      vsBody:
        'Headless Playwright spawns a fresh Chromium instance with gigabytes of RAM, no saved macOS logins, and raw accessibility dumps that burn context tokens. lino-agent drives your real native WebKit browser with compact @eN semantic trees, per-Space proxy routing, and instant human handoff.',
      proxyLinkLabel: 'Pair AI sessions with Per-Space Proxies →',
      commandsHeading: 'CLI & MCP command reference',
      commands: [
        { cmd: 'lino-agent setup', desc: 'Link ~/.local/bin/lino-agent and install agent skills.' },
        { cmd: 'lino-agent spaces / space bind "<name>"', desc: 'List Spaces or bind the session to a Space.' },
        { cmd: 'lino-agent space create "temp" --ephemeral', desc: 'Create an isolated scratch Space and clean it up on close.' },
        { cmd: 'lino-agent open <url>', desc: 'Open a URL in a leased tab and return a compact @eN semantic tree.' },
        { cmd: 'lino-agent batch \'[{"op":"fill",...},{"op":"click",...}]\'', desc: 'Execute ordered clicks, fills, iframe switches, and uploads with incremental diffs.' },
        { cmd: 'lino-agent screenshot --full-page', desc: 'Capture an annotated or full-page screenshot of the current tab.' },
        { cmd: 'lino-agent handoff "Please sign in"', desc: 'Bring Lino forward and pause cleanly for manual login or CAPTCHA.' },
      ],
      securityHeading: 'Security boundaries',
      securityPoints: [
        'Local Unix domain socket only — zero TCP ports opened on your network.',
        'File uploads and output paths are strictly restricted to /tmp and ~/Downloads.',
        'Login, 2FA, and CAPTCHA prompts are explicitly handed back to you.',
      ],
      skillLinkLabel: 'SKILL.md',
      llmsLinkLabel: 'llms-full.txt',
    },
    comparePage: {
      eyebrow: 'Compare',
      title: 'Lino Browser vs Safari, Arc, Orion & Chrome on macOS',
      lead: 'Looking for an open-source Arc alternative or a Safari alternative with isolated Spaces, per-Space sing-box proxies, Chrome/Firefox extensions, and local AI MCP on native WebKit?',
      tableCaption: 'Comparison of macOS browsers: Lino Browser vs Safari, Arc, Orion, and Chrome',
      columns: {
        feature: 'Feature',
        lino: 'Lino Browser',
        safari: 'Safari',
        arc: 'Arc',
        orion: 'Orion',
        chrome: 'Chrome',
      },
      rows: [
        {
          feature: 'Rendering engine',
          lino: 'Native WebKit',
          safari: 'Native WebKit',
          arc: 'Chromium',
          orion: 'Native WebKit',
          chrome: 'Chromium',
        },
        {
          feature: 'Isolated Spaces',
          lino: 'Built-in + env presets',
          safari: 'Profiles',
          arc: 'Spaces',
          orion: 'Profiles',
          chrome: 'Separate windows',
        },
        {
          feature: 'Per-Space proxy',
          lino: 'Built-in sing-box',
          safari: 'System proxy only',
          arc: 'Extensions only',
          orion: 'System proxy only',
          chrome: 'Extensions only',
        },
        {
          feature: 'Ad blocking',
          lino: 'Built-in AdGuard/EasyList',
          safari: 'Extensions',
          arc: 'Extensions',
          orion: 'Built-in',
          chrome: 'Extensions',
        },
        {
          feature: 'Web Extensions',
          lino: 'Chrome, Firefox & Safari (15.4+)',
          safari: 'Safari Store only',
          arc: 'Chrome Store',
          orion: 'Chrome & Firefox',
          chrome: 'Chrome Store',
        },
        {
          feature: 'Userscripts',
          lino: 'Built-in per Space',
          safari: 'Paid/3P extension',
          arc: 'Extension',
          orion: 'Extension',
          chrome: 'Extension',
        },
        {
          feature: 'Idle tab freezing',
          lino: '3-state + RAM-scaled',
          safari: 'System-managed',
          arc: 'Chromium sleep',
          orion: 'Low-power WebKit',
          chrome: 'Memory Saver',
        },
        {
          feature: 'Local AI Agent (MCP)',
          lino: 'Built-in CLI & stdio MCP',
          safari: '—',
          arc: '—',
          orion: '—',
          chrome: 'External Playwright/CDP',
        },
        {
          feature: 'License & telemetry',
          lino: 'Open source (GPL-3.0) · None',
          safari: 'Closed · Apple',
          arc: 'Closed · Account required',
          orion: 'Closed · Zero telemetry',
          chrome: 'Closed · Google',
        },
      ],
      headToHeadHeading: 'Head-to-head macOS browser comparisons',
      headToHead: [
        {
          title: 'Lino Browser vs Arc (Arc Alternative on macOS)',
          body: 'Arc uses Chromium, requires an account, and is in maintenance mode. Lino keeps sidebar Spaces and pinned tab folders on native macOS WebKit — using less RAM and battery while adding per-Space sing-box proxies and GPL-3.0 open-source transparency.',
        },
        {
          title: 'Lino Browser vs Safari',
          body: 'Both run on Apple’s native WebKit engine for crisp macOS scrolling and Touch ID passkeys. Lino adds sidebar Spaces, per-Space sing-box proxy routing, Chrome/Firefox Web Extensions (macOS 15.4+), built-in userscripts, AdGuard ad blocking, and local MCP.',
        },
        {
          title: 'Lino Browser vs Orion',
          body: 'Both are native WebKit browsers with extension support and built-in ad blocking. Lino is 100% open source under GPL-3.0 and adds embedded per-Space sing-box proxies, environment isolation, native userscripts, and lino-agent MCP automation.',
        },
        {
          title: 'Lino Browser vs Chrome',
          body: 'Chrome ships a heavy cross-platform Chromium engine and requires separate windows for profiles. Lino stays native to macOS with SwiftUI, AppKit, and WebKit, 3-state tab freezing, zero telemetry, and instant Space switching inside one window.',
        },
      ],
      chooseLinoHeading: 'When Lino Browser fits best',
      chooseLino: [
        'You want native macOS WebKit speed and battery life with Arc-style sidebar Spaces.',
        'You need separate sing-box proxies and isolated cookies/timezones per Space without touching system networking.',
        'You want open-source code (GPL-3.0) with built-in ad blocking, Chrome/Firefox extensions, userscripts, and local AI MCP.',
      ],
      chooseOtherHeading: 'When another browser fits better',
      chooseOther: [
        'You need cross-platform sync across Windows, Linux, or mobile (Lino is macOS-only).',
        'You rely on Safari’s iCloud Tab and Keychain sync with iPhone or iPad.',
        'You depend on Chromium-only enterprise APIs not available in WebKit.',
      ],
    },
    changelogPage: {
      eyebrow: 'Changelog',
      title: 'Lino Browser Release History',
      lead: 'Major changes in each Lino Browser release for macOS. New versions arrive automatically in-app via Sparkle 2.',
      githubReleasesLabel: 'GitHub Releases',
      rssLabel: 'RSS',
      entries: [
        {
          version: '1.6.0',
          tag: 'v1.6.0',
          date: '2026-12-25',
          summary: 'Per-Space browser extensions, pinned folders, 3-state idle tab freezing, and overall performance improvements.',
          items: [
            {
              title: 'Chrome, Firefox & Safari extensions',
              body: 'Install Chrome, Firefox, and Safari Web Extensions per Space on macOS 15.4+ from store URLs, archives, or installed browsers.',
            },
            {
              title: 'Pinned folders & bookmark import',
              body: 'Group pinned tabs into collapsible folders and import bookmarks from Chrome, Safari, or Firefox.',
            },
            {
              title: '3-state idle tab freezing',
              body: 'Automatically suspend inactive tabs at 0% CPU to lower memory usage, with quick wake on click and an Always-Active whitelist.',
            },
            {
              title: 'Userscript auto-detection & concurrent proxy latency test',
              body: 'Auto-detects script pages on Greasy Fork, GitHub, and OpenUserJS and adds Clash API concurrent proxy speed testing.',
            },
          ],
        },
        {
          version: '1.5.0',
          tag: 'v1.5.0',
          date: '2026-12-24',
          summary: 'Per-Space userscripts, parallel AI Agent v2.2 sessions, Pinyin search, and lower memory usage.',
          items: [
            {
              title: 'Tampermonkey-style userscripts',
              body: 'Run .user.js scripts with independent activation and isolated storage per Space.',
            },
            {
              title: 'Parallel AI sessions (lino-agent v2.2)',
              body: 'Concurrent AI tools use separate leased tabs over local stdio MCP without interfering with each other.',
            },
            {
              title: 'Launcher bookmarks & Pinyin search',
              body: 'Search favorites, pinned tabs, and Chinese titles by Pinyin right from the omnibox launcher.',
            },
            {
              title: 'Site icons & memory',
              body: 'Fixed missing favicons and reduced memory growth during long sessions.',
            },
          ],
        },
        {
          version: '1.4.0',
          tag: 'v1.4.0',
          date: '2026-12-22',
          summary: 'Touch ID and phone QR passkeys, smoother scrolling, and RAM-based tab cleanup.',
          items: [
            {
              title: 'Native passkeys',
              body: 'Sign in with Touch ID or scan a hybrid QR code from your phone.',
            },
            {
              title: 'Scrolling & ad blocking',
              body: 'Reduced content-blocking overhead to keep long pages responsive.',
            },
            {
              title: 'Memory cleanup',
              body: 'Background tabs release memory based on available system RAM.',
            },
          ],
        },
        {
          version: '1.3.0',
          tag: 'v1.3.0',
          date: '2026-12-20',
          summary: 'Per-Space sing-box proxy settings, address bar route switching, and autofill fixes.',
          items: [
            {
              title: 'Per-Space sing-box proxies',
              body: 'Assign Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, or SOCKS5 proxies per Space and switch routes from the address bar.',
            },
            {
              title: 'Proxy chains & link import',
              body: 'Bulk import share links, configure proxy chains, and bypass localhost/LAN addresses.',
            },
            {
              title: 'Password autofill',
              body: 'Improved login form detection across more sites.',
            },
          ],
        },
        {
          version: '1.2.0',
          tag: 'v1.2.0',
          date: '2026-12-16',
          summary: 'URL autocomplete, smoother tab drag-and-drop, and OAuth login fixes.',
          items: [
            {
              title: 'Address bar autocomplete',
              body: 'Inline URL autocomplete with clearer suggestion ranking.',
            },
            {
              title: 'Tab organization',
              body: 'Smoother drag-and-drop across pinned and regular tabs.',
            },
            {
              title: 'Sign-in popups & localhost',
              body: 'Fixed third-party OAuth popups and kept localhost direct.',
            },
          ],
        },
      ],
    },
    faqPage: {
      eyebrow: 'FAQ',
      title: 'Frequently Asked Questions — Lino Browser',
      lead: 'Direct answers about Lino Browser (thelino.org), installation, sing-box proxies, extensions, privacy, and how it compares to other macOS browsers.',
      items: [
        {
          id: 'standalone-browser',
          question: 'What is Lino Browser? Is it related to Linoit, Lino AI Canvas, or The Lino?',
          answer:
            'Lino Browser (thelino.org) is a standalone, free, open-source native macOS desktop web browser built with SwiftUI, AppKit, and WebKit (installed as Lino.app). It is completely unrelated to Linoit web sticky notes (linoit.com), Lino AI Canvas (lino.one), Lilo Browser, or thelino.com tableware.',
        },
        {
          id: 'privacy-and-free',
          question: 'Is Lino Browser free? Does it collect telemetry or require an account?',
          answer:
            'Lino Browser is 100% free and open source under GPL-3.0. There is no account requirement, no telemetry, and no hosted backend — your browsing history, passwords, Spaces, and proxy settings stay strictly on your Mac.',
        },
        {
          id: 'gatekeeper',
          question: 'Why does macOS Gatekeeper warn on first launch?',
          answer:
            'Open-source GitHub releases are ad-hoc signed rather than Apple notarized. Approve Lino.app once via System Settings → Privacy & Security → Open Anyway, the helper script inside the DMG, or xattr -dr com.apple.quarantine "/Applications/Lino.app". Subsequent Sparkle 2 EdDSA-verified in-app updates do not prompt again.',
        },
        {
          id: 'arc-safari-alternative',
          question: 'How does Lino Browser compare to Arc, Safari, and Orion on macOS?',
          answer:
            'Unlike Arc and Chrome (Chromium), Lino runs on Apple’s native WebKit engine for lower memory and battery usage. Compared to Safari and Orion, Lino is GPL-3.0 open source and adds sidebar Spaces, embedded per-Space sing-box proxies, environment isolation, native userscripts, and built-in MCP AI automation.',
        },
        {
          id: 'proxy-protocols',
          question: 'Which proxy protocols does Lino Browser’s built-in sing-box support?',
          answer:
            'Lino supports Shadowsocks, VMess, VLESS (including Reality), Trojan, Hysteria2, HTTP/HTTPS, and SOCKS5, along with multi-hop proxy chains, bulk share-link import, concurrent latency testing, and per-host bypass rules — all scoped per Space without touching macOS system proxy settings.',
        },
        {
          id: 'spaces-and-proxies',
          question: 'How do isolated Spaces and environment presets work together?',
          answer:
            'Each Space maintains separate tabs, cookies, site storage, and logins. Optionally configure device presets, timezone, language, font isolation, and WebRTC IP leak protection independently from which proxy route you select in the URL bar.',
        },
        {
          id: 'extensions-and-scripts',
          question: 'Are Chrome, Firefox, and Safari extensions and Tampermonkey userscripts supported?',
          answer:
            'Yes. Native AdGuard/EasyList ad blocking is built in. On macOS 15.4+, Chrome, Firefox, and Safari Web Extensions can be installed per Space from store URLs or archives, alongside built-in Tampermonkey-style .user.js userscripts with Greasy Fork auto-detection.',
        },
        {
          id: 'ai-agent',
          question: 'How does the AI Agent (lino-agent CLI & MCP) integration work?',
          answer:
            'Run "/Applications/Lino.app/Contents/Helpers/lino-agent" setup once to connect Claude Code, Cursor, Codex, or other MCP clients over a local Unix domain socket. Agents receive parallel tab leases, compact semantic trees, Space isolation, and explicit handoff for logins or CAPTCHA.',
        },
        {
          id: 'platforms',
          question: 'Which Macs and macOS versions are supported?',
          answer:
            'Lino Browser requires macOS 15.0 or later and ships dedicated native builds for both Apple Silicon (M1–M4) and Intel (x86_64) Macs. Web Extensions require macOS 15.4+. There are no plans for Windows, Linux, or mobile versions.',
        },
      ],
    },
    footer: {
      description: 'Open-source native macOS WebKit browser.',
      disambiguation:
        'Official site of Lino Browser (thelino.org) — standalone native macOS WebKit browser, distinct from Linoit and Lino AI Canvas.',
      licenseLine: 'GPL-3.0 · Modified fork of Ora Browser · Acknowledges Linux.do',
      productLinks: [
        { label: 'Docs', href: '/docs/' },
        { label: 'Per-Space Proxy', href: '/proxy/' },
        { label: 'Extensions', href: '/extensions/' },
        { label: 'AI Agent', href: '/agent/' },
        { label: 'Compare', href: '/compare/' },
        { label: 'Changelog', href: '/changelog/' },
        { label: 'FAQ', href: '/faq/' },
        { label: 'GitHub', href: LINKS.repo, external: true },
      ],
      resourceLinks: [
        { label: 'Releases', href: LINKS.releases, external: true },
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
        title: 'Lino Browser — 开源原生 macOS WebKit 浏览器（独立空间与代理）',
        description:
          'Lino Browser 是一款免费开源的原生 macOS WebKit 浏览器，可替代 Arc 与 Safari：支持独立空间隔离、按空间 sing-box 代理、Chrome/Firefox 扩展、油猴脚本与本地 AI Agent（MCP）。',
        ogAlt: 'Lino Browser — 开源原生 macOS WebKit 浏览器，支持独立空间、按空间 sing-box 代理与扩展',
      },
      docs: {
        title: '安装与使用文档 — Lino Browser（macOS 原生浏览器）',
        description:
          'Lino Browser macOS 15+ 安装指南（Apple Silicon 与 Intel）、Gatekeeper 首次放行、按空间 sing-box 代理、浏览器扩展、油猴脚本与源码构建教程。',
        ogAlt: 'Lino Browser macOS 安装、空间隔离、sing-box 代理、扩展与用户脚本完整文档',
      },
      proxy: {
        title: '按空间代理与环境隔离浏览器（sing-box）— Lino Browser macOS',
        description:
          '在 macOS 原生 WebKit 浏览器中按空间独立绑定 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP 与 SOCKS5 代理，支持代理链、并发测速与 WebRTC 防泄露。',
        ogAlt: 'Lino Browser 按空间 sing-box 代理路由与浏览器环境隔离指南',
      },
      extensions: {
        title: 'macOS WebKit 浏览器扩展、油猴脚本与广告拦截 — Lino Browser',
        description:
          '在 macOS 15.4+ 原生 WebKit 上按空间安装 Chrome、Firefox 与 Safari 扩展，内置 Greasy Fork 油猴脚本与 AdGuard / EasyList 广告拦截。',
        ogAlt: 'Lino Browser Chrome/Firefox/Safari 扩展、油猴用户脚本与原生广告拦截介绍',
      },
      agent: {
        title: 'AI Agent 浏览器 MCP 与 CLI（lino-agent）— Lino Browser',
        description:
          '通过 lino-agent v2.2 CLI 与本地 stdio MCP 让 Claude Code、Cursor、Codex 驱动真实 macOS WebKit 标签页，支持并行租约、低 Token 语义树与空间隔离。',
        ogAlt: 'Lino Browser 内置 lino-agent v2.2 CLI 与 MCP 协议说明',
      },
      compare: {
        title: 'Lino Browser 对比 Safari、Arc、Orion 与 Chrome — macOS 浏览器替代方案',
        description:
          '客观对比 Lino Browser 与 Safari、Arc、Orion、Chrome 在 WebKit 内核、独立空间、按空间 sing-box 代理、扩展、油猴脚本与 AI MCP 上的差异。',
        ogAlt: 'Lino Browser 与 Safari、Arc、Orion、Chrome 的 macOS 浏览器对比',
      },
      changelog: {
        title: '版本更新日志 — Lino Browser（macOS 浏览器）',
        description:
          'Lino Browser macOS 更新日志：v1.6.0（按空间浏览器扩展、固定标签文件夹、三态闲置冻结）、v1.5.0（油猴脚本、Agent v2.2）、v1.4.0 与 v1.3.0。',
        ogAlt: 'Lino Browser macOS 版本更新日志与发布历史',
      },
      faq: {
        title: '常见问题 FAQ — Lino Browser 独立 macOS WebKit 浏览器',
        description:
          '解答关于 Lino Browser 的常见问题：独立 macOS 桌面浏览器说明（区分 Linoit 与 Lino AI Canvas）、Gatekeeper 放行、sing-box 代理、扩展、隐私与 MCP。',
        ogAlt: 'Lino Browser macOS 常见问题解答',
      },
    },
    nav: {
      ariaLabel: '主菜单',
      docs: '文档',
      proxy: '按空间代理',
      extensions: '扩展与脚本',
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
        proxy: '按空间代理',
        extensions: '扩展与脚本',
        agent: 'AI Agent 与 MCP',
        compare: '浏览器对比',
        changelog: '更新日志',
        faq: '常见问题',
      },
    },
    hero: {
      githubLabel: 'GitHub',
      headline: 'Lino Browser，原生 macOS WebKit 浏览器。',
      subhead:
        '每一次点击，都轻盈自如。基于 Swift 与系统 WebKit 的免费开源 macOS 浏览器，内置独立空间、按空间 sing-box 代理、Chrome/Firefox 扩展、油猴脚本、广告拦截与本地 AI Agent（MCP）。',
      primaryCta: '下载 macOS 版',
      intelLink: 'Intel 版本',
      requirement: 'macOS 15+',
      screenshotAlt: 'Lino Browser 独立 macOS WebKit 浏览器主窗口与侧边栏空间实机截图',
    },
    features: {
      heading: '专为 macOS 原生打造',
      subheading:
        '系统级 WebKit 轻快体验，内置按空间 sing-box 代理、浏览器扩展、油猴脚本与本地 AI 接口。',
      points: [
        {
          title: '按空间 sing-box 代理',
          body: '每个空间独立绑定 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP 或 SOCKS5 节点与代理链，在地址栏一键切换。',
          href: 'proxy',
          linkLabel: '查看按空间代理指南 →',
        },
        {
          title: '空间环境与隐私隔离',
          body: '标签、Cookie、设备预设、时区、语言、字体隔离与 WebRTC IP 防泄露按空间彻底分离，互不干扰。',
          href: 'proxy',
          linkLabel: '了解环境隔离 →',
        },
        {
          title: 'Chrome / Firefox 扩展与油猴脚本',
          body: 'macOS 15.4+ 支持按空间安装 Chrome、Firefox 与 Safari 扩展，内置 Greasy Fork 油猴脚本与原生 AdGuard 广告拦截。',
          href: 'extensions',
          linkLabel: '扩展与油猴脚本指南 →',
        },
        {
          title: '原生 SwiftUI 与 WebKit 性能',
          body: '不捆绑 Chromium 内核，支持三态闲置标签冻结、Touch ID 与扫码通行密钥、启动器中文拼音检索。',
          href: 'compare',
          linkLabel: '对比 Safari、Arc、Orion 与 Chrome →',
        },
        {
          title: '本地 AI Agent（CLI & MCP）',
          body: '通过本地 Unix Socket 与 lino-agent MCP，让 Claude Code、Cursor、Codex 并行操作真实标签页并支持人工接管。',
          href: 'agent',
          linkLabel: '配置 lino-agent MCP →',
        },
        {
          title: '开源免费 · 零数据收集',
          body: '基于 GPL-3.0 完全开源，无需登录账号，Apple Silicon 与 Intel 均支持 Sparkle 2 EdDSA 增量更新。',
          href: 'docs',
          linkLabel: '安装与源码构建文档 →',
        },
      ],
      gatekeeperHeading: 'macOS 首次打开说明（临时签名）',
      gatekeeperNote:
        '首次打开如遇临时签名提示，可在「隐私与安全性」放行、运行 DMG 内脚本，或在终端执行：',
      gatekeeperCmd: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"',
      copyLabel: '复制',
      copiedLabel: '已复制',
    },
    homeCompare: {
      heading: 'Lino Browser 与其他 macOS 浏览器有何不同',
      body: '想要 Safari 级别的原生 WebKit 轻快与省电，同时拥有 Arc 风格的空间隔离、内置按空间 sing-box 代理、Chrome/Firefox 扩展与本地 MCP 接口？',
      cta: '查看与 Safari / Arc / Orion / Chrome 的对比',
      agentCta: '了解 lino-agent CLI 与 MCP',
    },
    homeFaq: {
      heading: '常见问题',
      subheading: '快速了解 Lino Browser 的定位、安装放行、按空间代理与扩展能力。',
      moreLink: '查看全部常见问题',
      items: [
        {
          id: 'what-is-lino-browser',
          question: '什么是 Lino Browser？它是一款独立的 macOS 浏览器吗？',
          answer:
            '是的。Lino Browser（thelino.org）是一款独立安装、免费开源的原生 macOS 桌面网页浏览器，使用 SwiftUI、AppKit 与 Apple WebKit 构建，安装后即为 /Applications/Lino.app。它与网页便签 Linoit（linoit.com）、Lino AI Canvas（lino.one）及 Lilo Browser 完全无关。',
        },
        {
          id: 'why-gatekeeper',
          question: '为什么首次打开会提示「无法验证开发者」？安全吗？',
          answer:
            'GitHub 开源发行版使用 ad-hoc 临时签名而非 Apple 公证。Lino Browser 基于 GPL-3.0 完全开源，源码公开可审计，也可使用 XcodeGen 自行编译。首次通过「系统设置 → 隐私与安全性 → 仍要打开」、DMG 助启脚本或终端命令放行一次即可；后续 Sparkle 2 应用内更新经 EdDSA 签名校验，不再拦截。',
        },
        {
          id: 'per-space-proxy',
          question: '按空间代理（Per-Space Proxy）是如何工作的？',
          answer:
            'Lino Browser 内嵌 sing-box 核心，每个空间都可以独立绑定 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP 或 SOCKS5 节点或代理链，不修改 macOS 系统代理，也不影响其他空间的流量，在地址栏即可随时切换。',
        },
        {
          id: 'extensions-and-mcp',
          question: '是否支持 Chrome 扩展、油猴脚本与 AI Agent MCP？',
          answer:
            '支持。macOS 15.4+ 可按空间安装 Chrome、Firefox 与 Safari 扩展，内置油猴脚本与 AdGuard / EasyList 广告拦截；同时内置 lino-agent v2.2（CLI 与本地 stdio MCP），可直接接入 Claude Code、Cursor 与 Codex。',
        },
      ],
    },
    docsPage: {
      eyebrow: '文档',
      title: 'Lino Browser 安装与使用文档（macOS）',
      lead: '涵盖 macOS 15+（Apple Silicon 与 Intel）下载安装、Gatekeeper 首次放行、独立空间、按空间 sing-box 代理、扩展、油猴脚本与源码构建。',
      tocLabel: '概览',
      installSteps: [
        {
          title: '下载',
          body: 'M 系列芯片选 Apple Silicon DMG，Intel Mac 选 Intel（x86_64）DMG。',
        },
        {
          title: '安装',
          body: '打开 DMG 镜像，将 Lino.app 拖入「应用程序」文件夹。',
        },
        {
          title: '首次打开',
          body: '在「隐私与安全性」放行一次、双击 DMG 助启脚本或运行下方命令。',
        },
      ],
      sections: [
        {
          id: 'install',
          title: '首次打开提示「无法验证开发者」（Gatekeeper）',
          paragraphs: [
            '开源版本采用本地临时签名（未经 Apple 公证），首次启动需放行一次，后续通过 Sparkle 2 EdDSA 增量更新不再提示：',
          ],
          bullets: [
            '双击 DMG 内「打不开？ Can’t open?」文件夹里的「打开 Lino · Open Lino.command」。',
            '前往「系统设置 → 隐私与安全性」，点击「仍要打开」。',
            '或在终端清除隔离属性并启动：',
          ],
          code: {
            id: 'docs-gatekeeper-cmd',
            label: '允许在 macOS 上打开 Lino',
            content: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"\nopen "/Applications/Lino.app"',
          },
        },
        {
          id: 'spaces',
          title: '独立空间与环境隔离',
          paragraphs: [
            '在一个原生 macOS 窗口内区分工作、个人与调研场景。每个空间的标签页、Cookie、站点存储、登录态与书签彻底独立，并可按需开启设备预设、时区、语言、字体隔离与 WebRTC 防泄露。',
          ],
          link: {
            page: 'proxy',
            label: '查看空间隔离与代理详情 →',
          },
        },
        {
          id: 'proxies',
          title: '按空间 sing-box 代理',
          paragraphs: [
            '在「设置 → 代理」导入 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP 或 SOCKS5 节点与代理链，支持分享链接批量导入、Clash API 并发测速与本机直连绕过规则，在地址栏直接切换且不修改系统代理。',
          ],
          link: {
            page: 'proxy',
            label: '阅读按空间代理完整指南 →',
          },
        },
        {
          id: 'extensions',
          title: '浏览器扩展、油猴脚本与广告拦截',
          paragraphs: [
            '内置 AdGuard 与 EasyList 原生 WebKit 广告拦截。macOS 15.4+ 支持按空间安装 Chrome、Firefox 与 Safari 扩展（商店链接、压缩包或从本地浏览器导入），并支持在 Greasy Fork、GitHub 与 OpenUserJS 一键安装油猴脚本。',
          ],
          link: {
            page: 'extensions',
            label: '查看扩展与油猴脚本指南 →',
          },
        },
        {
          id: 'everyday',
          title: '性能、通行密钥与启动器',
          paragraphs: [
            '基于 SwiftUI、AppKit 与系统 WebKit，内置三态闲置标签冻结、按内存自动回收、可折叠固定标签文件夹、Touch ID 与手机扫码通行密钥、Chrome/Safari/Firefox 书签导入与启动器中文拼音搜索。',
          ],
          link: {
            page: 'compare',
            label: '对比 Safari、Arc、Orion 与 Chrome →',
          },
        },
        {
          id: 'build',
          title: '从源码构建（XcodeGen）',
          paragraphs: [
            '基于 GPL-3.0 开源并使用 XcodeGen（project.yml）管理工程，本地编译需要 macOS 15+ 与 Xcode：',
          ],
          code: {
            id: 'docs-build-cmd',
            label: '克隆并从源码构建 Lino Browser',
            content:
              'git clone https://github.com/the-lino/LinoBrowser.git\ncd LinoBrowser\n./scripts/setup.sh\nopen Lino.xcodeproj',
          },
        },
      ],
    },
    proxyPage: {
      eyebrow: '按空间代理',
      title: 'macOS 按空间代理与环境隔离浏览器（内置 sing-box）',
      lead: '为每个 Space 空间独立绑定 sing-box 代理节点或代理链——不改动 macOS 系统代理，同时隔离不同账号的 Cookie、时区、语言、字体与 WebRTC IP。',
      pillarsHeading: '为什么使用按空间代理',
      pillars: [
        {
          title: '内嵌 sing-box 核心',
          body: '无需额外代理软件接管全局流量。工作、日常、测试空间可同时走不同地区的节点或保持直连。',
        },
        {
          title: '地址栏即时切换线路',
          body: '在任意空间的地址栏一键切换直连、单节点或代理链，并支持单进程并发测速查看真实延迟。',
        },
        {
          title: '代理与环境隔离解耦',
          body: '独立 Cookie、设备预设、时区、语言、字体隔离与 WebRTC IP 防泄露均按空间生效，与代理节点自由组合。',
        },
      ],
      protocolsHeading: '支持的 sing-box 协议与路由能力',
      protocolsLead: '支持主流代理分享链接批量导入、Clash API 并发测速，以及 localhost/局域网自动直连绕过。',
      protocolCols: {
        protocol: '协议 / 能力',
        support: 'Lino 支持',
        notes: '说明',
      },
      protocols: [
        { protocol: 'VLESS（Reality / Vision）', support: '原生内置', notes: '支持分享链接导入、TLS/Reality 指纹与按空间绑定' },
        { protocol: 'Hysteria2', support: '原生内置', notes: '基于 QUIC 的低延迟传输，支持并发延迟测速' },
        { protocol: 'Shadowsocks（SS）', support: '原生内置', notes: '主流加密方式与 URI 批量导入' },
        { protocol: 'Trojan 与 VMess', support: '原生内置', notes: '支持 TLS/WS/gRPC 传输并直接从链接导入' },
        { protocol: 'SOCKS5 与 HTTP(S)', support: '原生内置', notes: '可对接本机代理端口、SSH 隧道或企业内网网关' },
        { protocol: '代理链与绕过规则', support: '原生内置', notes: '多跳代理链、本机/局域网默认直连及自定义绕过域名' },
      ],
      stepsHeading: '三步配置按空间代理',
      steps: [
        {
          title: '导入或添加代理节点',
          body: '打开「设置 → 代理」，批量粘贴分享链接、手动新建 sing-box 节点或组合多跳代理链。',
        },
        {
          title: '一键并发测速',
          body: '使用内置单进程并发测速功能，快速筛选各出站节点的真实延迟与可用性。',
        },
        {
          title: '在地址栏为当前空间选路',
          body: '点击地址栏代理菜单选择直连或指定节点，其他空间的路由与连接状态不受任何影响。',
        },
      ],
      isolationHeading: '浏览器环境隔离',
      isolationCards: [
        {
          title: '独立 Cookie 与站点存储',
          body: '每个空间拥有独立的 WebKit 数据存储（Cookie、localStorage、IndexedDB 与登录状态），适合在 macOS 上多账号并行办公。',
        },
        {
          title: '时区、语言、字体与 WebRTC 防护',
          body: '可按需为空间指定设备预设、时区、Accept-Language、字体隔离与 WebRTC IP 防泄露，减少跨账号关联风险。',
        },
      ],
      faqHeading: '按空间代理常见问题',
      faq: [
        {
          id: 'proxy-system-settings',
          question: '使用 Lino 的代理功能会修改 macOS 系统代理或影响其他软件吗？',
          answer:
            '不会。Lino 内置的 sing-box 仅作用于你所配置的特定空间，其他空间以及 Mac 上的其他应用全部保持原有网络连接不变。',
        },
        {
          id: 'proxy-multi-account',
          question: '能否在同一个窗口里用不同代理同时登录同一个网站的两个账号？',
          answer:
            '可以。每个空间的 Cookie、站点存储和代理线路彼此独立，你可以在同一窗口的不同空间里同时登录不同账号并走不同地区线路。',
        },
        {
          id: 'proxy-localhost',
          question: '开启空间代理后，访问 localhost 或内网开发服务会受影响吗？',
          answer:
            '不会。localhost 与局域网地址默认直连绕过代理，你也可以在「设置 → 代理」中自定义更多绕过域名与规则。',
        },
      ],
    },
    extensionsPage: {
      eyebrow: '扩展与隐私',
      title: '原生 WebKit 上的 Chrome、Firefox 与 Safari 扩展及油猴脚本',
      lead: '保留 macOS 原生 WebKit 的轻快与低内存占用，同时按空间使用主流浏览器扩展、Greasy Fork 油猴脚本与内置 AdGuard / EasyList 广告拦截。',
      pillarsHeading: '扩展与隐私核心能力',
      pillars: [
        {
          title: '按空间安装浏览器扩展',
          body: '在 macOS 15.4+ 上按空间独立安装 Chrome、Firefox 与 Safari 扩展，完整支持弹窗、选项页与快捷键。',
        },
        {
          title: '原生油猴脚本（Userscripts）',
          body: '访问 Greasy Fork、GitHub 与 OpenUserJS 时自动识别 .user.js 一键安装，并按空间隔离脚本存储。',
        },
        {
          title: '内置原生广告拦截',
          body: 'AdGuard 与 EasyList 规则、Scriptlets 与元素隐藏直接编译为 WebKit 原生内容拦截规则。',
        },
      ],
      guidesHeading: '扩展、油猴脚本与广告拦截说明',
      guides: [
        {
          id: 'web-extensions',
          title: '从商店链接、压缩包或已安装浏览器导入扩展',
          body: '无需退回耗内存的 Chromium 浏览器，即可在原生 WebKit 上使用常用扩展：',
          bullets: [
            'macOS 15.4+ 支持直接通过 Chrome 网上应用店或 Firefox 附加组件链接安装。',
            '支持加载 .crx、.xpi、.zip 扩展包，或从本机已安装的浏览器直接导入。',
            '按空间独立开关扩展，工作工具与日常浏览互不干扰。',
          ],
        },
        {
          id: 'userscripts',
          title: '油猴风格脚本与空间隔离存储',
          body: '用轻量的 .user.js 脚本增强网页功能，无需额外安装脚本管理器扩展：',
          bullets: [
            '自动检测 Greasy Fork、GitHub 与 OpenUserJS 上的用户脚本页面，一键安装与更新。',
            '兼容常见 Tampermonkey 元数据与 GM 存储接口，不同空间的数据完全隔离。',
            '按空间独立启用或停用单个脚本，不影响其他空间会话。',
          ],
        },
      ],
      perfHeading: '既能装扩展，依然保持轻快：三态闲置冻结与原生内容规则',
      perfBody:
        'Lino 将广告拦截规则直接编译进 WebKit 原生内容引擎，并结合三态闲置标签冻结与按设备内存自动回收机制，避免后台标签与扩展拖慢 Mac。',
      perfPoints: [
        '三态闲置标签冻结将不活跃标签降至 0% CPU，点击秒级恢复，支持常驻白名单。',
        '后台内存回收根据 Mac 物理内存容量自动调节水位。',
        '原生广告拦截开箱即用，无需再叠加第三方去广告扩展。',
      ],
      faqHeading: '扩展与油猴脚本常见问题',
      faq: [
        {
          id: 'ext-macos-version',
          question: '使用 Chrome 与 Firefox 扩展需要什么版本的 macOS？',
          answer:
            'Lino Browser 支持 macOS 15.0 及以上系统；按空间安装 Chrome、Firefox 与 Safari 浏览器扩展基于 Apple 的 WKWebExtension API，需要 macOS 15.4 及以上版本。',
        },
        {
          id: 'ext-adblock-needed',
          question: '还需要自己安装 AdGuard 或 uBlock Origin 去广告扩展吗？',
          answer:
            '不需要。Lino 已内置基于 AdGuard 与 EasyList 的原生 WebKit 广告拦截、Scriptlets 与元素隐藏，安装后默认生效。',
        },
        {
          id: 'ext-userscripts',
          question: '运行油猴脚本需要先装 Tampermonkey 扩展吗？',
          answer:
            '不需要。Lino 原生内置油猴用户脚本引擎，在 Greasy Fork、GitHub 或 OpenUserJS 打开脚本页即可一键安装并按空间隔离运行。',
        },
      ],
    },
    agentPage: {
      eyebrow: 'AI Agent',
      title: '本地 AI Agent 浏览器自动化（CLI 与 MCP）',
      lead: '通过内置 lino-agent v2.2 CLI 与本地 stdio MCP，让 Claude Code、Cursor、Codex、Antigravity 与 OpenClaw 直接驱动真实 macOS WebKit 标签页，支持并行租约、低 Token 语义树与空间隔离。',
      whyHeading: '特性',
      whyPoints: [
        {
          title: '多会话并行与标签租约',
          body: '每个 MCP 连接与终端自动获得独立标签页租约，多个 AI 任务并行执行互不覆盖。',
        },
        {
          title: '空间隔离与代理复用',
          body: '可绑定已有空间复用登录状态与该空间的 sing-box 代理，也可创建临时空间并在结束后自动清理。',
        },
        {
          title: '本机通信与人工接管',
          body: '仅通过本地 Unix Domain Socket 通信，遇到登录、二次验证或人机校验时将窗口置前交由你处理。',
        },
      ],
      setupHeading: '安装本地桥接',
      setupLead: '在终端运行一次，自动配置 ~/.local/bin/lino-agent 与 lino-browser 技能文件：',
      setupCmd: '"/Applications/Lino.app/Contents/Helpers/lino-agent" setup',
      mcpHeading: '配置 stdio MCP',
      mcpLead: '添加到 Claude Code、Cursor、Codex 或任意兼容 MCP 的客户端配置中：',
      mcpConfig: `{
  "mcpServers": {
    "lino-browser": {
      "command": "/Users/<you>/.local/bin/lino-agent",
      "args": ["mcp"]
    }
  }
}`,
      vsHeading: '为什么用 lino-agent 替代无头 Chromium / Playwright MCP？',
      vsBody:
        '无头 Playwright 每次都要拉起沉重的 Chromium 进程，既占内存又缺少现成登录态，庞大 DOM 还会消耗大量 Token。lino-agent 直接操控原生 WebKit 浏览器，输出紧凑的 @eN 语义树，天然支持按空间代理与验证码人工接管。',
      proxyLinkLabel: '搭配按空间代理隔离自动化会话 →',
      commandsHeading: 'CLI 与 MCP 命令参考',
      commands: [
        { cmd: 'lino-agent setup', desc: '配置 ~/.local/bin/lino-agent 命令行并安装技能文件。' },
        { cmd: 'lino-agent spaces / space bind "<名称>"', desc: '查看空间列表或将当前会话绑定到指定空间。' },
        { cmd: 'lino-agent space create "temp" --ephemeral', desc: '创建隔离临时空间，关闭后自动清理。' },
        { cmd: 'lino-agent open <url>', desc: '在独立租约标签页中打开网页并返回紧凑 @eN 语义树。' },
        { cmd: 'lino-agent batch \'[{"op":"fill",...},{"op":"click",...}]\'', desc: '批量执行填表、点击、iframe 切换与上传，并返回增量差异。' },
        { cmd: 'lino-agent screenshot --full-page', desc: '截取当前标签页标注图或整页画面。' },
        { cmd: 'lino-agent handoff "请完成登录或验证"', desc: '将 Lino 置前并暂停，等待你完成登录或人机验证。' },
      ],
      securityHeading: '安全边界',
      securityPoints: [
        '仅限本机 Unix Domain Socket 通信，不监听任何网络端口。',
        '文件上传与输出读写严格限制在 /tmp 与 ~/Downloads 目录。',
        '登录、验证码与二次验证交由人工接管完成。',
      ],
      skillLinkLabel: 'SKILL.md',
      llmsLinkLabel: 'llms-full.txt',
    },
    comparePage: {
      eyebrow: '对比',
      title: 'Lino Browser 对比 Safari、Arc、Orion 与 Chrome（macOS）',
      lead: '正在寻找开源的 Arc 替代品或功能更强的 Safari 替代浏览器？一览 Lino Browser 在原生 WebKit、独立空间、按空间 sing-box 代理、扩展与本地 AI MCP 上的完整对比。',
      tableCaption: 'macOS 浏览器对比：Lino Browser vs Safari、Arc、Orion、Chrome',
      columns: {
        feature: '对比项目',
        lino: 'Lino Browser',
        safari: 'Safari',
        arc: 'Arc',
        orion: 'Orion',
        chrome: 'Chrome',
      },
      rows: [
        {
          feature: '渲染内核',
          lino: '原生 WebKit',
          safari: '原生 WebKit',
          arc: 'Chromium',
          orion: '原生 WebKit',
          chrome: 'Chromium',
        },
        {
          feature: '独立空间',
          lino: '内置 + 环境预设',
          safari: '用户档案',
          arc: '空间',
          orion: '用户档案',
          chrome: '多窗口档案',
        },
        {
          feature: '按空间代理',
          lino: '内置 sing-box',
          safari: '仅系统代理',
          arc: '仅靠扩展',
          orion: '仅系统代理',
          chrome: '仅靠扩展',
        },
        {
          feature: '广告拦截',
          lino: '内置 AdGuard / EasyList',
          safari: '需装扩展',
          arc: '需装扩展',
          orion: '内置',
          chrome: '需装扩展',
        },
        {
          feature: '浏览器扩展',
          lino: 'Chrome / Firefox / Safari（15.4+）',
          safari: '仅 Safari 商店',
          arc: 'Chrome 商店',
          orion: 'Chrome / Firefox',
          chrome: 'Chrome 商店',
        },
        {
          feature: '油猴用户脚本',
          lino: '内置并按空间隔离',
          safari: '需第三方扩展',
          arc: '需装扩展',
          orion: '需装扩展',
          chrome: '需装扩展',
        },
        {
          feature: '闲置标签冻结',
          lino: '三态冻结 + 按内存回收',
          safari: '系统调度',
          arc: 'Chromium 休眠',
          orion: '低功耗 WebKit',
          chrome: '内存节省程序',
        },
        {
          feature: '本地 AI 控制（MCP）',
          lino: '内置 CLI 与 stdio MCP',
          safari: '—',
          arc: '—',
          orion: '—',
          chrome: '外部 Playwright / CDP',
        },
        {
          feature: '开源与隐私',
          lino: '开源（GPL-3.0）· 无遥测',
          safari: '闭源 · Apple',
          arc: '闭源 · 需注册账号',
          orion: '闭源 · 零遥测',
          chrome: '闭源 · Google',
        },
      ],
      headToHeadHeading: '热门 macOS 浏览器逐一对比',
      headToHead: [
        {
          title: 'Lino Browser vs Arc（macOS Arc 替代方案）',
          body: 'Arc 基于 Chromium、强制登录账号且已进入维护状态。Lino 在原生 WebKit 上保留侧边栏空间与固定标签文件夹，显著降低内存与耗电，同时提供按空间 sing-box 代理与 GPL-3.0 开源代码。',
        },
        {
          title: 'Lino Browser vs Safari',
          body: '两者同样基于苹果系统 WebKit 与 Touch ID 通行密钥。Lino 在此之上补齐了侧边栏空间、按空间 sing-box 代理、Chrome/Firefox 扩展（macOS 15.4+）、内置油猴脚本、广告拦截与本地 MCP 接口。',
        },
        {
          title: 'Lino Browser vs Orion',
          body: '两者均主打原生 WebKit、内置广告拦截与多浏览器扩展。Lino 完全以 GPL-3.0 开源，并额外内置按空间 sing-box 代理、环境隔离、原生油猴脚本以及 lino-agent MCP 自动化能力。',
        },
        {
          title: 'Lino Browser vs Chrome',
          body: 'Chrome 捆绑庞大的跨平台 Chromium 内核且多档案依赖多窗口。Lino 专为 macOS 打造，采用 SwiftUI + WebKit 架构、三态标签冻结、零数据遥测，并在单窗口内丝滑切换空间。',
        },
      ],
      chooseLinoHeading: '适合选择 Lino Browser 的场景',
      chooseLino: [
        '希望拥有原生 WebKit 的低内存与续航表现，同时使用 Arc 风格的侧边栏空间管理。',
        '需要不同空间独立配置 sing-box 代理、Cookie 与时区，而不影响本机其他软件。',
        '看重 GPL-3.0 开源透明，并希望开箱即用广告拦截、Chrome/Firefox 扩展、油猴脚本或本地 AI MCP。',
      ],
      chooseOtherHeading: '更适合其他浏览器的场景',
      chooseOther: [
        '需要在 Windows、Linux 或手机端跨平台同步（Lino 仅专注 macOS）。',
        '深度依赖 Safari 与 iPhone / iPad 的 iCloud 标签页同步。',
        '依赖极少数仅支持 Chromium 私有接口的企业扩展。',
      ],
    },
    changelogPage: {
      eyebrow: '更新日志',
      title: 'Lino Browser 版本历史',
      lead: 'Lino Browser 各版本主要更新内容。新版本支持通过 Sparkle 2 在应用内自动增量更新。',
      githubReleasesLabel: 'GitHub Releases',
      rssLabel: 'RSS',
      entries: [
        {
          version: '1.6.0',
          tag: 'v1.6.0',
          date: '2026-12-25',
          summary: '支持按空间安装浏览器扩展、固定标签文件夹、三态闲置标签冻结与整体性能提升。',
          items: [
            {
              title: 'Chrome、Firefox 与 Safari 扩展',
              body: 'macOS 15.4+ 支持按空间安装 Chrome、Firefox 与 Safari 扩展，支持商店链接、压缩包或从本地浏览器导入。',
            },
            {
              title: '固定标签文件夹与书签导入',
              body: '支持将固定标签整理为可折叠文件夹，并从 Chrome、Safari 或 Firefox 导入书签。',
            },
            {
              title: '三态闲置标签冻结',
              body: '不活跃的标签页自动冻结降至 0% CPU 占用，点击快速唤醒，支持常驻白名单。',
            },
            {
              title: '油猴脚本自动识别与代理并发测速',
              body: '在 Greasy Fork、GitHub 与 OpenUserJS 自动识别脚本一键安装，代理设置新增 Clash API 并发测速。',
            },
          ],
        },
        {
          version: '1.5.0',
          tag: 'v1.5.0',
          date: '2026-12-24',
          summary: '新增按空间油猴脚本、多 AI 会话并行（Agent v2.2）、启动器拼音搜索与内存优化。',
          items: [
            {
              title: '油猴用户脚本',
              body: '支持按空间独立启用 .user.js 脚本并隔离存储。',
            },
            {
              title: '并行 AI 会话（lino-agent v2.2）',
              body: '多个 AI 工具通过本地 stdio MCP 使用独立租约标签页，互不干扰。',
            },
            {
              title: '启动器书签与拼音搜索',
              body: '在启动器中直接检索常用收藏、固定标签与中文标题拼音。',
            },
            {
              title: '图标与内存优化',
              body: '修复部分网站图标缺失，降低长时间浏览的内存增长。',
            },
          ],
        },
        {
          version: '1.4.0',
          tag: 'v1.4.0',
          date: '2026-12-22',
          summary: '支持 Touch ID 与手机扫码通行密钥、滚动优化与按内存回收标签。',
          items: [
            {
              title: '原生通行密钥',
              body: '支持 Touch ID 与手机扫码混合传输登录。',
            },
            {
              title: '滚动与广告拦截',
              body: '降低内容拦截开销，提升长页面滚动流畅度。',
            },
            {
              title: '内存回收',
              body: '按设备物理内存自动释放后台标签页占用。',
            },
          ],
        },
        {
          version: '1.3.0',
          tag: 'v1.3.0',
          date: '2026-12-20',
          summary: '新增按空间 sing-box 代理设置、地址栏线路切换与密码填充改进。',
          items: [
            {
              title: '按空间 sing-box 代理',
              body: '每个空间独立配置 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP 或 SOCKS5 代理，在地址栏直接切换。',
            },
            {
              title: '代理链与链接导入',
              body: '支持批量导入分享链接、配置代理链与本机直连绕过规则。',
            },
            {
              title: '密码自动填充',
              body: '改进更多网站登录表单的识别准确率。',
            },
          ],
        },
        {
          version: '1.2.0',
          tag: 'v1.2.0',
          date: '2026-12-16',
          summary: '地址栏自动补全、标签拖拽优化与第三方登录弹窗修复。',
          items: [
            {
              title: '地址栏补全',
              body: '支持网址自动补全，优化历史与搜索建议排序。',
            },
            {
              title: '标签拖拽',
              body: '改进固定标签与普通标签的拖拽排序体验。',
            },
            {
              title: '登录弹窗与本地直连',
              body: '修复第三方 OAuth 登录弹窗，localhost 默认直连。',
            },
          ],
        },
      ],
    },
    faqPage: {
      eyebrow: '常见问题',
      title: '常见问题 FAQ — Lino Browser',
      lead: '关于 Lino Browser（thelino.org）安装放行、sing-box 代理、浏览器扩展、隐私与 macOS 兼容性的直接解答。',
      items: [
        {
          id: 'standalone-browser',
          question: 'Lino Browser 是什么？和 Linoit、Lino AI Canvas 或 thelino.com 有关系吗？',
          answer:
            'Lino Browser（thelino.org）是一款独立安装、免费开源的原生 macOS 桌面网页浏览器，基于 SwiftUI、AppKit 与 WebKit 构建（即 Lino.app）。它与网页便签 Linoit（linoit.com）、Lino AI Canvas（lino.one）、Lilo Browser 以及 thelino.com 餐具品牌均无任何关系。',
        },
        {
          id: 'privacy-and-free',
          question: 'Lino Browser 免费吗？会收集数据或要求登录账号吗？',
          answer:
            '基于 GPL-3.0 协议完全免费开源，无需登录账号，也没有遥测统计或云端后端——你的浏览记录、密码、空间与代理配置全部仅保存在本机。',
        },
        {
          id: 'gatekeeper',
          question: '为什么首次打开会提示「无法验证开发者」？',
          answer:
            '开源发行版采用本地临时签名（未经 Apple 公证）。首次打开在「系统设置 → 隐私与安全性」点击「仍要打开」、运行 DMG 内助启脚本，或在终端执行 xattr -dr com.apple.quarantine "/Applications/Lino.app" 放行一次即可；后续 Sparkle 2 应用内更新均带 EdDSA 校验，不再提示。',
        },
        {
          id: 'arc-safari-alternative',
          question: 'Lino Browser 与 Arc、Safari、Orion 相比有什么优势？',
          answer:
            '相比基于 Chromium 的 Arc 与 Chrome，Lino 采用系统原生 WebKit，内存与耗电显著更低；相比闭源的 Safari 与 Orion，Lino 基于 GPL-3.0 开源，并提供侧边栏空间、按空间 sing-box 代理、环境隔离、原生油猴脚本与内置 AI MCP 接口。',
        },
        {
          id: 'proxy-protocols',
          question: '内置的 sing-box 代理支持哪些协议？',
          answer:
            '支持 Shadowsocks、VMess、VLESS（含 Reality）、Trojan、Hysteria2、HTTP/HTTPS 与 SOCKS5，支持多跳代理链、分享链接批量导入、并发测速与自定义绕过规则，且只对所选空间生效，不改动 macOS 系统代理。',
        },
        {
          id: 'spaces-and-proxies',
          question: '独立空间与环境隔离如何配合使用？',
          answer:
            '每个空间拥有独立的标签页、Cookie、站点存储与登录态；你还可以独立设置设备预设、时区、语言、字体隔离与 WebRTC IP 防泄露，与地址栏所选代理线路自由解耦。',
        },
        {
          id: 'extensions-and-scripts',
          question: '支持 Chrome、Firefox、Safari 扩展和油猴脚本吗？',
          answer:
            '支持。广告拦截（AdGuard / EasyList）默认内置；macOS 15.4+ 可按空间安装 Chrome、Firefox 与 Safari 扩展；同时原生内置油猴脚本引擎，在 Greasy Fork 等站可一键安装。',
        },
        {
          id: 'ai-agent',
          question: '内置的 AI Agent（lino-agent CLI 与 MCP）如何工作？',
          answer:
            '在终端运行一次 setup 命令即可通过本地 Unix Domain Socket 接入 Claude Code、Cursor 或 Codex。AI 会话拥有独立标签租约与低 Token 语义树，遇到登录或验证码时自动交由你手动操作。',
        },
        {
          id: 'platforms',
          question: '支持哪些 Mac 机型和系统版本？',
          answer:
            '支持 macOS 15.0 及以上系统的 Apple Silicon（M1–M4）与 Intel（x86_64）Mac；浏览器扩展功能需要 macOS 15.4+。目前专注 macOS 体验，暂无 Windows、Linux 或移动端计划。',
        },
      ],
    },
    footer: {
      description: '开源原生 macOS WebKit 浏览器。',
      disambiguation:
        'Lino Browser 官方站点（thelino.org）— 独立原生 macOS WebKit 桌面浏览器，与 Linoit 及 Lino AI Canvas 无关。',
      licenseLine: 'GPL-3.0 · 基于 Ora Browser 修改 · 致谢 Linux.do',
      productLinks: [
        { label: '文档', href: '/zh/docs/' },
        { label: '按空间代理', href: '/zh/proxy/' },
        { label: '扩展与脚本', href: '/zh/extensions/' },
        { label: 'AI Agent', href: '/zh/agent/' },
        { label: '对比', href: '/zh/compare/' },
        { label: '更新日志', href: '/zh/changelog/' },
        { label: '常见问题', href: '/zh/faq/' },
        { label: 'GitHub', href: LINKS.repo, external: true },
      ],
      resourceLinks: [
        { label: '版本发布', href: LINKS.releases, external: true },
        { label: '开源协议', href: LINKS.license, external: true },
        { label: '第三方许可', href: LINKS.notices, external: true },
      ],
    },
  },
};
