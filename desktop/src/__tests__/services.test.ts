import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import * as cadenceApi from "../api/cadenceClient";
import * as subsonicApi from "../api/subsonicClient";
import { checkForUpdate, isNewerVersion } from "../api/updateCheck";
import { CrossfadeAudioEngine } from "../audio/crossfadeEngine";
import { deckVolume, loudnessMultiplier } from "../audio/loudness";
import { scrubStoredCoverUrls } from "../lib/storage";
import { OutputDeviceController } from "../playback/outputDevices";
import { buildPlaybackState, PlaybackStateSync, type PlaybackReport } from "../playback/stateSync";
import { diagnoseStream } from "../playback/streamProblem";
import { spaceTogglesPlayback } from "../state/keyboard";
import { Router } from "../state/router";
import type { RemotePlaybackState } from "../types/cadence";
import { companionAccount, deferred, jsonResponse, makeTrack, settle, tracks } from "./helpers";

beforeEach(() => localStorage.clear());
afterEach(() => {
  vi.unstubAllGlobals();
});

describe("router", () => {
  const album = { id: "al", title: "LP", artist: "A", song_count: 1 };

  it("goes back and forward, bringing page state and scroll position with it", () => {
    const router = new Router();
    router.navigate({ view: "search" });
    router.setPageState("query", "zaho");
    const searchPage = router.store.get().entry.key;
    router.saveScroll(searchPage, 420);
    router.navigate({ view: "album", album });
    expect(router.getPageState("query", "")).toBe("");

    expect(router.back()).toBe(true);
    expect(router.store.get().route.view).toBe("search");
    expect(router.getPageState("query", "")).toBe("zaho");
    expect(router.store.get().entry.scrollTop).toBe(420);
    expect(router.store.get()).toMatchObject({ canGoBack: true, canGoForward: true });

    router.forward();
    expect(router.store.get().route.view).toBe("album");
    router.back();
    router.back();
    expect(router.back()).toBe(false);
    expect(router.store.get().route.view).toBe("home");
  });

  it("drops the forward history after a new page and ignores re-opening the same one", () => {
    const router = new Router();
    router.navigate({ view: "library" });
    router.navigate({ view: "library" });
    router.navigate({ view: "discover" });
    router.back();
    router.navigate({ view: "search" });

    expect(router.store.get().canGoForward).toBe(false);
    router.back();
    expect(router.store.get().route.view).toBe("library");
    router.back();
    expect(router.store.get().route.view).toBe("home");
  });
});

describe("Space bar", () => {
  const element = (html: string) => {
    document.body.innerHTML = html;
    return document.body.firstElementChild;
  };

  it("controls playback after using a slider or on the page", () => {
    expect(spaceTogglesPlayback(element('<input type="range">'))).toBe(true);
    expect(spaceTogglesPlayback(element("<div></div>"))).toBe(true);
    expect(spaceTogglesPlayback(document.body)).toBe(true);
  });

  it("is left to text fields and focused buttons", () => {
    for (const html of [
      '<input type="text">',
      '<input type="search">',
      '<input type="checkbox">',
      "<textarea></textarea>",
      "<select></select>",
      "<button>x</button>",
      '<div role="switch"></div>',
      '<div contenteditable="true"></div>',
      '<a href="#x">x</a>',
    ]) {
      expect(spaceTogglesPlayback(element(html)), html).toBe(false);
    }
  });
});

describe("update check", () => {
  const release = (tag: string, url = `https://github.com/JhinxDev/cadence/releases/tag/${tag}`) =>
    vi.fn(async () => jsonResponse({ tag_name: tag, html_url: url }));

  it("asks at most once a day and only reports newer versions", async () => {
    const fetchImpl = release("v0.7.0");
    const day = 24 * 60 * 60 * 1000;
    expect(await checkForUpdate("0.5.1", { now: 1000, fetchImpl })).toMatchObject({ version: "0.7.0" });
    expect(await checkForUpdate("0.5.1", { now: 1000 + day - 1, fetchImpl })).not.toBeNull();
    expect(fetchImpl).toHaveBeenCalledTimes(1);
    expect(await checkForUpdate("0.7.0", { now: 2000, fetchImpl })).toBeNull();
    await checkForUpdate("0.5.1", { now: 1000 + day, fetchImpl });
    expect(fetchImpl).toHaveBeenCalledTimes(2);
  });

  it("refuses a link that does not lead to this project", async () => {
    const fetchImpl = release("v9.9.9", "https://evil.example/download");
    expect(await checkForUpdate("0.5.1", { now: 1, fetchImpl })).toBeNull();
  });

  it("compares versions by number", () => {
    expect(isNewerVersion("v0.10.0", "0.9.9")).toBe(true);
    expect(isNewerVersion("0.5.1", "0.5.1")).toBe(false);
    expect(isNewerVersion("0.5.0", "0.5.1")).toBe(false);
  });
});

