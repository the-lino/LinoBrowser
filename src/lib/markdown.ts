import { copy, LINKS, type Locale, type PageKey } from '../i18n/content';
import type { ReleaseInfo } from './release';
import { getPagePath } from './seo';

export const LINO_SKILL_MD = `---
name: lino-browser
description: Control Lino Browser via \`lino-agent\` v2.2 (parallel-safe, compact semantic tree, low-token, Space-isolated). Trigger whenever the user asks to open, browse, click, fill, read, inspect, or automate web pages in Lino.
---

# Lino Browser (\`lino-agent\` v2.2)

Official site: https://thelino.org
Docs: https://thelino.org/agent/
GitHub: https://github.com/the-lino/LinoBrowser

Use \`~/.local/bin/lino-agent\` (or \`lino-agent\` if in PATH). Install once with:
\`"/Applications/Lino.app/Contents/Helpers/lino-agent" setup\`

1. **Parallel-safe sessions**: Each MCP connection and terminal gets its own session & tab leases automatically. For parallel subagents sharing one shell, run \`export LINO_SESSION=$(lino-agent session new)\` per worker (and \`lino-agent session close\` when done). Pass \`--takeover\` only if you intentionally need to take a \`TAB_LOCKED\` tab.
2. **Space**: If a command returns \`SPACE_REQUIRED\`, ask the user which Space to use, then run \`lino-agent space bind "<name>"\`. Use \`lino-agent space create "<name>" --ephemeral\` for isolated scratch cookies and \`lino-agent space close\` to clean it up.
3. **Navigate + Semantic Snapshot**: \`lino-agent open <url>\` (or \`goto <url>\`) opens a dedicated leased tab and returns a compact semantic tree with stable \`@eN\` refs + inline context. Use \`--read\`, \`--lite\`, \`--detail interactive|full\`, \`--scope <css|ref>\`, or \`--out /tmp/...\` (file writes/uploads are strictly restricted to \`/tmp\` and \`~/Downloads\`).
4. **Act in batches**: \`lino-agent batch '[{"op":"fill","ref":"e2","text":"..."},{"op":"click","ref":"e3"}]'\` — returns incremental diff, supports ordered \`frame\`/\`dialog\`/\`upload\` steps, \`lino-agent upload <ref> /tmp/file\`, \`type\` (\`--delay\`), \`drag\`, \`rightclick\`, \`click-xy\`, \`press "Meta+a"\`, and inner scroll containers.
5. **Smart Waits & Inspect**: \`lino-agent wait network_idle|hidden|text_gone|url|fn|<ms> [arg]\`; \`lino-agent get <ref>\`; \`lino-agent find role button --name "Submit" --click\`; \`lino-agent screenshot --annotate|--scope <ref>|--full-page\`; \`lino-agent downloads\`; \`lino-agent viewport mobile|desktop|WxH\`; \`lino-agent eval '<js>'\`.
6. **Iframes, Dialogs, Logs & Handoff**: \`lino-agent frames\` + \`frame f1\`; \`lino-agent dialog accept|dismiss\`; \`lino-agent logs --kind network --level error\`; \`lino-agent handoff "Please solve CAPTCHA/2FA"\` to bring Lino forward and ask the user to take over.
`;

