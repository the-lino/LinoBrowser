import type { APIRoute } from 'astro';
import { getLatestRelease } from '../lib/release';
import { ALL_PAGE_KEYS, getPagePath, getSiteUrl } from '../lib/seo';

export const GET: APIRoute = async ({ site }) => {
  const release = await getLatestRelease();
  const siteUrl = getSiteUrl(site);
  const lastmod = release.publishedAt;

  const urlEntries = ALL_PAGE_KEYS.flatMap((page) => {
    const enUrl = `${siteUrl}${getPagePath('en', page)}`;
    const zhUrl = `${siteUrl}${getPagePath('zh', page)}`;
    const priority = page === 'home' ? '1.0' : page === 'docs' || page === 'agent' ? '0.9' : '0.8';

    const makeEntry = (loc: string) => `  <url>
    <loc>${loc}</loc>
    <lastmod>${lastmod}</lastmod>
    <priority>${priority}</priority>
    <xhtml:link rel="alternate" hreflang="en" href="${enUrl}" />
    <xhtml:link rel="alternate" hreflang="zh-Hans" href="${zhUrl}" />
    <xhtml:link rel="alternate" hreflang="x-default" href="${enUrl}" />
  </url>`;

    return [makeEntry(enUrl), makeEntry(zhUrl)];
  });

  const xml = `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"
        xmlns:xhtml="http://www.w3.org/1999/xhtml">
${urlEntries.join('\n')}
</urlset>
`;

  return new Response(xml, {
    headers: {
      'Content-Type': 'application/xml; charset=utf-8',
    },
  });
};
