export type Locale = 'en' | 'zh';

export interface FeatureItem {
  title: string;
  body: string;
  meta: string;
}

export interface StepItem {
  title: string;
  body: string;
  code?: string;
}

export interface DocSection {
  id: string;
  title: string;
  paragraphs: string[];
  bullets?: string[];
  code?: { label: string; content: string };
}

export interface SiteCopy {
  meta: {
    homeTitle: string;
    homeDescription: string;
    docsTitle: string;
    docsDescription: string;
  };
  nav: {
    label: string;
    menu: string;
    features: string;
    install: string;
    releases: string;
    docs: string;
    github: string;
    langSwitch: string;
    langHref: string;
    toDark: string;
    toLight: string;
  };
  hero: {
    meta: string;
    title: string;
    subtitle: string;
    downloadArm: string;
    downloadArmMeta: string;
    downloadIntel: string;
    downloadIntelMeta: string;
    requirement: string;
    docsLink: string;
    preview: {
      spaceWork: string;
      spacePersonal: string;
      spaceResearch: string;
      pinned: string;
      tabs: string[];
      activeTab: string;
      urlText: string;
      proxyLabel: string;
      envSummary: string;
      pageEyebrow: string;
      pageTitle: string;
      pageBody: string;
      menuTitle: string;
      menuMeta: string;
      routes: { name: string; region: string; latency: string; active?: boolean }[];
      bypassLabel: string;
      statusAdblock: string;
      statusWebrtc: string;
      statusEngine: string;
    };
  };
  features: {
    heading: string;
    subheading: string;
    lead: FeatureItem[];
    secondary: FeatureItem[];
  };
  install: {
    heading: string;
    subheading: string;
    steps: StepItem[];
    copy: string;
    copied: string;
    note: string;
  };
  release: {
    heading: string;
    version: string;
    label: string;
    notesLink: string;
    items: { title: string; body: string }[];
  };
  openSource: {
    heading: string;
    body: string;
    credits: string;
    githubCta: string;
    docsCta: string;
  };
  docs: {
    heading: string;
    subheading: string;
    onThisPage: string;
    backHome: string;
    sections: DocSection[];
  };
  footer: {
    license: string;
    forkNote: string;
    links: { label: string; href: string }[];
  };
}

export const LINKS = {
  repo: 'https://github.com/the-lino/LinoBrowser',
  releases: 'https://github.com/the-lino/LinoBrowser/releases/latest',
  armDmg: 'https://github.com/the-lino/LinoBrowser/releases/download/v1.3.0/Lino-Browser-1.3.0.dmg',
  intelDmg: 'https://github.com/the-lino/LinoBrowser/releases/download/v1.3.0/Lino-Browser-1.3.0-intel.dmg',
  org: 'https://github.com/the-lino',
  ora: 'https://github.com/the-ora/browser',
  linuxDo: 'https://linux.do/',
  license: 'https://github.com/the-lino/LinoBrowser/blob/main/LICENSE',
  notices: 'https://github.com/the-lino/LinoBrowser/blob/main/THIRD_PARTY_NOTICES.md',
};

