import type {
  AlbumDetail,
  ArtistProfile,
  ArtistSongList,
  DeleteTrackResult,
  FeedbackItem,
  FeedbackKind,
  HomeFeed,
  Likes,
  ListeningEvent,
  ListeningStats,
  LoginResponse,
  LyricsResponse,
  MixDetail,
  MixStyle,
  PlaylistChange,
  RadioBatch,
  RadioMode,
  Release,
  RemotePlaybackState,
  SaveTrackResult,
  SearchHomeResponse,
  SearchResponse,
  SearchSuggestResponse,
  ServerCapabilities,
  ServerFeature,
  StarTrackResult,
  StatsRange,
  Track,
  UserAccount,
} from "../types/cadence";
import { CadenceHttpError } from "./errors";
import { normalizeBaseUrl } from "./url";
import {
  parseCoverRef,
  probeSubsonicPing,
  subsonicCoverUrl,
  subsonicStreamUrl,
  type SubsonicProbeInfo,
} from "./subsonicClient";

export { CadenceHttpError, normalizeBaseUrl };

export type ServerProbeResult =
  | { kind: "companion"; capabilities: ServerCapabilities }
  | { kind: "navidrome"; info: SubsonicProbeInfo }
  | { kind: "unreachable" };

export type CompanionProbe =
  | { kind: "companion"; capabilities: ServerCapabilities }
  /** The server answered and it is not Cadence Companion. */
  | { kind: "not_companion" }
  /** No usable answer (timeout, network, 5xx): it may be a Companion that is down. */
  | { kind: "unknown" };

export function hasFeature(
  capabilities: ServerCapabilities | null | undefined,
  feature: ServerFeature
): boolean {
  return Boolean(capabilities?.features?.includes(feature));
}

async function requestJson<T>(
  baseUrl: string,
  path: string,
  options: {
    method?: "GET" | "POST" | "PUT" | "DELETE";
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
    let code: string | null = null;
    try {
      const payload = (await res.json()) as { detail?: unknown; code?: string };
      if (typeof payload?.detail === "string" && payload.detail) detail = payload.detail;
      if (typeof payload?.code === "string") code = payload.code;
    } catch {
      // The body was not JSON
    }
    throw new CadenceHttpError(res.status, detail, code);
  }
  return (await res.json()) as T;
}

function authed<T>(
  account: UserAccount,
  path: string,
  options: { method?: "GET" | "POST" | "PUT" | "DELETE"; body?: unknown; signal?: AbortSignal } = {}
): Promise<T> {
  return requestJson<T>(account.serverUrl, path, { ...options, bearerToken: account.bearerToken });
}

export async function probeCompanion(serverUrl: string, signal?: AbortSignal): Promise<CompanionProbe> {
  const normalized = normalizeBaseUrl(serverUrl);
  if (!normalized) return { kind: "unknown" };
  try {
    const timeoutSignal =
      !signal && typeof AbortSignal !== "undefined" && "timeout" in AbortSignal
        ? AbortSignal.timeout(6000)
        : signal;
    const res = await fetch(`${normalized}/api/v1/capabilities`, { signal: timeoutSignal });
    if (res.status >= 500 || res.status === 408 || res.status === 429) return { kind: "unknown" };
    if (!res.ok) return { kind: "not_companion" };
    let data: ServerCapabilities;
    try {
      data = (await res.json()) as ServerCapabilities;
    } catch {
      return { kind: "not_companion" };
    }
    if (!data || data.service !== "cadence" || typeof data.discovery_enabled !== "boolean") {
      return { kind: "not_companion" };
    }
    return { kind: "companion", capabilities: data };
  } catch {
    return { kind: "unknown" };
  }
}

export async function probeCapabilities(
  serverUrl: string,
  signal?: AbortSignal
): Promise<ServerCapabilities | null> {
  const probe = await probeCompanion(serverUrl, signal);
  return probe.kind === "companion" ? probe.capabilities : null;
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
  return authed<HomeFeed>(account, `/api/v1/home?${params.toString()}`);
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
  return authed<MixDetail>(account, `/api/v1/mixes/${encodeURIComponent(mixId)}?${params.toString()}`);
}

/** One event. Older servers get neither `event_id`, `occurred_at` nor `device`. */
export async function sendPlayEvent(
  account: UserAccount,
  event: ListeningEvent | Omit<ListeningEvent, "event_id" | "occurred_at" | "device">
): Promise<void> {
  await authed(account, "/api/v1/events/play", { method: "POST", body: event });
}

/** Requires the `events_batch` feature. At most 200 events, oldest first. */
export async function sendEventBatch(
  account: UserAccount,
  events: ListeningEvent[]
): Promise<{ recorded: number }> {
  return authed(account, "/api/v1/events/batch", { method: "POST", body: { events } });
}

