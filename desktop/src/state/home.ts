import * as cadenceApi from "../api/cadenceClient";
import { DEMO_DISCOVERY_TRACKS, DEMO_HOME_FEED, DEMO_LIBRARY_TRACKS, DEMO_SEARCH_HOME } from "../api/demoCatalog";
import * as subsonicApi from "../api/subsonicClient";
import { errorMessage } from "../api/errors";
import { Recent } from "../lib/recent";
import { readJson, scopedKey, STORAGE_KEYS, writeJson } from "../lib/storage";
import { createStore } from "../lib/store";
import type {
  AlbumCard,
  HomeFeed,
  MixCard,
  MixDetail,
  MixStyle,
  RadioMode,
  SearchHomeResponse,
  Track,
  UserAccount,
} from "../types/cadence";
import type { ListenNotice } from "../playback/playbackController";
import type { SessionController } from "./session";

export interface HomeState {
  selectedMood: string;
  feeds: Record<string, HomeFeed>;
  /** The feed on screen: the selected mood's, or the previous one while it loads. */
  homeFeed: HomeFeed | null;
  isLoadingHome: boolean;
  searchHome: SearchHomeResponse | null;
}

export interface MixOptions {
  mode?: RadioMode;
  style?: MixStyle;
  forceRefresh?: boolean;
}

const EMPTY: HomeState = {
  selectedMood: "All",
  feeds: {},
  homeFeed: null,
  isLoadingHome: false,
  searchHome: null,
};

const STYLE_LABELS: Record<MixStyle, string> = {
  natural: "Mixed",
  deep_cuts: "Deep cuts",
  upbeat: "High energy",
  chill: "Chill down",
};

export function localDay(now = new Date()): string {
  return `${now.getFullYear()}-${now.getMonth() + 1}-${now.getDate()}`;
}

/** Orders tracks for a mix style, then keeps the same artist from playing twice in a row. */
export function sequenceTracks(tracks: Track[], style: MixStyle): Track[] {
  const remaining = [...tracks];
  if (style === "deep_cuts") {
    remaining.sort((a, b) => (a.play_count ?? 0) - (b.play_count ?? 0));
  } else if (style === "upbeat") {
    remaining.sort((a, b) => (b.bpm ?? 110) - (a.bpm ?? 110));
  } else if (style === "chill") {
    remaining.sort((a, b) => (a.bpm ?? 95) - (b.bpm ?? 95));
  } else {
    for (let i = remaining.length - 1; i > 0; i -= 1) {
      const j = Math.floor(Math.random() * (i + 1));
      [remaining[i], remaining[j]] = [remaining[j], remaining[i]];
    }
  }
  const spaced: Track[] = [];
  while (remaining.length > 0) {
    const lastArtist = spaced[spaced.length - 1]?.artist.trim().toLowerCase() ?? "";
    const nextIdx = remaining.findIndex((t) => t.artist.trim().toLowerCase() !== lastArtist);
    spaced.push(remaining.splice(nextIdx >= 0 ? nextIdx : 0, 1)[0]);
  }
  return spaced;
}

/** Home for a plain Navidrome server, built from /rest answers. */
async function directFeed(account: UserAccount): Promise<HomeFeed> {
  const [recent, newest, randomSongs] = await Promise.all([
    subsonicApi.fetchAlbums(account, "recent", 16),
    subsonicApi.fetchAlbums(account, "newest", 16),
    subsonicApi.fetchRandomSongs(account, 12).catch(() => []),
  ]);
  const art = (albums: AlbumCard[]) =>
    albums
      .map((a) => a.artwork_url)
      .filter((u): u is string => Boolean(u))
      .slice(0, 4);
  const mixes: MixCard[] = [
    {
      id: "library-shuffle",
      title: "Library Shuffle",
      subtitle: "Random songs from your library",
      accent_hex: "#7C5CFF",
      track_count: Math.max(20, randomSongs.length),
      artwork_urls: art(recent),
      badge: "LIBRARY RADIO",
    },
    {
      id: "library-replay",
      title: "Liked songs mix",
      subtitle: "Songs you have liked",
      accent_hex: "#FF3B5C",
      track_count: 25,
      artwork_urls: art([...recent].reverse()),
      badge: "YOUR LIBRARY",
    },
    {
      id: "library-recent",
      title: "Recently added mix",
      subtitle: "Songs from your newest albums",
      accent_hex: "#F59E0B",
      track_count: 20,
      artwork_urls: art(newest),
      badge: "RECENTLY ADDED",
    },
  ];
  return {
    mood: "All",
    moods: ["All"],
    speed_dial: recent.slice(0, 8).map((a) => ({
      id: a.id,
      kind: "album",
      title: a.title,
      subtitle: a.artist,
      artwork_url: a.artwork_url,
      target_id: a.id,
      tracks: [],
    })),
    quick_picks: randomSongs.slice(0, 10),
    made_for_you: mixes,
    listen_again: recent,
    recommended_artists: [],
    new_in_library: newest,
  };
}

