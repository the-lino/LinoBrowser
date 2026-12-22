export type Locale = 'en' | 'zh';

export interface FeaturePoint {
  title: string;
  body: string;
}

export interface SiteCopy {
  lang: string;
  meta: {
    homeTitle: string;
    homeDescription: string;
  };
  nav: {
    ariaLabel: string;
    features: string;
    download: string;
    langSwitchLabel: string;
    skipToContent: string;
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
    ariaLabel: string;
    points: FeaturePoint[];
    gatekeeperNote: string;
    gatekeeperCmd: string;
    copyLabel: string;
    copiedLabel: string;
  };
  footer: {
    description: string;
    licenseLine: string;
    links: { label: string; href: string }[];
  };
}

export const LINKS = {
  repo: 'https://github.com/the-lino/LinoBrowser',
  releases: 'https://github.com/the-lino/LinoBrowser/releases',
  latestRelease: 'https://github.com/the-lino/LinoBrowser/releases/latest',
  ora: 'https://github.com/the-ora/browser',
  linuxDo: 'https://linux.do/',
  license: 'https://github.com/the-lino/LinoBrowser/blob/main/LICENSE',
  notices: 'https://github.com/the-lino/LinoBrowser/blob/main/THIRD_PARTY_NOTICES.md',
};

export const copy: Record<Locale, SiteCopy> = {
  en: {
    lang: 'en',
    meta: {
      homeTitle: 'Lino — Native macOS WebKit browser',
      homeDescription:
        'Where every click feels light. An open-source macOS browser built with Swift and WebKit, featuring isolated spaces, per-space sing-box proxies, and built-in ad blocking.',
    },
    nav: {
      ariaLabel: 'Primary navigation',
      features: 'Features',
      download: 'Download',
      langSwitchLabel: '中文',
      skipToContent: 'Skip to content',
    },
    hero: {
      githubLabel: 'GitHub',
      headline: 'Where every click feels light.',
      subhead:
        'Lino is an open-source macOS browser built with Swift and WebKit. Fast, native, and calm — with isolated spaces, per-space sing-box proxies, and built-in ad blocking.',
      primaryCta: 'Download for macOS',
      intelLink: 'Intel DMG',
      requirement: 'macOS 15+ · Apple Silicon',
      screenshotAlt: 'Lino Browser running natively on macOS',
    },
    features: {
      ariaLabel: 'Features',
      points: [
        {
          title: 'Per-space proxies',
          body: 'Bind sing-box nodes or chains to each space and switch routes right from the URL bar.',
        },
        {
          title: 'Isolated spaces',
          body: 'Keep tabs, cookies, timezone, language, fonts, and WebRTC cleanly separated per space.',
        },
        {
          title: 'Native WebKit',
          body: 'SwiftUI and system WebKit with built-in ad blocking, Touch ID passkeys, and Picture in Picture.',
        },
        {
          title: 'Local AI & delta updates',
          body: 'Drive live tabs via lino-agent CLI and MCP, with quiet Sparkle 2 in-app updates.',
        },
      ],
      gatekeeperNote: 'First launch (ad-hoc signed) — approve once in Privacy & Security, via the DMG script, or run:',
      gatekeeperCmd: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"',
      copyLabel: 'Copy',
      copiedLabel: 'Copied',
    },
    footer: {
      description:
        'Lino is an open-source macOS browser built with Swift and WebKit. Fast, native, and calm.',
      licenseLine: 'GPL-3.0 · Modified fork of Ora Browser · Acknowledges Linux.do',
      links: [
        { label: 'Releases', href: LINKS.releases },
        { label: 'GitHub', href: LINKS.repo },
        { label: 'License', href: LINKS.license },
        { label: 'Notices', href: LINKS.notices },
      ],
    },
  },
  zh: {
    lang: 'zh-Hans',
    meta: {
      homeTitle: 'Lino — 面向 macOS 的原生 WebKit 浏览器',
      homeDescription:
        '每一次点击，都轻盈自如。基于 Swift 与 WebKit 构建的开源 macOS 浏览器，支持独立空间、按空间 sing-box 代理与内置广告拦截。',
    },
    nav: {
      ariaLabel: '主导航',
      features: '功能',
      download: '下载',
      langSwitchLabel: 'EN',
      skipToContent: '跳到正文',
    },
    hero: {
      githubLabel: 'GitHub',
      headline: '每一次点击，都轻盈自如。',
      subhead:
        'Lino 是一款基于 Swift 与 WebKit 构建的开源 macOS 浏览器。轻快原生，支持独立空间、按空间 sing-box 代理与内置广告拦截。',
      primaryCta: '下载 macOS 版',
      intelLink: 'Intel 版本',
      requirement: 'macOS 15+ · Apple Silicon',
      screenshotAlt: 'Lino Browser 在 macOS 上的实机界面截图',
    },
    features: {
      ariaLabel: '核心功能',
      points: [
        {
          title: '按空间代理',
          body: '每个空间独立绑定 sing-box 节点或代理链，在地址栏随时切换线路。',
        },
        {
          title: '空间环境隔离',
          body: '标签、Cookie、时区、语言、字体与 WebRTC 按空间完全隔离。',
        },
        {
          title: '原生 WebKit',
          body: '基于 SwiftUI 与系统 WebKit，内置广告拦截、Touch ID 通行密钥与画中画。',
        },
        {
          title: '本地 Agent 与增量更新',
          body: '内置 lino-agent CLI / MCP 接口，并通过 Sparkle 2 应用内静默更新。',
        },
      ],
      gatekeeperNote: '首次打开如遇临时签名提示，可在「隐私与安全性」放行、运行 DMG 内脚本，或在终端执行一次：',
      gatekeeperCmd: 'xattr -dr com.apple.quarantine "/Applications/Lino.app"',
      copyLabel: '复制',
      copiedLabel: '已复制',
    },
    footer: {
      description: 'Lino 是一款基于 Swift 与 WebKit 构建的开源 macOS 浏览器，轻快原生。',
      licenseLine: 'GPL-3.0 · 基于 Ora Browser 修改 · 致谢 Linux.do',
      links: [
        { label: '版本发布', href: LINKS.releases },
        { label: 'GitHub', href: LINKS.repo },
        { label: 'GPL-3.0 协议', href: LINKS.license },
        { label: '第三方许可', href: LINKS.notices },
      ],
    },
  },
};
