import type {
  DeleteTrackResult,
  HomeFeed,
  ListeningPulse,
  LoginResponse,
  LyricsResponse,
  MixDetail,
  MixStyle,
  PlaybackEventKind,
  RadioBatch,
  RadioMode,
  SaveTrackResult,
  SearchHomeResponse,
  SearchResponse,
  SearchSuggestResponse,
  ServerCapabilities,
  StarTrackResult,
  Track,
  UserAccount,
} from "../types/cadence";
import { probeSubsonicPing, subsonicStreamUrl, type SubsonicProbeInfo } from "./subsonicClient";

export type ServerProbeResult =
  | { kind: "companion"; capabilities: ServerCapabilities }
  | { kind: "navidrome"; info: SubsonicProbeInfo }
  | { kind: "unreachable" };

export class CadenceHttpError extends Error {
  readonly status: number;

  constructor(status: number, message: string) {
    super(message);
    this.name = "CadenceHttpError";
    this.status = status;
  }
}

const LOCAL_HOST_RE =
  /^(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|10\.\d+\.\d+\.\d+|192\.168\.\d+\.\d+|172\.(1[6-9]|2\d|3[01])\.\d+\.\d+|[^/:]+\.local)(:\d+)?(\/|$)/i;

export function normalizeBaseUrl(raw: string): string {
  let trimmed = raw.trim();
  if (!trimmed) return "";
  if (!/^https?:\/\//i.test(trimmed)) {
    const scheme = LOCAL_HOST_RE.test(trimmed) ? "http://" : "https://";
    trimmed = `${scheme}${trimmed}`;
  }
  return trimmed.replace(/\/+$/, "");
}

async function requestJson<T>(
  baseUrl: string,
  path: string,
  options: {
    method?: "GET" | "POST" | "DELETE";
    bearerToken?: string | null;
    body?: unknown;
    signal?: AbortSignal;
  } = {}
): Promise<T> {
  const headers: Record<string, string> = {};
  if (options.bearerToken) {
    headers["Authorization"] = `Bearer ${options.bearerToken}`;
  }
  if (options.body !== undefined) {
    headers["Content-Type"] = "application/json";
  }

  const res = await fetch(`${normalizeBaseUrl(baseUrl)}${path}`, {
    method: options.method ?? "GET",
    headers,
    body: options.body !== undefined ? JSON.stringify(options.body) : undefined,
    signal: options.signal,
  });

  if (!res.ok) {
    let detail = `HTTP ${res.status}`;
    try {
      const payload = (await res.json()) as { detail?: string };
      if (payload?.detail) detail = payload.detail;
    } catch {
      // Ignore JSON parse fallback errors
    }
    throw new CadenceHttpError(res.status, detail);
  }
  return (await res.json()) as T;
}

export async function probeCapabilities(
  serverUrl: string,
  signal?: AbortSignal
): Promise<ServerCapabilities | null> {
  const normalized = normalizeBaseUrl(serverUrl);
  if (!normalized) return null;
  try {
    const timeoutSignal =
      !signal && typeof AbortSignal !== "undefined" && "timeout" in AbortSignal
        ? AbortSignal.timeout(6000)
        : signal;
    const data = await requestJson<ServerCapabilities>(normalized, "/api/v1/capabilities", {
      signal: timeoutSignal,
    });
    if (
      !data ||
      data.service !== "cadence" ||
      typeof data.discovery_enabled !== "boolean"
    ) {
      return null;
    }
    return data;
  } catch {
    return null;
  }
}

export async function probeServerMode(
  serverUrl: string,
  signal?: AbortSignal
): Promise<ServerProbeResult> {
  const caps = await probeCapabilities(serverUrl, signal);
  if (caps) {
    return { kind: "companion", capabilities: caps };
  }
  if (signal?.aborted) {
    return { kind: "unreachable" };
  }
  const subInfo = await probeSubsonicPing(serverUrl, signal);
  if (subInfo) {
    return { kind: "navidrome", info: subInfo };
  }
  return { kind: "unreachable" };
}

export async function login(
  serverUrl: string,
  username: string,
  password: string
): Promise<LoginResponse> {
  return requestJson<LoginResponse>(serverUrl, "/api/v1/auth/login", {
    method: "POST",
    body: { username, password },
  });
}

