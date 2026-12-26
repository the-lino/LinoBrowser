export interface ReleaseHighlight {
  title: string;
  body: string;
}

export interface ReleaseInfo {
  tag: string;
  version: string;
  publishedAt: string;
  releaseUrl: string;
  armDmgUrl: string;
  intelDmgUrl: string;
  armFilename: string;
  intelFilename: string;
  armSizeLabel?: string;
  intelSizeLabel?: string;
  stars: number;
  source: 'github' | 'fallback';
  parsedBullets?: string[];
}

export const FALLBACK_RELEASE: ReleaseInfo = {
  tag: 'v1.6.0',
  version: '1.6.0',
  publishedAt: '2026-12-25',
  releaseUrl: 'https://github.com/the-lino/LinoBrowser/releases/tag/v1.6.0',
  armDmgUrl: 'https://github.com/the-lino/LinoBrowser/releases/download/v1.6.0/Lino-Browser-1.6.0.dmg',
  intelDmgUrl: 'https://github.com/the-lino/LinoBrowser/releases/download/v1.6.0/Lino-Browser-1.6.0-intel.dmg',
  armFilename: 'Lino-Browser-1.6.0.dmg',
  intelFilename: 'Lino-Browser-1.6.0-intel.dmg',
  armSizeLabel: '22.1 MB',
  intelSizeLabel: '26.4 MB',
  stars: 51,
  source: 'fallback',
};

interface GitHubAsset {
  name?: string;
  browser_download_url?: string;
  size?: number;
}

interface GitHubReleaseResponse {
  tag_name?: string;
  published_at?: string;
  html_url?: string;
  body?: string;
  assets?: GitHubAsset[];
}

function formatMB(bytes?: number): string | undefined {
  if (!bytes || bytes <= 0) return undefined;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function parseReleaseBullets(markdown?: string): string[] | undefined {
  if (!markdown) return undefined;
  const lines = markdown
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter((line) => /^[-*•]\s+/.test(line))
    .map((line) =>
      line
        .replace(/^[-*•]\s+/, '')
        .replace(/\*\*([^*]+)\*\*/g, '$1')
        .replace(/`([^`]+)`/g, '$1')
        .replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
        .trim(),
    )
    .filter((line) => line.length > 0)
    .slice(0, 6);

  return lines.length > 0 ? lines : undefined;
}

let cachedReleasePromise: Promise<ReleaseInfo> | null = null;

export function getLatestRelease(): Promise<ReleaseInfo> {
  if (cachedReleasePromise) return cachedReleasePromise;
  cachedReleasePromise = fetchLatestRelease();
  return cachedReleasePromise;
}

async function fetchLatestRelease(): Promise<ReleaseInfo> {
  if (import.meta.env.SKIP_RELEASE_FETCH === '1') {
    return FALLBACK_RELEASE;
  }

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 3000);

  try {
    const headers: Record<string, string> = {
      Accept: 'application/vnd.github+json',
      'User-Agent': 'lino-browser-website-build',
    };
    const token = import.meta.env.GITHUB_TOKEN;
    if (token) {
      headers.Authorization = `Bearer ${token}`;
    }

    const [relRes, repoRes] = await Promise.all([
      fetch('https://api.github.com/repos/the-lino/LinoBrowser/releases/latest', {
        headers,
        signal: controller.signal,
      }),
      fetch('https://api.github.com/repos/the-lino/LinoBrowser', {
        headers,
        signal: controller.signal,
      }).catch(() => null),
    ]);

    let stars = FALLBACK_RELEASE.stars;
    if (repoRes && repoRes.ok) {
      const repoJson = (await repoRes.json()) as { stargazers_count?: number };
      if (typeof repoJson.stargazers_count === 'number') {
        stars = repoJson.stargazers_count;
      }
    }

    if (!relRes.ok) return { ...FALLBACK_RELEASE, stars };

    const data = (await relRes.json()) as GitHubReleaseResponse;
    const tag = data.tag_name?.trim();
    if (!tag) return { ...FALLBACK_RELEASE, stars };

    const version = tag.replace(/^v/i, '');
    const assets = Array.isArray(data.assets) ? data.assets : [];

    const intelAsset = assets.find(
      (a) => typeof a.name === 'string' && /intel\.dmg$/i.test(a.name),
    );
    const armAsset = assets.find(
      (a) =>
        typeof a.name === 'string' &&
        /\.dmg$/i.test(a.name) &&
        !/intel\.dmg$/i.test(a.name),
    );

    const armFilename = armAsset?.name || `Lino-Browser-${version}.dmg`;
    const intelFilename = intelAsset?.name || `Lino-Browser-${version}-intel.dmg`;

    return {
      tag,
      version,
      publishedAt: data.published_at ? data.published_at.slice(0, 10) : FALLBACK_RELEASE.publishedAt,
      releaseUrl: data.html_url || `https://github.com/the-lino/LinoBrowser/releases/tag/${tag}`,
      armDmgUrl:
        armAsset?.browser_download_url ||
        `https://github.com/the-lino/LinoBrowser/releases/download/${tag}/${armFilename}`,
      intelDmgUrl:
        intelAsset?.browser_download_url ||
        `https://github.com/the-lino/LinoBrowser/releases/download/${tag}/${intelFilename}`,
      armFilename,
      intelFilename,
      armSizeLabel: formatMB(armAsset?.size),
      intelSizeLabel: formatMB(intelAsset?.size),
      stars,
      source: 'github',
      parsedBullets: parseReleaseBullets(data.body),
    };
  } catch {
    return FALLBACK_RELEASE;
  } finally {
    clearTimeout(timeout);
  }
}
