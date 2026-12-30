import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import App from "../App";
import {
  normalizeBaseUrl,
  probeCapabilities,
  probeServerMode,
} from "../api/cadenceClient";
import {
  fetchRandomSongs,
  fetchSimilarSongs,
  fetchSubsonicLyrics,
  searchSubsonic,
  starTrackSubsonic,
} from "../api/subsonicClient";
import { CrossfadeAudioEngine } from "../audio/crossfadeEngine";
import type { Track, UserAccount } from "../types/cadence";

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function makeAccount(overrides: Partial<UserAccount> = {}): UserAccount {
  return {
    serverUrl: "https://navidrome.example.com",
    username: "listener",
    password: "secret",
    bearerToken: null,
    isDemo: false,
    ...overrides,
  };
}

function makeTrack(id: string, inLibrary = true): Track {
  return {
    id,
    title: `Song ${id}`,
    artist: "Artist Name",
    album: "Album Title",
    duration_sec: 195,
    source: inLibrary ? "library" : "discovery",
    in_library: inLibrary,
    is_preview: false,
    is_starred: false,
  };
}

describe("URL normalization & server capability probing", () => {
  const originalFetch = globalThis.fetch;

  afterEach(() => {
    globalThis.fetch = originalFetch;
    vi.restoreAllMocks();
  });

  it("normalizes local/LAN hosts to http and public domains to https while preserving explicit schemes", () => {
    expect(normalizeBaseUrl("music.example.com/")).toBe("https://music.example.com");
    expect(normalizeBaseUrl("http://music.example.com///")).toBe("http://music.example.com");
    expect(normalizeBaseUrl("localhost:4533")).toBe("http://localhost:4533");
    expect(normalizeBaseUrl("192.168.1.50:4533")).toBe("http://192.168.1.50:4533");
    expect(normalizeBaseUrl("10.0.0.12:8000")).toBe("http://10.0.0.12:8000");
    expect(normalizeBaseUrl("navidrome.local:4533")).toBe("http://navidrome.local:4533");
    expect(normalizeBaseUrl("")).toBe("");
  });

  it("rejects non-Cadence JSON in probeCapabilities and detects Navidrome via OpenSubsonic ping", async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.endsWith("/api/v1/capabilities")) {
        return jsonResponse({ status: "ok", service: "other-app" });
      }
      if (url.includes("/rest/ping.view")) {
        return jsonResponse({
          "subsonic-response": {
            status: "failed",
            version: "1.16.1",
            type: "navidrome",
            openSubsonic: true,
          },
        });
      }
      return new Response("Not Found", { status: 404 });
    });
    globalThis.fetch = fetchMock as unknown as typeof fetch;

    expect(await probeCapabilities("https://navidrome.example.com")).toBeNull();
    const probe = await probeServerMode("navidrome.example.com");
    expect(probe.kind).toBe("navidrome");
    if (probe.kind === "navidrome") {
      expect(probe.info.serverType).toBe("navidrome");
      expect(probe.info.openSubsonic).toBe(true);
      expect(probe.info.version).toBe("1.16.1");
    }
  });

  it("detects Cadence Companion when /api/v1/capabilities returns valid service metadata", async () => {
    globalThis.fetch = vi.fn(async () =>
      jsonResponse({
        service: "cadence",
        version: "0.3.0",
        discovery_enabled: true,
        full_discovery_streaming: true,
        save_to_library_enabled: true,
        lyrics_enabled: true,
        subsonic_proxy_enabled: true,
        mode: "companion",
        provider: "command",
        library_delete_enabled: true,
      })
    ) as unknown as typeof fetch;

    const probe = await probeServerMode("cadence.example.com");
    expect(probe.kind).toBe("companion");
    if (probe.kind === "companion") {
      expect(probe.capabilities.full_discovery_streaming).toBe(true);
      expect(probe.capabilities.mode).toBe("companion");
    }
  });
});

