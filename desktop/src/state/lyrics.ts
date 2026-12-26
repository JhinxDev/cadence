import * as cadenceApi from "../api/cadenceClient";
import { DEMO_LYRICS } from "../api/demoCatalog";
import { CadenceHttpError, errorMessage } from "../api/errors";
import * as subsonicApi from "../api/subsonicClient";
import { createStore } from "../lib/store";
import type { LyricsResponse, Track } from "../types/cadence";
import type { SessionController } from "./session";

export type LyricsStatus = "idle" | "loading" | "ready" | "empty" | "error";

export interface LyricsState {
  trackId: string | null;
  status: LyricsStatus;
  lyrics: LyricsResponse | null;
  error: string | null;
}

const EMPTY: LyricsState = { trackId: null, status: "idle", lyrics: null, error: null };

export class LyricsController {
  readonly store = createStore<LyricsState>(EMPTY);
  private cache = new Map<string, LyricsResponse | null>();
  private request: AbortController | null = null;

  constructor(private readonly session: SessionController) {}

  private show(trackId: string, lyrics: LyricsResponse | null): void {
    const hasText = Boolean(lyrics && (lyrics.lines.length || lyrics.plain_text?.trim()));
    this.store.set({ trackId, status: hasText ? "ready" : "empty", lyrics: hasText ? lyrics : null, error: null });
  }

  private async fetch(track: Track, signal: AbortSignal): Promise<LyricsResponse | null> {
    const account = this.session.account;
    if (!account) return null;
    if (account.isDemo) return DEMO_LYRICS;
    if (this.session.capabilities.lyrics_enabled && account.bearerToken) {
      try {
        return await this.session.withAuthRetry((acct) => cadenceApi.fetchLyrics(acct, track, signal));
      } catch (err) {
        if (err instanceof CadenceHttpError && err.status === 404) return null;
        throw err;
      }
    }
    return subsonicApi.fetchSubsonicLyrics(account, track, signal);
  }

  load = async (track: Track | null): Promise<void> => {
    const current = this.store.get();
    if (track && current.trackId === track.id && current.status !== "error") return;
    this.request?.abort();
    if (!track) {
      this.store.set(EMPTY);
      return;
    }
    if (this.cache.has(track.id)) {
      this.show(track.id, this.cache.get(track.id) ?? null);
      return;
    }
    const request = new AbortController();
    this.request = request;
    this.store.set({ trackId: track.id, status: "loading", lyrics: null, error: null });
    try {
      const lyrics = await this.fetch(track, request.signal);
      if (request.signal.aborted) return;
      this.cache.set(track.id, lyrics);
      this.show(track.id, lyrics);
    } catch (err) {
      if (request.signal.aborted) return;
      this.store.set({ trackId: track.id, status: "error", lyrics: null, error: errorMessage(err, "Lyrics could not be loaded") });
    }
  };

  reset(): void {
    this.request?.abort();
    this.cache.clear();
    this.store.set(EMPTY);
  }
}