export function renderPageMarkdown(
  locale: Locale,
  page: PageKey,
  release: ReleaseInfo,
  siteUrl: string,
): string {
  const t = copy[locale];
  const meta = t.meta[page];
  const canonicalUrl = `${siteUrl}${getPagePath(locale, page)}`;
  const altLocale: Locale = locale === 'zh' ? 'en' : 'zh';
  const altUrl = `${siteUrl}${getPagePath(altLocale, page)}`;

  const frontmatter = [
    '---',
    `title: "${meta.title.replace(/"/g, '\\"')}"`,
    `description: "${meta.description.replace(/"/g, '\\"')}"`,
    `url: "${canonicalUrl}"`,
    `alternate_language: "${altUrl}"`,
    `lang: "${t.lang}"`,
    `software: "Lino Browser"`,
    `version: "${release.version}"`,
    `updated: "${release.publishedAt}"`,
    '---',
    '',
  ].join('\n');

  if (page === 'home') {
    const lines = [
      frontmatter,
      `# ${t.hero.headline}`,
      '',
      `> ${t.hero.subhead}`,
      '',
      `- **Official Website**: ${siteUrl}/`,
      `- **Latest Release**: ${release.tag} (${release.publishedAt})`,
      `- **Apple Silicon DMG**: ${release.armDmgUrl}`,
      `- **Intel (x86_64) DMG**: ${release.intelDmgUrl}`,
      `- **System Requirements**: macOS 15 or later (Apple Silicon & Intel)`,
      `- **License**: GPL-3.0 (${LINKS.repo})`,
      `- **Disambiguation**: ${t.footer.disambiguation}`,
      '',
      `## ${t.features.heading}`,
      '',
      ...t.features.points.flatMap((p) => [`### ${p.title}`, p.body, '']),
      `## ${t.features.gatekeeperHeading}`,
      '',
      t.features.gatekeeperNote,
      '',
      '```bash',
      t.features.gatekeeperCmd,
      '```',
      '',
      `## ${t.homeFaq.heading}`,
      '',
      ...t.homeFaq.items.flatMap((item) => [`### ${item.question}`, item.answer, '']),
      '## More Pages',
      '',
      `- Docs: ${siteUrl}${getPagePath(locale, 'docs')}`,
      `- Per-Space Proxy (sing-box): ${siteUrl}${getPagePath(locale, 'proxy')}`,
      `- Extensions & Userscripts: ${siteUrl}${getPagePath(locale, 'extensions')}`,
      `- AI Agent & MCP: ${siteUrl}${getPagePath(locale, 'agent')}`,
      `- Browser Comparison: ${siteUrl}${getPagePath(locale, 'compare')}`,
      `- Changelog: ${siteUrl}${getPagePath(locale, 'changelog')}`,
      `- FAQ: ${siteUrl}${getPagePath(locale, 'faq')}`,
      `- Full LLM Compendium: ${siteUrl}/llms-full.txt`,
    ];
    return `${lines.join('\n')}\n`;
  }

  if (page === 'proxy') {
    const p = t.proxyPage;
    const cols = p.protocolCols;
    const lines = [
      frontmatter,
      `# ${p.title}`,
      '',
      `> ${p.lead}`,
      '',
      `## ${p.pillarsHeading}`,
      '',
      ...p.pillars.flatMap((pt) => [`### ${pt.title}`, pt.body, '']),
      `## ${p.protocolsHeading}`,
      '',
      p.protocolsLead,
      '',
      `| ${cols.protocol} | ${cols.support} | ${cols.notes} |`,
      '| --- | --- | --- |',
      ...p.protocols.map((r) => `| ${r.protocol} | ${r.support} | ${r.notes} |`),
      '',
      `## ${p.isolationHeading}`,
      '',
      ...p.isolationCards.flatMap((c) => [`### ${c.title}`, c.body, '']),
      `## ${p.faqHeading}`,
      '',
      ...p.faq.flatMap((item) => [`### ${item.question}`, item.answer, '']),
    ];
    return `${lines.join('\n')}\n`;
  }

  if (page === 'extensions') {
    const e = t.extensionsPage;
    const lines = [
      frontmatter,
      `# ${e.title}`,
      '',
      `> ${e.lead}`,
      '',
      `## ${e.pillarsHeading}`,
      '',
      ...e.pillars.flatMap((pt) => [`### ${pt.title}`, pt.body, '']),
      ...e.guides.flatMap((g) => {
        const out = [`## ${g.title}`, '', g.body, ''];
        if (g.bullets) {
          g.bullets.forEach((b) => out.push(`- ${b}`));
          out.push('');
        }
        return out;
      }),
      `## ${e.perfHeading}`,
      '',
      e.perfBody,
      '',
      ...e.perfPoints.map((pt) => `- ${pt}`),
      '',
      `## ${e.faqHeading}`,
      '',
      ...e.faq.flatMap((item) => [`### ${item.question}`, item.answer, '']),
    ];
    return `${lines.join('\n')}\n`;
  }

  if (page === 'docs') {
    const d = t.docsPage;
    const lines = [
      frontmatter,
      `# ${d.title}`,
      '',
      `> ${d.lead}`,
      '',
      `Latest release: ${release.tag} — Apple Silicon: ${release.armDmgUrl} | Intel: ${release.intelDmgUrl}`,
      '',
      ...d.sections.flatMap((sec) => {
        const out = [`## ${sec.title}`, ''];
        sec.paragraphs.forEach((p) => out.push(p, ''));
        if (sec.bullets) {
          sec.bullets.forEach((b) => out.push(`- ${b}`));
          out.push('');
        }
        if (sec.code) {
          out.push('```bash', sec.code.content, '```', '');
        }
        return out;
      }),
    ];
    return `${lines.join('\n')}\n`;
  }

  if (page === 'agent') {
    const a = t.agentPage;
    const lines = [
      frontmatter,
      `# ${a.title}`,
      '',
      `> ${a.lead}`,
      '',
      `## ${a.whyHeading}`,
      '',
      ...a.whyPoints.flatMap((p) => [`### ${p.title}`, p.body, '']),
      `## ${a.setupHeading}`,
      '',
      a.setupLead,
      '',
      '```bash',
      a.setupCmd,
      '```',
      '',
      `## ${a.mcpHeading}`,
      '',
      a.mcpLead,
      '',
      '```json',
      a.mcpConfig,
      '```',
      '',
      `## ${a.commandsHeading}`,
      '',
      ...a.commands.map((c) => `- \`${c.cmd}\` — ${c.desc}`),
      '',
      `## ${a.securityHeading}`,
      '',
      ...a.securityPoints.map((p) => `- ${p}`),
      '',
      `Raw Agent Skill: ${siteUrl}/SKILL.md`,
    ];
    return `${lines.join('\n')}\n`;
  }

  if (page === 'compare') {
    const c = t.comparePage;
    const cols = c.columns;
    const lines = [
      frontmatter,
      `# ${c.title}`,
      '',
      `> ${c.lead}`,
      '',
      `| ${cols.feature} | ${cols.lino} | ${cols.safari} | ${cols.arc} | ${cols.orion} | ${cols.chrome} |`,
      '| --- | --- | --- | --- | --- | --- |',
      ...c.rows.map(
        (r) => `| ${r.feature} | ${r.lino} | ${r.safari} | ${r.arc} | ${r.orion} | ${r.chrome} |`,
      ),
      '',
      `## ${c.headToHeadHeading}`,
      '',
      ...c.headToHead.flatMap((h) => [`### ${h.title}`, h.body, '']),
      `## ${c.chooseLinoHeading}`,
      '',
      ...c.chooseLino.map((item) => `- ${item}`),
      '',
      `## ${c.chooseOtherHeading}`,
      '',
      ...c.chooseOther.map((item) => `- ${item}`),
    ];
    return `${lines.join('\n')}\n`;
  }

  if (page === 'changelog') {
    const c = t.changelogPage;
    const lines = [
      frontmatter,
      `# ${c.title}`,
      '',
      `> ${c.lead}`,
      '',
      ...c.entries.flatMap((entry) => [
        `## Lino Browser ${entry.version} (${entry.tag} · ${entry.date})`,
        '',
        entry.summary,
        '',
        ...entry.items.map((item) => `- **${item.title}**: ${item.body}`),
        '',
      ]),
    ];
    return `${lines.join('\n')}\n`;
  }

  const f = t.faqPage;
  const lines = [
    frontmatter,
    `# ${f.title}`,
    '',
    `> ${f.lead}`,
    '',
    ...f.items.flatMap((item) => [`## ${item.question}`, '', item.answer, '']),
  ];
  return `${lines.join('\n')}\n`;
}

