import { invoke } from "@tauri-apps/api/core";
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

export async function listOfflineTracks(): Promise<CachedTrackRecord[]> {
  if (!isTauriRuntime()) return [];
  return invoke<CachedTrackRecord[]>("cache_list");
}

export async function getOfflineCacheStats(): Promise<CacheStats> {
  if (!isTauriRuntime()) {
    return { count: 0, totalBytes: 0, cacheDir: "Browser preview (Tauri required)" };
  }
  return invoke<CacheStats>("cache_stats");
}

export async function downloadTrackOffline(
  track: Track,
  streamUrl: string,
  bearerToken?: string | null
): Promise<CachedTrackRecord> {
  if (!isTauriRuntime()) {
    throw new Error("Offline downloads require the Cadence Windows app");
  }
  return invoke<CachedTrackRecord>("cache_download", {
    track: {
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      durationSec: track.duration_sec,
      artworkUrl: track.artwork_url ?? null,
    },
    url: streamUrl,
    bearerToken: bearerToken ?? null,
  });
}

export async function removeOfflineTrack(trackId: string): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke<boolean>("cache_remove", { trackId });
}

export async function clearOfflineCache(): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke<void>("cache_clear");
}

export async function setCloseToTrayPreference(enabled: boolean): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke<void>("set_close_to_tray", { enabled });
}
