import * as cadenceApi from "../api/cadenceClient";
import {
  DEMO_ALBUMS,
  DEMO_ARTISTS,
  DEMO_LIBRARY_TRACKS,
  DEMO_PLAYLISTS,
  demoAlbumTracks,
  demoPlaylistTracks,
} from "../api/demoCatalog";
import { errorMessage } from "../api/errors";
import * as subsonicApi from "../api/subsonicClient";
import { readJson, scopedKey, STORAGE_KEYS, writeJson } from "../lib/storage";
import { createStore } from "../lib/store";
import type {
  AlbumCard,
  ArtistCard,
  PlaylistChange,
  PlaylistSummary,
  Track,
  UserAccount,
} from "../types/cadence";
import type { SessionController } from "./session";
import type { AlbumSort, ArtistSort, SongSort } from "./sort";

export interface LibraryState {
  playlists: PlaylistSummary[];
  albums: AlbumCard[];
  artists: ArtistCard[];
  starredTracks: Track[];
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
}

const EMPTY: LibraryState = {
  playlists: [],
  albums: [],
  artists: [],
  starredTracks: [],
  songs: [],
  songsStatus: "idle",
  playlistTracks: {},
  albumTracks: {},
  isLoading: false,
  likedLoaded: false,
  albumSort: "name",
  artistSort: "name",
  songSort: "title",
};

type SavedLibrary = Pick<
  LibraryState,
  "playlists" | "albums" | "artists" | "starredTracks" | "albumSort" | "artistSort" | "songSort"
>;

export class LibraryController {
  readonly store = createStore<LibraryState>(EMPTY);
  private storageKey: string | null = null;
  private generation = 0;
  private loadSeq = 0;
  /** Playlist writes run one after another, so row indexes stay true. */
  private writes: Promise<unknown> = Promise.resolve();
  /** Counts failed changes per playlist: rows chosen on top of one no longer match the server. */
  private failedChanges: Record<string, number> = {};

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
      albumSort: saved.albumSort ?? "name",
      artistSort: saved.artistSort ?? "name",
      songSort: saved.songSort ?? "title",
    });
  }

  close(): void {
    this.generation += 1;
    this.storageKey = null;
    this.store.set(EMPTY);
  }

  private persist(): void {
    if (!this.storageKey) return;
    const s = this.store.get();
    if (!s.playlists.length && !s.albums.length && !s.starredTracks.length) return;
    const saved: SavedLibrary = {
      playlists: s.playlists,
      albums: s.albums,
      artists: s.artists,
      starredTracks: s.starredTracks,
      albumSort: s.albumSort,
      artistSort: s.artistSort,
      songSort: s.songSort,
    };
    writeJson(this.storageKey, saved);
  }

  loadDemo(): void {
    this.store.set({
      playlists: DEMO_PLAYLISTS,
      albums: DEMO_ALBUMS,
      artists: DEMO_ARTISTS,
      starredTracks: DEMO_LIBRARY_TRACKS.filter((t) => t.is_starred),
      songs: DEMO_LIBRARY_TRACKS,
      songsStatus: "ready",
    });
  }

  /** All albums, every artist, playlists and liked songs. What fails keeps what was cached. */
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
    // Each part stands alone, so one slow or failing request cannot hide the others.
    await Promise.allSettled([
      part(subsonicApi.fetchPlaylists(account), (playlists) => ({ playlists })),
      part(subsonicApi.fetchAllAlbums(account), (albums) => ({ albums })),
      part(subsonicApi.fetchArtists(account), (artists) => ({ artists })),
      part(subsonicApi.fetchStarredTracks(account), (starredTracks) => ({ starredTracks, likedLoaded: true })),
    ]);
    if (!isCurrent()) return;
    this.persist();
    this.store.set({ isLoading: false });
  }

  async loadSongs(force = false): Promise<void> {
    const account = this.session.account;
    const { songsStatus } = this.store.get();
    if (!account || account.isDemo || songsStatus === "loading" || (songsStatus === "ready" && !force)) return;
    const generation = this.generation;
    this.store.set({ songsStatus: "loading" });
    try {
      const songs = await subsonicApi.fetchAllSongs(account);
      if (generation === this.generation) this.store.set({ songs, songsStatus: "ready" });
    } catch {
      if (generation === this.generation) this.store.set({ songsStatus: "error" });
    }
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

  setStarred(track: Track, starred: boolean): void {
    this.store.set((s) => {
      const without = s.starredTracks.filter((t) => t.id !== track.id);
      return { starredTracks: starred ? [{ ...track, is_starred: true }, ...without] : without };
    });
    this.persist();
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
    this.store.set((s) => ({ albumTracks: { ...s.albumTracks, [albumId]: tracks } }));
  }

  private cachePlaylist(playlistId: string, tracks: Track[]): void {
    this.store.set((s) => ({ playlistTracks: { ...s.playlistTracks, [playlistId]: tracks } }));
  }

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
      this.store.set((s) => ({
        playlists: s.playlists.map((p) => (p.id === playlistId ? { ...p, name } : p)),
      }));
      this.persist();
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
      this.store.set((s) => ({
        playlists: s.playlists.map((p) => (p.id === playlistId ? { ...p, songCount: after.length } : p)),
      }));
      this.persist();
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
