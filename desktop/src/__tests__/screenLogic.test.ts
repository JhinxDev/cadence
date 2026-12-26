/* What the screens decide without drawing anything. */
import { afterEach, describe, expect, it, vi } from "vitest";
import { placeMenu } from "../components/ui/Menu";
import { tidy, type MenuEntry } from "../components/ui/menuStore";
import { bestMatch } from "../components/pages/SearchPage";
import { niceMax } from "../components/pages/charts";
import { minuteBars } from "../components/pages/StatsPage";
import { lineAt } from "../components/panel/LyricsView";
import { buildRows, fitColumns, nextSort, NO_SELECTION, selectAt } from "../components/table/tableModel";
import { handleShortcut, type ShortcutTarget } from "../state/keyboard";
import { createStore } from "../lib/store";
import type { DownloadManager } from "../state/downloads";
import type { LibraryController } from "../state/library";
import { newestLikesFirst, planLikedOffline, watchLikedOffline, type LikedOfflineInput } from "../state/likedOffline";
import type { Settings } from "../state/settings";
import { Router } from "../state/router";
import { UiController } from "../state/ui";
import type { CachedTrackRecord } from "../types/cadence";
import { idsOf, makeTrack, settle } from "./helpers";

const keys = ["a", "b", "c", "d", "e"];
const chosen = (s: { keys: ReadonlySet<string> }) => [...s.keys].sort();

describe("song table selection and sorting", () => {
  it("selects one, toggles with Ctrl and takes a range with Shift from the anchor", () => {
    let selection = selectAt(NO_SELECTION, keys, 1);
    expect(chosen(selection)).toEqual(["b"]);
    selection = selectAt(selection, keys, 3, { range: true });
    expect(chosen(selection)).toEqual(["b", "c", "d"]);
    selection = selectAt(selection, keys, 0, { range: true });
    expect(chosen(selection)).toEqual(["a", "b"]);
    selection = selectAt(selection, keys, 4, { toggle: true });
    expect(chosen(selection)).toEqual(["a", "b", "e"]);
    selection = selectAt(selection, keys, 4, { toggle: true });
    expect(chosen(selection)).toEqual(["a", "b"]);
  });

  it("keeps the place in the list it sorted, so queue and playlist edits hit the right song", () => {
    const list = [makeTrack("1", { title: "Cedar" }), makeTrack("2", { title: "Alder" }), makeTrack("3", { title: "Birch" })];
    const rows = buildRows(list, { key: "title", reversed: false });
    expect(rows.map((r) => r.track.title)).toEqual(["Alder", "Birch", "Cedar"]);
    expect(rows.map((r) => r.index)).toEqual([1, 2, 0]);
    expect(buildRows(list, { key: "title", reversed: true }).map((r) => r.index)).toEqual([0, 2, 1]);
  });

  it("sorts, reverses, then goes back to the list's own order where there is one", () => {
    const first = nextSort(null, "album", true);
    expect(first).toEqual({ key: "album", reversed: false });
    const second = nextSort(first, "album", true);
    expect(second).toEqual({ key: "album", reversed: true });
    expect(nextSort(second, "album", true)).toBeNull();
    expect(nextSort(second, "album", false)).toEqual({ key: "album", reversed: false });
  });

  it("drops columns as the list gets narrower", () => {
    const wanted = ["album", "plays", "added", "duration"] as const;
    expect(fitColumns(1200, wanted).columns).toEqual(["album", "plays", "added", "duration"]);
    expect(fitColumns(750, wanted).columns).toEqual(["album", "plays", "duration"]);
    expect(fitColumns(600, wanted).columns).toEqual(["album", "duration"]);
    expect(fitColumns(360, wanted).columns).toEqual(["duration"]);
  });
});