export const copy: Record<Locale, SiteCopy> = {
  en: {
    meta: {
      homeTitle: 'Lino Browser — Native WebKit browser for macOS',
      homeDescription:
        'A calm, native macOS browser built with SwiftUI, AppKit, and WebKit. Isolated Spaces, per-space sing-box proxies, built-in ad blocking, and a local AI agent interface.',
      docsTitle: 'Docs — Lino Browser',
      docsDescription: 'Installation, Gatekeeper first launch, per-space proxies, lino-agent MCP, and building from source.',
    },
    nav: {
      label: 'Primary navigation',
      menu: 'Menu',
      features: 'Features',
      install: 'Install',
      releases: 'v1.3.0',
      docs: 'Docs',
      github: 'GitHub',
      langSwitch: '中文',
      langHref: '/zh/',
      toDark: 'Switch to dark theme',
      toLight: 'Switch to light theme',
    },
    hero: {
      meta: 'v1.3.0 · macOS 15+ · GPL-3.0',
      title: 'A native macOS browser with quiet spaces and per-space proxies',
      subtitle:
        'Built with SwiftUI, AppKit, and WebKit. Separate work and personal sessions with isolated environments, embedded sing-box routing, and built-in ad blocking.',
      downloadArm: 'Download for Apple Silicon',
      downloadArmMeta: 'M-series · DMG',
      downloadIntel: 'Download for Intel',
      downloadIntelMeta: 'x86_64 · DMG',
      requirement: 'Requires macOS 15 or later · Sparkle 2 delta updates',
      docsLink: 'Read docs',
      preview: {
        spaceWork: 'Work',
        spacePersonal: 'Home',
        spaceResearch: 'Lab',
        pinned: 'Pinned',
        activeTab: 'Spaces & routing',
        tabs: ['the-lino/LinoBrowser', 'sing-box docs', 'Release notes v1.3.0'],
        urlText: 'docs.lino.local/spaces/work',
        proxyLabel: 'JP · Tokyo',
        envSummary: 'macOS · ja-JP · Asia/Tokyo',
        pageEyebrow: 'Space / Work',
        pageTitle: 'Each Space owns its route and environment',
        pageBody: 'Switch proxies directly from the URL bar without reloading your other Spaces or mixing cookies, fonts, and timezone settings.',
        menuTitle: 'Space proxy',
        menuMeta: 'sing-box',
        routes: [
          { name: 'Direct', region: 'Local network', latency: '—' },
          { name: 'JP · Tokyo', region: 'VLESS Reality', latency: '38 ms', active: true },
          { name: 'SG · Singapore', region: 'Hysteria2', latency: '64 ms' },
          { name: 'US · Oregon', region: 'Proxy chain', latency: '142 ms' },
        ],
        bypassLabel: 'Bypass rules enabled · 14 hosts',
        statusAdblock: 'Ad block on',
        statusWebrtc: 'WebRTC guarded',
        statusEngine: 'WebKit native',
      },
    },
    features: {
      heading: 'Built for multi-context browsing',
      subheading: 'Native macOS craft first, with routing and privacy tools tucked into the Space where they belong.',
      lead: [
        {
          meta: 'Proxy routing',
          title: 'Per-space sing-box nodes and chains',
          body: 'Assign Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, or SOCKS5 nodes independently to each Space. Import share links in bulk, define bypass rules, and switch routes right from the URL bar.',
        },
        {
          meta: 'Isolation',
          title: 'Spaces with optional environment presets',
          body: 'Keep work, personal, and research tabs separated alongside optional device presets, timezone, language, font isolation, and WebRTC IP leak protection — decoupled from which proxy you pick.',
        },
      ],
      secondary: [
        {
          meta: 'WebKit',
          title: 'SwiftUI, AppKit & system gestures',
          body: 'Uses macOS rendering, Touch ID passkeys, password autofill, floating player, and Picture in Picture with no bundled second engine.',
        },
        {
          meta: 'Privacy',
          title: 'Built-in ad blocking',
          body: 'AdGuard and EasyList filters, scriptlets, and cosmetic rules compile directly into native WebKit content rules.',
        },
        {
          meta: 'Automation',
          title: 'lino-agent CLI & stdio MCP',
          body: 'Expose browser control over a local Unix domain socket so coding assistants can inspect and drive tabs directly.',
        },
        {
          meta: 'Updates',
          title: 'Sparkle 2 delta updates',
          body: 'Apple Silicon and Intel builds receive EdDSA-verified in-app updates without repeating Gatekeeper approval.',
        },
      ],
    },
    install: {
      heading: 'Install in a minute',
      subheading: 'Choose the DMG for your Mac architecture. First launch requires one-time Gatekeeper approval.',
      steps: [
        {
          title: 'Download the matching DMG',
          body: 'Pick Lino-Browser-1.3.0.dmg for Apple Silicon (M1–M4) or Lino-Browser-1.3.0-intel.dmg for Intel Macs.',
        },
        {
          title: 'Move Lino.app to Applications',
          body: 'Open the mounted disk image and drag Lino.app into your Applications folder.',
        },
        {
          title: 'Approve first launch once',
          body: 'Release builds are ad-hoc signed. Double-click “Open Lino.command” inside the DMG helper folder, open Privacy & Security → Open Anyway, or run:',
          code: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"\nopen "/Applications/Lino.app"',
        },
      ],
      copy: 'Copy',
      copied: 'Copied',
      note: 'Subsequent updates arrive in-app via Sparkle 2 without triggering Gatekeeper again.',
    },
    release: {
      heading: 'What’s new in 1.3.0',
      version: 'v1.3.0',
      label: 'Latest release',
      notesLink: 'All releases on GitHub',
      items: [
        {
          title: 'New Proxies settings',
          body: 'Add custom nodes, proxy chains, bulk import and share links, plus bypass rules.',
        },
        {
          title: 'Proxy per space, independent of isolation',
          body: 'Pick a proxy for each space and switch it quickly from the URL bar menu.',
        },
        {
          title: 'More reliable password autofill',
          body: 'Better login form detection fixes filling on more sites.',
        },
        {
          title: 'Steadier browsing',
          body: 'HTTP sites are allowed, space language is applied on navigation, and error pages show details.',
        },
        {
          title: 'Faster launcher & icons',
          body: 'Quicker history ranking and no more repeated favicon downloads.',
        },
      ],
    },
    openSource: {
      heading: 'Open source under GPL-3.0',
      body: 'Lino Browser is developed in the open as a modified fork of Ora Browser. Inspect the source, report issues, or build locally with XcodeGen.',
      credits: 'Acknowledges the Linux.do community and open-source maintainers listed in THIRD_PARTY_NOTICES.md.',
      githubCta: 'View on GitHub',
      docsCta: 'Build instructions',
    },
    docs: {
      heading: 'Documentation',
      subheading: 'Install steps, Gatekeeper approval, per-space proxy routing, AI agent bridge, and building from source.',
      onThisPage: 'On this page',
      backHome: 'Back to home',
      sections: [
        {
          id: 'install',
          title: 'Download & Gatekeeper',
          paragraphs: [
            'Lino Browser requires macOS 15 or later and provides separate DMGs for Apple Silicon (Lino-Browser-x.y.z.dmg) and Intel (Lino-Browser-x.y.z-intel.dmg).',
            'Because release builds are ad-hoc signed rather than Apple notarized, macOS Gatekeeper may block the first launch. Allow it once using any method below:',
          ],
          bullets: [
            'Double-click “打开 Lino · Open Lino.command” inside the DMG’s helper folder.',
            'Or open System Settings → Privacy & Security and click Open Anyway.',
            'Or remove the quarantine attribute from Terminal using the command below.',
          ],
          code: {
            label: 'Terminal',
            content: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"\nopen "/Applications/Lino.app"',
          },
        },
        {
          id: 'proxies',
          title: 'Spaces, Proxies & Environments',
          paragraphs: [
            'Each Space holds its own tabs, favorites, pinned items, proxy selection, and optional browser environment preset.',
            'Proxy routing is powered by embedded sing-box and supports Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, and SOCKS5. In v1.3.0, proxy selection is decoupled from environment isolation — you can switch a Space’s proxy directly from the URL bar menu.',
          ],
          bullets: [
            'Custom nodes & proxy chains managed in the Proxies settings page.',
            'Bulk import, share links, and bypass rules.',
            'Optional device preset, timezone, language, font isolation, and WebRTC IP leak protection.',
          ],
        },
        {
          id: 'updates',
          title: 'Automatic Updates',
          paragraphs: [
            'Subsequent updates for both Apple Silicon and Intel builds are delivered inside the app via Sparkle 2 using EdDSA-verified delta packages, so you will not hit Gatekeeper prompts again after the initial approval.',
          ],
        },
        {
          id: 'agent',
          title: 'AI Agent Interface (lino-agent)',
          paragraphs: [
            'Lino includes the lino-agent CLI and a local stdio MCP bridge so compatible AI tools can interact with your browser over a local Unix domain socket.',
          ],
        },
        {
          id: 'build',
          title: 'Building from Source',
          paragraphs: [
            'The project uses XcodeGen (project.yml) and targets Xcode 26+ / Swift 5.9 on macOS 15+. Run the setup script to install tooling via Homebrew and generate Lino.xcodeproj.',
          ],
          code: {
            label: 'Quick Start',
            content: 'git clone https://github.com/the-lino/LinoBrowser.git\ncd LinoBrowser\n./scripts/setup.sh\nopen Lino.xcodeproj',
          },
          bullets: [
            'Debug build: ./scripts/xcbuild-debug.sh',
            'Run tests: xcodebuild test -scheme lino -destination "platform=macOS"',
            'Regenerate project after editing project.yml: xcodegen',
          ],
        },
      ],
    },
    footer: {
      license: 'GPL-3.0',
      forkNote: 'Modified fork of Ora Browser · Acknowledges Linux.do',
      links: [
        { label: 'Docs', href: '/docs/' },
        { label: 'Releases', href: LINKS.releases },
        { label: 'GitHub', href: LINKS.repo },
        { label: 'Third-party notices', href: LINKS.notices },
      ],
    },
  },
  zh: {
    meta: {
      homeTitle: 'Lino Browser — 原生 macOS WebKit 浏览器',
      homeDescription:
        '使用 SwiftUI、AppKit 与 WebKit 构建的原生 macOS 浏览器。支持 Space 环境隔离、按空间独立 sing-box 代理、内置广告拦截与本地 AI Agent 接口。',
      docsTitle: '文档 — Lino Browser',
      docsDescription: '下载安装、Gatekeeper 首次放行、按空间代理配置、lino-agent MCP 与源码构建指南。',
    },
    nav: {
      label: '主导航',
      menu: '菜单',
      features: '特性',
      install: '安装',
      releases: 'v1.3.0',
      docs: '文档',
      github: 'GitHub',
      langSwitch: 'EN',
      langHref: '/',
      toDark: '切换到深色模式',
      toLight: '切换到浅色模式',
    },
    hero: {
      meta: 'v1.3.0 · macOS 15+ · GPL-3.0',
      title: '按空间隔离环境与代理的原生 macOS 浏览器',
      subtitle:
        '基于 SwiftUI、AppKit 与 WebKit 构建。将工作与日常会话分隔在独立 Space 中，内嵌 sing-box 路由与原生广告拦截。',
      downloadArm: '下载 Apple Silicon 版',
      downloadArmMeta: 'M 系列芯片 · DMG',
      downloadIntel: '下载 Intel 版',
      downloadIntelMeta: 'x86_64 · DMG',
      requirement: '需要 macOS 15 及以上 · Sparkle 2 增量更新',
      docsLink: '查看文档',
      preview: {
        spaceWork: '工作',
        spacePersonal: '日常',
        spaceResearch: '调研',
        pinned: '固定标签',
        activeTab: '空间与路由',
        tabs: ['the-lino/LinoBrowser', 'sing-box 文档', 'v1.3.0 更新日志'],
        urlText: 'docs.lino.local/spaces/work',
        proxyLabel: '日本 · 东京',
        envSummary: 'macOS · ja-JP · Asia/Tokyo',
        pageEyebrow: 'Space / 工作',
        pageTitle: '每个空间，独立线路与环境',
        pageBody: '直接在地址栏切换当前 Space 的代理节点，不影响其他空间的标签、Cookie、字体与时区设置。',
        menuTitle: '空间代理',
        menuMeta: 'sing-box',
        routes: [
          { name: '直连', region: '本地网络', latency: '—' },
          { name: '日本 · 东京', region: 'VLESS Reality', latency: '38 ms', active: true },
          { name: '新加坡', region: 'Hysteria2', latency: '64 ms' },
          { name: '美国 · 俄勒冈', region: '代理链', latency: '142 ms' },
        ],
        bypassLabel: '已启用绕过规则 · 14 条主机',
        statusAdblock: '已拦截广告',
        statusWebrtc: 'WebRTC 防护',
        statusEngine: '原生 WebKit',
      },
    },
    features: {
      heading: '为多场景隔离浏览设计',
      subheading: '保留 macOS 原生体验，把代理路由与隐私隔离放在每个 Space 该在的位置。',
      lead: [
        {
          meta: '代理路由',
          title: '按空间配置 sing-box 节点与代理链',
          body: '支持 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP 与 SOCKS5 协议。支持批量导入、分享链接与绕过规则，在地址栏即可切换当前空间的线路。',
        },
        {
          meta: '环境隔离',
          title: 'Space 隔离与可选环境预设',
          body: '工作、日常与调研标签彼此独立，可按需开启设备预设、时区、语言、字体隔离与 WebRTC IP 防泄露，并与代理选择解耦。',
        },
      ],
      secondary: [
        {
          meta: 'WebKit',
          title: 'SwiftUI、AppKit 与系统手势',
          body: '直接使用 macOS 系统渲染、Touch ID 通行密钥、自动填充、悬浮播放器与画中画，不捆绑第二套内核。',
        },
        {
          meta: '隐私',
          title: '内置广告拦截',
          body: 'AdGuard 与 EasyList 规则、Scriptlets 与元素隐藏直接编译为原生 WebKit 内容规则运行。',
        },
        {
          meta: '自动化',
          title: 'lino-agent CLI 与 stdio MCP',
          body: '通过本地 Unix Domain Socket 提供浏览器控制接口，让 AI 工具直接读取与操作标签页。',
        },
        {
          meta: '更新',
          title: 'Sparkle 2 增量更新',
          body: 'Apple Silicon 与 Intel 版本均支持 EdDSA 签名校验的应用内增量更新，首次放行后无需再过 Gatekeeper。',
        },
      ],
    },
    install: {
      heading: '一分钟完成安装',
      subheading: '按 Mac 芯片架构下载对应 DMG，首次打开仅需放行一次 Gatekeeper。',
      steps: [
        {
          title: '下载对应架构安装包',
          body: 'Apple Silicon（M1–M4）请选择 Lino-Browser-1.3.0.dmg；Intel 芯片请选择 Lino-Browser-1.3.0-intel.dmg。',
        },
        {
          title: '拖入「应用程序」',
          body: '打开 DMG 后，将 Lino.app 拖动到 Applications（应用程序）文件夹。',
        },
        {
          title: '首次启动放行一次',
          body: '当前安装包采用本地临时签名。可双击 DMG 中「打不开？ Can’t open?」文件夹里的脚本，或在「系统设置 → 隐私与安全性」点击「仍要打开」，也可以在终端执行：',
          code: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"\nopen "/Applications/Lino.app"',
        },
      ],
      copy: '复制',
      copied: '已复制',
      note: '首次放行后，后续版本通过应用内 Sparkle 2 直接升级，不再触发 Gatekeeper 拦截。',
    },
    release: {
      heading: 'Lino 1.3.0 更新内容',
      version: 'v1.3.0',
      label: '最新版本',
      notesLink: '查看 GitHub 全部版本',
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
          title: '密码自动填充更可靠',
          body: '改进登录表单识别，修复部分网站无法填充的问题。',
        },
        {
          title: '网页访问更稳定',
          body: '允许访问 HTTP 网站，导航时应用空间的语言设置，错误页显示详细原因。',
        },
        {
          title: '启动器与图标优化',
          body: '历史建议排序更快，避免网站图标重复下载。',
        },
      ],
    },
    openSource: {
      heading: '基于 GPL-3.0 开源',
      body: 'Lino Browser 是 Ora Browser 的修改版分支，所有代码公开可查。欢迎提交 Issue 或使用 XcodeGen 自行构建。',
      credits: '感谢 Linux.do 社区及 THIRD_PARTY_NOTICES.md 中列出的所有开源项目维护者。',
      githubCta: '访问 GitHub',
      docsCta: '构建指南',
    },
    docs: {
      heading: '文档',
      subheading: '涵盖下载安装、Gatekeeper 放行、Space 与代理配置、AI Agent 接口以及源码构建的简洁指南。',
      onThisPage: '本页目录',
      backHome: '返回首页',
      sections: [
        {
          id: 'install',
          title: '下载与 Gatekeeper 放行',
          paragraphs: [
            'Lino Browser 需要 macOS 15 及以上系统，并分别为 Apple Silicon（Lino-Browser-x.y.z.dmg）与 Intel（Lino-Browser-x.y.z-intel.dmg）提供安装包。',
            '由于当前版本使用本地临时签名（未经 Apple 公证），首次打开可能被 macOS Gatekeeper 拦截，任选一种方式放行一次即可：',
          ],
          bullets: [
            '双击 DMG 中「打不开？ Can’t open?」文件夹里的「打开 Lino · Open Lino.command」。',
            '打开「系统设置 → 隐私与安全性」，点击「仍要打开」。',
            '或在终端执行以下命令清除隔离属性并启动应用。',
          ],
          code: {
            label: '终端命令',
            content: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"\nopen "/Applications/Lino.app"',
          },
        },
        {
          id: 'proxies',
          title: 'Space、代理与环境隔离',
          paragraphs: [
            '每个 Space 独立管理标签页、收藏、固定标签、代理选择以及可选的浏览器环境预设。',
            '内置代理由 sing-box 驱动，支持 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP 与 SOCKS5。自 v1.3.0 起，代理已与环境隔离解耦，可在地址栏菜单快速切换。',
          ],
          bullets: [
            '在「代理」设置页管理自定义节点与代理链。',
            '支持批量导入、分享链接与绕过规则配置。',
            '可选设备预设、时区、语言、字体隔离与 WebRTC IP 防泄露。',
          ],
        },
        {
          id: 'updates',
          title: '应用内自动更新',
          paragraphs: [
            'Apple Silicon 与 Intel 版本均支持通过应用内 Sparkle 2 接收 EdDSA 签名校验的二进制增量更新，首次放行后不会再触发 Gatekeeper 提示。',
          ],
        },
        {
          id: 'agent',
          title: 'AI Agent 接口（lino-agent）',
          paragraphs: [
            'Lino 内置 lino-agent CLI 与本地 stdio MCP 服务，通过本地 Unix Domain Socket 为兼容的 AI 工具提供浏览器控制能力。',
          ],
        },
        {
          id: 'build',
          title: '从源码构建',
          paragraphs: [
            '工程使用 XcodeGen（project.yml）管理，开发环境需要 macOS 15+、Xcode 26+ 与 Swift 5.9。运行安装脚本即可通过 Homebrew 安装依赖并生成 Lino.xcodeproj。',
          ],
          code: {
            label: '快速开始',
            content: 'git clone https://github.com/the-lino/LinoBrowser.git\ncd LinoBrowser\n./scripts/setup.sh\nopen Lino.xcodeproj',
          },
          bullets: [
            '调试构建：./scripts/xcbuild-debug.sh',
            '运行测试：xcodebuild test -scheme lino -destination "platform=macOS"',
            '修改 project.yml 后重新生成工程：xcodegen',
          ],
        },
      ],
    },
    footer: {
      license: 'GPL-3.0',
      forkNote: 'Ora Browser 修改版分支 · 致谢 Linux.do',
      links: [
        { label: '文档', href: '/zh/docs/' },
        { label: '版本发布', href: LINKS.releases },
        { label: 'GitHub', href: LINKS.repo },
        { label: '第三方许可', href: LINKS.notices },
      ],
    },
  },
};
