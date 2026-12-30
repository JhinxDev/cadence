import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { DownloadBackend, DownloadOptions } from "../api/offlineCache";
import { sortAlbums, sortSongs } from "../state/sort";
import { DownloadManager } from "../state/downloads";
import { HomeController } from "../state/home";
import { LibraryController } from "../state/library";
import { LyricsController } from "../state/lyrics";
import { RelatedController } from "../state/related";
import { SearchController } from "../state/search";
import { SessionController } from "../state/session";
import { STANDALONE_CAPABILITIES, type CachedTrackRecord, type HomeFeed, type Track } from "../types/cadence";
import { companionAccount, deferred, idsOf, jsonResponse, makeTrack, settle, tracks } from "./helpers";

type Handler = (url: URL, init?: RequestInit) => Response | Promise<Response>;
let requests: URL[] = [];

function serve(handler: Handler): void {
  requests = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input));
      requests.push(url);
      return handler(url, init);
    })
  );
}

const subsonic = (body: object) => jsonResponse({ "subsonic-response": { status: "ok", ...body } });
const paths = () => requests.map((url) => url.pathname);

function signedIn(mode: "companion" | "direct"): SessionController {
  const session = new SessionController();
  session.store.set({
    account: mode === "companion" ? companionAccount : { ...companionAccount, bearerToken: null },
    capabilities:
      mode === "companion"
        ? { ...STANDALONE_CAPABILITIES, discovery_enabled: true, lyrics_enabled: true }
        : STANDALONE_CAPABILITIES,
  });
  return session;
}

