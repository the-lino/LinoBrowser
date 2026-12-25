import type { APIRoute } from 'astro';
import { LINO_SKILL_MD } from '../lib/markdown';

export const GET: APIRoute = () => {
  return new Response(LINO_SKILL_MD, {
    headers: {
      'Content-Type': 'text/markdown; charset=utf-8',
    },
  });
};
