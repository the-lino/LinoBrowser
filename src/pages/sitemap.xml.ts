import type { APIRoute } from 'astro';
import { copy } from '../i18n/content';
import { withBase } from '../lib/paths';
import { getLatestRelease } from '../lib/release';
import { ALL_PAGE_KEYS, getPagePath, getSiteUrl } from '../lib/seo';

function escapeXml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

export const GET: APIRoute = async ({ site }) => {
  const release = await getLatestRelease();
  const siteUrl = getSiteUrl(site);
  const lastmod = release.publishedAt;

  const urlEntries = ALL_PAGE_KEYS.flatMap((page) => {
    const enUrl = `${siteUrl}${getPagePath('en', page)}`;
    const zhUrl = `${siteUrl}${getPagePath('zh', page)}`;
    const priority =
      page === 'home'
        ? '1.0'
        : page === 'docs' || page === 'proxy' || page === 'extensions' || page === 'compare' || page === 'agent'
          ? '0.9'
          : '0.8';

    const makeEntry = (loc: string, locale: 'en' | 'zh') => {
      const imageBlock =
        page === 'home'
          ? `\n    <image:image>
      <image:loc>${siteUrl}${withBase(locale === 'zh' ? '/assets/lino-zh-window.png' : '/assets/lino-en-window.png')}</image:loc>
      <image:title>${escapeXml(copy[locale].meta.home.title)}</image:title>
      <image:caption>${escapeXml(copy[locale].hero.screenshotAlt)}</image:caption>
    </image:image>`
          : '';

      return `  <url>
    <loc>${loc}</loc>
    <lastmod>${lastmod}</lastmod>
    <priority>${priority}</priority>
    <xhtml:link rel="alternate" hreflang="en" href="${enUrl}" />
    <xhtml:link rel="alternate" hreflang="zh-Hans" href="${zhUrl}" />
    <xhtml:link rel="alternate" hreflang="zh" href="${zhUrl}" />
    <xhtml:link rel="alternate" hreflang="x-default" href="${enUrl}" />${imageBlock}
  </url>`;
    };

    return [makeEntry(enUrl, 'en'), makeEntry(zhUrl, 'zh')];
  });

  const xml = `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"
        xmlns:xhtml="http://www.w3.org/1999/xhtml"
        xmlns:image="http://www.google.com/schemas/sitemap-image/1.1">
${urlEntries.join('\n')}
</urlset>
`;

  return new Response(xml, {
    headers: {
      'Content-Type': 'application/xml; charset=utf-8',
    },
  });
};