beforeEach(() => localStorage.clear());
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe("library", () => {
  it("pages through every album instead of stopping at the first answer", async () => {
    const albums = Array.from({ length: 1203 }, (_, i) => ({ id: `al${i}`, name: `Album ${i}`, artist: "A" }));
    serve((url) => {
      if (url.pathname.endsWith("getAlbumList2.view")) {
        const offset = Number(url.searchParams.get("offset") ?? 0);
        const size = Number(url.searchParams.get("size"));
        return subsonic({ albumList2: { album: albums.slice(offset, offset + size) } });
      }
      return subsonic({});
    });
    const library = new LibraryController(signedIn("direct"), vi.fn());
    library.open("acct");
    await library.load();

    expect(library.store.get().albums).toHaveLength(1203);
    expect(paths().filter((p) => p.endsWith("getAlbumList2.view"))).toHaveLength(3);
  });

  it("lists playlists by last change, the newest first, and a renamed one moves up", async () => {
    serve((url) => {
      if (url.pathname.endsWith("getPlaylists.view")) {
        return subsonic({
          playlists: {
            playlist: [
              { id: "p1", name: "Untouched", created: "2026-01-01T00:00:00Z" },
              { id: "p2", name: "Changed today", changed: "2026-09-01T00:00:00Z" },
              { id: "p3", name: "Changed before", changed: "2026-05-01T00:00:00Z" },
            ],
          },
        });
      }
      return subsonic({});
    });
    const library = new LibraryController(signedIn("direct"), vi.fn());
    library.open("acct");
    await library.load();
    const ids = () => library.store.get().playlists.map((p) => p.id);
    expect(ids()).toEqual(["p2", "p3", "p1"]);

    await library.renamePlaylist("p1", "Road");
    expect(ids()[0]).toBe("p1");
  });

  it("shows the parts that arrive when another one fails", async () => {
    serve((url) => {
      if (url.pathname.endsWith("getArtists.view")) return new Response("", { status: 500 });
      if (url.pathname.endsWith("getPlaylists.view")) {
        return subsonic({ playlists: { playlist: [{ id: "p1", name: "Road" }] } });
      }
      if (url.pathname.endsWith("getStarred2.view")) return subsonic({ starred2: { song: [{ id: "s1" }] } });
      return subsonic({});
    });
    const library = new LibraryController(signedIn("direct"), vi.fn());
    library.open("acct");
    library.store.set({ artists: [{ id: "ar1", name: "Cached", reason: "", in_library: true }] });
    await library.load();

    const state = library.store.get();
    expect(state.playlists.map((p) => p.name)).toEqual(["Road"]);
    expect(idsOf(state.starredTracks)).toEqual(["s1"]);
    expect(state.artists.map((a) => a.name)).toEqual(["Cached"]);
    expect(state).toMatchObject({ likedLoaded: true, isLoading: false });
  });

  it("sorts albums and songs", () => {
    const albums = [
      { id: "1", title: "Zeta", artist: "B", song_count: 1, year: 2001 },
      { id: "2", title: "alpha", artist: "C", song_count: 1, year: 1990 },
      { id: "3", title: "Mid", artist: "A", song_count: 1, year: 2020 },
    ];
    expect(sortAlbums(albums, "name").map((a) => a.id)).toEqual(["2", "3", "1"]);
    expect(sortAlbums(albums, "artist").map((a) => a.id)).toEqual(["3", "1", "2"]);
    expect(sortAlbums(albums, "year").map((a) => a.id)).toEqual(["3", "1", "2"]);
    const songs = [
      makeTrack("x", { album: "A", track_number: 2 }),
      makeTrack("y", { album: "A", track_number: 1 }),
    ];
    expect(idsOf(sortSongs(songs, "album"))).toEqual(["y", "x"]);
  });

  const playlist = [{ id: "dup", title: "Twice" }, { id: "other", title: "Other" }, { id: "dup", title: "Twice" }];

  /** A server that holds one playlist, which any device can change. */
  function playlistServer(...ids: string[]) {
    const server = { ids };
    serve((url, init) => {
      const form = new URLSearchParams(String(init?.body ?? ""));
      if (url.pathname.endsWith("getPlaylist.view")) {
        return subsonic({ playlist: { entry: server.ids.map((id) => ({ id, title: id })) } });
      }
      if (url.pathname.endsWith("createPlaylist.view")) server.ids = form.getAll("songId");
      if (url.pathname.endsWith("updatePlaylist.view")) {
        const gone = form.getAll("songIndexToRemove").map(Number);
        server.ids = server.ids.filter((_, i) => !gone.includes(i));
      }
      return subsonic({});
    });
    return server;
  }

  async function openPlaylist() {
    const notify = vi.fn();
    const library = new LibraryController(signedIn("direct"), notify);
    library.open("acct");
    await library.loadPlaylistTracks("p1");
    return { library, notify, shown: () => idsOf(library.getCachedPlaylistTracks("p1")!) };
  }

  it("moves and removes rows, also several at once and one after another", async () => {
    const server = playlistServer("a", "b", "c", "d");
    const { library, shown } = await openPlaylist();
    const results = await Promise.all([
      library.reorderPlaylist("p1", tracks("d", "a", "b", "c")),
      library.reorderPlaylist("p1", tracks("d", "c", "a", "b")),
      library.removeFromPlaylist("p1", [0, 3]),
    ]);

    expect(results).toEqual([true, true, true]);
    expect(server.ids).toEqual(["c", "a"]);
    expect(shown()).toEqual(["c", "a"]);
  });

  it("does not overwrite songs that another device added to the playlist", async () => {
    const server = playlistServer("a", "b", "c");
    const { library, notify, shown } = await openPlaylist();
    server.ids = ["a", "b", "c", "phone"];

    expect(await library.reorderPlaylist("p1", tracks("b", "a", "c"))).toBe(false);
    expect(server.ids).toEqual(["a", "b", "c", "phone"]);
    expect(notify).toHaveBeenCalledWith(expect.stringMatching(/changed in the meantime/));
    expect(shown()).toEqual(["a", "b", "c", "phone"]);
    // What is shown now matches the server, so the same move works.
    expect(await library.reorderPlaylist("p1", tracks("b", "a", "c", "phone"))).toBe(true);
    expect(server.ids).toEqual(["b", "a", "c", "phone"]);
  });

  it("does not remove another song when the rows moved on another device", async () => {
    const server = playlistServer("a", "b", "c");
    const { library } = await openPlaylist();
    server.ids = ["b", "c"];

    expect(await library.removeFromPlaylist("p1", [1])).toBe(false);
    expect(server.ids).toEqual(["b", "c"]);
  });

  it("does not remove another song when the list reloaded behind an open menu", async () => {
    const server = playlistServer("a", "b", "c", "d");
    const { library } = await openPlaylist();
    const whenOpened = library.getCachedPlaylistTracks("p1")!;
    server.ids = ["b", "c", "d"];
    await library.loadPlaylistTracks("p1");

    expect(await library.removeFromPlaylist("p1", [1], whenOpened)).toBe(false);
    expect(server.ids).toEqual(["b", "c", "d"]);
  });

  it("brings removed songs back only while the list is still the one after the removal", async () => {
    const server = playlistServer("a");
    const { library } = await openPlaylist();
    await library.removeFromPlaylist("p1", [0]);
    expect(server.ids).toEqual([]);
    expect(await library.reorderPlaylist("p1", tracks("a"), [])).toBe(true);
    expect(server.ids).toEqual(["a"]);

    await library.removeFromPlaylist("p1", [0]);
    server.ids = ["new"];
    await library.loadPlaylistTracks("p1");
    expect(await library.reorderPlaylist("p1", tracks("a"), [])).toBe(false);
    expect(server.ids).toEqual(["new"]);
  });

  it("removes the chosen copy of a song that is in a playlist twice", async () => {
    const sent: string[] = [];
    serve((url, init) => {
      if (url.pathname.endsWith("updatePlaylist.view")) sent.push(String(init?.body));
      return url.pathname.endsWith("getPlaylist.view") ? subsonic({ playlist: { entry: playlist } }) : subsonic({});
    });
    const library = new LibraryController(signedIn("direct"), vi.fn());
    library.open("acct");
    await library.loadPlaylistTracks("p1");
    expect(await library.removeFromPlaylist("p1", [2])).toBe(true);

    expect(sent.map((body) => new URLSearchParams(body).getAll("songIndexToRemove"))).toEqual([["2"]]);
    expect(idsOf(library.getCachedPlaylistTracks("p1")!)).toEqual(["dup", "other"]);
  });

  it("shows the server's own error when a removal fails and puts the row back", async () => {
    serve((url) => {
      if (url.pathname.endsWith("getPlaylist.view")) return subsonic({ playlist: { entry: playlist } });
      if (url.pathname.endsWith("updatePlaylist.view")) {
        return jsonResponse({
          "subsonic-response": { status: "failed", error: { code: 50, message: "User is not authorized" } },
        });
      }
      return subsonic({});
    });
    const notify = vi.fn();
    const library = new LibraryController(signedIn("direct"), notify);
    library.open("acct");
    await library.loadPlaylistTracks("p1");

    expect(await library.removeFromPlaylist("p1", [0])).toBe(false);
    expect(notify).toHaveBeenCalledWith("User is not authorized");
    expect(idsOf(library.getCachedPlaylistTracks("p1")!)).toEqual(["dup", "other", "dup"]);
  });

  it("does not run a second removal chosen on top of one that failed", async () => {
    serve((url) => {
      if (url.pathname.endsWith("getPlaylist.view")) return subsonic({ playlist: { entry: playlist } });
      if (url.pathname.endsWith("updatePlaylist.view")) return new Response("", { status: 500 });
      return subsonic({});
    });
    const library = new LibraryController(signedIn("direct"), vi.fn());
    library.open("acct");
    await library.loadPlaylistTracks("p1");
    const results = await Promise.all([
      library.removeFromPlaylist("p1", [0]),
      library.removeFromPlaylist("p1", [0]),
    ]);

    expect(results).toEqual([false, false]);
    expect(requests.filter((url) => url.pathname.endsWith("updatePlaylist.view"))).toHaveLength(1);
  });

  it("creates a plain Navidrome playlist through /rest", async () => {
    serve(() => subsonic({ playlist: { id: "new" } }));
    const library = new LibraryController(signedIn("direct"), vi.fn());
    const change = await library.createPlaylist("Mine", [makeTrack("s1"), makeTrack("ext:1", { in_library: false })]);

    expect(change).toMatchObject({ playlist_id: "new", added: 1, failed: ["ext:1"] });
    expect(paths().some((p) => p.startsWith("/api/v1/"))).toBe(false);
  });
});

