import { newestChangedFirst, newestLikedFirst } from "../state/sort";
import type {
  AlbumCard,
  ArtistCard,
  Likes,
  LyricsLine,
  LyricsResponse,
  PlaylistSummary,
  SearchResponse,
  Track,
  UserAccount,
} from "../types/cadence";
import { SubsonicError } from "./errors";
import { md5 } from "./md5";
import { normalizeBaseUrl } from "./url";

export { SubsonicError };

export type SubsonicParams = Record<string, string | string[]>;

function baseUrl(account: UserAccount): string {
  return normalizeBaseUrl(account.serverUrl);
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

function appendParams(params: URLSearchParams, extra: SubsonicParams): URLSearchParams {
  for (const [key, value] of Object.entries(extra)) {
    if (Array.isArray(value)) {
      for (const item of value) params.append(key, item);
    } else {
      params.set(key, value);
    }
  }
  return params;
}

function buildRestUrl(
  account: UserAccount,
  endpoint: string,
  extra: SubsonicParams = {},
  deterministic = false
): string {
  const params = appendParams(authParams(account, deterministic), extra);
  return `${baseUrl(account)}/rest/${endpoint}?${params.toString()}`;
}

/*
 * Artwork from a plain Navidrome needs a password-derived token in the URL. Saved data keeps only
 * a `cover:` reference, and the real URL is built when the picture is shown.
 */
const COVER_PREFIX = "cover:";

export function coverArtworkUrl(
  account: UserAccount,
  coverId?: string | null,
  size = 500
): string | null {
  if (!coverId) return null;
  if (account.bearerToken) {
    return `/api/v1/artwork/${encodeURIComponent(coverId)}?size=${size}`;
  }
  return `${COVER_PREFIX}${encodeURIComponent(coverId)}?size=${size}`;
}

export function parseCoverRef(raw: string): { id: string; size: number } | null {
  if (!raw.startsWith(COVER_PREFIX)) return null;
  const [encoded, query = ""] = raw.slice(COVER_PREFIX.length).split("?");
  const size = Number(new URLSearchParams(query).get("size")) || 500;
  try {
    return { id: decodeURIComponent(encoded), size };
  } catch {
    return { id: encoded, size };
  }
}

export function subsonicCoverUrl(account: UserAccount, coverId: string, size = 500): string {
  return buildRestUrl(account, "getCoverArt.view", { id: coverId, size: String(size) }, true);
}

/** Replaces a cover URL saved by v0.5 (it carried the sign-in token) with a `cover:` reference. */
export function scrubLegacyCoverUrl(url: string): string {
  if (!url.includes("/rest/getCoverArt.view")) return url;
  const params = new URLSearchParams(url.slice(url.indexOf("?") + 1));
  const id = params.get("id");
  if (!id) return url;
  return `${COVER_PREFIX}${encodeURIComponent(id)}?size=${Number(params.get("size")) || 500}`;
}

export function subsonicStreamUrl(account: UserAccount, songId: string): string {
  return buildRestUrl(account, "stream.view", { id: songId }, false);
}

async function callSubsonic<T>(
  account: UserAccount,
  endpoint: string,
  extra: SubsonicParams = {},
  options: { post?: boolean; signal?: AbortSignal } = {}
): Promise<T> {
  // Long id lists do not fit in a URL, so writes can be sent as a form body.
  const res = options.post
    ? await fetch(`${baseUrl(account)}/rest/${endpoint}`, {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: appendParams(authParams(account), extra).toString(),
        signal: options.signal,
      })
    : await fetch(buildRestUrl(account, endpoint, extra), { signal: options.signal });
  if (!res.ok) {
    throw new SubsonicError(`OpenSubsonic HTTP ${res.status}`, null, res.status);
  }
  const payload = (await res.json()) as {
    "subsonic-response": T & { status: string; error?: { message?: string; code?: number } };
  };
  const root = payload["subsonic-response"];
  if (!root || root.status !== "ok") {
    throw new SubsonicError(root?.error?.message || "Subsonic request failed", root?.error?.code ?? null);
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
  albumId?: string;
  artistId?: string;
  track?: number;
  discNumber?: number;
  playCount?: number;
  created?: string;
}

interface RawAlbum {
  id: string;
  name?: string;
  title?: string;
  artist?: string;
  year?: number;
  songCount?: number;
  coverArt?: string;
  genre?: string;
  created?: string;
  played?: string;
  playCount?: number;
  starred?: string;
}

interface RawArtist {
  id: string;
  name: string;
  coverArt?: string;
  artistImageUrl?: string;
  albumCount?: number;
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
    album_id: raw.albumId ?? null,
    artist_id: raw.artistId ?? null,
    track_number: raw.track ?? null,
    disc_number: raw.discNumber ?? null,
    play_count: raw.playCount ?? null,
    added_at: raw.created ?? null,
    starred_at: raw.starred ?? null,
  };
}

function parseAlbum(raw: RawAlbum, account: UserAccount): AlbumCard {
  return {
    id: raw.id,
    title: raw.name ?? raw.title ?? "Album",
    artist: raw.artist ?? "Artist",
    year: raw.year ?? null,
    song_count: raw.songCount ?? 0,
    artwork_url: coverArtworkUrl(account, raw.coverArt),
    genre: raw.genre ?? null,
    created: raw.created ?? null,
    played: raw.played ?? null,
    play_count: raw.playCount ?? null,
    in_library: true,
    starred_at: raw.starred ?? null,
  };
}

function parseArtist(raw: RawArtist, account: UserAccount): ArtistCard {
  return {
    id: raw.id,
    name: raw.name,
    reason: "In your Navidrome library",
    artwork_url: coverArtworkUrl(account, raw.coverArt) ?? raw.artistImageUrl ?? null,
    in_library: true,
    album_count: raw.albumCount ?? null,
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
  const normalized = normalizeBaseUrl(rawUrl);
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

interface RawPlaylist {
  id: string;
  name: string;
  songCount?: number;
  duration?: number;
  coverArt?: string;
  created?: string;
  changed?: string;
}

export async function fetchPlaylists(account: UserAccount): Promise<PlaylistSummary[]> {
  const data = await callSubsonic<{ playlists?: { playlist?: RawPlaylist[] } }>(account, "getPlaylists.view");
  const rows = data.playlists?.playlist ?? [];
  return newestChangedFirst(
    rows.map((p) => ({
      id: p.id,
      name: p.name,
      songCount: p.songCount ?? 0,
      durationSec: p.duration ?? 0,
      artworkUrl: coverArtworkUrl(account, p.coverArt),
      changed: p.changed ?? p.created ?? null,
    }))
  );
}

/** Entries in server order: a row index here is the index the server removes. */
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
  songIndexes: number[]
): Promise<void> {
  await callSubsonic(
    account,
    "updatePlaylist.view",
    { playlistId, songIndexToRemove: songIndexes.map(String) },
    { post: true }
  );
}

export async function createPlaylist(
  account: UserAccount,
  name: string,
  songIds: string[] = []
): Promise<string | null> {
  const data = await callSubsonic<{ playlist?: { id?: string } }>(
    account,
    "createPlaylist.view",
    { name, songId: songIds },
    { post: true }
  );
  return data.playlist?.id ?? null;
}

export async function addToPlaylist(
  account: UserAccount,
  playlistId: string,
  songIds: string[]
): Promise<void> {
  await callSubsonic(account, "updatePlaylist.view", { playlistId, songIdToAdd: songIds }, { post: true });
}

export async function renamePlaylist(
  account: UserAccount,
  playlistId: string,
  name: string
): Promise<void> {
  await callSubsonic(account, "updatePlaylist.view", { playlistId, name }, { post: true });
}

/** Writes the whole playlist in the given order. */
export async function reorderPlaylist(
  account: UserAccount,
  playlistId: string,
  songIds: string[]
): Promise<void> {
  if (!songIds.length) throw new SubsonicError("A playlist order cannot be empty", 10);
  await callSubsonic(account, "createPlaylist.view", { playlistId, songId: songIds }, { post: true });
}

export async function deletePlaylist(account: UserAccount, playlistId: string): Promise<void> {
  await callSubsonic(account, "deletePlaylist.view", { id: playlistId });
}

export type AlbumListType = "recent" | "frequent" | "newest" | "alphabeticalByName";

export async function fetchAlbums(
  account: UserAccount,
  type: AlbumListType = "newest",
  size = 40,
  offset = 0
): Promise<AlbumCard[]> {
  const params: SubsonicParams = { type, size: String(size) };
  if (offset > 0) params.offset = String(offset);
  const data = await callSubsonic<{ albumList2?: { album?: RawAlbum[] } }>(
    account,
    "getAlbumList2.view",
    params
  );
  return (data.albumList2?.album ?? []).map((a) => parseAlbum(a, account));
}

export const ALBUM_PAGE_SIZE = 500;
export const SONG_PAGE_SIZE = 500;
/** Guard against a server that ignores `offset` and returns the same page forever. */
const MAX_PAGES = 400;

async function fetchAllPages<T extends { id: string }>(
  load: (offset: number) => Promise<T[]>,
  pageSize: number
): Promise<T[]> {
  const out: T[] = [];
  const seen = new Set<string>();
  for (let page = 0; page < MAX_PAGES; page++) {
    const rows = await load(page * pageSize);
    let added = 0;
    for (const row of rows) {
      if (seen.has(row.id)) continue;
      seen.add(row.id);
      out.push(row);
      added += 1;
    }
    if (rows.length < pageSize || added === 0) break;
  }
  return out;
}

export async function fetchAllAlbums(account: UserAccount): Promise<AlbumCard[]> {
  return fetchAllPages(
    (offset) => fetchAlbums(account, "alphabeticalByName", ALBUM_PAGE_SIZE, offset),
    ALBUM_PAGE_SIZE
  );
}

export async function fetchSongsPage(
  account: UserAccount,
  offset: number,
  count = SONG_PAGE_SIZE
): Promise<Track[]> {
  // OpenSubsonic: an empty query lists everything.
  const data = await callSubsonic<{ searchResult3?: { song?: RawSong[] } }>(account, "search3.view", {
    query: "",
    songCount: String(count),
    songOffset: String(offset),
    albumCount: "0",
    artistCount: "0",
  });
  return (data.searchResult3?.song ?? []).map((s) => parseSong(s, account));
}

export async function fetchAllSongs(account: UserAccount): Promise<Track[]> {
  return fetchAllPages((offset) => fetchSongsPage(account, offset), SONG_PAGE_SIZE);
}

export async function fetchAlbumTracks(account: UserAccount, albumId: string): Promise<Track[]> {
  const data = await callSubsonic<{ album?: { song?: RawSong[] } }>(account, "getAlbum.view", {
    id: albumId,
  });
  return (data.album?.song ?? []).map((s) => parseSong(s, account));
}

export async function fetchArtists(account: UserAccount): Promise<ArtistCard[]> {
  const data = await callSubsonic<{
    artists?: { index?: Array<{ artist?: RawArtist[] }> };
  }>(account, "getArtists.view");
  const out: ArtistCard[] = [];
  for (const idx of data.artists?.index ?? []) {
    for (const a of idx.artist ?? []) {
      out.push(parseArtist(a, account));
    }
  }
  return out;
}

/** Liked songs and albums, the latest like first. */
export async function fetchStarred(account: UserAccount): Promise<Likes> {
  const data = await callSubsonic<{ starred2?: { song?: RawSong[]; album?: RawAlbum[] } }>(
    account,
    "getStarred2.view"
  );
  return {
    songs: newestLikedFirst((data.starred2?.song ?? []).map((s) => parseSong(s, account))),
    albums: newestLikedFirst((data.starred2?.album ?? []).map((a) => parseAlbum(a, account))),
  };
}

export async function fetchStarredTracks(account: UserAccount): Promise<Track[]> {
  return (await fetchStarred(account)).songs;
}

/** The albums of one artist. Takes the id `getArtists` gave. */
export async function fetchArtistAlbums(account: UserAccount, artistId: string): Promise<AlbumCard[]> {
  const data = await callSubsonic<{ artist?: { album?: RawAlbum[] } }>(account, "getArtist.view", {
    id: artistId,
  });
  return (data.artist?.album ?? []).map((a) => parseAlbum(a, account));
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
  count = 20,
  signal?: AbortSignal
): Promise<Track[]> {
  try {
    const data = await callSubsonic<{ similarSongs2?: { song?: RawSong[] } }>(
      account,
      "getSimilarSongs2.view",
      { id: songId, count: String(count) },
      { signal }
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

export async function starAlbumSubsonic(account: UserAccount, albumId: string, starred: boolean): Promise<void> {
  await callSubsonic(account, starred ? "star.view" : "unstar.view", { albumId });
}

export async function searchSubsonic(
  account: UserAccount,
  query: string,
  signal?: AbortSignal
): Promise<SearchResponse> {
  const data = await callSubsonic<{
    searchResult3?: { song?: RawSong[]; album?: RawAlbum[]; artist?: RawArtist[] };
  }>(
    account,
    "search3.view",
    { query, songCount: "25", albumCount: "16", artistCount: "16" },
    { signal }
  );
  const res = data.searchResult3;
  return {
    query,
    library_tracks: (res?.song ?? []).map((s) => parseSong(s, account)),
    discovery_tracks: [],
    library_albums: (res?.album ?? []).map((a) => parseAlbum(a, account)),
    artists: (res?.artist ?? []).map((a) => parseArtist(a, account)),
  };
}

/** `time` (epoch ms) keeps the right date for a scrobble that is sent late. Throws on failure. */
export async function scrobbleTrack(
  account: UserAccount,
  trackId: string,
  submission: boolean,
  time?: number
): Promise<void> {
  const params: Record<string, string> = {
    id: trackId,
    submission: submission ? "true" : "false",
  };
  if (time !== undefined) params.time = String(time);
  await callSubsonic(account, "scrobble.view", params);
}

interface RawStructuredLyrics {
  synced?: boolean;
  line?: Array<{ start?: number; value?: string }>;
}

/** Null means the server has no lyrics for this song; a throw means it could not be asked. */
export async function fetchSubsonicLyrics(
  account: UserAccount,
  track: Track,
  signal?: AbortSignal
): Promise<LyricsResponse | null> {
  const songId = track.navidrome_id ?? track.id;
  if (songId) {
    try {
      const data = await callSubsonic<{
        lyricsList?: { structuredLyrics?: RawStructuredLyrics[] };
      }>(account, "getLyricsBySongId.view", { id: songId }, { signal });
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
    }>(account, "getLyrics.view", { artist: track.artist, title: track.title }, { signal });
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
  } catch (err) {
    if (!(err instanceof SubsonicError && err.code === 70)) throw err;
  }
  return null;
}

export interface SongFile {
  /** As the server lists it; some servers build it from the tags instead of the folder. */
  path: string;
  suffix: string | null;
  size: number | null;
  title: string;
  artist: string;
  album: string;
}

/** The file behind a library song, so a delete can name it. Null when the server has none. */
export async function fetchSongFile(
  account: UserAccount,
  songId: string,
  signal?: AbortSignal
): Promise<SongFile | null> {
  const data = await callSubsonic<{ song?: RawSong & { path?: string; suffix?: string; size?: number } }>(
    account,
    "getSong.view",
    { id: songId },
    { signal }
  );
  const song = data.song;
  if (!song?.path) return null;
  return {
    path: song.path,
    suffix: song.suffix ?? null,
    size: song.size ?? null,
    title: song.title ?? "",
    artist: song.artist ?? "",
    album: song.album ?? "",
  };
}