describe("menus, search, lyrics and charts", () => {
  it("keeps a menu inside the window, opening upwards near the bottom edge", () => {
    const size = { width: 200, height: 300 };
    const view = { width: 1000, height: 700 };
    const below = placeMenu({ top: 80, bottom: 100, left: 50, right: 70 }, size, view);
    expect(below).toEqual({ left: 50, top: 100 });
    const corner = placeMenu({ top: 660, bottom: 680, left: 960, right: 980 }, size, view);
    expect(corner.top + size.height).toBeLessThanOrEqual(view.height);
    expect(corner.left + size.width).toBeLessThanOrEqual(view.width);
    expect(corner.top).toBeLessThan(660);
  });

  it("never starts, ends or doubles up a menu on a separator", () => {
    const item = (label: string) => ({ label });
    const entries: MenuEntry[] = [null, item("a"), null, null, item("b"), null];
    expect(tidy(entries).map((e) => e?.label ?? "-")).toEqual(["a", "-", "b"]);
  });

  it("puts a named artist first in search, then an album named like the query, else a song", () => {
    const artist = { id: "1", name: "Marlowe Vale", reason: "", in_library: true };
    const album = { id: "2", title: "Night Kitchen", artist: "Marlowe Vale", song_count: 8 };
    const song = makeTrack("3", { title: "Copper Pan" });
    expect(bestMatch("marl", [song], [artist], [album])?.kind).toBe("artist");
    expect(bestMatch("night", [song], [], [album])?.kind).toBe("album");
    expect(bestMatch("copper", [song], [], [])?.kind).toBe("song");
    expect(bestMatch("zzz", [], [], [])).toBeNull();
  });

  it("finds the line being sung", () => {
    const lines = [{ time_ms: 1000, text: "a" }, { time_ms: 5000, text: "b" }];
    expect(lineAt(lines, 0)).toBe(-1);
    expect(lineAt(lines, 1000)).toBe(0);
    expect(lineAt(lines, 9000)).toBe(1);
  });

  it("rounds a chart's top and groups a year into weeks", () => {
    expect(niceMax(0)).toBe(1);
    expect(niceMax(83)).toBe(100);
    expect(niceMax(180)).toBe(200);
    const days = Array.from({ length: 14 }, (_, i) => ({ date: `2026-03-${String(i + 1).padStart(2, "0")}`, minutes: 10, plays: 1 }));
    expect(minuteBars(days, "year").map((b) => b.value)).toEqual([70, 70]);
    expect(minuteBars(days, "month")).toHaveLength(14);
  });
});

describe("window shortcuts", () => {
  const target = (patch: Partial<ShortcutTarget> = {}) => {
    const spies = {
      signedIn: () => true,
      overlayOpen: () => false,
      isNowPlayingOpen: () => false,
      isPanelOpen: () => false,
      closeNowPlaying: vi.fn(),
      closePanel: vi.fn(),
      toggleQueue: vi.fn(),
      search: vi.fn(),
      back: vi.fn(),
      forward: vi.fn(),
      togglePlayPause: vi.fn(),
      next: vi.fn(),
      previous: vi.fn(),
      changeVolume: vi.fn(),
      likeCurrent: vi.fn(),
    };
    return { ...spies, ...patch } as typeof spies;
  };
  const press = (app: ShortcutTarget, init: KeyboardEventInit, on: Element = document.body) => {
    const event = new KeyboardEvent("keydown", { bubbles: true, cancelable: true, ...init });
    Object.defineProperty(event, "target", { value: on });
    handleShortcut(event, app);
    return event;
  };

  it("covers the keys of DESIGN.md", () => {
    const app = target();
    press(app, { key: "k", ctrlKey: true });
    press(app, { key: " ", code: "Space" });
    press(app, { key: "ArrowRight", ctrlKey: true });
    press(app, { key: "ArrowLeft", ctrlKey: true });
    press(app, { key: "ArrowUp", ctrlKey: true });
    press(app, { key: "ArrowDown", ctrlKey: true });
    press(app, { key: "l" });
    press(app, { key: "q" });
    expect(app.search).toHaveBeenCalledTimes(1);
    expect(app.togglePlayPause).toHaveBeenCalledTimes(1);
    expect(app.next).toHaveBeenCalledTimes(1);
    expect(app.previous).toHaveBeenCalledTimes(1);
    expect(app.changeVolume.mock.calls).toEqual([[0.05], [-0.05]]);
    expect(app.likeCurrent).toHaveBeenCalledTimes(1);
    expect(app.toggleQueue).toHaveBeenCalledTimes(1);
  });

  it("closes full screen before the panel, and leaves open menus and typing alone", () => {
    const both = target({ isNowPlayingOpen: () => true, isPanelOpen: () => true });
    press(both, { key: "Escape" });
    expect(both.closeNowPlaying).toHaveBeenCalled();
    expect(both.closePanel).not.toHaveBeenCalled();

    const covered = target({ overlayOpen: () => true });
    press(covered, { key: "q" });
    press(covered, { key: " ", code: "Space" });
    expect(covered.toggleQueue).not.toHaveBeenCalled();
    expect(covered.togglePlayPause).not.toHaveBeenCalled();

    const typing = target();
    const input = document.createElement("input");
    press(typing, { key: "q" }, input);
    press(typing, { key: "l" }, input);
    press(typing, { key: " ", code: "Space" }, input);
    expect(typing.toggleQueue).not.toHaveBeenCalled();
    expect(typing.likeCurrent).not.toHaveBeenCalled();
    expect(typing.togglePlayPause).not.toHaveBeenCalled();
  });
});