describe("Direct OpenSubsonic client helpers", () => {
  const originalFetch = globalThis.fetch;

  afterEach(() => {
    globalThis.fetch = originalFetch;
    vi.restoreAllMocks();
  });

  it("searches, fetches random/similar songs, and toggles stars using /rest/* endpoints", async () => {
    const requestedUrls: string[] = [];
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      requestedUrls.push(url);
      if (url.includes("/rest/search3.view")) {
        return jsonResponse({
          "subsonic-response": {
            status: "ok",
            searchResult3: {
              song: [{ id: "s1", title: "Midnight", artist: "Zaho", album: "Dima", duration: 210 }],
              album: [{ id: "a1", name: "Dima", artist: "Zaho", year: 2008, songCount: 15 }],
              artist: [{ id: "ar1", name: "Zaho" }],
            },
          },
        });
      }
      if (url.includes("/rest/getRandomSongs.view")) {
        return jsonResponse({
          "subsonic-response": {
            status: "ok",
            randomSongs: {
              song: [{ id: "r1", title: "Random Song", artist: "Artist", duration: 180 }],
            },
          },
        });
      }
      if (url.includes("/rest/getSimilarSongs2.view")) {
        return jsonResponse({
          "subsonic-response": {
            status: "ok",
            similarSongs2: {
              song: [{ id: "sim1", title: "Similar Song", artist: "Artist", duration: 200 }],
            },
          },
        });
      }
      return jsonResponse({ "subsonic-response": { status: "ok" } });
    }) as unknown as typeof fetch;

    const acct = makeAccount();
    const search = await searchSubsonic(acct, "Zaho");
    expect(search.library_tracks).toHaveLength(1);
    expect(search.discovery_tracks).toEqual([]);
    expect(search.library_albums[0].title).toBe("Dima");
    expect(search.artists[0].name).toBe("Zaho");

    const randoms = await fetchRandomSongs(acct, 5);
    expect(randoms[0].id).toBe("r1");

    const similar = await fetchSimilarSongs(acct, "s1", 5);
    expect(similar[0].id).toBe("sim1");

    await starTrackSubsonic(acct, "s1", true);
    await starTrackSubsonic(acct, "s1", false);

    expect(requestedUrls.some((u) => u.includes("/rest/star.view"))).toBe(true);
    expect(requestedUrls.some((u) => u.includes("/rest/unstar.view"))).toBe(true);
    expect(requestedUrls.every((u) => !u.includes("/api/v1/"))).toBe(true);
  });

  it("fetches structured synced lyrics via OpenSubsonic getLyricsBySongId.view in Direct mode", async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes("/rest/getLyricsBySongId.view")) {
        return jsonResponse({
          "subsonic-response": {
            status: "ok",
            lyricsList: {
              structuredLyrics: [
                {
                  synced: true,
                  line: [
                    { start: 1200, value: "First line" },
                    { start: 4500, value: "Second line" },
                  ],
                },
              ],
            },
          },
        });
      }
      return jsonResponse({ "subsonic-response": { status: "ok" } });
    }) as unknown as typeof fetch;

    const lyrics = await fetchSubsonicLyrics(makeAccount(), makeTrack("s1"));
    expect(lyrics?.synced).toBe(true);
    expect(lyrics?.source).toBe("navidrome");
    expect(lyrics?.lines).toHaveLength(2);
    expect(lyrics?.lines[0]).toEqual({ time_ms: 1200, text: "First line" });
  });
});

