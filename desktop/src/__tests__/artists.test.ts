/* Every song by an artist: a list that keeps growing, played without waiting for all of it. */
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { CrossfadeAudioEngine } from "../audio/crossfadeEngine";
import { createCadenceApp, type CadenceApp } from "../state/app";
import { MORE_TRIES, MORE_WAIT_MS } from "../state/artists";
import { STANDALONE_CAPABILITIES, type ServerFeature } from "../types/cadence";
import { companionAccount, FakeEngine, idsOf, jsonResponse, tracks } from "./helpers";

beforeEach(() => {
  localStorage.clear();
  vi.useFakeTimers();
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

let requests: URL[] = [];

function serve(answer: (url: URL) => Response): void {
  requests = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL) => {
      const url = new URL(String(input));
      requests.push(url);
      return answer(url);
    })
  );
}

const asked = () => requests.filter((url) => url.pathname.endsWith("/artists/songs")).length;
const subsonic = (body: object) => jsonResponse({ "subsonic-response": { status: "ok", ...body } });

/** Answers `/artists/songs` with the next list, keeping the last one. */
function artistServer(...lists: Array<{ songs: string[]; complete: boolean }>): void {
  let next = 0;
  serve((url) => {
    if (!url.pathname.endsWith("/artists/songs")) return subsonic({});
    const list = lists[Math.min(next++, lists.length - 1)];
    return jsonResponse({ name: "Mira", songs: tracks(...list.songs), total: list.songs.length, complete: list.complete });
  });
}

function signedIn(features: ServerFeature[] | null): CadenceApp {
  const app = createCadenceApp({
    playback: { createEngine: (callbacks) => new FakeEngine(callbacks, { now: 0 }) as unknown as CrossfadeAudioEngine },
  });
  app.session.store.set({
    account: features ? companionAccount : { ...companionAccount, bearerToken: null },
    capabilities: features
      ? { ...STANDALONE_CAPABILITIES, discovery_enabled: true, features }
      : STANDALONE_CAPABILITIES,
  });
  return app;
}

const listed = (app: CadenceApp) => idsOf(app.artists.getSongs("Mira")?.songs ?? []);
const queued = (app: CadenceApp) => idsOf(app.playback.state.get().queue.tracks);
const wait = (ms: number) => vi.advanceTimersByTimeAsync(ms);

describe("an artist's songs from the Cadence server", () => {
  it("grow at the end until the server has all of them, without moving what is shown", async () => {
    artistServer({ songs: ["a", "b"], complete: false }, { songs: ["c", "b", "a"], complete: true });
    const app = signedIn(["artist_songs"]);

    void app.artists.refresh("Mira");
    await wait(0);
    expect(listed(app)).toEqual(["a", "b"]);
    expect(app.artists.getSongs("Mira")?.loading).toBe(true);

    await wait(MORE_WAIT_MS);
    expect(listed(app)).toEqual(["a", "b", "c"]);
    expect(app.artists.getSongs("Mira")).toMatchObject({ loading: false, complete: true, total: 3 });
    await wait(MORE_WAIT_MS * 3);
    expect(asked()).toBe(2);
  });

  it("stops asking after five more tries", async () => {
    artistServer({ songs: ["a"], complete: false });
    const app = signedIn(["artist_songs"]);

    void app.artists.refresh("Mira");
    await wait(MORE_WAIT_MS * (MORE_TRIES + 3));

    expect(asked()).toBe(1 + MORE_TRIES);
    expect(app.artists.getSongs("Mira")?.loading).toBe(false);
  });

  it("play at once, and the songs found later join that queue", async () => {
    artistServer({ songs: ["a", "b"], complete: false }, { songs: ["a", "b", "c", "d"], complete: true });
    const app = signedIn(["artist_songs"]);

    void app.playArtist("Mira");
    await wait(0);
    expect(queued(app)).toEqual(["a", "b"]);
    expect(app.playback.state.get().queue.contextTitle).toBe("Mira");

    await wait(MORE_WAIT_MS);
    expect(queued(app)).toEqual(["a", "b", "c", "d"]);
  });

  it("leave another queue alone when one was started meanwhile", async () => {
    artistServer({ songs: ["a", "b"], complete: false }, { songs: ["a", "b", "c"], complete: true });
    const app = signedIn(["artist_songs"]);

    void app.playArtist("Mira");
    await wait(0);
    app.playback.playTracks(tracks("z"), 0);
    await wait(MORE_WAIT_MS);

    expect(queued(app)).toEqual(["z"]);
  });
});

describe("an artist's songs without it", () => {
  it("are read from the artist's albums in Navidrome, newest album first", async () => {
    serve((url) => {
      if (url.pathname.endsWith("getArtist.view")) {
        const album = [
          { id: "old", name: "First", artist: "Mira", year: 2019 },
          { id: "new", name: "Second", artist: "Mira", year: 2024 },
          { id: "guest", name: "Friends", artist: "Others", year: 2020 },
        ];
        return subsonic({ artist: { album } });
      }
      if (url.pathname.endsWith("getAlbum.view")) {
        const id = url.searchParams.get("id");
        const song =
          id === "guest"
            ? [
                { id: "g1", title: "Theirs", artist: "Others" },
                { id: "g2", title: "With Mira", artist: "Others feat. Mira" },
              ]
            : [{ id: `${id}-1`, title: `${id} song`, artist: "Mira" }];
        return subsonic({ album: { song } });
      }
      return subsonic({});
    });
    const app = signedIn(null);
    app.library.store.set({ artists: [{ id: "ar1", name: "Mira", reason: "", in_library: true }] });

    const songs = await app.artists.allSongs("Mira");
    await app.artists.loadProfile("Mira");

    expect(idsOf(songs)).toEqual(["new-1", "g2", "old-1"]);
    expect(requests.filter((url) => url.pathname.startsWith("/api/v1/"))).toEqual([]);
  });
});
