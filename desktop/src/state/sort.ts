import type { AlbumCard, ArtistCard, PlaylistSummary, Track } from "../types/cadence";

export type AlbumSort = "name" | "artist" | "year" | "added" | "played" | "plays";
export type ArtistSort = "name" | "albums";
export type SongSort = "title" | "artist" | "album" | "added" | "plays" | "duration" | "year";
/** Liked songs can also stay in the order they were liked. */
export type LikedSort = "recent" | SongSort;

const collator = new Intl.Collator(undefined, { sensitivity: "base", numeric: true });
const text = (a?: string | null, b?: string | null) => collator.compare(a ?? "", b ?? "");
/** Largest or newest first; missing values last. */
const desc = (a?: number | null, b?: number | null) => (b ?? -Infinity) - (a ?? -Infinity) || 0;
const newest = (a?: string | null, b?: string | null) => (b ?? "").localeCompare(a ?? "");
const moment = (date?: string | null) => Date.parse(date ?? "") || 0;

/** When something was liked, in milliseconds; 0 when nobody knows. */
export const likedAt = (item: { liked_at?: number | null; starred_at?: string | null }): number =>
  item.liked_at ? item.liked_at * 1000 : moment(item.starred_at);

/** Latest like first. Items without a date go last, in the order they came. */
export function newestLikedFirst<T extends { liked_at?: number | null; starred_at?: string | null }>(
  items: readonly T[]
): T[] {
  return [...items].sort((a, b) => likedAt(b) - likedAt(a));
}

export function newestChangedFirst(playlists: readonly PlaylistSummary[]): PlaylistSummary[] {
  return [...playlists].sort((a, b) => moment(b.changed) - moment(a.changed));
}

export function sortAlbums(albums: readonly AlbumCard[], sort: AlbumSort): AlbumCard[] {
  const by: Record<AlbumSort, (a: AlbumCard, b: AlbumCard) => number> = {
    name: (a, b) => text(a.title, b.title),
    artist: (a, b) => text(a.artist, b.artist) || desc(a.year, b.year) || text(a.title, b.title),
    year: (a, b) => desc(a.year, b.year) || text(a.title, b.title),
    added: (a, b) => newest(a.created, b.created) || text(a.title, b.title),
    played: (a, b) => newest(a.played, b.played) || text(a.title, b.title),
    plays: (a, b) => desc(a.play_count, b.play_count) || text(a.title, b.title),
  };
  return [...albums].sort(by[sort]);
}

export function sortArtists(artists: readonly ArtistCard[], sort: ArtistSort): ArtistCard[] {
  return [...artists].sort((a, b) =>
    sort === "albums" ? desc(a.album_count, b.album_count) || text(a.name, b.name) : text(a.name, b.name)
  );
}

export function sortSongs(songs: readonly Track[], sort: SongSort): Track[] {
  const inAlbum = (a: Track, b: Track) =>
    (a.disc_number ?? 1) - (b.disc_number ?? 1) || (a.track_number ?? 0) - (b.track_number ?? 0);
  const by: Record<SongSort, (a: Track, b: Track) => number> = {
    title: (a, b) => text(a.title, b.title),
    artist: (a, b) => text(a.artist, b.artist) || text(a.album, b.album) || inAlbum(a, b),
    album: (a, b) => text(a.album, b.album) || inAlbum(a, b),
    added: (a, b) => newest(a.added_at, b.added_at) || text(a.title, b.title),
    plays: (a, b) => desc(a.play_count, b.play_count) || text(a.title, b.title),
    duration: (a, b) => a.duration_sec - b.duration_sec,
    year: (a, b) => desc(a.year, b.year) || text(a.album, b.album) || inAlbum(a, b),
  };
  return [...songs].sort(by[sort]);
}