export async function fetchHome(
  account: UserAccount,
  mood: string = "All",
  refresh: boolean = false,
  localHour: number = new Date().getHours()
): Promise<HomeFeed> {
  const params = new URLSearchParams({ mood, local_hour: String(localHour) });
  if (refresh) params.set("refresh", "true");
  return requestJson<HomeFeed>(account.serverUrl, `/api/v1/home?${params.toString()}`, {
    bearerToken: account.bearerToken,
  });
}

export async function fetchMix(
  account: UserAccount,
  mixId: string,
  mood: string = "All",
  refresh: boolean = false,
  localHour: number = new Date().getHours(),
  options?: { mode?: RadioMode; style?: MixStyle }
): Promise<MixDetail> {
  const params = new URLSearchParams({
    mood,
    style: options?.style ?? "natural",
    local_hour: String(localHour),
  });
  if (options?.mode) params.set("mode", options.mode);
  if (refresh) params.set("refresh", "true");
  return requestJson<MixDetail>(
    account.serverUrl,
    `/api/v1/mixes/${encodeURIComponent(mixId)}?${params.toString()}`,
    { bearerToken: account.bearerToken }
  );
}

export async function recordPlaybackEvent(
  account: UserAccount,
  options: {
    track: Track;
    eventType: PlaybackEventKind;
    listenedSec?: number;
    durationSec?: number;
    localHour?: number;
    mood?: string | null;
  }
): Promise<void> {
  if (account.isDemo || !account.bearerToken) return;
  try {
    await requestJson(account.serverUrl, "/api/v1/events/play", {
      method: "POST",
      bearerToken: account.bearerToken,
      body: {
        track: options.track,
        event_type: options.eventType,
        listened_sec: Math.max(0, options.listenedSec ?? 0),
        duration_sec: Math.max(0, options.durationSec ?? options.track.duration_sec ?? 0),
        local_hour: options.localHour ?? new Date().getHours(),
        mood: options.mood ?? null,
      },
    });
  } catch {
    // Best-effort live telemetry
  }
}

export async function fetchInsights(
  account: UserAccount,
  localHour: number = new Date().getHours()
): Promise<ListeningPulse> {
  const params = new URLSearchParams({ local_hour: String(localHour) });
  return requestJson<ListeningPulse>(account.serverUrl, `/api/v1/insights?${params.toString()}`, {
    bearerToken: account.bearerToken,
  });
}

export async function fetchSearchHome(
  account: UserAccount,
  localHour: number = new Date().getHours()
): Promise<SearchHomeResponse> {
  const params = new URLSearchParams({ local_hour: String(localHour) });
  return requestJson<SearchHomeResponse>(
    account.serverUrl,
    `/api/v1/search/home?${params.toString()}`,
    { bearerToken: account.bearerToken }
  );
}

export async function recordSearchHistory(
  account: UserAccount,
  options: { query: string; kind?: string; artworkUrl?: string | null; subtitle?: string | null }
): Promise<void> {
  if (account.isDemo || !account.bearerToken) return;
  try {
    await requestJson(account.serverUrl, "/api/v1/search/history", {
      method: "POST",
      bearerToken: account.bearerToken,
      body: {
        query: options.query,
        kind: options.kind ?? "recent",
        artwork_url: options.artworkUrl ?? null,
        subtitle: options.subtitle ?? null,
      },
    });
  } catch {
    // Best-effort history sync
  }
}

export async function clearSearchHistory(account: UserAccount, query?: string): Promise<void> {
  if (account.isDemo || !account.bearerToken) return;
  try {
    const suffix = query ? `?q=${encodeURIComponent(query)}` : "";
    await requestJson(account.serverUrl, `/api/v1/search/history${suffix}`, {
      method: "DELETE",
      bearerToken: account.bearerToken,
    });
  } catch {
    // Best-effort history delete
  }
}

export async function startRadio(
  account: UserAccount,
  options: {
    seedTrack?: Track | null;
    seedArtist?: string | null;
    mood?: string | null;
    mode?: RadioMode;
    count?: number;
  }
): Promise<RadioBatch> {
  return requestJson<RadioBatch>(account.serverUrl, "/api/v1/radio/start", {
    method: "POST",
    bearerToken: account.bearerToken,
    body: {
      seed_track: options.seedTrack ?? null,
      seed_artist: options.seedArtist ?? null,
      mood: options.mood ?? null,
      mode: options.mode ?? "balanced",
      count: options.count ?? 22,
    },
  });
}