describe("playback state sync", () => {
  const report = (count: number, index: number): PlaybackReport => ({
    queue: tracks(...Array.from({ length: count }, (_, i) => `t${i}`)),
    index,
    positionSec: 12.5,
    isPlaying: true,
    contextLabel: "Mix",
    radioSessionId: null,
  });

  it("sends at most 200 tracks around the current one", () => {
    const state = buildPlaybackState(report(500, 300), { id: "me", name: "PC" }, 5000);
    expect(state.queue).toHaveLength(200);
    expect(state.queue[state.index].id).toBe("t300");
    expect(state.updated_at).toBe(5);
  });

  it("offers only another device's recent queue, and not after it was dismissed", async () => {
    const now = 100 * 3600 * 1000;
    let remote: RemotePlaybackState = buildPlaybackState(report(2, 0), { id: "phone", name: "Phone" }, now);
    const sync = new PlaybackStateSync({
      transport: () => ({ get: async () => remote, put: async () => {} }),
      deviceId: "me",
      deviceName: () => "PC",
      now: () => now,
    });
    await sync.refresh();
    expect(sync.offer.get().remote?.device_name).toBe("Phone");
    sync.dismiss();
    await sync.refresh();
    expect(sync.offer.get().remote).toBeNull();

    remote = { ...remote, updated_at: remote.updated_at + 60 };
    await sync.refresh();
    expect(sync.offer.get().remote).not.toBeNull();
    remote = { ...remote, device_id: "me" };
    await sync.refresh();
    expect(sync.offer.get().remote).toBeNull();
    remote = { ...remote, device_id: "phone", updated_at: now / 1000 - 13 * 3600 };
    await sync.refresh();
    expect(sync.offer.get().remote).toBeNull();
  });

  it("sends one report at a time and only the newest one waiting", async () => {
    const sent: number[] = [];
    const gate = deferred<void>();
    const sync = new PlaybackStateSync({
      transport: () => ({
        get: async () => null,
        put: async (state) => {
          sent.push(state.index);
          if (sent.length === 1) await gate.promise;
        },
      }),
      deviceId: "me",
      deviceName: () => "PC",
    });
    sync.report(report(10, 0));
    sync.report(report(10, 1));
    sync.report(report(10, 2));
    gate.resolve();
    await settle();

    expect(sent).toEqual([0, 2]);
  });
});

describe("loudness levelling", () => {
  it("turns loud songs down and never clips quiet ones", () => {
    expect(loudnessMultiplier(-6, true)).toBeCloseTo(0.501, 2);
    expect(loudnessMultiplier(-6, false)).toBe(1);
    expect(loudnessMultiplier(null, true)).toBe(1);
    expect(deckVolume({ volume: 1, gainDb: 6, levelling: true, fade: 1, sleep: 1 })).toBe(1);
    expect(deckVolume({ volume: 0.5, gainDb: 6, levelling: true, fade: 1, sleep: 1 })).toBeCloseTo(0.998, 2);
    expect(deckVolume({ volume: 1, gainDb: -6, levelling: true, fade: 0.5, sleep: 0.5 })).toBeCloseTo(0.125, 2);
  });

  it("applies each song's own gain to its deck", async () => {
    const decks: Array<{ volume: number; play: () => Promise<void> }> = [];
    vi.stubGlobal(
      "Audio",
      vi.fn(function FakeAudio() {
        const deck = {
          volume: 1,
          paused: true,
          currentTime: 0,
          duration: NaN,
          readyState: 0,
          error: null,
          src: "",
          preload: "",
          addEventListener: () => {},
          removeEventListener: () => {},
          setAttribute: () => {},
          removeAttribute: () => {},
          getAttribute: () => null,
          load: () => {},
          play: () => Promise.resolve(),
          pause: () => {},
        };
        decks.push(deck);
        return deck;
      })
    );
    const engine = new CrossfadeAudioEngine({
      resolveUrl: (t) => `https://srv.test/${t.id}`,
      peekNextTrack: () => null,
      onAdvanceFromAuto: () => null,
      onStatusChange: () => {},
      onEndedNoNext: () => {},
      onControlNext: () => {},
      onControlPrev: () => {},
      onControlToggle: () => {},
    });
    engine.setVolume(0.8);
    await engine.playTrack(makeTrack("loud", { gain_db: -6 }));
    const volumes = () => decks.map((d) => d.volume);
    expect(Math.max(...volumes())).toBeCloseTo(0.8 * 0.501, 2);

    engine.setLoudnessLevelling(false);
    expect(Math.max(...volumes())).toBeCloseTo(0.8, 2);
  });
});