function feed(mood: string): HomeFeed {
  return {
    mood,
    moods: ["All"],
    speed_dial: [],
    quick_picks: tracks(`${mood}-pick`),
    made_for_you: [],
    listen_again: [],
    recommended_artists: [],
    new_in_library: [],
  };
}

describe("home", () => {
  it("shows the mood chosen last, whatever order the answers arrive in", async () => {
    const answers: Record<string, ReturnType<typeof deferred<Response>>> = {};
    serve((url) => {
      const mood = url.searchParams.get("mood")!;
      answers[mood] = deferred<Response>();
      return answers[mood].promise;
    });
    const home = new HomeController(signedIn("companion"), vi.fn(), () => false);
    home.open("acct");
    home.selectMood("Chill");
    home.selectMood("Focus");
    await settle();
    answers.Focus.resolve(jsonResponse(feed("Focus")));
    await vi.waitFor(() => expect(home.store.get().homeFeed?.mood).toBe("Focus"));
    answers.Chill.resolve(jsonResponse(feed("Chill")));
    await vi.waitFor(() => expect(home.store.get().feeds.Chill).toBeDefined());

    expect(home.store.get().homeFeed?.mood).toBe("Focus");
  });

  it("updates only the recent items after a play", async () => {
    serve(() => jsonResponse(feed("All")));
    const home = new HomeController(signedIn("companion"), vi.fn(), () => false);
    home.open("acct");
    await home.load();
    const before = home.store.get().homeFeed!;
    requests = [];
    home.noteListened({ track: makeTrack("played"), kind: "started" });

    const after = home.store.get().homeFeed!;
    expect(after.speed_dial[0].target_id).toBe("played");
    expect(after.quick_picks).toBe(before.quick_picks);
    expect(requests).toEqual([]);

    home.noteListened({ track: makeTrack("played"), kind: "skipped" });
    expect(home.store.get().homeFeed!.speed_dial).toEqual([]);
  });
});

