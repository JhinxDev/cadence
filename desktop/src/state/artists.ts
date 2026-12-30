/*
 * Artist pages: who the artist is, and every song of theirs. The Cadence server reads a long
 * discography bit by bit, so the list is asked for again until it says it is complete.
 */
import * as cadenceApi from "../api/cadenceClient";
import { demoArtistProfile, demoArtistSongs } from "../api/demoCatalog";
import { errorMessage } from "../api/errors";
import * as subsonicApi from "../api/subsonicClient";
import { Recent } from "../lib/recent";
import { createStore } from "../lib/store";
import type { AlbumCard, ArtistProfile, ArtistSongList, Track, UserAccount } from "../types/cadence";
import type { LibraryController } from "./library";
import type { SessionController } from "./session";

export interface ArtistSongs {
  songs: Track[];
  /** What the server counts, which can be more than are here. */
  total: number;
  /** True while more may still arrive by itself. */
  loading: boolean;
  complete: boolean;
  error: string | null;
}

/** The server is asked again this often, this far apart, while its list is not complete. */
export const MORE_TRIES = 5;
export const MORE_WAIT_MS = 3000;

/** Artists whose answers stay in memory. */
const RECENT_ARTISTS = 30;
/** Albums read at once from Navidrome. */
const ALBUMS_AT_ONCE = 4;

interface Job {
  first: Promise<void>;
  all: Promise<void>;
}

const nameKey = (name: string): string => name.trim().toLowerCase();

/** Keeps the rows that are on screen where they are, and puts new songs at the end. */
export function extendSongs(shown: Track[], next: Track[], complete: boolean): Track[] {
  if (!shown.length) return next;
  const fresh = new Map(next.map((t) => [t.id, t]));
  const known = new Set(shown.map((t) => t.id));
  // Only a complete answer says that a song is gone.
  const kept = shown.filter((t) => !complete || fresh.has(t.id)).map((t) => fresh.get(t.id) ?? t);
  return [...kept, ...next.filter((t) => !known.has(t.id))];
}

/** An older server's artist page: its popular songs first, then the rest of the owned ones. */
function profileSongs(profile: ArtistProfile): Track[] {
  const owned = new Map(profile.library_tracks.map((t) => [nameKey(t.title), t]));
  const popular = profile.top_tracks.map((t) => owned.get(nameKey(t.title)) ?? t);
  const listed = new Set(popular.map((t) => t.id));
  return [...popular, ...profile.library_tracks.filter((t) => !listed.has(t.id))];
}

async function inGroups<T, R>(items: T[], size: number, run: (item: T) => Promise<R>): Promise<R[]> {
  const out: R[] = [];
  for (let from = 0; from < items.length; from += size) {
    out.push(...(await Promise.all(items.slice(from, from + size).map(run))));
  }
  return out;
}

export class ArtistController {
  readonly store = createStore<{ songs: Record<string, ArtistSongs> }>({ songs: {} });
  private profiles = new Recent<ArtistProfile>(RECENT_ARTISTS);
  private recent = new Recent<true>(RECENT_ARTISTS);
  private jobs = new Map<string, Job>();
  private generation = 0;

  constructor(
    private readonly session: SessionController,
    private readonly library: LibraryController
  ) {}

  reset(): void {
    this.generation += 1;
    this.jobs.clear();
    this.profiles.clear();
    this.recent.clear();
    this.store.set({ songs: {} });
  }

  private server(account: UserAccount, feature: "artist_pages" | "artist_songs"): boolean {
    return Boolean(account.bearerToken) && cadenceApi.hasFeature(this.session.capabilities, feature);
  }

  /* ---------------------------------------------------------------- the artist */

  getProfile = (name: string): ArtistProfile | null => this.profiles.get(nameKey(name)) ?? null;

  loadProfile = async (name: string): Promise<ArtistProfile> => {
    const account = this.session.account;
    const generation = this.generation;
    let profile: ArtistProfile;
    if (account?.isDemo) {
      profile = demoArtistProfile(name);
    } else if (account && this.server(account, "artist_pages")) {
      profile = await this.session.withAuthRetry((acct) => cadenceApi.fetchArtistProfile(acct, name));
    } else {
      const card = this.library.store.get().artists.find((a) => nameKey(a.name) === nameKey(name));
      profile = {
        name,
        picture_url: card?.artwork_url ?? null,
        genres: [],
        fans: 0,
        in_library: Boolean(card),
        blocked: false,
        plays: 0,
        library_tracks: [],
        top_tracks: [],
        releases: [],
        related_artists: [],
      };
    }
    if (generation === this.generation) this.profiles.set(nameKey(name), profile);
    return profile;
  };

  /* ---------------------------------------------------------------- their songs */

  getSongs = (name: string): ArtistSongs | undefined => this.store.get().songs[nameKey(name)];

