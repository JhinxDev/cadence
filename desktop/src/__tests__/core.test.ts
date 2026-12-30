import { afterEach, describe, expect, it, vi } from "vitest";
import { md5 } from "../api/md5";
import { CrossfadeAudioEngine, crossfadeGains, PRELOAD_DEBOUNCE_MS } from "../audio/crossfadeEngine";
import { QueueEngine, shuffleTracks } from "../audio/queueEngine";
import type { Track } from "../types/cadence";
import { buildMiniPlayerState, clampMiniVolume } from "../types/miniPlayer";

function makeTrack(id: string, inLibrary = true): Track {
  return {
    id,
    title: `Track ${id}`,
    artist: "Artist",
    album: "Album",
    duration_sec: 180,
    source: inLibrary ? "library" : "discovery",
    in_library: inLibrary,
    is_preview: false,
    is_starred: false,
  };
}

describe("md5 RFC 1321", () => {
  it("matches official RFC 1321 vectors for Subsonic token hashing", () => {
    expect(md5("")).toBe("d41d8cd98f00b204e9800998ecf8427e");
    expect(md5("abc")).toBe("900150983cd24fb0d6963f7d28e17f72");
    expect(md5("message digest")).toBe("f96b697d7cb7938d525a2f31aaf161d0");
  });
});

describe("crossfadeGains equal-power curve", () => {
  it("preserves unit power across progress and clamps boundaries", () => {
    const start = crossfadeGains(0);
    expect(start.outgoing).toBeCloseTo(1, 4);
    expect(start.incoming).toBeCloseTo(0, 4);

    const mid = crossfadeGains(0.5);
    expect(mid.outgoing ** 2 + mid.incoming ** 2).toBeCloseTo(1, 4);

    const end = crossfadeGains(1);
    expect(end.outgoing).toBeCloseTo(0, 4);
    expect(end.incoming).toBeCloseTo(1, 4);

    expect(crossfadeGains(-1).outgoing).toBeCloseTo(1, 4);
    expect(crossfadeGains(2).incoming).toBeCloseTo(1, 4);
  });
});

describe("QueueEngine", () => {
  it("advances, peeks next, wraps on repeat-all, and removes tracks safely", () => {
    const engine = new QueueEngine();
    engine.load({
      tracks: [makeTrack("1"), makeTrack("2"), makeTrack("3", false)],
      startAt: 2,
      radioSessionId: "rad-1",
      radioMode: "discover",
    });

    expect(engine.currentTrack?.id).toBe("3");
    expect(engine.peekNextTrack()).toBeNull();

    engine.repeatMode = "all";
    expect(engine.peekNextTrack()?.id).toBe("1");

    // Removing before currentIndex keeps currentIndex anchored on track 3
    expect(engine.removeTrack("1")).toBe(true);
    expect(engine.tracks.map((t) => t.id)).toEqual(["2", "3"]);
    expect(engine.currentIndex).toBe(1);
    expect(engine.currentTrack?.id).toBe("3");

    // Replacing upcoming keeps history intact and swaps future tracks cleanly
    engine.replaceUpcoming([makeTrack("3", false), makeTrack("4", false)], "discover");
    expect(engine.tracks.map((t) => t.id)).toEqual(["2", "3", "4"]);
    expect(engine.upNextTracks.map((t) => t.id)).toEqual(["4"]);
  });

  it("restores currentIndex from a saved QueueStateSnapshot and shuffles without mutation", () => {
    const engine = new QueueEngine();
    const list = [makeTrack("a"), makeTrack("b"), makeTrack("c"), makeTrack("d")];
    engine.load({
      tracks: list,
      currentIndex: 2,
      radioSessionId: "rad-9",
      radioMode: "familiar",
      isRadioActive: true,
      contextTitle: "My Supermix",
    });

    expect(engine.currentIndex).toBe(2);
    expect(engine.currentTrack?.id).toBe("c");
    expect(engine.snapshot().currentIndex).toBe(2);

    const originalIds = list.map((t) => t.id);
    const shuffled = shuffleTracks(list);
    expect(list.map((t) => t.id)).toEqual(originalIds);
    expect(shuffled.map((t) => t.id).sort()).toEqual([...originalIds].sort());
  });
});

class FakeAudioElement {
  private listeners = new Map<string, Array<() => void>>();
  private _src = "";
  preload = "auto";
  volume = 1;
  readyState = 0;
  duration = 200;
  currentTime = 0;
  paused = true;
  ended = false;
  error: { code: number; message: string } | null = null;
  playImpl: (audio: FakeAudioElement) => Promise<void> = async () => {
    this.paused = false;
  };
  loadCount = 0;
  playCount = 0;

  get src(): string {
    return this._src;
  }

  set src(val: string) {
    this._src = val;
    this.readyState = 0;
  }