describe("search", () => {
  const catalog = (url: URL) => {
    const query = url.searchParams.get("q") ?? url.searchParams.get("query") ?? "";
    if (url.pathname.endsWith("search3.view")) {
      return subsonic({ searchResult3: { song: [{ id: `lib-${query}`, title: query }] } });
    }
    if (url.pathname === "/api/v1/search/suggest") {
      return jsonResponse({ query, suggestions: [`${query} live`], top_tracks: [], top_artists: [] });
    }
    if (url.pathname === "/api/v1/search") {
      return jsonResponse({ query, library_tracks: [], discovery_tracks: [], library_albums: [], artists: [] });
    }
    return jsonResponse({ recent_searches: [], for_you_artists: [], suggested_queries: [], vibe_tiles: [] });
  };

  function controller() {
    const session = signedIn("companion");
    return new SearchController(session, new HomeController(session, vi.fn(), () => false));
  }

  it("records nothing while typing, and records on Enter", async () => {
    vi.useFakeTimers();
    serve(catalog);
    const search = controller();
    for (const typed of ["d", "da", "daf"]) {
      search.setQuery(typed);
      await vi.advanceTimersByTimeAsync(100);
    }
    await vi.advanceTimersByTimeAsync(300);

    expect(search.store.get().results?.library_tracks[0].id).toBe("lib-daf");
    expect(search.store.get().suggestions).toEqual(["daf live"]);
    // GET /search writes history on the server, so live typing must not call it.
    expect(paths()).not.toContain("/api/v1/search");
    expect(paths()).not.toContain("/api/v1/search/history");

    await search.submit("daf");
    expect(paths()).toContain("/api/v1/search");
    expect(paths()).toContain("/api/v1/search/history");
  });

  it("records a search when a result is opened", async () => {
    vi.useFakeTimers();
    serve(catalog);
    const search = controller();
    search.setQuery("zaho");
    await vi.advanceTimersByTimeAsync(300);
    search.openResult({ kind: "track" });
    await vi.advanceTimersByTimeAsync(10);

    expect(paths().filter((p) => p === "/api/v1/search/history")).toHaveLength(1);
  });

  it("ignores a late answer and clears old results on error", async () => {
    vi.useFakeTimers();
    const slow = deferred<Response>();
    serve((url) => {
      const query = url.searchParams.get("query") ?? "";
      if (query === "slow") return slow.promise;
      if (query === "broken") return new Response("no", { status: 500 });
      return catalog(url);
    });
    const session = signedIn("direct");
    const search = new SearchController(session, new HomeController(session, vi.fn(), () => false));
    search.setQuery("slow");
    await vi.advanceTimersByTimeAsync(300);
    search.setQuery("fast");
    await vi.advanceTimersByTimeAsync(300);
    slow.resolve(subsonic({ searchResult3: { song: [{ id: "stale" }] } }));
    await vi.advanceTimersByTimeAsync(10);
    expect(search.store.get().results?.library_tracks[0].id).toBe("lib-fast");

    search.setQuery("broken");
    await vi.advanceTimersByTimeAsync(300);
    expect(search.store.get().results).toBeNull();
    expect(search.store.get().error).toBeTruthy();
  });
});