describe("keeping liked songs on this computer", () => {
  const cached = (id: string, automatic: boolean, byteSize = 1_000_000) =>
    ({ id, automatic, byteSize }) as CachedTrackRecord;
  const liked = (id: string, at: string, extra = {}) => makeTrack(id, { is_starred: true, starred_at: at, ...extra });
  const input = (patch: Partial<LikedOfflineInput> = {}): LikedOfflineInput => ({
    enabled: true,
    online: true,
    likedIsCurrent: true,
    liked: [liked("old", "2026-01-01T00:00:00Z"), liked("new", "2026-05-01T00:00:00Z")],
    cached: [],
    busy: new Set(),
    tried: new Set(),
    limitBytes: 0,
    ...patch,
  });

  it("downloads the newest like first, one song at a time", () => {
    expect(planLikedOffline(input()).download?.id).toBe("new");
    expect(planLikedOffline(input({ cached: [cached("new", true)] })).download?.id).toBe("old");
    expect(planLikedOffline(input({ busy: new Set(["x"]) })).download).toBeNull();
    expect(planLikedOffline(input({ tried: new Set(["new"]) })).download?.id).toBe("old");
    expect(idsOf(newestLikesFirst([liked("a", "2026-01-01T00:00:00Z"), makeTrack("b"), liked("c", "2026-02-01T00:00:00Z")]))).toEqual(["b", "c", "a"]);
  });

  it("removes only its own copies of unliked songs", () => {
    const plan = planLikedOffline(input({ cached: [cached("gone", true), cached("asked", false), cached("new", true)] }));
    expect(plan.remove).toEqual(["gone"]);
  });

  it("does nothing until the liked list is current, and fetches nothing while off or offline", () => {
    const stale = input({ likedIsCurrent: false, cached: [cached("gone", true)] });
    expect(planLikedOffline(stale)).toEqual({ download: null, remove: [] });
    expect(planLikedOffline(input({ enabled: false, cached: [cached("gone", true)] }))).toEqual({ download: null, remove: ["gone"] });
    expect(planLikedOffline(input({ online: false })).download).toBeNull();
  });

  it("stops before the size limit and skips songs that are not in the library", () => {
    // 180 seconds is guessed at 7.2 MB.
    expect(planLikedOffline(input({ limitBytes: 5_000_000 })).download).toBeNull();
    expect(planLikedOffline(input({ limitBytes: 50_000_000 })).download?.id).toBe("new");
    expect(planLikedOffline(input({ liked: [liked("x", "", { in_library: false })] })).download).toBeNull();
  });
});

describe("toasts and navigation", () => {
  afterEach(() => vi.useRealTimers());

  it("keeps a toast with Undo longer, and while the pointer is on it", () => {
    vi.useFakeTimers();
    const ui = new UiController();
    ui.showToast("Cleared the queue", { label: "Undo", run: () => {} });
    vi.advanceTimersByTime(5000);
    expect(ui.store.get().toast?.message).toBe("Cleared the queue");
    ui.holdToast(true);
    vi.advanceTimersByTime(60_000);
    expect(ui.store.get().toast).not.toBeNull();
    ui.holdToast(false);
    vi.advanceTimersByTime(10_000);
    expect(ui.store.get().toast).toBeNull();
    ui.dispose();
  });

  it("opens a page with the tab it was asked for", () => {
    const router = new Router();
    router.navigate({ view: "library" }, { state: { tab: "songs" } });
    expect(router.store.get().entry.state).toMatchObject({ tab: "songs" });
  });
});


describe("the liked-songs watcher", () => {
  const watch = (accountKey: string | null) => {
    const settings = createStore({ keepLikedOffline: true, cacheLimitMb: 0 } as Settings);
    const connectivity = createStore({ online: true });
    const library = createStore({ likedLoaded: true, starredTracks: [makeTrack("liked", { is_starred: true })] });
    const downloads = createStore({
      cachedTracks: [{ id: "unliked", automatic: true }, { id: "mine", automatic: false }] as CachedTrackRecord[],
      downloadingTrackIds: new Set<string>(),
    });
    const manager = { store: downloads, remove: vi.fn(async () => {}), enqueue: vi.fn() };
    const stop = watchLikedOffline({
      settings,
      connectivity,
      library: { store: library } as unknown as LibraryController,
      downloads: manager as unknown as DownloadManager,
      accountKey: () => accountKey,
    });
    return { manager, settings, stop };
  };

  it("downloads a liked song as its own copy and removes only its own copy of an unliked one", async () => {
    const { manager, settings, stop } = watch("server|me");
    await settle();
    expect(manager.enqueue).toHaveBeenCalledWith([expect.objectContaining({ id: "liked" })], {
      automatic: true,
      label: "Liked songs",
    });
    expect(manager.remove.mock.calls).toEqual([["unliked", { quiet: true }]]);
    // The same song is not asked for a second time in one run.
    settings.set({ cacheLimitMb: 10_000 });
    await settle();
    expect(manager.enqueue).toHaveBeenCalledTimes(1);
    stop();
  });

  it("does nothing without a signed-in server", async () => {
    const { manager, stop } = watch(null);
    await settle();
    expect(manager.enqueue).not.toHaveBeenCalled();
    expect(manager.remove).not.toHaveBeenCalled();
    stop();
  });
});