interface SavedHome {
  feeds: Record<string, HomeFeed>;
  day: string;
}

/** Home, mixes and the search start page. */
export class HomeController {
  readonly store = createStore<HomeState>(EMPTY);
  private storageKey: string | null = null;
  private generation = 0;
  private requests: Record<string, number> = {};
  private day = "";
  private searchHomeAt = 0;
  private mixes = new Recent<MixDetail>(30);
  /** Songs a like put under "Worth saving", so taking the like back takes them out again. */
  private likedIntoWorthSaving = new Set<string>();

  constructor(
    private readonly session: SessionController,
    private readonly notify: (message: string) => void,
    private readonly isExcluded: (trackId: string) => boolean
  ) {}

  open(account: string): void {
    this.close();
    if (account === "demo") return;
    this.storageKey = scopedKey(STORAGE_KEYS.content, account) + ".home";
    let saved = readJson<SavedHome | null>(this.storageKey, null);
    if (!saved) {
      // v0.5 kept the feeds in the shared content snapshot.
      const legacy = readJson<{ homeFeedsByMood?: Record<string, HomeFeed> } | null>(
        scopedKey(STORAGE_KEYS.content, account),
        null
      );
      if (legacy?.homeFeedsByMood) saved = { feeds: legacy.homeFeedsByMood, day: "" };
    }
    if (!saved) return;
    this.day = saved.day;
    this.store.set({ feeds: saved.feeds, homeFeed: saved.feeds.All ?? null });
  }

  close(): void {
    this.generation += 1;
    this.storageKey = null;
    this.requests = {};
    this.day = "";
    this.searchHomeAt = 0;
    this.mixes.clear();
    this.likedIntoWorthSaving.clear();
    this.store.set(EMPTY);
  }

  private setFeed(mood: string, feed: HomeFeed): void {
    this.store.set((s) => ({
      feeds: { ...s.feeds, [mood]: feed },
      homeFeed: s.selectedMood === mood ? feed : s.homeFeed,
    }));
    if (this.storageKey) writeJson(this.storageKey, { feeds: this.store.get().feeds, day: this.day });
  }

  selectMood = (mood: string): void => {
    const feed = this.store.get().feeds[mood];
    this.store.set({ selectedMood: mood, ...(feed ? { homeFeed: feed } : {}) });
    void this.load(mood);
  };

  /** Loads one mood. The answer only shows if that mood is still selected. */
  async load(mood = this.store.get().selectedMood, refresh = false): Promise<void> {
    const account = this.session.account;
    if (!account) return;
    if (account.isDemo) {
      this.setFeed(mood, DEMO_HOME_FEED);
      return;
    }
    const generation = this.generation;
    const request = (this.requests[mood] ?? 0) + 1;
    this.requests[mood] = request;
    const stale = () => generation !== this.generation || request !== this.requests[mood];
    this.store.set({ isLoadingHome: true });
    try {
      const smart = this.session.capabilities.discovery_enabled && account.bearerToken;
      const feed = smart
        ? await this.session.withAuthRetry((acct) => cadenceApi.fetchHome(acct, mood, refresh))
        : await directFeed(account);
      if (stale()) return;
      this.day = localDay();
      if (smart) this.setFeed(mood, feed);
      else this.setFeed(this.store.get().selectedMood, feed);
    } catch (err) {
      if (!stale()) this.notify(errorMessage(err, "Could not load Home"));
    } finally {
      if (generation === this.generation) this.store.set({ isLoadingHome: false });
    }
  }