  getAttribute(name: string): string | null {
    if (name === "src") return this._src ? this._src : null;
    return null;
  }

  removeAttribute(name: string): void {
    if (name === "src") this._src = "";
  }

  addEventListener(type: string, cb: () => void): void {
    const arr = this.listeners.get(type) ?? [];
    arr.push(cb);
    this.listeners.set(type, arr);
  }

  dispatch(type: string): void {
    for (const cb of this.listeners.get(type) ?? []) {
      cb();
    }
  }

  load(): void {
    this.loadCount += 1;
  }

  play(): Promise<void> {
    this.playCount += 1;
    return this.playImpl(this);
  }

  pause(): void {
    this.paused = true;
  }
}

describe("CrossfadeAudioEngine regression suite", () => {
  const originalAudio = globalThis.Audio;
  const originalMediaMetadata = globalThis.MediaMetadata;
  const originalMediaSession = Object.getOwnPropertyDescriptor(navigator, "mediaSession");

  afterEach(() => {
    globalThis.Audio = originalAudio;
    globalThis.MediaMetadata = originalMediaMetadata;
    if (originalMediaSession) {
      Object.defineProperty(navigator, "mediaSession", originalMediaSession);
    } else {
      Reflect.deleteProperty(navigator, "mediaSession");
    }
  });

  function installFakeMediaEnv() {
    const created: FakeAudioElement[] = [];
    globalThis.Audio = vi.fn(function MockAudio() {
      const el = new FakeAudioElement();
      created.push(el);
      return el;
    }) as unknown as typeof HTMLAudioElement;

    const actionHandlers = new Map<string, (details?: { seekTime?: number }) => void>();
    globalThis.MediaMetadata = vi.fn(function MockMetadata(init: MediaMetadataInit) {
      return init;
    }) as unknown as typeof MediaMetadata;
    Object.defineProperty(navigator, "mediaSession", {
      configurable: true,
      value: {
        metadata: null,
        playbackState: "none",
        setActionHandler: (action: string, handler: ((details?: { seekTime?: number }) => void) | null) => {
          if (handler) actionHandlers.set(action, handler);
        },
      },
    });
    return { created, actionHandlers };
  }

  function preloadingEngine(next: () => Track | null) {
    const engine = new CrossfadeAudioEngine({
      resolveUrl: (t) => `https://cadence.test/stream/${t.id}`,
      peekNextTrack: next,
      onAdvanceFromAuto: () => null,
      onStatusChange: () => {},
      onEndedNoNext: () => {},
      onControlNext: () => {},
      onControlPrev: () => {},
      onControlToggle: () => {},
    });
    return engine;
  }

  /** Plays on in steps of a second, the way `timeupdate` reports it. */
  const playOn = (deck: FakeAudioElement, from: number, to: number) => {
    for (let at = from; at <= to; at += 1) {
      deck.currentTime = at;
      deck.dispatch("timeupdate");
    }
  };

  it("loads the next song once this one plays steadily, and Next starts it without loading again", async () => {
    const { created } = installFakeMediaEnv();
    const engine = preloadingEngine(() => makeTrack("n1"));
    await engine.playTrack(makeTrack("a"));
    const [first, second] = created;

    playOn(first, 1, 2);
    expect(second.src).toBe("");
    playOn(first, 3, 5);
    expect(second.src).toBe("https://cadence.test/stream/n1");
    const loads = second.loadCount;

    // Pausing and seeking keep what was prepared.
    engine.pause();
    engine.seek(40);
    expect(second.src).toBe("https://cadence.test/stream/n1");

    second.readyState = 4;
    await engine.playTrack(makeTrack("n1"));
    expect(second.loadCount).toBe(loads);
    expect(second.playCount).toBe(1);
    expect(first.src).toBe("");
  });

  it("replaces the prepared song when something else comes next, after the changes stop", async () => {
    vi.useFakeTimers();
    try {
      const { created } = installFakeMediaEnv();
      let next = makeTrack("n1");
      const engine = preloadingEngine(() => next);
      await engine.playTrack(makeTrack("a"));
      const [first, second] = created;
      playOn(first, 1, 5);

      // The same next song stays loaded.
      engine.recheckStandby();
      expect(second.src).toBe("https://cadence.test/stream/n1");

      next = makeTrack("n2");
      engine.recheckStandby();
      expect(second.src).toBe("");
      playOn(first, 6, 6);
      expect(second.src).toBe("");

      vi.advanceTimersByTime(PRELOAD_DEBOUNCE_MS);
      playOn(first, 7, 7);
      expect(second.src).toBe("https://cadence.test/stream/n2");
    } finally {
      vi.useRealTimers();
    }
  });

  it("starts over, not from the prepared deck, when the next song is a different one", async () => {
    const { created } = installFakeMediaEnv();
    const engine = preloadingEngine(() => makeTrack("n1"));
    await engine.playTrack(makeTrack("a"));
    const [first, second] = created;
    playOn(first, 1, 5);

    await engine.playTrack(makeTrack("other"));

    expect(first.src).toBe("https://cadence.test/stream/other");
    expect(second.src).toBe("");
  });

  it("starts playback when toggle() is called after restoreMetadataOnly() without prior decks", async () => {
    const { created } = installFakeMediaEnv();
    const statuses: Array<{ isPlaying: boolean; currentTime: number }> = [];
    const errors: string[] = [];
    const track = makeTrack("restored-1");

    const engine = new CrossfadeAudioEngine({
      resolveUrl: (t) => `https://cadence.test/stream/${t.id}`,
      peekNextTrack: () => null,
      onAdvanceFromAuto: () => null,
      onStatusChange: (s) => statuses.push({ isPlaying: s.isPlaying, currentTime: s.currentTime }),
      onEndedNoNext: () => {},
      onPlaybackError: (msg) => errors.push(msg),
      onControlNext: () => {},
      onControlPrev: () => {},
      onControlToggle: () => engine.toggle(),
    });

    engine.restoreMetadataOnly(track, 45, 200);
    expect(created).toHaveLength(0);

    engine.toggle();
    await Promise.resolve();
    await Promise.resolve();

    expect(created).toHaveLength(2);
    expect(created[0].getAttribute("src")).toBe("https://cadence.test/stream/restored-1");
    expect(created[0].loadCount).toBe(1);
    expect(created[0].playCount).toBe(1);
    expect(errors).toEqual([]);

    created[0].readyState = 1;
    created[0].dispatch("loadedmetadata");
    expect(created[0].currentTime).toBe(45);
  });

  it("updates restored timestamp on seek() before decks exist and starts there on toggle()", async () => {
    const { created } = installFakeMediaEnv();
    const track = makeTrack("restored-seek");

    const engine = new CrossfadeAudioEngine({
      resolveUrl: (t) => `https://cadence.test/stream/${t.id}`,
      peekNextTrack: () => null,
      onAdvanceFromAuto: () => null,
      onStatusChange: () => {},
      onEndedNoNext: () => {},
      onControlNext: () => {},
      onControlPrev: () => {},
      onControlToggle: () => engine.toggle(),
    });

    engine.restoreMetadataOnly(track, 0, 200);
    engine.seek(62);
    engine.toggle();
    await Promise.resolve();

    created[0].readyState = 1;
    created[0].dispatch("loadedmetadata");
    expect(created[0].currentTime).toBe(62);
  });

  it("suppresses AbortError when rapid playTrack() or pause() supersedes an in-flight play()", async () => {
    const { created } = installFakeMediaEnv();
    const errors: string[] = [];
    const t1 = makeTrack("t1");
    const t2 = makeTrack("t2");

    let rejectFirstPlay: (err: unknown) => void = () => {};
    const engine = new CrossfadeAudioEngine({
      resolveUrl: (t) => `https://cadence.test/stream/${t.id}`,
      peekNextTrack: () => null,
      onAdvanceFromAuto: () => null,
      onStatusChange: () => {},
      onEndedNoNext: () => {},
      onPlaybackError: (msg) => errors.push(msg),
      onControlNext: () => {},
      onControlPrev: () => {},
      onControlToggle: () => engine.toggle(),
    });

    const p1 = engine.playTrack(t1);
    created[0].playImpl = () =>
      new Promise((_, reject) => {
        rejectFirstPlay = reject;
      });
    // Re-trigger with explicit pending promise on deckA
    const p1b = engine.playTrack(t1);
    created[0].playImpl = async (el) => {
      el.paused = false;
    };
    const p2 = engine.playTrack(t2);
    rejectFirstPlay(new DOMException("The play() request was interrupted", "AbortError"));
    await Promise.all([p1, p1b, p2]);

    // Also test pause() interrupting an in-flight play()
    let rejectPausedPlay: (err: unknown) => void = () => {};
    created[0].playImpl = () =>
      new Promise((_, reject) => {
        rejectPausedPlay = reject;
      });
    const p3 = engine.playTrack(t1);
    engine.pause();
    rejectPausedPlay(new DOMException("interrupted by pause", "AbortError"));
    await p3;

    expect(errors).toEqual([]);
  });

  it("recovers in resume() after a deck error and routes MediaSession play/pause separately", async () => {
    const { created, actionHandlers } = installFakeMediaEnv();
    const onPlay = vi.fn();
    const onPause = vi.fn();
    const track = makeTrack("err-track");
    track.artwork_url = "/api/v1/artwork/cover-1";

    const engine = new CrossfadeAudioEngine({
      resolveUrl: (t) => `https://cadence.test/stream/${t.id}`,
      resolveArtworkUrl: (raw) => (raw ? `https://cadence.test${raw}` : null),
      peekNextTrack: () => null,
      onAdvanceFromAuto: () => null,
      onStatusChange: () => {},
      onEndedNoNext: () => {},
      onControlNext: () => {},
      onControlPrev: () => {},
      onControlToggle: () => {},
      onControlPlay: onPlay,
      onControlPause: onPause,
    });

    await engine.playTrack(track);
    created[0].error = { code: 4, message: "Format error" };
    created[0].paused = true;

    await engine.resume();
    expect(created[0].loadCount).toBe(2);
    expect(created[0].playCount).toBe(2);

    actionHandlers.get("play")?.();
    actionHandlers.get("pause")?.();
    expect(onPlay).toHaveBeenCalledTimes(1);
    expect(onPause).toHaveBeenCalledTimes(1);
  });
});

