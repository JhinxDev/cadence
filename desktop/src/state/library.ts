import * as cadenceApi from "../api/cadenceClient";
import {
  DEMO_ALBUMS,
  DEMO_ARTISTS,
  DEMO_LIBRARY_TRACKS,
  DEMO_LIKED_ALBUMS,
  DEMO_LIKED_TRACKS,
  DEMO_PLAYLISTS,
  demoAlbumDetail,
  demoAlbumTracks,
  demoPlaylistTracks,
} from "../api/demoCatalog";
import { errorMessage } from "../api/errors";
import * as subsonicApi from "../api/subsonicClient";
import { Recent } from "../lib/recent";
import { readJson, scopedKey, STORAGE_KEYS, writeJson } from "../lib/storage";
import { createStore } from "../lib/store";
import type {
  AlbumCard,
  AlbumDetail,
  ArtistCard,
  Likes,
  PlaylistChange,
  PlaylistSummary,
  Track,
  UserAccount,
} from "../types/cadence";
import type { SessionController } from "./session";
import { newestChangedFirst, type AlbumSort, type ArtistSort, type LikedSort, type SongSort } from "./sort";

export interface LibraryState {
  playlists: PlaylistSummary[];
  albums: AlbumCard[];
  artists: ArtistCard[];
  /** Liked songs and albums, the latest like first. */
  starredTracks: Track[];
  likedAlbums: AlbumCard[];
  /** Every song; empty until `loadSongs()` is called. Not saved between runs. */
  songs: Track[];
  songsStatus: "idle" | "loading" | "ready" | "error";
  /** Playlist rows in server order, so a row index is the one the server knows. */
  playlistTracks: Record<string, Track[]>;
  albumTracks: Record<string, Track[]>;
  isLoading: boolean;
  /** The liked songs came from the server in this run, so a missing one is really unliked. */
  likedLoaded: boolean;
  albumSort: AlbumSort;
  artistSort: ArtistSort;
  songSort: SongSort;
  likedSort: LikedSort;
}

const EMPTY: LibraryState = {
  playlists: [],
  albums: [],
  artists: [],
  starredTracks: [],
  likedAlbums: [],
  songs: [],
  songsStatus: "idle",
  playlistTracks: {},
  albumTracks: {},
  isLoading: false,
  likedLoaded: false,
  albumSort: "name",
  artistSort: "name",
  songSort: "title",
  likedSort: "recent",
};

type SavedLibrary = Pick<
  LibraryState,
  | "playlists"
  | "albums"
  | "artists"
  | "starredTracks"
  | "likedAlbums"
  | "albumSort"
  | "artistSort"
  | "songSort"
  | "likedSort"
>;

/** How many opened pages are kept in memory. */
const RECENT_PAGES = 40;

const sameSong = (a: Track, b: Track): boolean => {
  const ids = [a.id, a.navidrome_id];
  return ids.includes(b.id) || Boolean(b.navidrome_id && ids.includes(b.navidrome_id));
};

/** Takes the matches out of a liked list, puts `added` first, and remembers what was there. */
function relike<T>(list: T[], matches: (item: T) => boolean, added: T | null) {
  const index = list.findIndex(matches);
  const rest = list.filter((item) => !matches(item));
  return { next: added ? [added, ...rest] : rest, before: index < 0 ? null : list[index], index };
}

function unrelike<T>(list: T[], matches: (item: T) => boolean, before: T | null, index: number): T[] {
  const rest = list.filter((item) => !matches(item));
  if (before) rest.splice(Math.min(index, rest.length), 0, before);
  return rest;
}

const nowSeconds = () => Math.floor(Date.now() / 1000);

export class LibraryController {
  readonly store = createStore<LibraryState>(EMPTY);
  private storageKey: string | null = null;
  private generation = 0;
  private loadSeq = 0;
  /** Playlist writes run one after another, so row indexes stay true. */
  private writes: Promise<unknown> = Promise.resolve();
  /** Counts failed changes per playlist: rows chosen on top of one no longer match the server. */
  private failedChanges: Record<string, number> = {};
  private recentAlbums = new Recent<true>(RECENT_PAGES);
  private recentPlaylists = new Recent<true>(RECENT_PAGES);
  private releases = new Recent<AlbumDetail>(RECENT_PAGES);
  private songsRequest: Promise<void> | null = null;

