import { copy, LINKS, type Locale, type PageKey } from '../i18n/content';
import { withBase } from './paths';
import type { ReleaseInfo } from './release';

export const DEFAULT_SITE_URL = 'https://thelino.org';

export const PAGE_SLUGS: Record<PageKey, { en: string; zh: string; mdEn: string; mdZh: string }> = {
  home: { en: '/', zh: '/zh/', mdEn: '/index.md', mdZh: '/zh/index.md' },
  docs: { en: '/docs/', zh: '/zh/docs/', mdEn: '/docs.md', mdZh: '/zh/docs.md' },
  proxy: { en: '/proxy/', zh: '/zh/proxy/', mdEn: '/proxy.md', mdZh: '/zh/proxy.md' },
  extensions: { en: '/extensions/', zh: '/zh/extensions/', mdEn: '/extensions.md', mdZh: '/zh/extensions.md' },
  agent: { en: '/agent/', zh: '/zh/agent/', mdEn: '/agent.md', mdZh: '/zh/agent.md' },
  compare: { en: '/compare/', zh: '/zh/compare/', mdEn: '/compare.md', mdZh: '/zh/compare.md' },
  changelog: { en: '/changelog/', zh: '/zh/changelog/', mdEn: '/changelog.md', mdZh: '/zh/changelog.md' },
  faq: { en: '/faq/', zh: '/zh/faq/', mdEn: '/faq.md', mdZh: '/zh/faq.md' },
};

export const ALL_PAGE_KEYS: PageKey[] = [
  'home',
  'docs',
  'proxy',
  'extensions',
  'agent',
  'compare',
  'changelog',
  'faq',
];

export function getSiteUrl(astroSite?: URL): string {
  return (astroSite?.toString() || DEFAULT_SITE_URL).replace(/\/$/, '');
}

export function getPagePath(locale: Locale, page: PageKey): string {
  return withBase(PAGE_SLUGS[page][locale]);
}

export function getMarkdownPath(locale: Locale, page: PageKey): string {
  return withBase(locale === 'zh' ? PAGE_SLUGS[page].mdZh : PAGE_SLUGS[page].mdEn);
}