describe("lyrics", () => {
  it("reports loading, then empty, ready or error", async () => {
    const pending = deferred<Response>();
    serve((url) => {
      const title = url.searchParams.get("title");
      if (title === "Song slow") return pending.promise;
      if (title === "Song broken") return new Response("no", { status: 500 });
      return jsonResponse({ synced: false, source: "x", lines: [], plain_text: "words" });
    });
    const lyrics = new LyricsController(signedIn("companion"));
    void lyrics.load(makeTrack("slow"));
    expect(lyrics.store.get().status).toBe("loading");
    pending.resolve(new Response("{}", { status: 404 }));
    await vi.waitFor(() => expect(lyrics.store.get().status).toBe("empty"));

    await lyrics.load(makeTrack("broken"));
    expect(lyrics.store.get().status).toBe("error");
    await lyrics.load(makeTrack("fine"));
    expect(lyrics.store.get().status).toBe("ready");
  });
});

describe("related songs", () => {
  it("asks once per song, cancels on change and never creates a radio session", async () => {
    const signals: AbortSignal[] = [];
    const first = deferred<Response>();
    serve((url, init) => {
      signals.push(init!.signal as AbortSignal);
      if (url.searchParams.get("q") === "Artist a") return first.promise;
      return jsonResponse({ query: "", suggestions: [], top_tracks: tracks("r1"), top_artists: [] });
    });
    const related = new RelatedController(signedIn("companion"), () => null);
    void related.load(makeTrack("a"));
    void related.load(makeTrack("a"));
    expect(requests).toHaveLength(1);

    await related.load(makeTrack("b"));
    expect(signals[0].aborted).toBe(true);
    first.resolve(jsonResponse({ query: "", suggestions: [], top_tracks: tracks("late"), top_artists: [] }));
    await settle();
    expect(idsOf(related.store.get().tracks)).toEqual(["r1"]);

    await related.load(makeTrack("b"));
    expect(requests).toHaveLength(2);
    expect(paths().some((p) => p.includes("/radio/"))).toBe(false);
  });
});

function fakeBackend() {
  const running = new Map<string, ReturnType<typeof deferred<CachedTrackRecord>> & { options: DownloadOptions }>();
  const stored: CachedTrackRecord[] = [];
  const cancelled: string[] = [];
  const backend: DownloadBackend = {
    list: async () => [...stored],
    stats: async () => ({ count: stored.length, totalBytes: 0, cacheDir: "" }),
    download: (track, _url, options) => {
      const request = { ...deferred<CachedTrackRecord>(), options };
      running.set(track.id, request);
      return request.promise;
    },
    cancel: async (id) => {
      cancelled.push(id);
      running.get(id)?.reject("Download cancelled");
      running.delete(id);
    },
    remove: async () => {},
    clear: async () => {},
    setLimit: async () => {},
    touch: async () => {},
  };
  const finish = async (id: string) => {
    const record = { id, title: id } as CachedTrackRecord;
    stored.push(record);
    running.get(id)?.resolve(record);
    running.delete(id);
    await settle();
  };
  const fail = async (id: string) => {
    running.get(id)?.reject("Server returned HTTP 500");
    running.delete(id);
    await settle();
  };
  return { backend, running, cancelled, finish, fail };
}

