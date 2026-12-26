import { openUrl } from "@tauri-apps/plugin-opener";
import { readJson, STORAGE_KEYS, writeJson } from "../lib/storage";
import { isTauriRuntime } from "./offlineCache";

/*
 * Looks at the public GitHub releases at most once a day and only reports that a newer version
 * exists. Nothing is downloaded or installed.
 */
const LATEST_RELEASE_API = "https://api.github.com/repos/JhinxDev/cadence/releases/latest";
const RELEASE_PAGE_PREFIX = "https://github.com/JhinxDev/cadence/";
const DAY_MS = 24 * 60 * 60 * 1000;

export interface UpdateNotice {
  version: string;
  url: string;
}

interface StoredCheck {
  checkedAt: number;
  latest: UpdateNotice | null;
}

function parts(version: string): number[] {
  return version.replace(/^v/i, "").split(/[.+-]/).slice(0, 3).map((part) => Number(part) || 0);
}

export function isNewerVersion(candidate: string, current: string): boolean {
  const [a, b] = [parts(candidate), parts(current)];
  for (let i = 0; i < 3; i++) {
    if ((a[i] ?? 0) !== (b[i] ?? 0)) return (a[i] ?? 0) > (b[i] ?? 0);
  }
  return false;
}

export async function checkForUpdate(
  currentVersion: string,
  options: { now?: number; fetchImpl?: typeof fetch } = {}
): Promise<UpdateNotice | null> {
  const now = options.now ?? Date.now();
  const stored = readJson<StoredCheck | null>(STORAGE_KEYS.update, null);
  const newer = (notice: UpdateNotice | null) =>
    notice && isNewerVersion(notice.version, currentVersion) ? notice : null;
  if (stored && now - stored.checkedAt >= 0 && now - stored.checkedAt < DAY_MS) {
    return newer(stored.latest);
  }

  let latest = stored?.latest ?? null;
  // Recorded before the request, so a failing check is not repeated all day.
  writeJson(STORAGE_KEYS.update, { checkedAt: now, latest });
  try {
    const res = await (options.fetchImpl ?? fetch)(LATEST_RELEASE_API, {
      headers: { Accept: "application/vnd.github+json" },
    });
    if (res.ok) {
      const body = (await res.json()) as { tag_name?: string; html_url?: string };
      if (body.tag_name && body.html_url?.startsWith(RELEASE_PAGE_PREFIX)) {
        latest = { version: body.tag_name.replace(/^v/i, ""), url: body.html_url };
        writeJson(STORAGE_KEYS.update, { checkedAt: now, latest });
      }
    }
  } catch {
    // Offline or rate limited: try again tomorrow
  }
  return newer(latest);
}

export async function openReleasePage(url: string): Promise<void> {
  if (!url.startsWith(RELEASE_PAGE_PREFIX)) return;
  if (isTauriRuntime()) await openUrl(url);
  else window.open(url, "_blank", "noopener,noreferrer");
}
