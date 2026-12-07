import type {
  AlbumCard,
  ArtistCard,
  LyricsLine,
  LyricsResponse,
  PlaylistSummary,
  SearchResponse,
  Track,
  UserAccount,
} from "../types/cadence";
import { md5 } from "./md5";

const LOCAL_HOST_RE =
  /^(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|10\.\d+\.\d+\.\d+|192\.168\.\d+\.\d+|172\.(1[6-9]|2\d|3[01])\.\d+\.\d+|[^/:]+\.local)(:\d+)?(\/|$)/i;

function normalizeSubsonicUrl(raw: string): string {
  let trimmed = raw.trim();
  if (!trimmed) return "";
  if (!/^https?:\/\//i.test(trimmed)) {
    const scheme = LOCAL_HOST_RE.test(trimmed) ? "http://" : "https://";
    trimmed = `${scheme}${trimmed}`;
  }
  return trimmed.replace(/\/+$/, "");
}

function baseUrl(account: UserAccount): string {
  return normalizeSubsonicUrl(account.serverUrl);
}

function deterministicSalt(account: UserAccount): string {
  const digest = md5(`${account.username}:${account.serverUrl}`);
  return `cad${digest.slice(0, 8)}`;
}

function authParams(account: UserAccount, deterministic = false): URLSearchParams {
  const salt = deterministic
    ? deterministicSalt(account)
    : `cd${Math.floor(Math.random() * 1_000_000)}`;
  const token = md5(`${account.password}${salt}`);
  return new URLSearchParams({
    u: account.username,
    t: token,
    s: salt,
    v: "1.16.1",
    c: "CadenceDesktop",
    f: "json",
  });
}

function buildRestUrl(
  account: UserAccount,
  endpoint: string,
  extra: Record<string, string> = {},
  deterministic = false
): string {
  const params = authParams(account, deterministic);
  for (const [k, v] of Object.entries(extra)) {
    params.set(k, v);
  }
  return `${baseUrl(account)}/rest/${endpoint}?${params.toString()}`;
}

export function coverArtworkUrl(
  account: UserAccount,
  coverId?: string | null,
  size = 500
): string | null {
  if (!coverId) return null;
  if (account.bearerToken) {
    return `/api/v1/artwork/${encodeURIComponent(coverId)}?size=${size}`;
  }
  return buildRestUrl(account, "getCoverArt.view", { id: coverId, size: String(size) }, true);
}

export function subsonicStreamUrl(account: UserAccount, songId: string): string {
  return buildRestUrl(account, "stream.view", { id: songId }, false);
}

async function callSubsonic<T>(
  account: UserAccount,
  endpoint: string,
  extra: Record<string, string> = {}
): Promise<T> {
  const res = await fetch(buildRestUrl(account, endpoint, extra));
  if (!res.ok) {
    throw new Error(`OpenSubsonic HTTP ${res.status}`);
  }
  const payload = (await res.json()) as {
    "subsonic-response": T & { status: string; error?: { message?: string } };
  };
  const root = payload["subsonic-response"];
  if (!root || root.status !== "ok") {
    throw new Error(root?.error?.message || "Subsonic request failed");
  }
  return root;
}

interface RawSong {
  id: string;
  title?: string;
  artist?: string;
  album?: string;
  duration?: number;
  coverArt?: string;
  starred?: string;
  year?: number;
  genre?: string;
  bpm?: number;
}

function parseSong(raw: RawSong, account: UserAccount): Track {
  return {
    id: raw.id,
    title: raw.title ?? "Untitled",
    artist: raw.artist ?? "Unknown Artist",
    album: raw.album ?? "",
    duration_sec: raw.duration ?? 0,
    artwork_url: coverArtworkUrl(account, raw.coverArt),
    source: "library",
    in_library: true,
    is_preview: false,
    is_starred: Boolean(raw.starred),
    navidrome_id: raw.id,
    year: raw.year ?? null,
    genre: raw.genre ?? null,
    bpm: raw.bpm ?? null,
  };
}

export interface SubsonicProbeInfo {
  serverType?: string;
  version?: string;
  openSubsonic: boolean;
}