describe("a deck that cannot play", () => {
  it("reports silence, not Pause, and leaves the decision to the controller", async () => {
    const decks: Array<{ fire: (type: string) => void }> = [];
    vi.stubGlobal(
      "Audio",
      vi.fn(function FakeAudio() {
        const listeners: Record<string, () => void> = {};
        const deck = {
          volume: 1,
          // A real element that failed to load still says it is not paused.
          paused: false,
          ended: false,
          currentTime: 0,
          duration: NaN,
          readyState: 0,
          error: null as null | { code: number; message: string },
          src: "",
          preload: "",
          fire: (type: string) => listeners[type]?.(),
          addEventListener: (type: string, listener: () => void) => {
            listeners[type] = listener;
          },
          getAttribute: () => deck.src || null,
          removeAttribute: () => {
            deck.src = "";
          },
          load: () => {},
          play: () => new Promise<void>(() => {}),
          pause: () => {},
        };
        decks.push(deck);
        return deck;
      })
    );
    const statuses: boolean[] = [];
    const failures: string[] = [];
    const advance = vi.fn(() => null);
    const engine = new CrossfadeAudioEngine({
      resolveUrl: (t) => `https://srv.test/${t.id}`,
      peekNextTrack: () => null,
      onAdvanceFromAuto: advance,
      onStatusChange: (status) => statuses.push(status.isPlaying),
      onStreamError: (t) => failures.push(t.id),
      onEndedNoNext: () => {},
      onControlNext: () => {},
      onControlPrev: () => {},
      onControlToggle: () => {},
    });
    void engine.playTrack(makeTrack("broken"));
    const active = decks[0] as unknown as { error: object; fire: (type: string) => void };
    active.error = { code: 4, message: "bad source" };
    active.fire("error");
    active.fire("error");

    expect(failures).toEqual(["broken"]);
    expect(statuses.at(-1)).toBe(false);
    expect(advance).not.toHaveBeenCalled();
  });
});

describe("output device", () => {
  it("falls back to the default when the chosen device disappears", async () => {
    let devices = [
      { kind: "audiooutput", deviceId: "default", label: "Default" },
      { kind: "audiooutput", deviceId: "usb", label: "USB headset" },
    ];
    const listeners: Array<() => void> = [];
    vi.stubGlobal("navigator", {
      mediaDevices: {
        enumerateDevices: async () => devices,
        addEventListener: (_: string, listener: () => void) => listeners.push(listener),
        removeEventListener: () => {},
      },
    });
    vi.stubGlobal("HTMLMediaElement", class { setSinkId() {} });
    const setSinkId = vi.fn(async (_id: string) => {});
    let preference = "";
    const notify = vi.fn();
    const outputs = new OutputDeviceController({
      setSinkId,
      preference: () => preference,
      savePreference: (id) => {
        preference = id;
      },
      notify,
    });
    outputs.start();
    await outputs.select("usb");
    expect(setSinkId).toHaveBeenLastCalledWith("usb");

    devices = [devices[0]];
    listeners.forEach((listener) => listener());
    await settle();
    expect(setSinkId).toHaveBeenLastCalledWith("");
    expect(outputs.state.get().activeId).toBe("");
    // The choice is kept for when the headset comes back.
    expect(preference).toBe("usb");
  });
});

describe("why a stream failed", () => {
  const answer = (response: Response) => diagnoseStream("u", (async () => response) as typeof fetch);

  it("reads the Companion's error codes", async () => {
    expect(await answer(jsonResponse({ code: "track_unavailable" }, 404))).toBe("track_unavailable");
    expect(await answer(jsonResponse({ code: "library_offline" }, 503))).toBe("library_offline");
    expect(await answer(new Response("", { status: 401 }))).toBe("unauthorized");
    expect(await answer(new Response("", { status: 502 }))).toBe("server_error");
    expect(await answer(new Response("x", { headers: { "Content-Type": "audio/mpeg" } }))).toBe("playable");
    expect(await answer(jsonResponse({ "subsonic-response": { error: { code: 40 } } }))).toBe("unauthorized");
    expect(await diagnoseStream("u", (async () => { throw new TypeError("net"); }) as typeof fetch)).toBe("offline");
  });
});

