# Lino Browser Website (`website` branch)

Bilingual (`/` English, `/zh/` 简体中文) static official site for [Lino Browser](https://github.com/the-lino/LinoBrowser), built with Astro 5.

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

- `SITE_URL` — Canonical site origin (default: `https://the-lino.github.io`)
- `BASE_PATH` — URL base path (default: `/`)
- `GITHUB_TOKEN` — Optional token for higher GitHub API rate limits during build
- `SKIP_RELEASE_FETCH=1` — Skip build-time GitHub API lookup and use fallback release metadata

## Automatic Release Sync

- **Build time** (`src/lib/release.ts`): Fetches the latest GitHub Release (`tag_name`, Apple Silicon & Intel DMG URLs) and repository star count from `the-lino/LinoBrowser`.
- **Client side** (`src/scripts/release-sync.ts`): Progressively refreshes download URLs and version tags (cached for 15 minutes in `sessionStorage`) whenever a newer release is published.
