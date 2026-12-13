import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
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
      onScrobble: () => {},
      onRequestMoreRadio: () => {},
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

describe("Dual-mode UI flows (LoginScreen & Direct Navidrome isolation)", () => {
  const originalFetch = globalThis.fetch;

  beforeEach(() => {
    localStorage.clear();
    if (!HTMLDialogElement.prototype.showModal) {
      HTMLDialogElement.prototype.showModal = function showModal() {
        this.setAttribute("open", "");
      };
    }
    if (!HTMLDialogElement.prototype.close) {
      HTMLDialogElement.prototype.close = function close() {
        this.removeAttribute("open");
        this.dispatchEvent(new Event("close"));
      };
    }
  });

  afterEach(() => {
    cleanup();
    localStorage.clear();
    globalThis.fetch = originalFetch;
    vi.restoreAllMocks();
  });

  it("shows live probe feedback, dual-mode guide, password toggle, and Demo CTA on LoginScreen", async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.endsWith("/api/v1/capabilities")) {
        return new Response("Not Found", { status: 404 });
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
    }) as unknown as typeof fetch;

    render(<App />);

    expect(screen.getByText("Direct Navidrome")).toBeTruthy();
    expect(screen.getByText("Cadence Companion (Optional)")).toBeTruthy();
    expect(screen.getByRole("button", { name: /Try Demo Mode/i })).toBeTruthy();

    const urlInput = screen.getByLabelText(/Server URL/i) as HTMLInputElement;
    fireEvent.change(urlInput, { target: { value: "192.168.1.50:4533" } });
    fireEvent.blur(urlInput);

    await waitFor(() => {
      expect(screen.getByText(/Direct Navidrome \/ OpenSubsonic server detected/i)).toBeTruthy();
    });

    const pwdInput = screen.getByLabelText("Password") as HTMLInputElement;
    expect(pwdInput.type).toBe("password");
    fireEvent.click(screen.getByRole("button", { name: "Show password" }));
    expect(pwdInput.type).toBe("text");
  });

  it("connects in Standalone Direct Navidrome mode with zero /api/v1/* calls after login", async () => {
    const apiV1CallsAfterLogin: string[] = [];
    let loggedIn = false;

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (loggedIn && url.includes("/api/v1/")) {
        apiV1CallsAfterLogin.push(url);
      }
      if (url.endsWith("/api/v1/capabilities")) {
        return new Response("Not Found", { status: 404 });
      }
      if (url.includes("/rest/ping.view")) {
        return jsonResponse({
          "subsonic-response": { status: "ok", version: "1.16.1", type: "navidrome" },
        });
      }
      if (url.includes("/rest/getAlbumList2.view")) {
        return jsonResponse({
          "subsonic-response": {
            status: "ok",
            albumList2: {
              album: [{ id: "alb-9", name: "Obsidian Nights", artist: "Zaho", songCount: 10 }],
            },
          },
        });
      }
      if (url.includes("/rest/getRandomSongs.view")) {
        return jsonResponse({
          "subsonic-response": {
            status: "ok",
            randomSongs: {
              song: [{ id: "song-9", title: "Night Drive", artist: "Zaho", duration: 205 }],
            },
          },
        });
      }
      if (url.includes("/rest/getPlaylists.view")) {
        return jsonResponse({ "subsonic-response": { status: "ok", playlists: { playlist: [] } } });
      }
      if (url.includes("/rest/getArtists.view")) {
        return jsonResponse({ "subsonic-response": { status: "ok", artists: { index: [] } } });
      }
      if (url.includes("/rest/getStarred2.view")) {
        return jsonResponse({ "subsonic-response": { status: "ok", starred2: { song: [] } } });
      }
      if (url.includes("/rest/search3.view")) {
        return jsonResponse({
          "subsonic-response": {
            status: "ok",
            searchResult3: {
              song: [{ id: "song-9", title: "Night Drive", artist: "Zaho", duration: 205 }],
              album: [],
              artist: [],
            },
          },
        });
      }
      return jsonResponse({ "subsonic-response": { status: "ok" } });
    }) as unknown as typeof fetch;

    render(<App />);

    fireEvent.change(screen.getByLabelText(/Server URL/i), {
      target: { value: "http://192.168.1.50:4533" },
    });
    fireEvent.change(screen.getByLabelText("Username"), { target: { value: "alice" } });
    fireEvent.change(screen.getByLabelText("Password"), { target: { value: "pass123" } });

    fireEvent.click(screen.getByRole("button", { name: "Connect to Server" }));

    await waitFor(() => {
      expect(screen.getByRole("button", { name: /Play Library Radio/i })).toBeTruthy();
    });

    loggedIn = true;

    expect(screen.getAllByText("Library Shuffle").length).toBeGreaterThan(0);
    expect(screen.getAllByText(/Direct Navidrome/i).length).toBeGreaterThan(0);
    expect(screen.getByText("Night Drive")).toBeTruthy();

    // Trigger Library Radio and Refresh in Direct Navidrome mode to prove zero /api/v1/* calls
    fireEvent.click(screen.getByRole("button", { name: /Play Library Radio/i }));
    fireEvent.click(screen.getByRole("button", { name: "Refresh" }));

    // Open Settings via interactive Crossfade button and verify Companion Only badge & app version
    fireEvent.click(screen.getByRole("button", { name: "Open crossfade settings" }));
    expect(screen.getByText("Companion Only")).toBeTruthy();
    expect(screen.getAllByText(/^v\d+\.\d+\.\d+$/).length).toBeGreaterThanOrEqual(2);
    const autoSaveToggle = screen.getByLabelText(
      /Auto-save liked discovery songs to Navidrome/i
    ) as HTMLInputElement;
    expect(autoSaveToggle.disabled).toBe(true);
    fireEvent.click(screen.getByRole("button", { name: "Close settings" }));

    // Search in Direct Navidrome mode uses search3.view, never demo tracks or /api/v1/*
    fireEvent.click(screen.getByRole("button", { name: /Search music/i }));
    const searchInput = screen.getByLabelText("Search music");
    fireEvent.change(searchInput, { target: { value: "Night" } });

    await waitFor(() => {
      expect(screen.getByText("From your library")).toBeTruthy();
    });
    expect(apiV1CallsAfterLogin).toEqual([]);
  });

  it("renders v0.4.0 adaptive Home, Listening Pulse, Smart Search Hub, and Mixes in Demo Mode", async () => {
    render(<App />);
    fireEvent.click(screen.getByRole("button", { name: /Try Demo Mode/i }));

    await waitFor(() => {
      expect(screen.getByText("Speed dial")).toBeTruthy();
    });

    // Live 2-page Speed Dial pagination
    expect(screen.getByText("1 / 2")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Next Speed dial page" }));
    expect(screen.getByText("2 / 2")).toBeTruthy();

    // Worth Saving shelf and Listening Pulse card
    expect(screen.getByText("Ready for your library")).toBeTruthy();
    expect(screen.getByText("Evening R&B & Rap pulse")).toBeTruthy();

    // Open Listening Pulse dialog
    fireEvent.click(screen.getByRole("button", { name: /View insights/i }));
    expect(screen.getByText("MOST REPLAYED")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Close Listening Pulse" }));

    // Mixes & Radio view shows editorial and adaptive Time/Artist mixes
    fireEvent.click(screen.getByRole("button", { name: /Mixes & Radio/i }));
    expect(screen.getByText("Built around your artists & time")).toBeTruthy();
    expect(screen.getAllByText("Evening Unwind").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Zaho Mix").length).toBeGreaterThan(0);

    // Open My Supermix and verify Mix Tuner controls & Remix flow
    fireEvent.click(screen.getAllByText("My Supermix")[0]);
    await waitFor(() => {
      expect(screen.getByRole("button", { name: "Deep Cuts" })).toBeTruthy();
    });
    expect(screen.getByRole("button", { name: "Familiar" })).toBeTruthy();
    expect(screen.getByRole("button", { name: "Balanced" })).toBeTruthy();
    expect(screen.getByRole("button", { name: "Discover" })).toBeTruthy();
    expect(screen.getByRole("button", { name: "High Energy" })).toBeTruthy();
    expect(screen.getByRole("button", { name: "Remix" })).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Deep Cuts" }));
    await waitFor(() => {
      expect(screen.getByText(/Deep cuts/i)).toBeTruthy();
    });

    // Smart Search Hub replaces empty idle screen
    fireEvent.click(screen.getByRole("button", { name: /Search music/i }));
    expect(screen.getByText("Recent searches")).toBeTruthy();
    expect(screen.getByText("Picked from your listening")).toBeTruthy();
    expect(screen.getByText("Browse vibes")).toBeTruthy();
  });
});