export function buildStructuredData(options: {
  siteUrl: string;
  locale: Locale;
  page: PageKey;
  release: ReleaseInfo;
}): Record<string, unknown> {
  const { siteUrl, locale, page, release } = options;
  const t = copy[locale];
  const meta = t.meta[page];
  const canonicalUrl = `${siteUrl}${getPagePath(locale, page)}`;
  const ogImage = `${siteUrl}${withBase(locale === 'zh' ? '/assets/og-zh.jpg' : '/assets/og-en.jpg')}`;
  const iconUrl = `${siteUrl}${withBase('/assets/icon.png')}`;
  const shotUrl = `${siteUrl}${withBase(locale === 'zh' ? '/assets/lino-zh-window.png' : '/assets/lino-en-window.png')}`;

  const disambiguationEn =
    'Lino Browser (thelino.org) is a standalone, free, open-source native macOS desktop web browser built with SwiftUI, AppKit, and WebKit — a separate macOS application, distinct from Linoit web sticky notes and Lino AI Canvas.';
  const disambiguationZh =
    'Lino Browser（thelino.org）是一款独立、免费、开源的原生 macOS 桌面网页浏览器，基于 SwiftUI、AppKit 与 WebKit 构建，是独立安装的 macOS 应用程序，与 Linoit 网页便签或 Lino AI Canvas 无关。';

  const organization = {
    '@type': 'Organization',
    '@id': `${siteUrl}/#organization`,
    name: 'Lino Browser',
    alternateName: ['Lino', 'the-lino', 'Lino 浏览器'],
    url: `${siteUrl}/`,
    logo: {
      '@type': 'ImageObject',
      url: iconUrl,
      width: 1024,
      height: 1024,
    },
    sameAs: [LINKS.repo, LINKS.org],
  };

  const website = {
    '@type': 'WebSite',
    '@id': `${siteUrl}/#website`,
    name: 'Lino Browser',
    alternateName: ['Lino', 'Lino macOS Browser', 'Lino 浏览器'],
    url: `${siteUrl}/`,
    inLanguage: ['en', 'zh-Hans'],
    description: t.meta.home.description,
    publisher: { '@id': `${siteUrl}/#organization` },
  };

  const software: Record<string, unknown> = {
    '@type': 'SoftwareApplication',
    '@id': `${siteUrl}/#software`,
    name: 'Lino Browser',
    alternateName: ['Lino', 'Lino macOS Browser', 'Lino WebKit Browser', 'Lino 浏览器'],
    applicationCategory: 'BrowserApplication',
    applicationSubCategory: 'Web Browser',
    operatingSystem: 'macOS 15 or later (Apple Silicon & Intel)',
    softwareRequirements: 'macOS 15.0 or later',
    processorRequirements: 'Apple Silicon (M1–M4) or Intel x86_64',
    softwareVersion: release.version,
    datePublished: '2026-12-16',
    dateModified: release.publishedAt,
    ...(release.armSizeLabel ? { fileSize: release.armSizeLabel } : {}),
    url: `${siteUrl}/`,
    downloadUrl: release.armDmgUrl,
    installUrl: `${siteUrl}${getPagePath(locale, 'docs')}`,
    releaseNotes: release.releaseUrl,
    softwareHelp: {
      '@type': 'CreativeWork',
      url: `${siteUrl}${getPagePath(locale, 'docs')}`,
    },
    license: 'https://www.gnu.org/licenses/gpl-3.0.html',
    isAccessibleForFree: true,
    keywords:
      locale === 'zh'
        ? 'Lino Browser, macOS 浏览器, WebKit 浏览器, 开源浏览器, 按空间代理浏览器, sing-box 浏览器, Arc 替代, Safari 替代, 油猴脚本, AI Agent MCP 浏览器'
        : 'Lino Browser, macOS web browser, native WebKit browser, open source macOS browser, per-space proxy browser, sing-box browser, Arc browser alternative, Safari alternative, Chrome extensions WebKit, MCP AI agent browser',
    offers: {
      '@type': 'Offer',
      price: '0',
      priceCurrency: 'USD',
      availability: 'https://schema.org/InStock',
    },
    screenshot: [
      {
        '@type': 'ImageObject',
        url: shotUrl,
        width: 1856,
        height: 1160,
        caption: t.hero.screenshotAlt,
      },
    ],
    image: ogImage,
    description: locale === 'zh' ? disambiguationZh : disambiguationEn,
    disambiguatingDescription: locale === 'zh' ? disambiguationZh : disambiguationEn,
    featureList:
      locale === 'zh'
        ? [
            '基于 SwiftUI、AppKit 与原生 WebKit 构建，不捆绑 Chromium 内核',
            '独立 Space 空间与环境隔离（Cookie、时区、语言、字体、WebRTC 防泄露）',
            '按空间独立 sing-box 代理与代理链（Shadowsocks、VMess、VLESS、Trojan、Hysteria2、HTTP、SOCKS5）',
            'macOS 15.4+ 按空间安装 Chrome、Firefox 与 Safari 浏览器扩展',
            '油猴风格用户脚本（Userscripts），支持 Greasy Fork 一键安装与空间隔离存储',
            '内置 AdGuard / EasyList 原生 WebKit 广告拦截',
            '三态闲置标签冻结与按设备内存自动回收',
            '内置 lino-agent v2.2 CLI 与本地 stdio MCP 协议，支持多会话并行与独立标签租约',
            '原生 Touch ID 与手机扫码混合传输 Passkey 通行密钥与密码自动填充',
            'Sparkle 2 EdDSA 签名校验增量自动更新',
          ]
        : [
            'Native macOS web browser built with SwiftUI, AppKit, and system WebKit (no bundled Chromium)',
            'Isolated Spaces with per-Space environment presets (cookies, timezone, language, fonts, WebRTC leak guard)',
            'Per-Space embedded sing-box proxies and proxy chains (Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, SOCKS5)',
            'Per-Space Chrome, Firefox, and Safari Web Extensions on macOS 15.4+',
            'Tampermonkey-style Userscripts with Greasy Fork auto-detection and isolated per-Space storage',
            'Built-in AdGuard & EasyList ad blocking compiled into native WebKit content rules',
            '3-state idle tab freezing and RAM-scaled background memory reclamation',
            'Built-in lino-agent v2.2 CLI and local stdio MCP bridge with parallel sessions and tab leases',
            'Native Touch ID and hybrid QR passkeys, password autofill, and Picture in Picture',
            'Sparkle 2 EdDSA-verified delta auto-updates for Apple Silicon and Intel Macs',
          ],
    sameAs: [LINKS.repo],
    publisher: { '@id': `${siteUrl}/#organization` },
  };

  const graph: Record<string, unknown>[] = [organization, website, software];

  const webPage: Record<string, unknown> = {
    '@type': page === 'home' ? 'WebPage' : 'TechArticle',
    '@id': `${canonicalUrl}#webpage`,
    url: canonicalUrl,
    name: meta.title,
    headline: meta.title,
    description: meta.description,
    inLanguage: t.lang,
    isPartOf: { '@id': `${siteUrl}/#website` },
    about: { '@id': `${siteUrl}/#software` },
    datePublished: '2026-12-16',
    dateModified: release.publishedAt,
    image: ogImage,
    primaryImageOfPage: {
      '@type': 'ImageObject',
      url: ogImage,
      width: 1200,
      height: 630,
    },
  };

  if (page !== 'home') {
    webPage.author = { '@id': `${siteUrl}/#organization` };
    webPage.publisher = { '@id': `${siteUrl}/#organization` };
  }

  graph.push(webPage);

  if (page !== 'home') {
    graph.push({
      '@type': 'BreadcrumbList',
      itemListElement: [
        {
          '@type': 'ListItem',
          position: 1,
          name: locale === 'zh' ? 'Lino Browser 首页' : 'Lino Browser',
          item: `${siteUrl}${getPagePath(locale, 'home')}`,
        },
        {
          '@type': 'ListItem',
          position: 2,
          name: t.nav.pageLabels[page],
          item: canonicalUrl,
        },
      ],
    });
  }

  if (page === 'home') {
    graph.push({
      '@type': 'FAQPage',
      mainEntity: t.homeFaq.items.map((item) => ({
        '@type': 'Question',
        name: item.question,
        acceptedAnswer: {
          '@type': 'Answer',
          text: item.answer,
        },
      })),
    });
  }

  if (page === 'proxy') {
    graph.push({
      '@type': 'FAQPage',
      mainEntity: t.proxyPage.faq.map((item) => ({
        '@type': 'Question',
        name: item.question,
        acceptedAnswer: {
          '@type': 'Answer',
          text: item.answer,
        },
      })),
    });
  }

  if (page === 'extensions') {
    graph.push({
      '@type': 'FAQPage',
      mainEntity: t.extensionsPage.faq.map((item) => ({
        '@type': 'Question',
        name: item.question,
        acceptedAnswer: {
          '@type': 'Answer',
          text: item.answer,
        },
      })),
    });
  }

  if (page === 'faq') {
    graph.push({
      '@type': 'FAQPage',
      mainEntity: t.faqPage.items.map((item) => ({
        '@type': 'Question',
        name: item.question,
        acceptedAnswer: {
          '@type': 'Answer',
          text: item.answer,
        },
      })),
    });
  }

  if (page === 'docs') {
    graph.push({
      '@type': 'HowTo',
      name:
        locale === 'zh'
          ? '如何在 macOS 上安装并首次打开 Lino Browser'
          : 'How to install Lino Browser on macOS and approve Gatekeeper first launch',
      description: t.meta.docs.description,
      step: t.docsPage.installSteps.map((step, index) => ({
        '@type': 'HowToStep',
        position: index + 1,
        name: step.title,
        text: step.body,
      })),
    });
  }

  return {
    '@context': 'https://schema.org',
    '@graph': graph,
  };
}