  /** Home is rebuilt when the day changes, not after every play. */
  ensureFreshDay(): void {
    if (!this.day || this.day === localDay() || !this.session.account) return;
    this.day = localDay();
    this.mixes.clear();
    const { selectedMood, feeds } = this.store.get();
    const current = feeds[selectedMood];
    this.store.set({ feeds: current ? { [selectedMood]: current } : {} });
    void this.load(selectedMood);
    void this.loadSearchHome(true);
  }

  /** Updates only the recent items, without asking the server to rebuild Home. */
  noteListened(notice: ListenNotice): void {
    const { track, kind } = notice;
    this.store.set((s) => {
      const feed = s.homeFeed;
      if (!feed) return {};
      const itemId = `track:${track.id}`;
      const others = feed.speed_dial.filter((item) => item.id !== itemId && item.target_id !== track.id);
      const speed_dial =
        kind === "skipped"
          ? others
          : [
              {
                id: itemId,
                kind: "track" as const,
                title: track.title,
                subtitle: track.artist,
                artwork_url: track.artwork_url,
                target_id: track.id,
                tracks: [track],
                badge: "RECENT",
                reason: "Just played",
              },
              ...others,
            ].slice(0, 16);
      const updated = { ...feed, speed_dial };
      const feeds = Object.fromEntries(
        Object.entries(s.feeds).map(([mood, value]) => [mood, value === feed ? updated : value])
      );
      return { homeFeed: updated, feeds };
    });
  }

  private rewrite(change: (feed: HomeFeed) => HomeFeed): void {
    this.store.set((s) => ({
      homeFeed: s.homeFeed ? change(s.homeFeed) : null,
      feeds: Object.fromEntries(Object.entries(s.feeds).map(([mood, feed]) => [mood, change(feed)])),
    }));
  }

  removeWorthSaving(trackId: string): void {
    this.rewrite((feed) => ({
      ...feed,
      worth_saving: (feed.worth_saving ?? []).filter((t) => t.id !== trackId),
    }));
  }

  /** A liked song that is not saved heads "Worth saving" at once, as the server will list it. */
  setLikedForLater(track: Track, liked: boolean): void {
    if (!liked) {
      if (this.likedIntoWorthSaving.delete(track.id)) this.removeWorthSaving(track.id);
      return;
    }
    if (this.store.get().homeFeed?.worth_saving?.some((t) => t.id === track.id)) return;
    this.likedIntoWorthSaving.add(track.id);
    this.rewrite((feed) => ({
      ...feed,
      worth_saving: [track, ...(feed.worth_saving ?? []).filter((t) => t.id !== track.id)],
    }));
  }

  removeTrack(trackId: string): void {
    this.rewrite((feed) => ({
      ...feed,
      quick_picks: feed.quick_picks.filter((t) => t.id !== trackId),
      worth_saving: (feed.worth_saving ?? []).filter((t) => t.id !== trackId),
      speed_dial: feed.speed_dial.filter((item) => item.target_id !== trackId),
    }));
    this.mixes.update((detail) => ({ ...detail, tracks: detail.tracks.filter((t) => t.id !== trackId) }));
  }

  /* ---------------------------------------------------------------- search start page */

  loadSearchHome = async (force = false): Promise<void> => {
    const account = this.session.account;
    if (!account) return;
    if (account.isDemo) {
      this.store.set({ searchHome: this.store.get().searchHome ?? DEMO_SEARCH_HOME });
      return;
    }
    if (!this.session.capabilities.discovery_enabled || !account.bearerToken) return;
    if (!force && this.searchHomeAt > 0 && Date.now() - this.searchHomeAt < 60_000) return;
    const generation = this.generation;
    try {
      const searchHome = await this.session.withAuthRetry((acct) => cadenceApi.fetchSearchHome(acct));
      if (generation !== this.generation) return;
      this.searchHomeAt = Date.now();
      this.store.set({ searchHome });
    } catch {
      // Keep the previous page
    }
  };

  clearSearchHistory = async (query?: string): Promise<void> => {
    const account = this.session.account;
    if (!account) return;
    const previous = this.store.get().searchHome;
    if (previous) {
      this.store.set({
        searchHome: {
          ...previous,
          recent_searches: query ? previous.recent_searches.filter((r) => r.query !== query) : [],
        },
      });
    }
    if (account.isDemo || !this.session.capabilities.discovery_enabled || !account.bearerToken) return;
    try {
      await cadenceApi.clearSearchHistory(account, query);
    } catch (err) {
      this.notify(errorMessage(err, "Could not clear the search history"));
    }
    await this.loadSearchHome(true);
  };