export async function nextRadio(
  account: UserAccount,
  sessionId: string,
  mode?: RadioMode,
  replace: boolean = false,
  count: number = 15
): Promise<RadioBatch> {
  return requestJson<RadioBatch>(account.serverUrl, "/api/v1/radio/next", {
    method: "POST",
    bearerToken: account.bearerToken,
    body: {
      session_id: sessionId,
      mode: mode ?? null,
      count,
      replace,
    },
  });
}

export async function prefetchStreams(account: UserAccount, trackIds: string[]): Promise<void> {
  if (!trackIds.length || !account.bearerToken) return;
  try {
    await requestJson(account.serverUrl, "/api/v1/stream/prefetch", {
      method: "POST",
      bearerToken: account.bearerToken,
      body: { track_ids: trackIds.slice(0, 10) },
    });
  } catch {
    // Best-effort warmup
  }
}

export async function searchSuggest(
  account: UserAccount,
  query: string
): Promise<SearchSuggestResponse> {
  const params = new URLSearchParams({ q: query });
  return requestJson<SearchSuggestResponse>(
    account.serverUrl,
    `/api/v1/search/suggest?${params.toString()}`,
    { bearerToken: account.bearerToken }
  );
}

export async function searchCatalog(
  account: UserAccount,
  query: string
): Promise<SearchResponse> {
  const params = new URLSearchParams({ q: query });
  return requestJson<SearchResponse>(account.serverUrl, `/api/v1/search?${params.toString()}`, {
    bearerToken: account.bearerToken,
  });
}

export async function fetchLyrics(account: UserAccount, track: Track): Promise<LyricsResponse> {
  const params = new URLSearchParams({
    title: track.title,
    artist: track.artist,
    duration_sec: String(track.duration_sec),
  });
  if (track.navidrome_id) {
    params.set("track_id", track.navidrome_id);
  } else if (track.in_library) {
    params.set("track_id", track.id);
  }
  return requestJson<LyricsResponse>(account.serverUrl, `/api/v1/lyrics?${params.toString()}`, {
    bearerToken: account.bearerToken,
  });
}

export async function saveTrack(
  account: UserAccount,
  trackId: string,
  star: boolean = false
): Promise<SaveTrackResult> {
  return requestJson<SaveTrackResult>(account.serverUrl, "/api/v1/library/save", {
    method: "POST",
    bearerToken: account.bearerToken,
    body: { track_id: trackId, star },
  });
}

export async function starTrack(
  account: UserAccount,
  trackId: string,
  starred: boolean,
  autoSave: boolean
): Promise<StarTrackResult> {
  return requestJson<StarTrackResult>(account.serverUrl, "/api/v1/library/star", {
    method: "POST",
    bearerToken: account.bearerToken,
    body: { track_id: trackId, starred, auto_save: autoSave },
  });
}

export async function deleteTrack(
  account: UserAccount,
  trackId: string
): Promise<DeleteTrackResult> {
  return requestJson<DeleteTrackResult>(
    account.serverUrl,
    `/api/v1/library/tracks/${encodeURIComponent(trackId)}`,
    {
      method: "DELETE",
      bearerToken: account.bearerToken,
    }
  );
}

export function resolveArtworkUrl(
  account: UserAccount | null,
  raw?: string | null
): string | null {
  if (!raw || !account) return null;
  if (raw.startsWith("http://") || raw.startsWith("https://")) {
    return raw;
  }
  const base = normalizeBaseUrl(account.serverUrl);
  const path = raw.startsWith("/") ? raw : `/${raw}`;
  const full = `${base}${path}`;
  if (account.bearerToken && path.startsWith("/api/v1/artwork/") && !full.includes("token=")) {
    const sep = full.includes("?") ? "&" : "?";
    return `${full}${sep}token=${encodeURIComponent(account.bearerToken)}`;
  }
  return full;
}

export function resolveStreamUrl(account: UserAccount | null, track: Track): string | null {
  if (!account) return track.preview_url ?? null;
  if (account.bearerToken) {
    const params = new URLSearchParams({ token: account.bearerToken });
    return `${normalizeBaseUrl(account.serverUrl)}/api/v1/stream/${encodeURIComponent(track.id)}?${params.toString()}`;
  }
  if (track.in_library) {
    return subsonicStreamUrl(account, track.id);
  }
  return track.preview_url ?? null;
}