describe("Mini-player state helpers", () => {
  it("clamps volume between 0 and 1 and falls back cleanly on non-finite input", () => {
    expect(clampMiniVolume(-0.4)).toBe(0);
    expect(clampMiniVolume(1.5)).toBe(1);
    expect(clampMiniVolume(0.754)).toBe(0.75);
    expect(clampMiniVolume(Number.NaN)).toBe(0.9);
  });

  it("maps active discovery track and null track snapshots cleanly", () => {
    const discoveryTrack = makeTrack("disc-1", false);
    const active = buildMiniPlayerState({
      track: discoveryTrack,
      artworkUrl: "https://example.invalid/art.jpg",
      isPlaying: true,
      isBuffering: false,
      currentTime: 42.3,
      duration: 180,
      volume: 1.2,
      canSave: true,
      isSaving: false,
      contextTitle: "Discover Mix",
      hasAccount: true,
    });
    expect(active.track?.id).toBe("disc-1");
    expect(active.track?.inLibrary).toBe(false);
    expect(active.track?.artworkUrl).toBe("https://example.invalid/art.jpg");
    expect(active.volume).toBe(1);
    expect(active.canSave).toBe(true);

    const empty = buildMiniPlayerState({
      track: null,
      artworkUrl: null,
      isPlaying: false,
      isBuffering: false,
      currentTime: -5,
      duration: 0,
      volume: 0,
      canSave: false,
      isSaving: false,
      contextTitle: null,
      hasAccount: false,
    });
    expect(empty.track).toBeNull();
    expect(empty.currentTime).toBe(0);
  });

  it("reports the start of a track once, then its position, so the controller can count the play", async () => {
    const originalAudio = globalThis.Audio;
    const originalMediaMetadata = globalThis.MediaMetadata;
    const originalMediaSession = Object.getOwnPropertyDescriptor(navigator, "mediaSession");
    try {
      const created: FakeAudioElement[] = [];
      globalThis.Audio = vi.fn(function MockAudio() {
        const el = new FakeAudioElement();
        created.push(el);
        return el;
      }) as unknown as typeof HTMLAudioElement;
      globalThis.MediaMetadata = vi.fn(function MockMetadata(init: MediaMetadataInit) {
        return init;
      }) as unknown as typeof MediaMetadata;
      Object.defineProperty(navigator, "mediaSession", {
        configurable: true,
        value: { metadata: null, playbackState: "none", setActionHandler: () => {} },
      });

      const events: Array<{ id: string; kind: string }> = [];
      const engine = new CrossfadeAudioEngine({
        resolveUrl: (t) => `https://cadence.test/${t.id}`,
        peekNextTrack: () => null,
        onAdvanceFromAuto: () => null,
        onStatusChange: () => {},
        onTrackStarted: (track) => events.push({ id: track.id, kind: "started" }),
        onProgress: (track, position) => events.push({ id: track.id, kind: `at ${position}` }),
        onEndedNoNext: () => {},
        onControlNext: () => {},
        onControlPrev: () => {},
        onControlToggle: () => {},
      });

      await engine.playTrack(makeTrack("ev-1"));
      expect(events).toEqual([{ id: "ev-1", kind: "started" }]);

      created[0].duration = 180;
      created[0].currentTime = 140;
      created[0].dispatch("timeupdate");
      expect(events).toEqual([
        { id: "ev-1", kind: "started" },
        { id: "ev-1", kind: "at 140" },
      ]);
    } finally {
      globalThis.Audio = originalAudio;
      globalThis.MediaMetadata = originalMediaMetadata;
      if (originalMediaSession) {
        Object.defineProperty(navigator, "mediaSession", originalMediaSession);
      } else {
        Reflect.deleteProperty(navigator, "mediaSession");
      }
    }
  });
});
