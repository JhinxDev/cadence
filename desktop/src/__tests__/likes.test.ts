/* What was liked: both kinds of server, latest first, and a heart that rolls back. */
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { CrossfadeAudioEngine } from "../audio/crossfadeEngine";
import { createCadenceApp, type CadenceApp } from "../state/app";
import { STANDALONE_CAPABILITIES, type AlbumCard, type ServerFeature } from "../types/cadence";
import { companionAccount, FakeEngine, idsOf, jsonResponse, makeTrack } from "./helpers";

beforeEach(() => localStorage.clear());
afterEach(() => vi.unstubAllGlobals());

let calls: Array<{ path: string; params: URLSearchParams; body: unknown }> = [];

function serve(answer: (path: string, params: URLSearchParams) => Response): void {
  calls = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(String(input));
      calls.push({
        path: url.pathname,
        params: url.searchParams,
        body: typeof init?.body === "string" && init.body.startsWith("{") ? JSON.parse(init.body) : null,
      });
      return answer(url.pathname, url.searchParams);
    })
  );
}

const subsonic = (body: object) => jsonResponse({ "subsonic-response": { status: "ok", ...body } });
const called = (end: string) => calls.filter((c) => c.path.endsWith(end));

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
  app.library.open(app.session.key!);
  return app;
}

const album = (id: string, extra: Partial<AlbumCard> = {}): AlbumCard => ({
  id,
  title: `Album ${id}`,
  artist: "A",
  song_count: 8,
  ...extra,
});
const likedAlbums = (app: CadenceApp) => app.library.store.get().likedAlbums.map((a) => a.id);
const likedSongs = (app: CadenceApp) => idsOf(app.library.store.get().starredTracks);

describe("with the Cadence server", () => {
  // The server lists the latest like first.
  const likes = {
    songs: [makeTrack("new", { liked_at: 300 }), makeTrack("mid", { liked_at: 200 }), makeTrack("old", { liked_at: 100 })],
    albums: [album("ext:x:1", { liked_at: 20, in_library: false }), album("first", { liked_at: 10 })],
  };

  it("reads songs and albums from the server, the latest like first", async () => {
    serve((path) => (path.endsWith("/library/likes") ? jsonResponse(likes) : subsonic({})));
    const app = signedIn(["likes"]);
    await app.library.load();

    expect(likedSongs(app)).toEqual(["new", "mid", "old"]);
    expect(likedAlbums(app)).toEqual(["ext:x:1", "first"]);
    expect(called("getStarred2.view")).toEqual([]);
  });

  it("likes an album at once and takes it back when the server refuses", async () => {
    let refuse = false;
    serve((path) => {
      if (path.endsWith("/library/likes")) return jsonResponse(likes);
      if (path.endsWith("/library/star-album")) {
        return refuse ? new Response("", { status: 500 }) : jsonResponse({ album_id: "n", starred: true });
      }
      return subsonic({});
    });
    const app = signedIn(["likes"]);
    await app.library.load();

    await app.actions.toggleAlbumStar(album("n"));
    expect(likedAlbums(app)).toEqual(["n", "ext:x:1", "first"]);
    expect(called("/library/star-album")[0].body).toEqual({ album_id: "n", starred: true });

    refuse = true;
    const unliking = app.actions.toggleAlbumStar(album("first"));
    expect(likedAlbums(app)).toEqual(["n", "ext:x:1"]);
    await unliking;
    expect(likedAlbums(app)).toEqual(["n", "ext:x:1", "first"]);
    expect(app.actions.isAlbumLiked("first")).toBe(true);
    expect(app.ui.store.get().toast?.message).toBeTruthy();
  });
});

describe("without it", () => {
  const starred2 = {
    song: [
      { id: "s1", title: "Older", starred: "2026-01-01T00:00:00Z" },
      { id: "s2", title: "Newer", starred: "2026-06-01T00:00:00Z" },
    ],
    album: [
      { id: "a1", name: "Older record", starred: "2026-02-01T00:00:00Z" },
      { id: "a2", name: "Newer record", starred: "2026-07-01T00:00:00Z" },
    ],
  };
  const navidrome = (path: string) => (path.endsWith("getStarred2.view") ? subsonic({ starred2 }) : subsonic({}));

  it.each([
    ["a plain Navidrome", null],
    ["an older Cadence server", [] as ServerFeature[]],
  ])("reads liked songs and albums from %s, the latest first", async (_name, features) => {
    serve(navidrome);
    const app = signedIn(features);
    await app.library.load();

    expect(likedSongs(app)).toEqual(["s2", "s1"]);
    expect(likedAlbums(app)).toEqual(["a2", "a1"]);
    expect(calls.filter((c) => c.path.startsWith("/api/v1/"))).toEqual([]);
  });

  it("likes and unlikes an album by its id, through Navidrome", async () => {
    serve(navidrome);
    const app = signedIn(null);
    await app.library.load();

    await app.actions.toggleAlbumStar(album("a9"));
    await app.actions.toggleAlbumStar(album("a9"));

    expect(called("/star.view")[0].params.get("albumId")).toBe("a9");
    expect(called("/unstar.view")[0].params.get("albumId")).toBe("a9");
    expect(likedAlbums(app)).toEqual(["a2", "a1"]);
    expect(calls.filter((c) => c.path.startsWith("/api/v1/"))).toEqual([]);
  });
});