  /** Asks again, showing what is already known. Resolves when the first answer is in. */
  refresh(name: string): Promise<void> {
    return this.request(name).first;
  }

  /** The songs known right now; waits only when there are none yet. */
  async firstSongs(name: string): Promise<Track[]> {
    const known = this.getSongs(name)?.songs;
    if (known?.length) {
      // Refreshed behind what is played.
      void this.refresh(name).catch(() => {});
      return known;
    }
    await this.refresh(name);
    return this.getSongs(name)?.songs ?? [];
  }

  /** Every song, waiting until the list has stopped growing. */
  async allSongs(name: string): Promise<Track[]> {
    const known = this.getSongs(name);
    if (known?.songs.length && !known.loading) return known.songs;
    const job = this.request(name);
    await job.first;
    await job.all;
    return this.getSongs(name)?.songs ?? [];
  }

  removeTrack(trackId: string): void {
    this.store.set((s) => ({
      songs: Object.fromEntries(
        Object.entries(s.songs).map(([key, list]) => [
          key,
          { ...list, songs: list.songs.filter((t) => t.id !== trackId) },
        ])
      ),
    }));
  }

  private put(key: string, patch: Partial<ArtistSongs>): void {
    const dropped = this.recent.set(key, true);
    this.store.set((s) => {
      const before = s.songs[key] ?? { songs: [], total: 0, loading: false, complete: false, error: null };
      const songs = { ...s.songs, [key]: { ...before, ...patch } };
      if (dropped) delete songs[dropped];
      return { songs };
    });
  }

  /** One request at a time per artist; a second caller joins it. */
  private request(name: string): Job {
    const key = nameKey(name);
    const running = this.jobs.get(key);
    if (running) return running;
    const generation = this.generation;
    const stale = () => generation !== this.generation;
    let answered!: () => void;
    let failed!: (reason: unknown) => void;
    const first = new Promise<void>((resolve, reject) => {
      answered = resolve;
      failed = reject;
    });
    // Not every caller waits for the first answer; the error is also kept in the store.
    first.catch(() => {});

    const run = async () => {
      // A list that was already complete is refreshed without saying so.
      this.put(key, { loading: !this.getSongs(name)?.complete, error: null });
      let heard = false;
      for (let tries = 0; tries <= MORE_TRIES; tries += 1) {
        try {
          const list = await this.fetch(name);
          if (stale()) return;
          heard = true;
          const songs = extendSongs(this.getSongs(name)?.songs ?? [], list.songs, list.complete);
          this.put(key, {
            songs,
            total: Math.max(list.total, songs.length),
            complete: list.complete,
            loading: !list.complete && tries < MORE_TRIES,
          });
          answered();
          if (list.complete) return;
        } catch (err) {
          if (stale()) return;
          if (!heard) {
            this.put(key, { loading: false, error: errorMessage(err, "Could not load the songs") });
            failed(err);
            return;
          }
          // What arrived stays; the next try may work.
        }
        if (tries === MORE_TRIES) break;
        await new Promise((resolve) => setTimeout(resolve, MORE_WAIT_MS));
        if (stale()) return;
      }
      this.put(key, { loading: false });
    };

    const all = run().finally(() => {
      answered();
      if (!stale()) this.jobs.delete(key);
    });
    const job = { first, all };
    this.jobs.set(key, job);
    return job;
  }

  private async fetch(name: string): Promise<ArtistSongList> {
    const account = this.session.account;
    if (!account) return { name, songs: [], total: 0, complete: true };
    if (account.isDemo) return demoArtistSongs(name);
    if (this.server(account, "artist_songs")) {
      return this.session.withAuthRetry((acct) => cadenceApi.fetchArtistSongs(acct, name));
    }
    const songs = this.server(account, "artist_pages")
      ? profileSongs(await this.loadProfile(name))
      : await this.fromNavidrome(account, name);
    return { name, songs, total: songs.length, complete: true };
  }

  /** Every song on the artist's albums, newest album first. */
  private async fromNavidrome(account: UserAccount, name: string): Promise<Track[]> {
    const needle = nameKey(name);
    const card = this.library.store.get().artists.find((a) => nameKey(a.name) === needle);
    if (!card) {
      await this.library.loadSongs();
      return this.library.store.get().songs.filter((t) => nameKey(t.artist) === needle);
    }
    const albums = await subsonicApi.fetchArtistAlbums(account, card.id);
    albums.sort((a: AlbumCard, b: AlbumCard) => (b.year ?? 0) - (a.year ?? 0));
    const lists = await inGroups(albums, ALBUMS_AT_ONCE, async (album) => {
      const tracks = await subsonicApi.fetchAlbumTracks(account, album.id);
      // An album by someone else is listed when the artist plays on it: only their songs count.
      return nameKey(album.artist) === needle
        ? tracks
        : tracks.filter((t) => nameKey(t.artist).includes(needle));
    });
    return lists.flat();
  }
}