export async function probeSubsonicPing(
  rawUrl: string,
  signal?: AbortSignal
): Promise<SubsonicProbeInfo | null> {
  const normalized = normalizeSubsonicUrl(rawUrl);
  if (!normalized) return null;
  try {
    const timeoutSignal =
      !signal && typeof AbortSignal !== "undefined" && "timeout" in AbortSignal
        ? AbortSignal.timeout(6000)
        : signal;
    const params = new URLSearchParams({
      v: "1.16.1",
      c: "CadenceDesktop",
      f: "json",
    });
    const res = await fetch(`${normalized}/rest/ping.view?${params.toString()}`, {
      signal: timeoutSignal,
    });
    if (!res.ok) return null;
    const payload = (await res.json()) as {
      "subsonic-response"?: {
        status?: string;
        version?: string;
        type?: string;
        openSubsonic?: boolean;
      };
    };
    const root = payload?.["subsonic-response"];
    if (!root || typeof root !== "object") return null;
    return {
      serverType: root.type,
      version: root.version,
      openSubsonic: Boolean(root.openSubsonic),
    };
  } catch {
    return null;
  }
}

export async function pingSubsonic(account: UserAccount): Promise<boolean> {
  await callSubsonic(account, "ping.view");
  return true;
}

export async function fetchPlaylists(account: UserAccount): Promise<PlaylistSummary[]> {
  const data = await callSubsonic<{
    playlists?: { playlist?: Array<{ id: string; name: string; songCount?: number; duration?: number; coverArt?: string }> };
  }>(account, "getPlaylists.view");
  const rows = data.playlists?.playlist ?? [];
  return rows.map((p) => ({
    id: p.id,
    name: p.name,
    songCount: p.songCount ?? 0,
    durationSec: p.duration ?? 0,
    artworkUrl: coverArtworkUrl(account, p.coverArt),
  }));
}

export async function fetchPlaylistTracks(
  account: UserAccount,
  playlistId: string
): Promise<Track[]> {
  const data = await callSubsonic<{ playlist?: { entry?: RawSong[] } }>(
    account,
    "getPlaylist.view",
    { id: playlistId }
  );
  return (data.playlist?.entry ?? []).map((s) => parseSong(s, account));
}

export async function removeFromPlaylist(
  account: UserAccount,
  playlistId: string,
  songIndex: number
): Promise<void> {
  await callSubsonic(account, "updatePlaylist.view", {
    playlistId,
    songIndexToRemove: String(songIndex),
  });
}

export async function fetchAlbums(
  account: UserAccount,
  type: "recent" | "frequent" | "newest" | "alphabeticalByName" = "newest",
  size = 40
): Promise<AlbumCard[]> {
  const data = await callSubsonic<{
    albumList2?: {
      album?: Array<{
        id: string;
        name?: string;
        title?: string;
        artist?: string;
        year?: number;
        songCount?: number;
        coverArt?: string;
      }>;
    };
  }>(account, "getAlbumList2.view", { type, size: String(size) });
  return (data.albumList2?.album ?? []).map((a) => ({
    id: a.id,
    title: a.name ?? a.title ?? "Album",
    artist: a.artist ?? "Artist",
    year: a.year ?? null,
    song_count: a.songCount ?? 0,
    artwork_url: coverArtworkUrl(account, a.coverArt),
  }));
}

export async function fetchAlbumTracks(account: UserAccount, albumId: string): Promise<Track[]> {
  const data = await callSubsonic<{ album?: { song?: RawSong[] } }>(account, "getAlbum.view", {
    id: albumId,
  });
  return (data.album?.song ?? []).map((s) => parseSong(s, account));
}

export async function fetchArtists(account: UserAccount): Promise<ArtistCard[]> {
  const data = await callSubsonic<{
    artists?: {
      index?: Array<{ artist?: Array<{ id: string; name: string; coverArt?: string; artistImageUrl?: string }> }>;
    };
  }>(account, "getArtists.view");
  const out: ArtistCard[] = [];
  for (const idx of data.artists?.index ?? []) {
    for (const a of idx.artist ?? []) {
      out.push({
        id: a.id,
        name: a.name,
        reason: "In your Navidrome library",
        artwork_url: coverArtworkUrl(account, a.coverArt) ?? a.artistImageUrl ?? null,
        in_library: true,
      });
    }
  }
  return out;
}

export async function fetchStarredTracks(account: UserAccount): Promise<Track[]> {
  const data = await callSubsonic<{ starred2?: { song?: RawSong[] } }>(account, "getStarred2.view");
  return (data.starred2?.song ?? []).map((s) => parseSong(s, account));
}