  constructor(
    private readonly session: SessionController,
    private readonly notify: (message: string) => void
  ) {}

  open(account: string): void {
    this.close();
    if (account === "demo") return;
    this.storageKey = scopedKey(STORAGE_KEYS.content, account);
    const saved = readJson<Partial<SavedLibrary> | null>(this.storageKey, null);
    if (!saved) return;
    this.store.set({
      playlists: saved.playlists ?? [],
      albums: saved.albums ?? [],
      artists: saved.artists ?? [],
      starredTracks: saved.starredTracks ?? [],
      likedAlbums: saved.likedAlbums ?? [],
      likedSort: saved.likedSort ?? "recent",
      albumSort: saved.albumSort ?? "name",
      artistSort: saved.artistSort ?? "name",
      songSort: saved.songSort ?? "title",
    });
  }

  close(): void {
    this.generation += 1;
    this.storageKey = null;
    this.recentAlbums.clear();
    this.recentPlaylists.clear();
    this.releases.clear();
    this.songsRequest = null;
    this.store.set(EMPTY);
  }

  private persist(): void {
    if (!this.storageKey) return;
    const s = this.store.get();
    if (!s.playlists.length && !s.albums.length && !s.starredTracks.length && !s.likedAlbums.length) return;
    const saved: SavedLibrary = {
      playlists: s.playlists,
      albums: s.albums,
      artists: s.artists,
      starredTracks: s.starredTracks,
      likedAlbums: s.likedAlbums,
      albumSort: s.albumSort,
      artistSort: s.artistSort,
      songSort: s.songSort,
      likedSort: s.likedSort,
    };
    writeJson(this.storageKey, saved);
  }

  loadDemo(): void {
    this.store.set({
      playlists: DEMO_PLAYLISTS,
      albums: DEMO_ALBUMS,
      artists: DEMO_ARTISTS,
      starredTracks: DEMO_LIKED_TRACKS,
      likedAlbums: DEMO_LIKED_ALBUMS,
      songs: DEMO_LIBRARY_TRACKS,
      songsStatus: "ready",
    });
  }

  /** The Cadence server also knows liked albums and catalog songs; Navidrome only the library. */
  usesServerLikes(): boolean {
    const account = this.session.account;
    return Boolean(account?.bearerToken) && cadenceApi.hasFeature(this.session.capabilities, "likes");
  }

  /** All albums, every artist, playlists and what is liked. What fails keeps what was cached. */
  async load(): Promise<void> {
    const account = this.session.account;
    if (!account) return;
    if (account.isDemo) {
      this.loadDemo();
      return;
    }
    const generation = this.generation;
    const sequence = ++this.loadSeq;
    this.store.set({ isLoading: true });
    const isCurrent = () => generation === this.generation && sequence === this.loadSeq;
    const part = async <T>(request: Promise<T>, show: (value: T) => Partial<LibraryState>) => {
      const value = await request;
      if (isCurrent()) this.store.set(show(value));
    };
    const liked = this.usesServerLikes()
      ? this.session.withAuthRetry(cadenceApi.fetchLikes)
      : subsonicApi.fetchStarred(account);
    const showLiked = ({ songs, albums }: Likes) => ({
      starredTracks: songs.map((song) => ({ ...song, is_starred: true })),
      likedAlbums: albums,
      likedLoaded: true,
    });
    // Each part stands alone, so one slow or failing request cannot hide the others.
    await Promise.allSettled([
      part(subsonicApi.fetchPlaylists(account), (playlists) => ({ playlists })),
      part(subsonicApi.fetchAllAlbums(account), (albums) => ({ albums })),
      part(subsonicApi.fetchArtists(account), (artists) => ({ artists })),
      part(liked, showLiked),
    ]);
    if (!isCurrent()) return;
    this.persist();
    this.store.set({ isLoading: false });
  }

