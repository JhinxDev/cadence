/* The screens in Demo Mode, worked the way a listener works them. */
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import App from "../App";
import {
  demoArtistSongs,
  DEMO_DISCOVERY_TRACKS,
  DEMO_LIKED_ALBUMS,
  DEMO_LIKED_TRACKS,
} from "../api/demoCatalog";
import type { CrossfadeAudioEngine } from "../audio/crossfadeEngine";
import { STORAGE_KEYS } from "../lib/storage";
import { createCadenceApp, type CadenceApp } from "../state/app";
import { createSettingsStore } from "../state/settings";
import { companionAccount, FakeEngine, jsonResponse, makeTrack } from "./helpers";

beforeEach(() => {
  localStorage.clear();
  vi.stubGlobal("fetch", vi.fn(async () => new Response("", { status: 404 })));
  HTMLDialogElement.prototype.showModal ??= function showModal(this: HTMLDialogElement) {
    this.setAttribute("open", "");
  };
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

function demo(before?: (app: CadenceApp) => void): CadenceApp {
  const app = createCadenceApp({
    playback: { createEngine: (callbacks) => new FakeEngine(callbacks, { now: 0 }) as unknown as CrossfadeAudioEngine },
  });
  before?.(app);
  render(<App app={app} />);
  act(() => app.loadDemoSession());
  return app;
}

const go = (app: CadenceApp, ...args: Parameters<CadenceApp["router"]["navigate"]>) =>
  act(() => app.router.navigate(...args));
const openSongs = (app: CadenceApp) => go(app, { view: "library" }, { state: { tab: "songs" } });
/** The rows of one list, without its heading row. */
const rowsOf = (name: string | RegExp) =>
  within(screen.getByRole("grid", { name }))
    .getAllByRole("row")
    .filter((row) => row.hasAttribute("data-position"));
const titleOf = (row: HTMLElement) => row.querySelector(".song-title")!.textContent;
const selected = (name: string | RegExp) => rowsOf(name).filter((r) => r.getAttribute("aria-selected") === "true");
const current = (app: CadenceApp) => app.playback.state.get().currentTrack;
const upcoming = (app: CadenceApp) => {
  const { queue } = app.playback.state.get();
  return queue.tracks.slice(queue.currentIndex + 1).map((t) => t.id);
};

describe("shell and pages", () => {
  it("offers Discover and Stats where the server has them, and shows the Home shelves", () => {
    demo();
    const nav = screen.getByRole("navigation", { name: "Main" });
    for (const name of ["Home", "Discover", "Library", "Search", "Stats", "Settings"]) {
      expect(within(nav).getByRole("button", { name })).toBeTruthy();
    }
    for (const name of ["Shortcuts", "Quick picks", "Made for you", "Worth saving"]) {
      expect(screen.getByRole("heading", { name })).toBeTruthy();
    }
    expect(screen.getByText(/Continue from Kitchen phone/)).toBeTruthy();
  });

  it("uses none of the words DESIGN.md leaves out, on any page", () => {
    const app = demo();
    const views = ["home", "discover", "library", "search", "stats", "settings"] as const;
    for (const view of views) {
      go(app, { view });
      expect(document.body.textContent).not.toMatch(/\b(vibes?|flow|blend|pulse|companion|tune)\b/i);
    }
  });

  it("offers keeping liked songs, off by default, with the size limit beside it", () => {
    const app = demo();
    go(app, { view: "settings" });
    const toggle = screen.getByRole("switch", { name: "Keep liked songs on this computer" });
    expect(toggle.getAttribute("aria-checked")).toBe("false");
    expect(screen.queryByText("No limit")).toBeNull();
    fireEvent.click(toggle);
    expect(app.settings.get().keepLikedOffline).toBe(true);
    expect(screen.getByRole("option", { name: "No limit" })).toBeTruthy();
  });

  it("shows songs, artists and albums together before Enter is pressed", async () => {
    const app = demo();
    go(app, { view: "search" });
    fireEvent.change(screen.getByLabelText("Search songs, artists and albums"), { target: { value: "ha" } });
    await waitFor(() => expect(screen.getByRole("heading", { name: "Best match" })).toBeTruthy());
    for (const name of ["Songs", "Artists", "Albums"]) expect(screen.getByRole("heading", { name })).toBeTruthy();
  });
});

describe("song table", () => {
  it("selects with Shift, Ctrl and Ctrl+A, and Enter plays from that row", () => {
    const app = demo();
    openSongs(app);
    const rows = () => rowsOf("All songs");
    fireEvent.click(rows()[1]);
    fireEvent.click(rows()[3], { shiftKey: true });
    expect(selected("All songs")).toHaveLength(3);
    fireEvent.click(rows()[2], { ctrlKey: true });
    expect(selected("All songs")).toHaveLength(2);

    fireEvent.keyDown(rows()[2], { key: "a", ctrlKey: true });
    expect(selected("All songs")).toHaveLength(rows().length);

    fireEvent.click(rows()[4]);
    fireEvent.keyDown(rows()[4], { key: "ArrowDown" });
    const sixth = rows()[5];
    expect(document.activeElement).toBe(sixth);
    fireEvent.keyDown(sixth, { key: "Enter" });
    expect(current(app)?.title).toBe(titleOf(sixth));
    expect(upcoming(app)[0]).toBeTruthy();
  });

  it("sorts from a heading and returns to the album's own order", async () => {
    const app = demo();
    go(app, { view: "album", album: app.library.store.get().albums[0] });
    await screen.findByRole("grid");
    const grid = () => screen.getByRole("grid");
    const titles = () => within(grid()).getAllByRole("row").slice(1).map(titleOf);
    const own = titles();
    const heading = () => within(grid()).getByRole("button", { name: "Title" });
    fireEvent.click(heading());
    expect(titles()).toEqual([...own].sort((a, b) => a!.localeCompare(b!)));
    fireEvent.click(heading());
    expect(titles()).toEqual([...own].sort((a, b) => b!.localeCompare(a!)));
    fireEvent.click(heading());
    expect(titles()).toEqual(own);
  });
});

describe("song menu", () => {
  it("lists actions in the order of DESIGN.md and gives focus back on Escape", () => {
    const app = demo();
    openSongs(app);
    const row = rowsOf("All songs")[0];
    row.focus();
    fireEvent.contextMenu(row, { button: 2 });
    const menu = screen.getByRole("menu");
    expect(within(menu).getAllByRole("menuitem").map((i) => i.textContent)).toEqual([
      "Play next",
      "Add to queue",
      "Start radio",
      "Add to playlist",
      "Go to album",
      "Go to artist",
      "Download",
      "Don't play again",
      "Delete from library",
    ]);
    fireEvent.keyDown(menu, { key: "ArrowDown" });
    expect(document.activeElement?.textContent).toBe("Play next");
    fireEvent.keyDown(menu, { key: "Escape" });
    expect(screen.queryByRole("menu")).toBeNull();
    expect(document.activeElement).toBe(row);
  });

  it("opens the playlist submenu from the keyboard and steps back out of it", () => {
    const app = demo();
    openSongs(app);
    fireEvent.click(within(rowsOf("All songs")[0]).getByRole("button", { name: /^More for/ }));
    const item = screen.getByRole("menuitem", { name: "Add to playlist" });
    item.focus();
    fireEvent.keyDown(item, { key: "ArrowRight" });
    const sub = screen.getByRole("menu", { name: "Add to playlist" });
    expect(within(sub).getByRole("menuitem", { name: "New playlist" })).toBeTruthy();
    expect(within(sub).getByRole("menuitem", { name: "Long drive" })).toBeTruthy();
    fireEvent.keyDown(sub, { key: "ArrowLeft" });
    expect(screen.getAllByRole("menu")).toHaveLength(1);
    expect(document.activeElement).toBe(item);
  });

  it("asks before deleting and names the file", () => {
    const app = demo();
    openSongs(app);
    const row = rowsOf("All songs")[0];
    const title = titleOf(row)!;
    const track = app.library.store.get().songs.find((t) => t.title === title)!;
    fireEvent.contextMenu(row, { button: 2 });
    fireEvent.click(screen.getByRole("menuitem", { name: "Delete from library" }));
    const dialog = screen.getByRole("dialog", { name: "Delete from library?" });
    expect(within(dialog).getByText(`${track.artist}/${track.album}/${track.title}.flac`)).toBeTruthy();
    fireEvent.click(within(dialog).getByRole("button", { name: "Cancel" }));
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(app.library.store.get().songs.some((t) => t.id === track.id)).toBe(true);
  });

  it("names the library copy of a saved catalog song before it can be deleted", async () => {
    const app = demo();
    const track = { ...makeTrack("ext:deezer:1", { in_library: false }), title: "Kite [Live]" };
    act(() => app.session.store.set({ account: { ...companionAccount } }));
    let answer!: (response: Response) => void;
    vi.stubGlobal("fetch", vi.fn(() => new Promise<Response>((resolve) => (answer = resolve))));
    act(() => {
      app.actions.store.set({ savedMap: { [track.id]: "nav-1" } });
      app.ui.requestDelete(track);
    });
    const button = () => screen.getByRole<HTMLButtonElement>("button", { name: "Delete file" });
    expect(button().disabled).toBe(true);
    const song = { id: "nav-1", title: "Kite", artist: "A", album: "Studio", path: "A/Studio/Kite.flac" };
    await act(async () => answer(jsonResponse({ "subsonic-response": { status: "ok", song } })));
    expect(button().disabled).toBe(false);
    expect(screen.getByText(/^Kite by A, from Studio\./)).toBeTruthy();
  });
});

describe("queue", () => {
  const openQueue = (app: CadenceApp) => {
    act(() => app.playback.playTracks(app.library.store.get().songs.slice(0, 6), 0));
    act(() => app.ui.openPanel("queue"));
  };

  it("removes with Delete and puts the song back with Undo", () => {
    const app = demo();
    openQueue(app);
    const before = upcoming(app);
    const row = rowsOf("Next up")[1];
    fireEvent.click(row);
    fireEvent.keyDown(row, { key: "Delete" });
    expect(upcoming(app)).toEqual(before.filter((_, i) => i !== 1));
    fireEvent.click(screen.getByRole("button", { name: "Undo" }));
    expect(upcoming(app)).toEqual(before);
  });

  it("reorders with Alt and the arrows, and clears with Undo", () => {
    const app = demo();
    openQueue(app);
    const before = upcoming(app);
    const row = rowsOf("Next up")[0];
    fireEvent.click(row);
    fireEvent.keyDown(row, { key: "ArrowDown", altKey: true });
    expect(upcoming(app).slice(0, 2)).toEqual([before[1], before[0]]);
    fireEvent.click(screen.getByRole("button", { name: "Clear" }));
    expect(upcoming(app)).toEqual([]);
    expect(current(app)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Undo" }));
    expect(upcoming(app)).toHaveLength(before.length);
  });

  it("opens with Q and closes with Escape", () => {
    demo();
    fireEvent.keyDown(window, { key: "q" });
    expect(screen.getByRole("tab", { name: "Queue" }).getAttribute("aria-selected")).toBe("true");
    fireEvent.keyDown(window, { key: "Escape" });
    expect(screen.queryByRole("tab", { name: "Queue" })).toBeNull();
  });
});

describe("problems", () => {
  it("keeps a playback problem in the player bar, with Retry, until it is solved", () => {
    let retry!: ReturnType<typeof vi.fn>;
    const app = demo((created) => {
      retry = vi.spyOn(created.playback, "retry").mockResolvedValue(undefined) as never;
    });
    act(() =>
      app.playback.state.set({
        problem: { kind: "offline", message: "You are offline. Playback stopped.", trackId: "demo-1" } as never,
      })
    );
    const player = screen.getByRole("contentinfo", { name: "Player" });
    expect(within(player).getByText("You are offline. Playback stopped.")).toBeTruthy();
    fireEvent.click(within(player).getByRole("button", { name: "Retry" }));
    expect(retry).toHaveBeenCalled();
    act(() => app.playback.state.set({ problem: null }));
    expect(within(player).queryByRole("button", { name: "Retry" })).toBeNull();
  });
});

describe("full screen", () => {
  it("takes the focus, closes with Escape and gives the focus back", () => {
    demo();
    const button = screen.getByRole("button", { name: "Full screen" });
    button.focus();
    fireEvent.click(button);
    const view = screen.getByRole("dialog", { name: "Now playing" });
    expect(document.activeElement).toBe(view);
    fireEvent.keyDown(view, { key: "Escape" });
    expect(screen.queryByRole("dialog", { name: "Now playing" })).toBeNull();
  });
});

describe("album and artist pages", () => {
  /** Every list believes it is this wide. */
  const widen = (width: number) =>
    vi.stubGlobal(
      "ResizeObserver",
      class {
        constructor(private readonly report: (entries: unknown[]) => void) {}
        observe() {
          this.report([{ contentRect: { width } }]);
        }
        unobserve() {}
        disconnect() {}
      }
    );
  const openAlbum = async (app: CadenceApp) => {
    const album = app.library.store.get().albums.find((a) => a.title === "Night Kitchen")!;
    go(app, { view: "album", album });
    await screen.findByRole("grid", { name: "Night Kitchen" });
    return album;
  };
  const subLines = (name: string) => rowsOf(name).map((row) => row.querySelector(".song-sub")?.textContent ?? null);

  it("leaves the album artist off every row and out of the heading", async () => {
    const app = demo();
    await openAlbum(app);
    expect(subLines("Night Kitchen").every((line) => line === null)).toBe(true);
    const grid = screen.getByRole("grid", { name: "Night Kitchen" });
    expect(within(grid).queryByRole("button", { name: "Artist" })).toBeNull();
  });

  it("still names a guest, and keeps the heading for them", async () => {
    const app = demo((created) => {
      const load = created.library.loadAlbumTracks;
      vi.spyOn(created.library, "getCachedAlbumTracks").mockReturnValue(null);
      vi.spyOn(created.library, "loadAlbumTracks").mockImplementation(async (id) =>
        (await load(id)).map((t, i) => (i === 1 ? { ...t, artist: "Ines Oduya" } : t))
      );
    });
    await openAlbum(app);
    expect(subLines("Night Kitchen").slice(0, 3)).toEqual([null, "Ines Oduya", null]);
    const grid = screen.getByRole("grid", { name: "Night Kitchen" });
    expect(within(grid).getByRole("button", { name: "Artist" })).toBeTruthy();
  });

  it("reads a long album down two columns on a wide window, as one list", async () => {
    widen(1600);
    const app = demo();
    const album = await openAlbum(app);
    const rows = () => rowsOf("Night Kitchen");
    const own = (await app.library.loadAlbumTracks(album.id)).map((t) => t.title);
    expect(rows().map(titleOf)).toEqual(own);
    const half = Math.ceil(own.length / 2);
    expect(rows()[half - 1].style.right).toContain("50%");
    expect(rows()[half].style.left).toContain("50%");
    expect(rows()[half].style.top).toBe(rows()[0].style.top);

    fireEvent.click(rows()[0]);
    fireEvent.keyDown(rows()[0], { key: "ArrowRight" });
    expect(document.activeElement).toBe(rows()[half]);
    fireEvent.keyDown(rows()[half], { key: "ArrowLeft" });
    expect(document.activeElement).toBe(rows()[0]);
    // A range runs from the foot of one column into the head of the next.
    fireEvent.click(rows()[half - 1]);
    fireEvent.keyDown(rows()[half - 1], { key: "ArrowDown", shiftKey: true });
    expect(selected("Night Kitchen")).toEqual([rows()[half - 1], rows()[half]]);
    fireEvent.contextMenu(rows()[half], { button: 2 });
    expect(screen.getByRole("menu", { name: "Actions for 2 songs" })).toBeTruthy();
  });

  it("keeps one column below that width", async () => {
    widen(960);
    const app = demo();
    await openAlbum(app);
    expect(rowsOf("Night Kitchen").every((row) => !row.style.left && !row.style.right)).toBe(true);
  });

  it("lists every song by an artist in one section, ten first, with Play, Shuffle and Radio", async () => {
    const app = demo();
    go(app, { view: "artist", name: "Marlowe Vale" });
    await screen.findByRole("grid", { name: "Songs" });
    const all = demoArtistSongs("Marlowe Vale").songs;
    expect(all.length).toBeGreaterThan(10);
    expect(rowsOf("Songs")).toHaveLength(10);
    expect(subLines("Songs")).not.toContain("Marlowe Vale");
    expect(screen.queryByRole("button", { name: "Album" })).toBeNull();

    fireEvent.click(screen.getByRole("button", { name: `See all ${all.length}` }));
    const grid = screen.getByRole("grid", { name: "Songs" });
    expect(grid.getAttribute("aria-rowcount")).toBe(String(all.length + 1));

    const header = within(document.querySelector<HTMLElement>(".collection-actions")!);
    for (const name of ["Play", "Shuffle", "Radio"]) expect(header.getByRole("button", { name })).toBeTruthy();
    fireEvent.click(header.getByRole("button", { name: "Play" }));
    await waitFor(() => expect(current(app)?.id).toBe(all[0].id));
    expect(app.playback.state.get().queue.tracks.map((t) => t.id)).toEqual(all.map((t) => t.id));
  });
});

describe("a mix", () => {
  it("makes a new version only when asked, not when the mode changes", async () => {
    const app = demo();
    const load = vi.spyOn(app.home, "loadMixDetail");
    const forced = () => load.mock.calls.map(([, , options]) => Boolean(options?.forceRefresh));
    go(app, { view: "mix", mix: app.home.store.get().homeFeed!.made_for_you[0] });
    await screen.findAllByRole("row");
    fireEvent.click(await screen.findByRole("button", { name: "New version" }));
    await waitFor(() => expect(forced()).toEqual([false, true]));
    fireEvent.click(screen.getByRole("radio", { name: "Familiar" }));
    await waitFor(() => expect(forced()).toEqual([false, true, false]));
  });
});

describe("a like saves nothing on its own", () => {
  it("is off until it is switched on, also after an update", () => {
    localStorage.setItem(STORAGE_KEYS.settings, JSON.stringify({ autoSaveOnLike: true }));
    expect(createSettingsStore().get().saveOnLike).toBe(false);
    localStorage.setItem(STORAGE_KEYS.settings, JSON.stringify({ saveOnLike: true }));
    expect(createSettingsStore().get().saveOnLike).toBe(true);
  });

  it("puts the liked song under Worth saving and takes it out again", async () => {
    const app = demo();
    const listed = () => app.home.store.get().homeFeed!.worth_saving!.map((t) => t.id);
    const before = listed();
    const song = DEMO_DISCOVERY_TRACKS.find((t) => !before.includes(t.id))!;
    await act(() => app.actions.toggleStar(song));
    expect(listed()[0]).toBe(song.id);
    expect(app.actions.isInLibrary(song)).toBe(false);
    await act(() => app.actions.toggleStar(song));
    expect(listed()).toEqual(before);
  });
});

describe("new music on Home", () => {
  const shelves = () => screen.getAllByRole("heading", { level: 2 }).map((heading) => heading.textContent);

  it("has its own shelf before everything else, apart from the mixes", () => {
    demo();
    expect(shelves().indexOf("New music for you")).toBeLessThan(shelves().indexOf("Shortcuts"));
    const shelf = screen.getByRole("region", { name: "New music for you" });
    expect(within(shelf).getByText("Weekly Finds")).toBeTruthy();
    expect(within(screen.getByRole("region", { name: "Made for you" })).queryByText("Weekly Finds")).toBeNull();
  });

  it("has no shelf without such playlists", () => {
    const app = demo();
    act(() =>
      app.home.store.set((s) => ({
        homeFeed: { ...s.homeFeed!, made_for_you: s.homeFeed!.made_for_you.filter((m) => m.kind !== "discovery") },
      }))
    );
    expect(shelves()).not.toContain("New music for you");
    expect(shelves()).toContain("Made for you");
  });
});

describe("Liked", () => {
  const openLiked = (app: CadenceApp) => go(app, { view: "library" }, { state: { tab: "songs", set: "liked" } });
  const covers = () => [...document.querySelectorAll(".card-title")].map((node) => node.textContent);

  it("shows liked albums above the songs, the latest like first", () => {
    const app = demo();
    openLiked(app);
    const shelves = screen.getAllByRole("heading", { level: 2 }).map((heading) => heading.textContent);
    expect(shelves).toEqual(["Albums", "Songs"]);
    expect(covers()).toEqual(DEMO_LIKED_ALBUMS.slice(0, covers().length).map((a) => a.title));
    expect(covers().length).toBeGreaterThan(0);
    expect((screen.getByLabelText("Sort by") as HTMLSelectElement).value).toBe("recent");
    const titles = rowsOf("Liked songs").map(titleOf);
    expect(titles).toEqual(DEMO_LIKED_TRACKS.slice(0, titles.length).map((t) => t.title));

    fireEvent.change(screen.getByLabelText("Sort by"), { target: { value: "title" } });
    const sorted = rowsOf("Liked songs").map(titleOf);
    expect(sorted).toEqual([...sorted].sort((a, b) => a!.localeCompare(b!)));
  });

  it("fills the heart of a liked album, and taking it back removes it from the list at once", async () => {
    const app = demo();
    const album = DEMO_LIKED_ALBUMS[0];
    go(app, { view: "album", album });
    const heart = await screen.findByRole("button", { name: "Unlike this album" });
    expect(heart.getAttribute("aria-pressed")).toBe("true");
    fireEvent.click(heart);
    expect(screen.getByRole("button", { name: "Like this album" }).getAttribute("aria-pressed")).toBe("false");

    openLiked(app);
    expect(covers()).not.toContain(album.title);
  });

  it("offers the like in an album's menu", () => {
    const app = demo();
    openLiked(app);
    fireEvent.contextMenu(screen.getByRole("button", { name: `Play ${DEMO_LIKED_ALBUMS[0].title}` }));
    expect(screen.getByRole("menuitem", { name: "Unlike" })).toBeTruthy();
  });
});