describe("downloads", () => {
  function manager() {
    const fake = fakeBackend();
    const notify = vi.fn();
    const downloads = new DownloadManager({
      backend: fake.backend,
      account: () => companionAccount,
      accountKey: () => "acct",
      streamUrl: (_account, track: Track) => `https://srv.test/${track.id}`,
      notify,
    });
    const status = () => Object.fromEntries(downloads.store.get().jobs.map((j) => [j.trackId, j.status]));
    return { ...fake, downloads, notify, status };
  }

  it("runs at most two at a time and reports progress", async () => {
    const t = manager();
    t.downloads.enqueue(tracks("a", "b", "c", "d"), { label: "Album" });
    expect([...t.running.keys()]).toEqual(["a", "b"]);
    t.running.get("a")!.options.onProgress?.({ received: 5, total: 10 });
    expect(t.downloads.store.get().jobs[0]).toMatchObject({ received: 5, total: 10 });
    expect(t.running.get("a")!.options).toMatchObject({ owner: "acct", automatic: false });

    await t.finish("a");
    expect([...t.running.keys()]).toEqual(["b", "c"]);
    await t.finish("b");
    await t.finish("c");
    await t.finish("d");
    expect(t.notify).toHaveBeenCalledWith("Downloaded 4 songs");
    expect(t.downloads.isDownloaded("a")).toBe(true);
  });

  it("turns an automatic download into the listener's own when asked for", async () => {
    const t = manager();
    const record = { id: "a", automatic: true } as CachedTrackRecord;
    t.downloads.store.set({ cachedTracks: [record], cachedIds: new Set(["a"]) });
    expect(t.downloads.enqueue(tracks("a"), { automatic: true })).toBeNull();
    expect(t.downloads.enqueue(tracks("a"))).not.toBeNull();
    expect(t.running.get("a")!.options.automatic).toBe(false);
  });

  it("makes a song the listener's own when they ask for it while it downloads by itself", async () => {
    const t = manager();
    t.downloads.enqueue(tracks("a", "b", "c"), { automatic: true });
    t.downloads.enqueue(tracks("a", "c"));
    expect(t.running.get("a")!.options.automatic).toBe(true);
    await t.finish("a");
    expect(t.running.get("a")!.options.automatic).toBe(false);
    await t.finish("a");
    expect(t.status().a).toBe("done");
    // Still waiting when it was asked for, so it starts as the listener's own.
    expect(t.running.get("c")!.options.automatic).toBe(false);
    expect(t.running.get("b")!.options.automatic).toBe(true);
  });

  it("keeps a failed download the listener's own when it is tried again by itself", async () => {
    const t = manager();
    t.downloads.enqueue(tracks("a"));
    await t.fail("a");
    t.downloads.enqueue(tracks("a"), { automatic: true });
    expect(t.running.get("a")!.options.automatic).toBe(false);
  });

  it("cancels and retries single songs and whole albums", async () => {
    const t = manager();
    const group = t.downloads.enqueue(tracks("a", "b", "c"), { label: "Album" })!;
    t.downloads.cancel("a");
    await settle();
    expect(t.cancelled).toEqual(["a"]);
    expect([...t.running.keys()]).toEqual(["b", "c"]);

    await t.fail("b");
    expect(t.status()).toMatchObject({ a: "cancelled", b: "error", c: "downloading" });
    t.downloads.retry("b");
    expect(t.status().b).toBe("downloading");

    t.downloads.cancelGroup(group);
    await settle();
    expect(t.status()).toEqual({ a: "cancelled", b: "cancelled", c: "cancelled" });
    expect(t.running.size).toBe(0);
  });
});
