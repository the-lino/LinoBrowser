import type { APIRoute } from 'astro';
import { LINKS } from '../i18n/content';
import { getLatestRelease } from '../lib/release';
import { getSiteUrl } from '../lib/seo';

export const GET: APIRoute = async ({ site }) => {
  const release = await getLatestRelease();
  const siteUrl = getSiteUrl(site);

  const payload = {
    name: 'Lino Browser',
    standaloneDesktopBrowser: true,
    disambiguation:
      'Lino Browser (thelino.org) is a standalone native macOS desktop web browser built with SwiftUI, AppKit, and WebKit — distinct from Linoit and Lino AI Canvas.',
    homepage: `${siteUrl}/`,
    repository: LINKS.repo,
    license: 'GPL-3.0',
    platform: 'macOS 15 or later',
    architectures: ['arm64', 'x86_64'],
    latest: {
      tag: release.tag,
      version: release.version,
      publishedAt: release.publishedAt,
      releaseUrl: release.releaseUrl,
      downloads: {
        appleSilicon: {
          filename: release.armFilename,
          url: release.armDmgUrl,
          size: release.armSizeLabel ?? null,
        },
        intel: {
          filename: release.intelFilename,
          url: release.intelDmgUrl,
          size: release.intelSizeLabel ?? null,
        },
      },
    },
    agentResources: {
      llmsTxt: `${siteUrl}/llms.txt`,
      llmsFullTxt: `${siteUrl}/llms-full.txt`,
      skillMd: `${siteUrl}/SKILL.md`,
      searchApi: `${siteUrl}/.well-known/search?q={query}`,
      docsMarkdown: `${siteUrl}/docs.md`,
      proxyMarkdown: `${siteUrl}/proxy.md`,
      extensionsMarkdown: `${siteUrl}/extensions.md`,
      agentMarkdown: `${siteUrl}/agent.md`,
    },
  };

  return new Response(`${JSON.stringify(payload, null, 2)}\n`, {
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
    },
  });
};
