import type { APIRoute, GetStaticPaths } from 'astro';
import type { PageKey } from '../../i18n/content';
import { renderPageMarkdown } from '../../lib/markdown';
import { getLatestRelease } from '../../lib/release';
import { getSiteUrl } from '../../lib/seo';

const SLUG_MAP: Record<string, PageKey> = {
  index: 'home',
  docs: 'docs',
  proxy: 'proxy',
  extensions: 'extensions',
  agent: 'agent',
  compare: 'compare',
  changelog: 'changelog',
  faq: 'faq',
};

export const getStaticPaths: GetStaticPaths = () => {
  return Object.keys(SLUG_MAP).map((slug) => ({ params: { slug } }));
};

export const GET: APIRoute = async ({ params, site }) => {
  const slug = params.slug || 'index';
  const page = SLUG_MAP[slug] || 'home';
  const release = await getLatestRelease();
  const body = renderPageMarkdown('zh', page, release, getSiteUrl(site));
  return new Response(body, {
    headers: {
      'Content-Type': 'text/markdown; charset=utf-8',
    },
  });
};