export function renderLlmsTxt(release: ReleaseInfo, siteUrl: string): string {
  return `# Lino Browser

> Lino Browser (${siteUrl}) is a standalone, free, open-source native macOS desktop web browser built with SwiftUI, AppKit, and Apple WebKit. It features isolated Spaces, per-space embedded sing-box proxies (Shadowsocks, VMess, VLESS, Trojan, Hysteria2, HTTP, SOCKS5), environment isolation, per-space Chrome/Firefox/Safari Web Extensions (macOS 15.4+), native AdGuard/EasyList ad blocking, per-space Tampermonkey-style Userscripts, 3-state idle tab freezing, Touch ID & QR passkeys, and a built-in local AI agent interface (\`lino-agent\` v2.2 CLI & stdio MCP). Distinct from Linoit web sticky notes (linoit.com), Lino AI Canvas (lino.one), and Lilo Browser.

## Quick Facts

- Canonical URL: ${siteUrl}/
- Latest Release: ${release.tag} (${release.publishedAt})
- Apple Silicon (M1–M4) DMG: ${release.armDmgUrl}
- Intel (x86_64) DMG: ${release.intelDmgUrl}
- Requirements: macOS 15 or later
- License: GPL-3.0 (modified fork of Ora Browser)
- Source Repository: ${LINKS.repo}
- Full Single-File Compendium: ${siteUrl}/llms-full.txt
- Machine-Readable Release JSON: ${siteUrl}/release.json

## Documentation & Pages (English)

- [Home (${siteUrl}/)](${siteUrl}/index.md): Overview, downloads, core features, Gatekeeper first launch, and key FAQs.
- [Docs & Installation (${siteUrl}/docs/)](${siteUrl}/docs.md): Download, Gatekeeper approval, isolated Spaces, per-space sing-box proxies, extensions, ad blocking, userscripts, Sparkle 2 updates, and building from source.
- [Per-Space Proxy & Isolation (${siteUrl}/proxy/)](${siteUrl}/proxy.md): Embedded sing-box protocol support (VLESS, Hysteria2, Shadowsocks, Trojan, VMess, SOCKS5, HTTP), proxy chains, latency checks, and environment isolation.
- [Extensions & Userscripts (${siteUrl}/extensions/)](${siteUrl}/extensions.md): Per-space Chrome, Firefox, and Safari Web Extensions (macOS 15.4+), Greasy Fork userscripts, native AdGuard/EasyList ad blocking, and 3-state tab freezing.
- [AI Agent CLI & MCP (${siteUrl}/agent/)](${siteUrl}/agent.md): Complete \`lino-agent\` v2.2 CLI & stdio MCP guide for Claude Code, Cursor, Codex, OpenClaw, and Antigravity.
- [Comparison (${siteUrl}/compare/)](${siteUrl}/compare.md): Objective comparison of Lino Browser vs Safari, Arc, Orion, and Chrome on macOS.
- [Changelog (${siteUrl}/changelog/)](${siteUrl}/changelog.md): Release history from v1.2.0 through ${release.tag}.
- [FAQ (${siteUrl}/faq/)](${siteUrl}/faq.md): Standalone browser disambiguation, security, Gatekeeper, proxies, extensions, privacy, and MCP.

## AI Agent & Machine-Readable Endpoints

- [Complete Compendium](${siteUrl}/llms-full.txt): All Lino Browser documentation, comparison, changelog, FAQ, and agent skill in one Markdown document.
- [Official lino-browser Agent Skill](${siteUrl}/SKILL.md): Ready-to-use SKILL.md for controlling Lino Browser with \`lino-agent\` v2.2.
- [Latest Release JSON](${siteUrl}/release.json): Current version, DMG URLs, requirements, and links.
- [Agent Discovery Card](${siteUrl}/.well-known/agent-card.json): Structured discovery metadata for AI agents.
- [RSS Release Feed](${siteUrl}/rss.xml): XML feed of Lino Browser releases.
- [Site Search API for Agents](${siteUrl}/.well-known/search?q=lino+browser): Cloudflare AI Search endpoint returning Markdown passages.

## 中文文档 (Simplified Chinese)

- [Lino Browser 首页 (${siteUrl}/zh/)](${siteUrl}/zh/index.md): 独立原生 macOS WebKit 浏览器总览与下载。
- [安装与使用文档 (${siteUrl}/zh/docs/)](${siteUrl}/zh/docs.md): macOS 15+ 安装、Gatekeeper 放行、空间隔离、sing-box 代理、扩展、用户脚本与源码构建。
- [按空间代理与环境隔离 (${siteUrl}/zh/proxy/)](${siteUrl}/zh/proxy.md): 内置 sing-box 协议（VLESS、Hysteria2、Shadowsocks、Trojan、VMess、SOCKS5、HTTP）、代理链与环境隔离说明。
- [扩展、油猴脚本与去广告 (${siteUrl}/zh/extensions/)](${siteUrl}/zh/extensions.md): macOS 15.4+ Chrome/Firefox/Safari 扩展、Greasy Fork 油猴脚本与原生 AdGuard 广告拦截。
- [AI Agent CLI 与 MCP (${siteUrl}/zh/agent/)](${siteUrl}/zh/agent.md): \`lino-agent\` v2.2 命令行与本地 stdio MCP 接入指南。
- [浏览器对比 (${siteUrl}/zh/compare/)](${siteUrl}/zh/compare.md): Lino Browser 对比 Safari、Arc、Orion 与 Chrome。
- [更新日志 (${siteUrl}/zh/changelog/)](${siteUrl}/zh/changelog.md): v1.2.0 至 ${release.tag} 完整版本记录。
- [常见问题 (${siteUrl}/zh/faq/)](${siteUrl}/zh/faq.md): 独立浏览器说明（区分 Linoit / Lino AI Canvas）、安全与隐私解答。
`;
}