describe("Companion client", () => {
  it("uses the documented routes", async () => {
    const calls: string[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = new URL(String(input));
        calls.push(`${init?.method ?? "GET"} ${url.pathname}${url.search}`);
        expect((init?.headers as Record<string, string>).Authorization).toBe("Bearer token");
        return jsonResponse({ releases: [], items: [], state: null });
      })
    );
    const a = companionAccount;
    await cadenceApi.fetchReleases(a);
    await cadenceApi.fetchAlbumDetail(a, "ext:al:1");
    await cadenceApi.fetchArtistProfile(a, "Sinik & Diam's");
    await cadenceApi.fetchFeedback(a);
    await cadenceApi.addFeedback(a, { kind: "artist", artist: "X" });
    await cadenceApi.removeFeedback(a, "artist", "x y");
    await cadenceApi.createServerPlaylist(a, "P", ["1"]);
    await cadenceApi.addToServerPlaylist(a, "p1", ["2"]);
    await cadenceApi.fetchStats(a, "month");
    await cadenceApi.fetchPlaybackState(a);
    await cadenceApi.sendEventBatch(a, []);

    expect(calls).toEqual([
      "GET /api/v1/releases?days=120",
      "GET /api/v1/albums/ext%3Aal%3A1",
      "GET /api/v1/artists/profile?name=Sinik%20%26%20Diam%27s",
      "GET /api/v1/feedback",
      "POST /api/v1/feedback",
      "DELETE /api/v1/feedback/artist?key=x%20y",
      "POST /api/v1/playlists",
      "POST /api/v1/playlists/p1/tracks",
      "GET /api/v1/stats?range=month",
      "GET /api/v1/playback/state",
      "POST /api/v1/events/batch",
    ]);
  });
});

describe("large playlists", () => {
  it("are sent in the batches the server accepts", async () => {
    const sizes: number[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (_input: RequestInfo | URL, init?: RequestInit) => {
        const { track_ids } = JSON.parse(String(init!.body)) as { track_ids: string[] };
        sizes.push(track_ids.length);
        return jsonResponse({ playlist_id: "p", added: track_ids.length, already_there: 0, failed: [] });
      })
    );
    const ids = Array.from({ length: 1201 }, (_, i) => `t${i}`);
    const change = await cadenceApi.createServerPlaylist(companionAccount, "Queue", ids);

    expect(sizes).toEqual([500, 500, 201]);
    expect(change).toMatchObject({ playlist_id: "p", added: 1201 });
  });
});

describe("plain Navidrome playlists and artwork", () => {
  const direct = { ...companionAccount, bearerToken: null };

  it("renames, reorders, adds and deletes through /rest", async () => {
    const calls: Array<[string, string]> = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = new URL(String(input));
        const params = init?.body ? new URLSearchParams(String(init.body)) : url.searchParams;
        for (const key of ["u", "t", "s", "v", "c", "f"]) params.delete(key);
        calls.push([url.pathname, params.toString()]);
        return jsonResponse({ "subsonic-response": { status: "ok" } });
      })
    );
    await subsonicApi.renamePlaylist(direct, "p", "New name");
    await subsonicApi.reorderPlaylist(direct, "p", ["b", "a"]);
    await subsonicApi.addToPlaylist(direct, "p", ["c", "d"]);
    await subsonicApi.deletePlaylist(direct, "p");

    expect(calls).toEqual([
      ["/rest/updatePlaylist.view", "playlistId=p&name=New+name"],
      ["/rest/createPlaylist.view", "playlistId=p&songId=b&songId=a"],
      ["/rest/updatePlaylist.view", "playlistId=p&songIdToAdd=c&songIdToAdd=d"],
      ["/rest/deletePlaylist.view", "id=p"],
    ]);
  });

  it("reads when a song was liked and where its file is", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string) =>
        jsonResponse({
          "subsonic-response": {
            status: "ok",
            ...(String(url).includes("getStarred2")
              ? { starred2: { song: [{ id: "s", title: "T", starred: "2026-12-01T10:00:00Z" }] } }
              : { song: { id: "s", title: "T", artist: "A", album: "B", path: "A/B/T.flac", suffix: "flac", size: 9 } }),
          },
        })
      )
    );
    const [liked] = await subsonicApi.fetchStarredTracks(direct);
    expect(liked.starred_at).toBe("2026-12-01T10:00:00Z");
    expect(await subsonicApi.fetchSongFile(direct, "s")).toMatchObject({
      path: "A/B/T.flac",
      title: "T",
      artist: "A",
      album: "B",
      size: 9,
    });
    // The demo's covers are drawn into the address itself.
    expect(cadenceApi.resolveArtworkUrl(direct, "data:image/png;base64,AA==")).toBe("data:image/png;base64,AA==");
  });

  it("keeps sign-in tokens out of saved artwork links", () => {
    const stored = subsonicApi.coverArtworkUrl(direct, "al-1", 300)!;
    expect(stored).toBe("cover:al-1?size=300");
    const shown = new URL(cadenceApi.resolveArtworkUrl(direct, stored)!);
    expect(shown.pathname).toBe("/rest/getCoverArt.view");
    expect(shown.searchParams.get("id")).toBe("al-1");

    localStorage.setItem("old", JSON.stringify([{ artwork_url: shown.toString() }]));
    scrubStoredCoverUrls("old");
    expect(localStorage.getItem("old")).toBe(JSON.stringify([{ artwork_url: "cover:al-1?size=300" }]));
  });
});
