import type { APIRoute } from 'astro';
import { renderLlmsFullTxt } from '../lib/markdown';
import { getLatestRelease } from '../lib/release';
import { getSiteUrl } from '../lib/seo';

export const GET: APIRoute = async ({ site }) => {
  const release = await getLatestRelease();
  const body = renderLlmsFullTxt(release, getSiteUrl(site));
  return new Response(body, {
    headers: {
      'Content-Type': 'text/plain; charset=utf-8',
    },
  });
};
