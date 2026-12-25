import type { APIRoute } from 'astro';
import { copy, LINKS } from '../i18n/content';
import { getSiteUrl } from '../lib/seo';

function escapeXml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

export const GET: APIRoute = ({ site }) => {
  const siteUrl = getSiteUrl(site);
  const entries = copy.en.changelogPage.entries;

  const itemsXml = entries
    .map((entry) => {
      const link = `${siteUrl}/changelog/#${entry.tag}`;
      const pubDate = new Date(`${entry.date}T00:00:00Z`).toUTCString();
      const details = entry.items.map((item) => `${item.title}: ${item.body}`).join(' • ');
      return `    <item>
      <title>${escapeXml(`Lino Browser ${entry.version} (${entry.tag})`)}</title>
      <link>${escapeXml(link)}</link>
      <guid isPermaLink="true">${escapeXml(link)}</guid>
      <pubDate>${pubDate}</pubDate>
      <description>${escapeXml(`${entry.summary} — ${details}`)}</description>
    </item>`;
    })
    .join('\n');

  const xml = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">
  <channel>
    <title>Lino Browser Releases</title>
    <link>${siteUrl}/changelog/</link>
    <atom:link href="${siteUrl}/rss.xml" rel="self" type="application/rss+xml" />
    <description>Official release notes for Lino Browser, a standalone open-source native macOS WebKit browser (${LINKS.repo}).</description>
    <language>en-us</language>
${itemsXml}
  </channel>
</rss>
`;

  return new Response(xml, {
    headers: {
      'Content-Type': 'application/rss+xml; charset=utf-8',
    },
  });
};