export async function fetchSearchHome(
  account: UserAccount,
  localHour: number = new Date().getHours()
): Promise<SearchHomeResponse> {
  const params = new URLSearchParams({ local_hour: String(localHour) });
  return authed<SearchHomeResponse>(account, `/api/v1/search/home?${params.toString()}`);
}

export async function recordSearchHistory(
  account: UserAccount,
  options: { query: string; kind?: string; artworkUrl?: string | null; subtitle?: string | null }
): Promise<void> {
  if (account.isDemo || !account.bearerToken) return;
  try {
    await authed(account, "/api/v1/search/history", {
      method: "POST",
      body: {
        query: options.query.slice(0, 120),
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
    await authed(account, `/api/v1/search/history${suffix}`, { method: "DELETE" });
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
  return authed<RadioBatch>(account, "/api/v1/radio/start", {
    method: "POST",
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
  return authed<RadioBatch>(account, "/api/v1/radio/next", {
    method: "POST",
    body: { session_id: sessionId, mode: mode ?? null, count, replace },
  });
}

/** False when the request did not get through, so that it can be made again. */
export async function prefetchStreams(account: UserAccount, trackIds: string[]): Promise<boolean> {
  if (!trackIds.length || !account.bearerToken) return true;
  try {
    await authed(account, "/api/v1/stream/prefetch", {
      method: "POST",
      body: { track_ids: trackIds.slice(0, 10) },
    });
    return true;
  } catch {
    return false;
  }
}

export async function searchSuggest(
  account: UserAccount,
  query: string,
  signal?: AbortSignal
): Promise<SearchSuggestResponse> {
  const params = new URLSearchParams({ q: query });
  return authed<SearchSuggestResponse>(account, `/api/v1/search/suggest?${params.toString()}`, { signal });
}

/** Full search. The server records the query in search history, so only call it on purpose. */
export async function searchCatalog(
  account: UserAccount,
  query: string,
  signal?: AbortSignal
): Promise<SearchResponse> {
  const params = new URLSearchParams({ q: query });
  return authed<SearchResponse>(account, `/api/v1/search?${params.toString()}`, { signal });
}

export async function fetchLyrics(
  account: UserAccount,
  track: Track,
  signal?: AbortSignal
): Promise<LyricsResponse> {
  const params = new URLSearchParams({
    title: track.title,
    artist: track.artist,
    duration_sec: String(Math.round(track.duration_sec)),
  });
  if (track.navidrome_id) {
    params.set("track_id", track.navidrome_id);
  } else if (track.in_library) {
    params.set("track_id", track.id);
  }
  return authed<LyricsResponse>(account, `/api/v1/lyrics?${params.toString()}`, { signal });
}

export async function saveTrack(
  account: UserAccount,
  trackId: string,
  star: boolean = false
): Promise<SaveTrackResult> {
  return authed<SaveTrackResult>(account, "/api/v1/library/save", {
    method: "POST",
    body: { track_id: trackId, star },
  });
}

export async function starTrack(
  account: UserAccount,
  trackId: string,
  starred: boolean,
  autoSave: boolean
): Promise<StarTrackResult> {
  return authed<StarTrackResult>(account, "/api/v1/library/star", {
    method: "POST",
    body: { track_id: trackId, starred, auto_save: autoSave },
  });
}

/* Feature `likes` */

export async function fetchLikes(account: UserAccount): Promise<Likes> {
  const data = await authed<Partial<Likes>>(account, "/api/v1/library/likes");
  return { songs: data.songs ?? [], albums: data.albums ?? [] };
}

/** Takes a library album id or `ext:deezer-album:<id>`. */
export async function starAlbum(account: UserAccount, albumId: string, starred: boolean): Promise<void> {
  await authed(account, "/api/v1/library/star-album", {
    method: "POST",
    body: { album_id: albumId, starred },
  });
}

export async function deleteTrack(account: UserAccount, trackId: string): Promise<DeleteTrackResult> {
  return authed<DeleteTrackResult>(account, `/api/v1/library/tracks/${encodeURIComponent(trackId)}`, {
    method: "DELETE",
  });
}

/* Feature `releases` */

export async function fetchReleases(account: UserAccount, days = 120): Promise<Release[]> {
  const data = await authed<{ releases: Release[] }>(account, `/api/v1/releases?days=${days}`);
  return data.releases ?? [];
}

/** Takes a library album id or `ext:deezer-album:<id>`. */
export async function fetchAlbumDetail(account: UserAccount, albumId: string): Promise<AlbumDetail> {
  return authed<AlbumDetail>(account, `/api/v1/albums/${encodeURIComponent(albumId)}`);
}

/* Feature `artist_pages` */

export async function fetchArtistProfile(
  account: UserAccount,
  name: string,
  signal?: AbortSignal
): Promise<ArtistProfile> {
  return authed<ArtistProfile>(account, `/api/v1/artists/profile?name=${encodeURIComponent(name)}`, {
    signal,
  });
}

/* Feature `artist_songs` */

export async function fetchArtistSongs(account: UserAccount, name: string): Promise<ArtistSongList> {
  return authed<ArtistSongList>(account, `/api/v1/artists/songs?name=${encodeURIComponent(name)}`);
}

/* Feature `feedback` */

type FeedbackList = { items: FeedbackItem[] };

export async function fetchFeedback(account: UserAccount): Promise<FeedbackItem[]> {
  return (await authed<FeedbackList>(account, "/api/v1/feedback")).items ?? [];
}

export async function addFeedback(
  account: UserAccount,
  target: { kind: "track"; track: Track } | { kind: "artist"; artist: string }
): Promise<FeedbackItem[]> {
  return (await authed<FeedbackList>(account, "/api/v1/feedback", { method: "POST", body: target })).items ?? [];
}

/** Undo a "don't play this again". */
export async function removeFeedback(
  account: UserAccount,
  kind: FeedbackKind,
  key: string
): Promise<FeedbackItem[]> {
  const path = `/api/v1/feedback/${encodeURIComponent(kind)}?key=${encodeURIComponent(key)}`;
  return (await authed<FeedbackList>(account, path, { method: "DELETE" })).items ?? [];
}

/* Feature `playlists` */

/** The server takes this many songs in one request. */
const PLAYLIST_BATCH = 500;

export async function createServerPlaylist(
  account: UserAccount,
  name: string,
  trackIds: string[]
): Promise<PlaylistChange> {
  const created = await authed<PlaylistChange>(account, "/api/v1/playlists", {
    method: "POST",
    body: { name, track_ids: trackIds.slice(0, PLAYLIST_BATCH) },
  });
  const rest = trackIds.slice(PLAYLIST_BATCH);
  if (!rest.length) return created;
  return addChanges(created, await addToServerPlaylist(account, created.playlist_id, rest));
}

export async function addToServerPlaylist(
  account: UserAccount,
  playlistId: string,
  trackIds: string[]
): Promise<PlaylistChange> {
  const path = `/api/v1/playlists/${encodeURIComponent(playlistId)}/tracks`;
  let change: PlaylistChange | null = null;
  for (let start = 0; start < trackIds.length; start += PLAYLIST_BATCH) {
    const next = await authed<PlaylistChange>(account, path, {
      method: "POST",
      body: { track_ids: trackIds.slice(start, start + PLAYLIST_BATCH) },
    });
    change = change ? addChanges(change, next) : next;
  }
  return change ?? { playlist_id: playlistId, added: 0, already_there: 0, failed: [] };
}

function addChanges(a: PlaylistChange, b: PlaylistChange): PlaylistChange {
  return {
    playlist_id: a.playlist_id,
    added: a.added + b.added,
    already_there: a.already_there + b.already_there,
    failed: [...a.failed, ...b.failed],
  };
}

/* Feature `stats` */

export async function fetchStats(account: UserAccount, range: StatsRange = "week"): Promise<ListeningStats> {
  return authed<ListeningStats>(account, `/api/v1/stats?range=${range}`);
}

/* Feature `playback_state` */

export async function fetchPlaybackState(account: UserAccount): Promise<RemotePlaybackState | null> {
  const data = await authed<{ state: RemotePlaybackState | null }>(account, "/api/v1/playback/state");
  return data.state ?? null;
}

export async function savePlaybackState(account: UserAccount, state: RemotePlaybackState): Promise<void> {
  await authed(account, "/api/v1/playback/state", { method: "PUT", body: state });
}

/** Turns a stored artwork reference into a URL that carries the current sign-in. */
export function resolveArtworkUrl(account: UserAccount | null, raw?: string | null): string | null {
  if (!raw || !account) return null;
  const cover = parseCoverRef(raw);
  if (cover && !account.bearerToken) {
    return account.password ? subsonicCoverUrl(account, cover.id, cover.size) : null;
  }
  const value = cover ? `/api/v1/artwork/${encodeURIComponent(cover.id)}?size=${cover.size}` : raw;
  if (value.startsWith("http://") || value.startsWith("https://") || value.startsWith("data:")) {
    return value;
  }
  const base = normalizeBaseUrl(account.serverUrl);
  const path = value.startsWith("/") ? value : `/${value}`;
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