  /** A second caller waits for the request that is running. */
  loadSongs(force = false): Promise<void> {
    const account = this.session.account;
    const { songsStatus } = this.store.get();
    if (!account || account.isDemo || (songsStatus === "ready" && !force)) return Promise.resolve();
    if (songsStatus === "loading" && this.songsRequest) return this.songsRequest;
    const generation = this.generation;
    this.store.set({ songsStatus: "loading" });
    this.songsRequest = subsonicApi.fetchAllSongs(account).then(
      (songs) => {
        if (generation === this.generation) this.store.set({ songs, songsStatus: "ready" });
      },
      () => {
        if (generation === this.generation) this.store.set({ songsStatus: "error" });
      }
    );
    return this.songsRequest;
  }

  setAlbumSort = (albumSort: AlbumSort): void => {
    this.store.set({ albumSort });
    this.persist();
  };

  setArtistSort = (artistSort: ArtistSort): void => {
    this.store.set({ artistSort });
    this.persist();
  };

  setSongSort = (songSort: SongSort): void => {
    this.store.set({ songSort });
    this.persist();
  };

  setLikedSort = (likedSort: LikedSort): void => {
    this.store.set({ likedSort });
    this.persist();
  };

  /** Puts a song on or off the liked list. The returned function takes that back. */
  setStarred(track: Track, starred: boolean): () => void {
    const matches = (t: Track) => sameSong(t, track);
    const added = starred ? { ...track, is_starred: true, liked_at: nowSeconds(), starred_at: null } : null;
    const { next, before, index } = relike(this.store.get().starredTracks, matches, added);
    this.store.set({ starredTracks: next });
    this.persist();
    const generation = this.generation;
    return () => {
      if (generation !== this.generation) return;
      this.store.set((s) => ({ starredTracks: unrelike(s.starredTracks, matches, before, index) }));
      this.persist();
    };
  }

  setAlbumStarred(album: AlbumCard, starred: boolean): () => void {
    const matches = (a: AlbumCard) => a.id === album.id;
    const added = starred ? { ...album, liked_at: nowSeconds(), starred_at: null } : null;
    const { next, before, index } = relike(this.store.get().likedAlbums, matches, added);
    this.store.set({ likedAlbums: next });
    this.persist();
    const generation = this.generation;
    return () => {
      if (generation !== this.generation) return;
      this.store.set((s) => ({ likedAlbums: unrelike(s.likedAlbums, matches, before, index) }));
      this.persist();
    };
  }

  removeTrack(trackId: string): void {
    const drop = (lists: Record<string, Track[]>) =>
      Object.fromEntries(
        Object.entries(lists).map(([id, tracks]) => [id, tracks.filter((t) => t.id !== trackId)])
      );
    this.store.set((s) => ({
      starredTracks: s.starredTracks.filter((t) => t.id !== trackId),
      songs: s.songs.filter((t) => t.id !== trackId),
      albumTracks: drop(s.albumTracks),
      playlistTracks: drop(s.playlistTracks),
    }));
    this.persist();
  }

  /* ---------------------------------------------------------------- albums and playlists */

  getCachedAlbumTracks = (albumId: string): Track[] | null => this.store.get().albumTracks[albumId] ?? null;

  getCachedPlaylistTracks = (playlistId: string): Track[] | null =>
    this.store.get().playlistTracks[playlistId] ?? null;

  private cacheAlbum(albumId: string, tracks: Track[]): void {
    const dropped = this.recentAlbums.set(albumId, true);
    this.store.set((s) => {
      const albumTracks = { ...s.albumTracks, [albumId]: tracks };
      if (dropped) delete albumTracks[dropped];
      return { albumTracks };
    });
  }

  private cachePlaylist(playlistId: string, tracks: Track[]): void {
    const dropped = this.recentPlaylists.set(playlistId, true);
    this.store.set((s) => {
      const playlistTracks = { ...s.playlistTracks, [playlistId]: tracks };
      if (dropped) delete playlistTracks[dropped];
      return { playlistTracks };
    });
  }

  getCachedRelease = (releaseId: string): AlbumDetail | null => this.releases.get(releaseId) ?? null;

  loadRelease = async (releaseId: string): Promise<AlbumDetail> => {
    const generation = this.generation;
    const detail = this.session.account?.isDemo
      ? demoAlbumDetail(releaseId)
      : await this.session.withAuthRetry((acct) => cadenceApi.fetchAlbumDetail(acct, releaseId));
    if (generation === this.generation) this.releases.set(releaseId, detail);
    return detail;
  };