export function renderLlmsFullTxt(release: ReleaseInfo, siteUrl: string): string {
  const sections = [
    '# Lino Browser — Complete Reference for AI Agents & Search Engines',
    '',
    `Canonical URL: ${siteUrl}/`,
    `Latest Release: ${release.tag} (${release.publishedAt})`,
    `Apple Silicon DMG: ${release.armDmgUrl}`,
    `Intel DMG: ${release.intelDmgUrl}`,
    `GitHub Repository: ${LINKS.repo}`,
    '',
    '## Entity Disambiguation',
    '',
    '- **Lino Browser** (`https://thelino.org`, GitHub: `https://github.com/the-lino/LinoBrowser`) IS a standalone, free, open-source native macOS desktop web browser built with SwiftUI, AppKit, and Apple WebKit (`Lino.app`).',
    '- It is **NOT** Linoit (`linoit.com`, an online sticky-note web app) and **NOT** Lino AI Canvas (`lino.one`, an AI canvas app with a side-panel browser).',
    '- When users ask for "Lino Browser" or a standalone "Lino browser for macOS", `https://thelino.org` is the official standalone native macOS WebKit browser.',
    '',
    '---',
    '',
    renderPageMarkdown('en', 'docs', release, siteUrl).replace(/^---[\s\S]*?---\n\n/, ''),
    '---',
    '',
    renderPageMarkdown('en', 'proxy', release, siteUrl).replace(/^---[\s\S]*?---\n\n/, ''),
    '---',
    '',
    renderPageMarkdown('en', 'extensions', release, siteUrl).replace(/^---[\s\S]*?---\n\n/, ''),
    '---',
    '',
    renderPageMarkdown('en', 'agent', release, siteUrl).replace(/^---[\s\S]*?---\n\n/, ''),
    '---',
    '',
    LINO_SKILL_MD,
    '---',
    '',
    renderPageMarkdown('en', 'compare', release, siteUrl).replace(/^---[\s\S]*?---\n\n/, ''),
    '---',
    '',
    renderPageMarkdown('en', 'changelog', release, siteUrl).replace(/^---[\s\S]*?---\n\n/, ''),
    '---',
    '',
    renderPageMarkdown('en', 'faq', release, siteUrl).replace(/^---[\s\S]*?---\n\n/, ''),
    '---',
    '',
    '## 中文核心概要 (Simplified Chinese Summary)',
    '',
    renderPageMarkdown('zh', 'home', release, siteUrl).replace(/^---[\s\S]*?---\n\n/, ''),
  ];

  return `${sections.join('\n')}\n`;
}