export async function fetchRandomSongs(
  account: UserAccount,
  size = 20,
  genre?: string
): Promise<Track[]> {
  const params: Record<string, string> = { size: String(size) };
  if (genre) params.genre = genre;
  const data = await callSubsonic<{ randomSongs?: { song?: RawSong[] } }>(
    account,
    "getRandomSongs.view",
    params
  );
  return (data.randomSongs?.song ?? []).map((s) => parseSong(s, account));
}

export async function fetchSimilarSongs(
  account: UserAccount,
  songId: string,
  count = 20
): Promise<Track[]> {
  try {
    const data = await callSubsonic<{ similarSongs2?: { song?: RawSong[] } }>(
      account,
      "getSimilarSongs2.view",
      { id: songId, count: String(count) }
    );
    return (data.similarSongs2?.song ?? []).map((s) => parseSong(s, account));
  } catch {
    return [];
  }
}

export async function starTrackSubsonic(
  account: UserAccount,
  trackId: string,
  starred: boolean
): Promise<void> {
  await callSubsonic(account, starred ? "star.view" : "unstar.view", { id: trackId });
}

export async function searchSubsonic(
  account: UserAccount,
  query: string
): Promise<SearchResponse> {
  const data = await callSubsonic<{
    searchResult3?: {
      song?: RawSong[];
      album?: Array<{
        id: string;
        name?: string;
        title?: string;
        artist?: string;
        year?: number;
        songCount?: number;
        coverArt?: string;
      }>;
      artist?: Array<{
        id: string;
        name: string;
        coverArt?: string;
        artistImageUrl?: string;
      }>;
    };
  }>(account, "search3.view", {
    query,
    songCount: "25",
    albumCount: "16",
    artistCount: "16",
  });
  const res = data.searchResult3;
  return {
    query,
    library_tracks: (res?.song ?? []).map((s) => parseSong(s, account)),
    discovery_tracks: [],
    library_albums: (res?.album ?? []).map((a) => ({
      id: a.id,
      title: a.name ?? a.title ?? "Album",
      artist: a.artist ?? "Artist",
      year: a.year ?? null,
      song_count: a.songCount ?? 0,
      artwork_url: coverArtworkUrl(account, a.coverArt),
    })),
    artists: (res?.artist ?? []).map((a) => ({
      id: a.id,
      name: a.name,
      reason: "In your Navidrome library",
      artwork_url: coverArtworkUrl(account, a.coverArt) ?? a.artistImageUrl ?? null,
      in_library: true,
    })),
  };
}

export async function scrobbleTrack(
  account: UserAccount,
  trackId: string,
  submission: boolean
): Promise<void> {
  try {
    await callSubsonic(account, "scrobble.view", {
      id: trackId,
      submission: submission ? "true" : "false",
    });
  } catch {
    // Non-fatal telemetry
  }
}

interface RawStructuredLyrics {
  synced?: boolean;
  line?: Array<{ start?: number; value?: string }>;
}

export async function fetchSubsonicLyrics(
  account: UserAccount,
  track: Track
): Promise<LyricsResponse | null> {
  const songId = track.navidrome_id ?? track.id;
  if (songId) {
    try {
      const data = await callSubsonic<{
        lyricsList?: { structuredLyrics?: RawStructuredLyrics[] };
      }>(account, "getLyricsBySongId.view", { id: songId });
      const blocks = data.lyricsList?.structuredLyrics ?? [];
      const chosen = blocks.find((b) => b.synced && b.line?.length) ?? blocks[0];
      if (chosen?.line?.length) {
        const lines: LyricsLine[] = chosen.line.map((item) => ({
          time_ms: typeof item.start === "number" ? item.start : null,
          text: item.value ?? "",
        }));
        const hasTimestamps = Boolean(chosen.synced) && lines.some((l) => l.time_ms !== null);
        return {
          title: track.title,
          artist: track.artist,
          synced: hasTimestamps,
          source: "navidrome",
          lines: hasTimestamps ? lines : [],
          plain_text: hasTimestamps ? null : lines.map((l) => l.text).join("\n"),
        };
      }
    } catch {
      // Fall back to legacy getLyrics.view
    }
  }

  try {
    const legacy = await callSubsonic<{
      lyrics?: { artist?: string; title?: string; value?: string };
    }>(account, "getLyrics.view", {
      artist: track.artist,
      title: track.title,
    });
    const text = legacy.lyrics?.value?.trim();
    if (text) {
      return {
        title: track.title,
        artist: track.artist,
        synced: false,
        source: "navidrome",
        lines: [],
        plain_text: text,
      };
    }
  } catch {
    // Lyrics unavailable on OpenSubsonic server
  }
  return null;
}
