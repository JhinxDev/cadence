import * as cadenceApi from "../api/cadenceClient";
import { DEMO_DISCOVERY_TRACKS } from "../api/demoCatalog";
import { errorMessage } from "../api/errors";
import * as subsonicApi from "../api/subsonicClient";
import { createStore } from "../lib/store";
import type { Track } from "../types/cadence";
import type { SessionController } from "./session";

export interface RelatedState {
  trackId: string | null;
  status: "idle" | "loading" | "ready" | "empty" | "error";
  tracks: Track[];
  error: string | null;
}

const EMPTY: RelatedState = { trackId: null, status: "idle", tracks: [], error: null };

/** Songs like the current one. It only reads: no radio session is created to show a list. */
export class RelatedController {
  readonly store = createStore<RelatedState>(EMPTY);
  private cache = new Map<string, Track[]>();
  private request: AbortController | null = null;

  constructor(
    private readonly session: SessionController,
    private readonly cachedDiscover: () => Track[] | null
  ) {}

  private show(trackId: string, tracks: Track[]): void {
    const others = tracks.filter((t) => t.id !== trackId).slice(0, 25);
    this.store.set({ trackId, status: others.length ? "ready" : "empty", tracks: others, error: null });
  }

  private async fetch(track: Track, signal: AbortSignal): Promise<Track[]> {
    const account = this.session.account;
    if (!account) return [];
    if (account.isDemo) return DEMO_DISCOVERY_TRACKS;
    const radio = this.cachedDiscover();
    if (radio?.length) return radio;
    const caps = this.session.capabilities;
    if (account.bearerToken && cadenceApi.hasFeature(caps, "artist_pages")) {
      const profile = await this.session.withAuthRetry((acct) =>
        cadenceApi.fetchArtistProfile(acct, track.artist, signal)
      );
      return [...profile.top_tracks, ...profile.library_tracks].filter(
        (t, i, all) => all.findIndex((other) => other.id === t.id) === i
      );
    }
    if (account.bearerToken && caps.discovery_enabled) {
      return (
        await this.session.withAuthRetry((acct) => cadenceApi.searchSuggest(acct, track.artist, signal))
      ).top_tracks;
    }
    return subsonicApi.fetchSimilarSongs(account, track.navidrome_id ?? track.id, 20, signal);
  }

  /** One request per song; choosing another song cancels it. */
  load = async (track: Track | null): Promise<void> => {
    const current = this.store.get();
    if (track && current.trackId === track.id && current.status !== "error") return;
    this.request?.abort();
    if (!track) {
      this.store.set(EMPTY);
      return;
    }
    const cached = this.cache.get(track.id);
    if (cached) {
      this.show(track.id, cached);
      return;
    }
    const request = new AbortController();
    this.request = request;
    this.store.set({ trackId: track.id, status: "loading", tracks: [], error: null });
    try {
      const tracks = await this.fetch(track, request.signal);
      if (request.signal.aborted) return;
      this.cache.set(track.id, tracks);
      this.show(track.id, tracks);
    } catch (err) {
      if (request.signal.aborted) return;
      this.store.set({ trackId: track.id, status: "error", tracks: [], error: errorMessage(err, "Could not load related songs") });
    }
  };

  reset(): void {
    this.request?.abort();
    this.cache.clear();
    this.store.set(EMPTY);
  }
}