  loadAlbumTracks = async (albumId: string): Promise<Track[]> => {
    const account = this.session.account;
    if (!account) return this.getCachedAlbumTracks(albumId) ?? [];
    const generation = this.generation;
    let tracks: Track[] | null = null;
    if (account.isDemo) {
      tracks = demoAlbumTracks(albumId);
    } else if (account.bearerToken && cadenceApi.hasFeature(this.session.capabilities, "releases")) {
      // Companion's album carries `gain_db`, and also opens releases that are not owned.
      try {
        tracks = (
          await this.session.withAuthRetry((acct) => cadenceApi.fetchAlbumDetail(acct, albumId))
        ).tracks;
      } catch (err) {
        if (albumId.startsWith("ext:")) throw err;
      }
    }
    tracks ??= await subsonicApi.fetchAlbumTracks(account, albumId);
    if (generation === this.generation) this.cacheAlbum(albumId, tracks);
    return tracks;
  };

  loadPlaylistTracks = async (playlistId: string): Promise<Track[]> => {
    const account = this.session.account;
    if (!account) return this.getCachedPlaylistTracks(playlistId) ?? [];
    const generation = this.generation;
    const tracks = account.isDemo
      ? (this.getCachedPlaylistTracks(playlistId) ?? demoPlaylistTracks(playlistId))
      : await subsonicApi.fetchPlaylistTracks(account, playlistId);
    if (generation === this.generation) this.cachePlaylist(playlistId, tracks);
    return tracks;
  };

  private async reloadPlaylists(playlistId?: string): Promise<void> {
    const account = this.session.account;
    if (!account || account.isDemo) return;
    const generation = this.generation;
    try {
      const playlists = await subsonicApi.fetchPlaylists(account);
      if (generation !== this.generation) return;
      this.store.set({ playlists });
      this.persist();
      if (playlistId) await this.loadPlaylistTracks(playlistId);
    } catch {
      // The next library load corrects it
    }
  }

  /** A change made here leads the list at once, without waiting for the next load. */
  private touchPlaylist(playlistId: string, patch: Partial<PlaylistSummary>): void {
    const changed = new Date().toISOString();
    this.store.set((s) => ({
      playlists: newestChangedFirst(
        s.playlists.map((p) => (p.id === playlistId ? { ...p, ...patch, changed } : p))
      ),
    }));
    this.persist();
  }

  private write<T>(run: (account: UserAccount) => Promise<T>, failure: string): Promise<T | null> {
    const task = this.writes.then(async () => {
      const account = this.session.account;
      if (!account) return null;
      try {
        return await run(account);
      } catch (err) {
        this.notify(errorMessage(err, failure));
        return null;
      }
    });
    this.writes = task;
    return task;
  }

  /** Songs a plain Navidrome playlist can hold, and the ones it cannot (discovery songs). */
  private split(tracks: Track[]): { ids: string[]; failed: string[] } {
    const ids: string[] = [];
    const failed: string[] = [];
    for (const track of tracks) {
      const id = track.navidrome_id ?? (track.in_library ? track.id : null);
      if (id) ids.push(id);
      else failed.push(track.id);
    }
    return { ids, failed };
  }

  private serverPlaylists(account: UserAccount): boolean {
    return Boolean(account.bearerToken) && cadenceApi.hasFeature(this.session.capabilities, "playlists");
  }

  createPlaylist = (name: string, tracks: Track[] = []): Promise<PlaylistChange | null> =>
    this.write(async (account) => {
      if (account.isDemo) throw new Error("Playlists cannot be changed in Demo Mode");
      let change: PlaylistChange;
      if (this.serverPlaylists(account)) {
        change = await this.session.withAuthRetry((acct) =>
          cadenceApi.createServerPlaylist(acct, name, tracks.map((t) => t.id))
        );
      } else {
        const { ids, failed } = this.split(tracks);
        const id = await subsonicApi.createPlaylist(account, name, ids);
        change = { playlist_id: id ?? "", added: ids.length, already_there: 0, failed };
      }
      await this.reloadPlaylists();
      this.notify(`Created ${name}`);
      return change;
    }, "Could not create the playlist");

