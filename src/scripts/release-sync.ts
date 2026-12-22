export interface ClientReleasePayload {
  tag: string;
  version: string;
  publishedAt: string;
  releaseUrl: string;
  armDmgUrl: string;
  intelDmgUrl: string;
  armFilename: string;
  intelFilename: string;
}

const CACHE_KEY = 'lino_latest_release_v1';
const CACHE_TTL_MS = 15 * 60 * 1000;

function compareSemver(a: string, b: string): number {
  const pa = a.replace(/^v/i, '').split('.').map((n) => Number.parseInt(n, 10) || 0);
  const pb = b.replace(/^v/i, '').split('.').map((n) => Number.parseInt(n, 10) || 0);
  const len = Math.max(pa.length, pb.length);
  for (let i = 0; i < len; i += 1) {
    const diff = (pa[i] ?? 0) - (pb[i] ?? 0);
    if (diff !== 0) return diff;
  }
  return 0;
}

function applyReleaseToDom(payload: ClientReleasePayload): void {
  const currentTag = document.documentElement.dataset.buildRelease || '';
  if (currentTag && compareSemver(payload.version, currentTag) <= 0) {
    return;
  }

  document.documentElement.dataset.buildRelease = payload.tag;

  document.querySelectorAll<HTMLElement>('[data-release-tag]').forEach((el) => {
    if (el === document.documentElement || el === document.body) return;
    el.textContent = payload.tag;
  });
  document.querySelectorAll<HTMLElement>('[data-release-version]').forEach((el) => {
    el.textContent = payload.version;
  });
  document.querySelectorAll<HTMLElement>('[data-release-date]').forEach((el) => {
    if (payload.publishedAt) el.textContent = payload.publishedAt;
  });
  document.querySelectorAll<HTMLElement>('[data-release-arm-file]').forEach((el) => {
    el.textContent = payload.armFilename;
  });
  document.querySelectorAll<HTMLElement>('[data-release-intel-file]').forEach((el) => {
    el.textContent = payload.intelFilename;
  });
  document.querySelectorAll<HTMLAnchorElement>('a[data-release-arm-href]').forEach((el) => {
    el.href = payload.armDmgUrl;
  });
  document.querySelectorAll<HTMLAnchorElement>('a[data-release-intel-href]').forEach((el) => {
    el.href = payload.intelDmgUrl;
  });
  document.querySelectorAll<HTMLAnchorElement>('a[data-release-url]').forEach((el) => {
    el.href = payload.releaseUrl;
  });
}

export async function syncLatestReleaseClient(): Promise<void> {
  try {
    const cachedRaw = sessionStorage.getItem(CACHE_KEY);
    if (cachedRaw) {
      const cached = JSON.parse(cachedRaw) as { ts: number; data: ClientReleasePayload };
      if (Date.now() - cached.ts < CACHE_TTL_MS && cached.data?.tag) {
        applyReleaseToDom(cached.data);
        return;
      }
    }
  } catch {
    // Ignore storage unavailability
  }

  try {
    const res = await fetch('https://api.github.com/repos/the-lino/LinoBrowser/releases/latest', {
      headers: { Accept: 'application/vnd.github+json' },
    });
    if (!res.ok) return;

    const json = (await res.json()) as {
      tag_name?: string;
      published_at?: string;
      html_url?: string;
      assets?: { name?: string; browser_download_url?: string }[];
    };

    const tag = json.tag_name?.trim();
    if (!tag) return;
    const version = tag.replace(/^v/i, '');
    const assets = Array.isArray(json.assets) ? json.assets : [];

    const intelAsset = assets.find((a) => typeof a.name === 'string' && /intel\.dmg$/i.test(a.name));
    const armAsset = assets.find(
      (a) => typeof a.name === 'string' && /\.dmg$/i.test(a.name) && !/intel\.dmg$/i.test(a.name),
    );

    const armFilename = armAsset?.name || `Lino-Browser-${version}.dmg`;
    const intelFilename = intelAsset?.name || `Lino-Browser-${version}-intel.dmg`;

    const payload: ClientReleasePayload = {
      tag,
      version,
      publishedAt: json.published_at ? json.published_at.slice(0, 10) : '',
      releaseUrl: json.html_url || `https://github.com/the-lino/LinoBrowser/releases/tag/${tag}`,
      armDmgUrl:
        armAsset?.browser_download_url ||
        `https://github.com/the-lino/LinoBrowser/releases/download/${tag}/${armFilename}`,
      intelDmgUrl:
        intelAsset?.browser_download_url ||
        `https://github.com/the-lino/LinoBrowser/releases/download/${tag}/${intelFilename}`,
      armFilename,
      intelFilename,
    };

    applyReleaseToDom(payload);

    try {
      sessionStorage.setItem(CACHE_KEY, JSON.stringify({ ts: Date.now(), data: payload }));
    } catch {
      // Ignore storage quota errors
    }
  } catch {
    // Network unavailable; keep build-time release info
  }
}