  /* ---------------------------------------------------------------- mixes */

  private mixKey(mixId: string, mood: string, options?: MixOptions): string {
    return `${mixId}|${mood}|${options?.mode ?? "default"}|${options?.style ?? "natural"}`;
  }

  private usable(detail: MixDetail): MixDetail {
    return { ...detail, tracks: detail.tracks.filter((t) => !this.isExcluded(t.id)) };
  }

  getCachedMixDetail = (
    mixId: string,
    mood = this.store.get().selectedMood,
    options?: { mode?: RadioMode; style?: MixStyle }
  ): MixDetail | null => {
    const cached = this.mixes.get(this.mixKey(mixId, mood, options));
    return cached ? this.usable(cached) : null;
  };

  loadMixDetail = async (
    mixId: string,
    mood = this.store.get().selectedMood,
    options?: MixOptions
  ): Promise<MixDetail> => {
    const mode = options?.mode;
    const style: MixStyle = options?.style ?? "natural";
    const account = this.session.account;
    const card: MixCard = this.store.get().homeFeed?.made_for_you.find((m) => m.id === mixId) ?? {
      id: mixId,
      title: mixId,
      subtitle: "A mix for you",
      accent_hex: "#FF3B5C",
      track_count: 0,
      artwork_urls: [],
      badge: "MADE FOR YOU",
    };
    if (!account) return this.getCachedMixDetail(mixId, mood, options) ?? { mix: card, tracks: [] };

    const generation = this.generation;
    let detail: MixDetail;
    if (account.isDemo) {
      const effectiveMode: RadioMode =
        mode ??
        (card.kind === "discovery" || mixId === "discover-mix" || mixId === "new-releases"
          ? "discover"
          : mixId === "replay-mix" || mixId === "forgotten-favorites"
            ? "familiar"
            : "balanced");
      const pool =
        effectiveMode === "discover"
          ? DEMO_DISCOVERY_TRACKS
          : effectiveMode === "familiar"
            ? DEMO_LIBRARY_TRACKS
            : [...DEMO_LIBRARY_TRACKS, ...DEMO_DISCOVERY_TRACKS];
      const tracks = sequenceTracks(pool, style);
      const libraryPct = tracks.length
        ? Math.round((tracks.filter((t) => t.in_library).length / tracks.length) * 100)
        : 0;
      detail = {
        mix: card,
        tracks,
        mode: effectiveMode,
        style,
        library_ratio: libraryPct / 100,
        insights_note: `${STYLE_LABELS[style]} · ${libraryPct}% Library / ${100 - libraryPct}% Discovery`,
        generated_at: Math.floor(Date.now() / 1000),
      };
    } else if (!this.session.capabilities.discovery_enabled || !account.bearerToken) {
      let list: Track[];
      if (mixId === "library-replay") {
        const starred = await subsonicApi.fetchStarredTracks(account).catch(() => []);
        list = starred.length ? starred : await subsonicApi.fetchRandomSongs(account, 25);
      } else if (mixId === "library-recent") {
        const albums = await subsonicApi.fetchAlbums(account, "newest", 4);
        const lists = await Promise.all(
          albums.map((album) => subsonicApi.fetchAlbumTracks(account, album.id).catch(() => []))
        );
        list = lists.flat().slice(0, 30);
      } else {
        list = await subsonicApi.fetchRandomSongs(account, 25);
      }
      detail = {
        mix: card,
        tracks: sequenceTracks(list, style),
        mode: "familiar",
        style,
        library_ratio: 1,
        insights_note: "Direct Navidrome · 100% Library",
        generated_at: Math.floor(Date.now() / 1000),
      };
    } else {
      detail = await this.session.withAuthRetry((acct) =>
        cadenceApi.fetchMix(acct, mixId, mood, Boolean(options?.forceRefresh), new Date().getHours(), {
          mode,
          style,
        })
      );
    }
    if (generation === this.generation) this.mixes.set(this.mixKey(mixId, mood, options), detail);
    return this.usable(detail);
  };

  loadMixTracks = async (mixId: string, mood?: string, forceRefresh = false): Promise<Track[]> =>
    (await this.loadMixDetail(mixId, mood, { forceRefresh })).tracks;
}