describe("CrossfadeAudioEngine reset()", () => {
  const originalAudio = globalThis.Audio;
  const originalMediaSession = Object.getOwnPropertyDescriptor(navigator, "mediaSession");

  afterEach(() => {
    globalThis.Audio = originalAudio;
    if (originalMediaSession) {
      Object.defineProperty(navigator, "mediaSession", originalMediaSession);
    } else {
      Reflect.deleteProperty(navigator, "mediaSession");
    }
  });

  it("clears playback state and MediaSession metadata on reset", async () => {
    globalThis.Audio = vi.fn(function MockAudio() {
      return {
        preload: "auto",
        volume: 1,
        readyState: 0,
        duration: 200,
        currentTime: 0,
        paused: true,
        ended: false,
        error: null,
        addEventListener: () => {},
        getAttribute: () => null,
        removeAttribute: () => {},
        load: () => {},
        play: async () => {},
        pause: () => {},
      };
    }) as unknown as typeof HTMLAudioElement;

    const mediaSessionMock = {
      metadata: { title: "Prev" } as unknown,
      playbackState: "playing",
      setActionHandler: () => {},
    };
    Object.defineProperty(navigator, "mediaSession", {
      configurable: true,
      value: mediaSessionMock,
    });

    const statuses: Array<{ isPlaying: boolean; duration: number }> = [];
    const engine = new CrossfadeAudioEngine({
      resolveUrl: (t) => `https://cadence.test/${t.id}`,
      peekNextTrack: () => null,
      onAdvanceFromAuto: () => null,
      onStatusChange: (s) => statuses.push({ isPlaying: s.isPlaying, duration: s.duration }),
      onEndedNoNext: () => {},
      onControlNext: () => {},
      onControlPrev: () => {},
      onControlToggle: () => {},
    });

    engine.restoreMetadataOnly(makeTrack("t1"), 25, 195);
    engine.reset();

    expect(mediaSessionMock.metadata).toBeNull();
    expect(mediaSessionMock.playbackState).toBe("none");
    expect(statuses[statuses.length - 1]).toEqual({ isPlaying: false, duration: 0 });
  });
});

