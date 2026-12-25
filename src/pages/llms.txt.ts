import type { APIRoute } from 'astro';
import { renderLlmsTxt } from '../lib/markdown';
import { getLatestRelease } from '../lib/release';
import { getSiteUrl } from '../lib/seo';

export const GET: APIRoute = async ({ site }) => {
  const release = await getLatestRelease();
  const body = renderLlmsTxt(release, getSiteUrl(site));
  return new Response(body, {
    headers: {
      'Content-Type': 'text/plain; charset=utf-8',
    },
  });
};