  addToPlaylist = (playlistId: string, tracks: Track[]): Promise<PlaylistChange | null> =>
    this.write(async (account) => {
      if (account.isDemo) throw new Error("Playlists cannot be changed in Demo Mode");
      let change: PlaylistChange;
      if (this.serverPlaylists(account)) {
        change = await this.session.withAuthRetry((acct) =>
          cadenceApi.addToServerPlaylist(acct, playlistId, tracks.map((t) => t.id))
        );
      } else {
        const { ids, failed } = this.split(tracks);
        if (ids.length) await subsonicApi.addToPlaylist(account, playlistId, ids);
        change = { playlist_id: playlistId, added: ids.length, already_there: 0, failed };
      }
      await this.reloadPlaylists(playlistId);
      this.notify(
        change.failed.length
          ? `Added ${change.added}, ${change.failed.length} could not be added`
          : `Added ${change.added} to the playlist`
      );
      return change;
    }, "Could not add to the playlist");

  renamePlaylist = async (playlistId: string, name: string): Promise<boolean> =>
    (await this.write(async (account) => {
      if (!account.isDemo) await subsonicApi.renamePlaylist(account, playlistId, name);
      this.touchPlaylist(playlistId, { name });
      return true;
    }, "Could not rename the playlist")) ?? false;

  /**
   * Changes the rows of a playlist. The server only knows whole lists and row numbers, so a list
   * that was edited somewhere else since `before` was loaded is left alone instead of overwritten.
   */
  private async changeRows(
    playlistId: string,
    before: Track[],
    after: Track[],
    failure: string,
    send: (account: UserAccount) => Promise<void>
  ): Promise<boolean> {
    const epoch = this.failedChanges[playlistId] ?? 0;
    const isStale = () => epoch !== (this.failedChanges[playlistId] ?? 0);
    this.cachePlaylist(playlistId, after);
    const done = await this.write(async (account) => {
      if (isStale()) return false;
      if (!account.isDemo) {
        const current = await subsonicApi.fetchPlaylistTracks(account, playlistId);
        if (current.length !== before.length || current.some((t, i) => t.id !== before[i].id)) {
          throw new Error("This playlist changed in the meantime. Check it and try again.");
        }
        await send(account);
      }
      this.touchPlaylist(playlistId, { songCount: after.length });
      return true;
    }, failure);
    if (done) return true;
    // A change skipped as stale leaves the rows to the one that failed.
    if (isStale()) return false;
    this.failedChanges[playlistId] = epoch + 1;
    this.cachePlaylist(playlistId, before);
    await this.reloadPlaylists(playlistId);
    return false;
  }

  /** Takes the rows in their new order. `before` is the list they were chosen on. */
  reorderPlaylist = async (
    playlistId: string,
    tracks: Track[],
    before = this.getCachedPlaylistTracks(playlistId)
  ): Promise<boolean> =>
    before !== null &&
    this.changeRows(playlistId, before, tracks, "Could not reorder the playlist", (account) =>
      subsonicApi.reorderPlaylist(account, playlistId, this.split(tracks).ids)
    );

  /** Removes exactly the rows at `indexes` of `before`, so a duplicate keeps its other copy. */
  removeFromPlaylist = async (
    playlistId: string,
    indexes: number[],
    before = this.getCachedPlaylistTracks(playlistId)
  ): Promise<boolean> => {
    if (!before) return false;
    const after = before.filter((_, i) => !indexes.includes(i));
    return this.changeRows(playlistId, before, after, "Could not remove the song from the playlist", (account) =>
      subsonicApi.removeFromPlaylist(account, playlistId, indexes)
    );
  };

  deletePlaylist = async (playlistId: string): Promise<boolean> =>
    (await this.write(async (account) => {
      if (!account.isDemo) await subsonicApi.deletePlaylist(account, playlistId);
      this.store.set((s) => ({ playlists: s.playlists.filter((p) => p.id !== playlistId) }));
      this.persist();
      return true;
    }, "Could not delete the playlist")) ?? false;
}
