import { md5 } from "../api/md5";
import { scrubLegacyCoverUrl } from "../api/subsonicClient";
import { normalizeBaseUrl } from "../api/url";
import type { UserAccount } from "../types/cadence";

export const STORAGE_KEYS = {
  account: "cadence.desktop.account.v1",
  content: "cadence.desktop.content.v1",
  session: "cadence.desktop.playback.v1",
  settings: "cadence.desktop.settings.v1",
  outbox: "cadence.desktop.outbox.v1",
  device: "cadence.desktop.device.v1",
  update: "cadence.desktop.update.v1",
} as const;

/** One id per server and user, so each account keeps its own cache, queue and outbox. */
export function accountKey(account: Pick<UserAccount, "serverUrl" | "username" | "isDemo">): string {
  if (account.isDemo) return "demo";
  return md5(`${normalizeBaseUrl(account.serverUrl)}|${account.username.trim().toLowerCase()}`).slice(0, 16);
}

export function scopedKey(base: string, account: string): string {
  return `${base}.${account}`;
}

export function readJson<T>(key: string, fallback: T): T {
  try {
    const raw = localStorage.getItem(key);
    if (!raw) return fallback;
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}

/** False when the storage is full. What was saved before is still there then. */
export function writeJson(key: string, value: unknown): boolean {
  try {
    localStorage.setItem(key, JSON.stringify(value));
    return true;
  } catch {
    return false;
  }
}

export function removeKey(key: string): void {
  try {
    localStorage.removeItem(key);
  } catch {
    // Storage unavailable
  }
}

/** Moves data written by v0.5 (one shared slot) into the slot of the account that wrote it. */
export function adoptLegacyKey(base: string, account: string): void {
  const legacy = localStorage.getItem(base);
  if (legacy === null) return;
  const target = scopedKey(base, account);
  if (localStorage.getItem(target) === null) {
    try {
      localStorage.setItem(target, legacy);
    } catch {
      return;
    }
  }
  removeKey(base);
}

/** v0.5 saved artwork URLs that carried a sign-in token. Replaces them in place. */
export function scrubStoredCoverUrls(key: string): void {
  try {
    const raw = localStorage.getItem(key);
    if (!raw?.includes("/rest/getCoverArt.view")) return;
    const clean: unknown = JSON.parse(raw, (_name, value: unknown) =>
      typeof value === "string" ? scrubLegacyCoverUrl(value) : value
    );
    localStorage.setItem(key, JSON.stringify(clean));
  } catch {
    removeKey(key);
  }
}
