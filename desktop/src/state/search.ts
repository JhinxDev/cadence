import * as cadenceApi from "../api/cadenceClient";
import { DEMO_DISCOVERY_TRACKS, DEMO_LIBRARY_TRACKS, DEMO_ARTISTS, DEMO_ALBUMS } from "../api/demoCatalog";
import { errorMessage } from "../api/errors";
import * as subsonicApi from "../api/subsonicClient";
import { createStore } from "../lib/store";
import type { SearchResponse, UserAccount } from "../types/cadence";
import type { HomeController } from "./home";
import type { SessionController } from "./session";

export interface SearchState {
  query: string;
  results: SearchResponse | null;
  suggestions: string[];
  isSearching: boolean;
  error: string | null;
  /** True once Enter was pressed for this query. */
  submitted: boolean;
}

const EMPTY: SearchState = {
  query: "",
  results: null,
  suggestions: [],
  isSearching: false,
  error: null,
  submitted: false,
};

const DEBOUNCE_MS = 220;

function demoResults(query: string): SearchResponse {
  const needle = query.toLowerCase();
  const match = (...values: string[]) => values.some((v) => v.toLowerCase().includes(needle));
  return {
    query,
    library_tracks: DEMO_LIBRARY_TRACKS.filter((t) => match(t.title, t.artist, t.album)),
    discovery_tracks: DEMO_DISCOVERY_TRACKS.filter((t) => match(t.title, t.artist, t.album)),
    library_albums: DEMO_ALBUMS.filter((a) => match(a.title, a.artist)),
    artists: DEMO_ARTISTS.filter((a) => match(a.name)),
  };
}

/**
 * Live results while typing come from the library search and suggestions, which record nothing.
 * The full search, which the server writes to history, runs on Enter.
 */
export class SearchController {
  readonly store = createStore<SearchState>(EMPTY);
  private sequence = 0;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private request: AbortController | null = null;

  constructor(
    private readonly session: SessionController,
    private readonly home: HomeController
  ) {}

  private supersede(): { sequence: number; signal: AbortSignal } {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
    this.request?.abort();
    this.request = new AbortController();
    return { sequence: ++this.sequence, signal: this.request.signal };
  }

  private smart(account: UserAccount): boolean {
    return Boolean(account.bearerToken) && this.session.capabilities.discovery_enabled;
  }

  setQuery = (query: string): void => {
    const state = this.store.get();
    if (query === state.query && (state.results || state.isSearching)) return;
    const { sequence, signal } = this.supersede();
    const trimmed = query.trim();
    if (!trimmed) {
      this.store.set({ ...EMPTY, query });
      return;
    }
    this.store.set({ query, submitted: false, isSearching: true, error: null });
    this.timer = setTimeout(() => {
      this.timer = null;
      void this.run(trimmed, sequence, signal, false);
    }, DEBOUNCE_MS);
  };

  /** Enter: the full search, recorded in history. */
  submit = async (query: string = this.store.get().query): Promise<void> => {
    const trimmed = query.trim();
    if (!trimmed) return;
    const { sequence, signal } = this.supersede();
    this.store.set({ query, submitted: true, isSearching: true, error: null });
    await this.run(trimmed, sequence, signal, true);
    if (sequence === this.sequence) await this.record(trimmed);
  };

  /** A result was opened or played: that is a search worth remembering. */
  openResult = (details: { kind?: string; subtitle?: string | null; artworkUrl?: string | null } = {}): void => {
    const query = this.store.get().query.trim();
    if (query) void this.record(query, details);
  };

  private async record(
    query: string,
    details: { kind?: string; subtitle?: string | null; artworkUrl?: string | null } = {}
  ): Promise<void> {
    const account = this.session.account;
    if (!account || account.isDemo || !this.smart(account)) return;
    try {
      await cadenceApi.recordSearchHistory(account, { query, ...details });
    } catch {
      // History is a convenience; the search itself already worked
      return;
    }
    await this.home.loadSearchHome(true);
  }

  private async fetch(
    query: string,
    signal: AbortSignal,
    full: boolean
  ): Promise<{ results: SearchResponse; suggestions: string[] }> {
    const account = this.session.account;
    if (!account) throw new Error("Not signed in");
    if (account.isDemo) return { results: demoResults(query), suggestions: [] };
    if (!this.smart(account)) {
      return { results: await subsonicApi.searchSubsonic(account, query, signal), suggestions: [] };
    }
    if (full) {
      const results = await this.session.withAuthRetry((acct) =>
        cadenceApi.searchCatalog(acct, query, signal)
      );
      return { results, suggestions: this.store.get().suggestions };
    }
    const [library, suggest] = await Promise.allSettled([
      subsonicApi.searchSubsonic(account, query, signal),
      this.session.withAuthRetry((acct) => cadenceApi.searchSuggest(acct, query, signal)),
    ]);
    if (library.status === "rejected" && suggest.status === "rejected") throw suggest.reason;
    const found = library.status === "fulfilled" ? library.value : null;
    const hints = suggest.status === "fulfilled" ? suggest.value : null;
    const libraryTracks = found?.library_tracks ?? hints?.top_tracks.filter((t) => t.in_library) ?? [];
    const names = new Set<string>();
    const artists = [...(hints?.top_artists ?? []), ...(found?.artists ?? [])].filter((artist) => {
      const key = artist.name.trim().toLowerCase();
      if (names.has(key)) return false;
      names.add(key);
      return true;
    });
    return {
      results: {
        query,
        library_tracks: libraryTracks,
        discovery_tracks: hints?.top_tracks.filter((t) => !t.in_library) ?? [],
        library_albums: found?.library_albums ?? [],
        artists,
      },
      suggestions: hints?.suggestions ?? [],
    };
  }

  private async run(query: string, sequence: number, signal: AbortSignal, full: boolean): Promise<void> {
    try {
      const { results, suggestions } = await this.fetch(query, signal, full);
      if (sequence !== this.sequence) return;
      this.store.set({ results, suggestions, isSearching: false, error: null });
    } catch (err) {
      if (sequence !== this.sequence) return;
      // Old results for another query would be misleading next to an error.
      this.store.set({
        results: null,
        suggestions: [],
        isSearching: false,
        error: errorMessage(err, "Search failed"),
      });
    }
  }

  clear = (): void => {
    this.supersede();
    this.store.set(EMPTY);
  };
}
