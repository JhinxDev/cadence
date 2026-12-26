import { Channel, invoke } from "@tauri-apps/api/core";
import type { CacheStats, CachedTrackRecord, Track } from "../types/cadence";

declare global {
  interface Window {
    __TAURI_INTERNALS__?: unknown;
  }
}

export function isTauriRuntime(): boolean {
  return typeof window !== "undefined" && Boolean(window.__TAURI_INTERNALS__);
}

export function offlineStreamUrl(trackId: string): string {
  return `http://cadence-cache.localhost/${encodeURIComponent(trackId)}`;
}

export interface DownloadProgress {
  received: number;
  total: number | null;
}

export interface DownloadOptions {
  bearerToken?: string | null;
  /** Account that owns the file; other accounts do not see it. */
  owner: string;
  /** Only automatic downloads may be removed to stay under the size limit. */
  automatic: boolean;
  onProgress?: (progress: DownloadProgress) => void;
}

export interface DownloadBackend {
  list(owner: string): Promise<CachedTrackRecord[]>;
  stats(owner: string): Promise<CacheStats>;
  download(track: Track, url: string, options: DownloadOptions): Promise<CachedTrackRecord>;
  cancel(trackId: string): Promise<void>;
  /** Takes the song off this account's list; the file goes when no account wants it. */
  remove(owner: string, trackId: string): Promise<void>;
  clear(owner: string): Promise<void>;
  /** 0 bytes means no limit. */
  setLimit(bytes: number): Promise<void>;
  /** Marks a file as just played, which protects it from eviction for longest. */
  touch(trackId: string): Promise<void>;
}

export const tauriDownloadBackend: DownloadBackend = {
  async list(owner) {
    if (!isTauriRuntime()) return [];
    return invoke<CachedTrackRecord[]>("cache_list", { owner });
  },
  async stats(owner) {
    if (!isTauriRuntime()) {
      return { count: 0, totalBytes: 0, cacheDir: "Browser preview (Tauri required)" };
    }
    return invoke<CacheStats>("cache_stats", { owner });
  },
  async download(track, url, options) {
    if (!isTauriRuntime()) {
      throw new Error("Offline downloads require the Cadence Windows app");
    }
    const onProgress = new Channel<DownloadProgress>();
    onProgress.onmessage = (progress) => options.onProgress?.(progress);
    return invoke<CachedTrackRecord>("cache_download", {
      track: {
        id: track.id,
        title: track.title,
        artist: track.artist,
        album: track.album,
        durationSec: Math.round(track.duration_sec),
        artworkUrl: track.artwork_url ?? null,
        gainDb: track.gain_db ?? null,
        owner: options.owner,
        automatic: options.automatic,
      },
      url,
      bearerToken: options.bearerToken ?? null,
      onProgress,
    });
  },
  async cancel(trackId) {
    if (isTauriRuntime()) await invoke<void>("cache_cancel", { trackId });
  },
  async remove(owner, trackId) {
    if (isTauriRuntime()) await invoke<boolean>("cache_remove", { owner, trackId });
  },
  async clear(owner) {
    if (isTauriRuntime()) await invoke<void>("cache_clear", { owner });
  },
  async setLimit(bytes) {
    if (isTauriRuntime()) await invoke<void>("cache_set_limit", { bytes });
  },
  async touch(trackId) {
    if (isTauriRuntime()) await invoke<void>("cache_touch", { trackId });
  },
};

export async function setCloseToTrayPreference(enabled: boolean): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke<void>("set_close_to_tray", { enabled });
}
