# Lino Browser Website (`website` branch)

Bilingual (`/` English, `/zh/` 简体中文) static official site for [Lino Browser](https://thelino.org) ([GitHub](https://github.com/the-lino/LinoBrowser)), built with Astro 5 and deployed via Cloudflare Pages.

## Development

```bash
pnpm install
pnpm dev
```

## Build & Deployment (Cloudflare Pages)

- Build command: `pnpm build`
- Output directory: `dist`
- Type check: `pnpm check`

Optional build environment variables:

- `SITE_URL` — Canonical site origin (default: `https://thelino.org`)
- `BASE_PATH` — URL base path (default: `/`)
- `GITHUB_TOKEN` — Optional token for higher GitHub API rate limits during build
- `SKIP_RELEASE_FETCH=1` — Skip build-time GitHub API lookup and use fallback release metadata

## Pages & AI-Agent Endpoints

- Bilingual HTML pages (`/` and `/zh/`): Home, `/docs/`, `/proxy/`, `/extensions/`, `/agent/`, `/compare/`, `/changelog/`, `/faq/`
- Dynamic `/sitemap.xml` (with bidirectional `hreflang`) and `/rss.xml`
- AI-agent endpoints: `/llms.txt`, `/llms-full.txt`, `/SKILL.md`, `/release.json`, `/.well-known/agent-card.json`, and clean `.md` mirrors for every EN/ZH page (`/<page>.md`, `/zh/<page>.md`)

## Automatic Release Sync

- **Build time** (`src/lib/release.ts`): Fetches the latest GitHub Release (`tag_name`, Apple Silicon & Intel DMG URLs) and repository star count from `the-lino/LinoBrowser`.
- **Client side** (`src/scripts/release-sync.ts`): Progressively refreshes download URLs and version tags (cached for 15 minutes in `sessionStorage`) whenever a newer release is published.
