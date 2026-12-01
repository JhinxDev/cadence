import type { AlbumCard, ArtistCard, PlaylistSummary, Track, UserAccount } from "../types/cadence";
import { md5 } from "./md5";

function baseUrl(account: UserAccount): string {
  return account.serverUrl.trim().replace(/\/+$/, "");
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
