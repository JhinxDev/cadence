import { createStore } from "../lib/store";
import type { AlbumCard, MixCard, PlaylistSummary, Release } from "../types/cadence";

export type AppRoute =
  | { view: "home" }
  | { view: "discover" }
  | { view: "library" }
  | { view: "search" }
  | { view: "stats" }
  | { view: "settings" }
  | { view: "mix"; mix: MixCard }
  | { view: "album"; album: AlbumCard }
  | { view: "release"; release: Release }
  | { view: "artist"; name: string }
  | { view: "playlist"; playlist: PlaylistSummary };

export interface HistoryEntry {
  key: number;
  route: AppRoute;
  /** Search text, library tab, filter: restored with the page. */
  state: Record<string, unknown>;
  scrollTop: number;
}

export interface RouterState {
  route: AppRoute;
  entry: HistoryEntry;
  canGoBack: boolean;
  canGoForward: boolean;
}

const LIMIT = 50;

function routeId(route: AppRoute): string {
  if (route.view === "mix") return `mix:${route.mix.id}`;
  if (route.view === "album") return `album:${route.album.id}`;
  if (route.view === "release") return `release:${route.release.id}`;
  if (route.view === "artist") return `artist:${route.name.toLowerCase()}`;
  if (route.view === "playlist") return `playlist:${route.playlist.id}`;
  return route.view;
}

/** A history stack with per-page state and scroll position. */
export class Router {
  private entries: HistoryEntry[] = [{ key: 0, route: { view: "home" }, state: {}, scrollTop: 0 }];
  private index = 0;
  private nextKey = 1;
  readonly store = createStore<RouterState>(this.snapshot());

  private snapshot(): RouterState {
    const entry = this.entries[this.index];
    return {
      route: entry.route,
      entry,
      canGoBack: this.index > 0,
      canGoForward: this.index < this.entries.length - 1,
    };
  }

  private publish(): void {
    this.store.set(this.snapshot());
  }

  /** `state` presets the page: the library tab to show, for example. */
  navigate = (route: AppRoute, options: { replace?: boolean; state?: Record<string, unknown> } = {}): void => {
    const current = this.entries[this.index];
    const preset = options.state ?? {};
    if (options.replace || routeId(route) === routeId(current.route)) {
      const same = routeId(route) === routeId(current.route);
      this.entries[this.index] = same
        ? { ...current, route, state: { ...current.state, ...preset } }
        : { key: this.nextKey++, route, state: preset, scrollTop: 0 };
    } else {
      this.entries = this.entries.slice(0, this.index + 1);
      this.entries.push({ key: this.nextKey++, route, state: preset, scrollTop: 0 });
      if (this.entries.length > LIMIT) this.entries.shift();
      this.index = this.entries.length - 1;
    }
    this.publish();
  };

  back = (): boolean => {
    if (this.index === 0) return false;
    this.index -= 1;
    this.publish();
    return true;
  };

  forward = (): boolean => {
    if (this.index >= this.entries.length - 1) return false;
    this.index += 1;
    this.publish();
    return true;
  };

  getPageState<T>(name: string, fallback: T): T {
    const value = this.entries[this.index].state[name];
    return value === undefined ? fallback : (value as T);
  }

  setPageState = (name: string, value: unknown): void => {
    const current = this.entries[this.index];
    if (Object.is(current.state[name], value)) return;
    this.entries[this.index] = { ...current, state: { ...current.state, [name]: value } };
    this.publish();
  };

  /** Recorded while scrolling; it does not re-render anything. */
  saveScroll = (key: number, scrollTop: number): void => {
    const entry = this.entries.find((item) => item.key === key);
    if (entry) entry.scrollTop = scrollTop;
  };

  reset = (): void => {
    this.entries = [{ key: this.nextKey++, route: { view: "home" }, state: {}, scrollTop: 0 }];
    this.index = 0;
    this.publish();
  };
}