describe("Sign-in and a plain Navidrome server", () => {
  const originalFetch = globalThis.fetch;

  beforeEach(() => {
    localStorage.clear();
    HTMLDialogElement.prototype.showModal ??= function showModal(this: HTMLDialogElement) {
      this.setAttribute("open", "");
    };
  });

  afterEach(() => {
    cleanup();
    localStorage.clear();
    globalThis.fetch = originalFetch;
    vi.restoreAllMocks();
  });

  const fillIn = (url: string, password = "pass123") => {
    fireEvent.change(screen.getByLabelText("Server address"), { target: { value: url } });
    fireEvent.change(screen.getByLabelText("Username"), { target: { value: "alice" } });
    fireEvent.change(screen.getByLabelText("Password"), { target: { value: password } });
  };

  it("says which server answers, shows the password on request and offers demo mode", async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes("/rest/ping.view")) {
        return jsonResponse({
          "subsonic-response": { status: "failed", version: "1.16.1", type: "navidrome", openSubsonic: true },
        });
      }
      return new Response("Not Found", { status: 404 });
    }) as unknown as typeof fetch;

    render(<App />);
    expect(screen.getByRole("button", { name: "Try demo mode" })).toBeTruthy();
    fireEvent.change(screen.getByLabelText("Server address"), { target: { value: "192.168.1.50:4533" } });
    await waitFor(() => expect(screen.getByText("Navidrome server found, version 1.16.1")).toBeTruthy());

    const password = screen.getByLabelText("Password") as HTMLInputElement;
    expect(password.type).toBe("password");
    fireEvent.click(screen.getByRole("button", { name: "Show password" }));
    expect(password.type).toBe("text");
  });

  it("stays on the sign-in screen and says why when the server refuses", async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).includes("/rest/")) {
        return jsonResponse({
          "subsonic-response": { status: "failed", error: { code: 40, message: "Wrong username or password" } },
        });
      }
      return new Response("Not Found", { status: 404 });
    }) as unknown as typeof fetch;

    render(<App />);
    fillIn("http://192.168.1.50:4533", "wrong");
    fireEvent.click(screen.getByRole("button", { name: "Sign in" }));
    await waitFor(() => expect(screen.getByRole("alert").textContent).toMatch(/password/i));
    expect(screen.getByRole("heading", { name: "Sign in to Cadence" })).toBeTruthy();
  });

  it("hides what a plain Navidrome cannot do and never calls /api/v1 after sign-in", async () => {
    const apiCalls: string[] = [];
    let signedIn = false;
    const song = { id: "song-9", title: "Night Drive", artist: "Marlowe Vale", album: "Night Kitchen", albumId: "alb-9", duration: 205 };
    const ok = (body: object) => jsonResponse({ "subsonic-response": { status: "ok", ...body } });

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes("/api/v1/")) {
        if (signedIn) apiCalls.push(url);
        return new Response("Not Found", { status: 404 });
      }
      if (url.includes("/rest/ping.view")) return ok({ version: "1.16.1", type: "navidrome" });
      if (url.includes("/rest/getAlbumList2.view")) {
        return ok({ albumList2: { album: [{ id: "alb-9", name: "Night Kitchen", artist: "Marlowe Vale", songCount: 10 }] } });
      }
      if (url.includes("/rest/getRandomSongs.view")) return ok({ randomSongs: { song: [song] } });
      if (url.includes("/rest/search3.view")) return ok({ searchResult3: { song: [song], album: [], artist: [] } });
      if (url.includes("/rest/getPlaylists.view")) return ok({ playlists: { playlist: [] } });
      if (url.includes("/rest/getArtists.view")) return ok({ artists: { index: [] } });
      if (url.includes("/rest/getStarred2.view")) return ok({ starred2: { song: [] } });
      return ok({});
    }) as unknown as typeof fetch;

    render(<App />);
    fillIn("http://192.168.1.50:4533");
    fireEvent.click(screen.getByRole("button", { name: "Sign in" }));
    await waitFor(() => expect(screen.getByRole("navigation", { name: "Main" })).toBeTruthy());
    signedIn = true;

    const nav = screen.getByRole("navigation", { name: "Main" });
    expect(within(nav).queryByRole("button", { name: "Discover" })).toBeNull();
    expect(within(nav).queryByRole("button", { name: "Stats" })).toBeNull();
    await waitFor(() => expect(screen.getAllByText("Night Drive").length).toBeGreaterThan(0));
    expect(screen.queryByText(/Continue from/)).toBeNull();

    fireEvent.click(screen.getAllByRole("button", { name: "More for Night Drive" })[0]);
    const actions = screen.getAllByRole("menuitem").map((item) => item.textContent);
    expect(actions).toContain("Play next");
    for (const missing of ["Don't play again", "Save to library", "Delete from library"]) {
      expect(actions).not.toContain(missing);
    }
    fireEvent.keyDown(screen.getByRole("menu"), { key: "Escape" });

    fireEvent.click(within(nav).getByRole("button", { name: "Settings" }));
    expect(screen.queryByText("Hidden songs and artists")).toBeNull();
    expect(screen.queryByRole("button", { name: "Save songs I like" })).toBeNull();

    fireEvent.click(within(nav).getByRole("button", { name: "Search" }));
    fireEvent.change(screen.getByLabelText("Search songs, artists and albums"), { target: { value: "Night" } });
    await waitFor(() => expect(screen.getByRole("heading", { name: "Best match" })).toBeTruthy());

    fireEvent.click(within(nav).getByRole("button", { name: "Library" }));
    fireEvent.click(screen.getByRole("tab", { name: "Songs" }));
    fireEvent.click(screen.getByRole("radio", { name: "Liked" }));
    expect(screen.getByText("Nothing liked yet")).toBeTruthy();
    fireEvent.click(screen.getByRole("radio", { name: "All songs" }));
    fireEvent.click((await screen.findAllByRole("button", { name: "Marlowe Vale" }))[0]);
    await waitFor(() => expect(screen.getByRole("grid", { name: "Songs" })).toBeTruthy());

    expect(apiCalls).toEqual([]);
  });
});
