import { vi } from "vitest";
import type { CrossfadeAudioEngine, CrossfadeControllerCallbacks } from "../audio/crossfadeEngine";
import type { OutboxItem } from "../playback/listeningOutbox";
import {
  PlaybackController,
  type PlaybackControllerOptions,
  type PlaybackHost,
  type PlaybackSettings,
} from "../playback/playbackController";
import type { RadioSeed, RadioSource } from "../playback/radioSource";
import type { StreamProblem } from "../playback/streamProblem";
import type { RadioBatch, RadioMode, Track, UserAccount } from "../types/cadence";

export function makeTrack(id: string, extra: Partial<Track> = {}): Track {
  return {
    id,
    title: `Song ${id}`,
    artist: `Artist ${id}`,
    album: "Album",
    duration_sec: 180,
    source: "library",
    in_library: true,
    is_preview: false,
    is_starred: false,
    ...extra,
  };
}

export const tracks = (...ids: string[]): Track[] => ids.map((id) => makeTrack(id));
export const idsOf = (list: Track[]): string[] => list.map((track) => track.id);

/** Lets every settled promise run its callbacks. */
export async function settle(): Promise<void> {
  for (let i = 0; i < 20; i++) await Promise.resolve();
}

export function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

export function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

/** Stands in for the two audio decks; the test plays the part of the media element. */
export class FakeEngine {
  log: string[] = [];
  track: Track | null = null;
  playing = false;
  position = 0;
  sleepLevel = 1;
  standbyCancelled = 0;
  standbyRechecked = 0;

  constructor(
    readonly callbacks: CrossfadeControllerCallbacks,
    private readonly clock: { now: number }
  ) {}

  private status(isBuffering = false): void {
    this.callbacks.onStatusChange({
      isPlaying: this.playing,
      isBuffering,
      currentTime: this.position,
      duration: this.track?.duration_sec ?? 0,
      isCrossfading: false,
    });
  }

  setCrossfadeDuration(): void {}
  setVolume(): void {}
  setLoudnessLevelling(): void {}
  setSleepLevel(level: number): void {
    this.sleepLevel = level;
  }
  setSinkId(): Promise<void> {
    return Promise.resolve();
  }
  cancelCrossfadeAndStandby(): void {
    this.standbyCancelled += 1;
  }
  recheckStandby(): void {
    this.standbyRechecked += 1;
  }
  playTrack(track: Track, position = 0): Promise<void> {
    this.log.push(`play ${track.id}`);
    this.track = track;
    this.position = position;
    this.playing = true;
    this.status();
    this.callbacks.onTrackStarted?.(track);
    return Promise.resolve();
  }
  restoreMetadataOnly(track: Track, position: number): void {
    this.log.push(`load ${track.id}`);
    this.track = track;
    this.position = position;
    this.playing = false;
    this.status();
  }
  resume(): Promise<void> {
    this.playing = true;
    this.status();
    return Promise.resolve();
  }
  pause(): void {
    this.playing = false;
    this.status();
  }
  reset(): void {
    this.log.push("reset");
    this.track = null;
    this.playing = false;
    this.position = 0;
    this.status();
  }
  seek(seconds: number): void {
    this.position = seconds;
    this.status();
  }
  isAudible(): boolean {
    return this.playing;
  }

  /* Things a real media element does. */

  listen(seconds: number): void {
    for (let i = 0; i < seconds; i++) {
      this.clock.now += 1000;
      this.position += 1;
      this.status();
      if (this.track) this.callbacks.onProgress?.(this.track, this.position, this.track.duration_sec);
    }
  }

  /** The data stops coming, without an error. */
  stall(): void {
    this.status(true);
  }

  /** The song reaches its end by itself. */
  end(): void {
    const next = this.callbacks.onAdvanceFromAuto();
    if (next) {
      this.track = next;
      this.position = 0;
      this.log.push(`auto ${next.id}`);
      this.status();
      this.callbacks.onTrackStarted?.(next);
    } else {
      this.playing = false;
      this.status();
      this.callbacks.onEndedNoNext();
    }
  }

  fail(url: string | null = `https://srv.test/stream/${this.track?.id}`): void {
    this.playing = false;
    this.status();
    this.callbacks.onStreamError?.(this.track as Track, this.position, {
      url,
      mediaCode: 4,
      message: "failed",
    });
  }
}

/** A radio whose answers the test hands out when it likes. */
export class FakeRadio implements RadioSource {
  starts: RadioSeed[] = [];
  nexts: Array<{ sessionId: string; mode: RadioMode; replace: boolean }> = [];
  private waiting: Array<ReturnType<typeof deferred<RadioBatch>>> = [];

  get pendingCount(): number {
    return this.waiting.length;
  }

  private ask(): Promise<RadioBatch> {
    const request = deferred<RadioBatch>();
    this.waiting.push(request);
    return request.promise;
  }

  start(seed: RadioSeed): Promise<RadioBatch> {
    this.starts.push(seed);
    return this.ask();
  }

  next(sessionId: string, mode: RadioMode, replace: boolean): Promise<RadioBatch> {
    this.nexts.push({ sessionId, mode, replace });
    return this.ask();
  }

  async answer(list: Track[], mode: RadioMode = "balanced", sessionId = "radio-1"): Promise<void> {
    this.waiting.shift()?.resolve({ session_id: sessionId, mode, seed_label: "Radio", tracks: list });
    await settle();
  }

  async fail(error: unknown = new Error("radio down")): Promise<void> {
    this.waiting.shift()?.reject(error);
    await settle();
  }
}

export const companionAccount: UserAccount = {
  serverUrl: "https://srv.test",
  username: "listener",
  password: "pw",
  bearerToken: "token",
  isDemo: false,
};

export function makePlayer(options: PlaybackControllerOptions = {}) {
  const clock = { now: 1_800_000_000_000 };
  const settings: PlaybackSettings = {
    crossfadeDuration: 0,
    volume: 1,
    loudnessLevelling: true,
    autoplay: false,
    preferredRadioMode: "balanced",
  };
  const radio = new FakeRadio();
  const events: OutboxItem[] = [];
  const notices: string[] = [];
  const flags = { online: true, excluded: new Set<string>(), cached: new Map<string, string>() };
  const problem: { value: StreamProblem } = { value: "playable" };
  let engine!: FakeEngine;

  const host: PlaybackHost = {
    account: () => companionAccount,
    settings: () => settings,
    mood: () => "All",
    radio: () => radio,
    streamUrl: (track) => `https://srv.test/stream/${track.id}`,
    cachedUrl: (id) => flags.cached.get(id) ?? null,
    artworkUrl: () => null,
    isExcluded: (id) => flags.excluded.has(id),
    reauthenticate: vi.fn(async () => true),
    isOnline: () => flags.online,
    notify: (message) => notices.push(message),
    sessionKey: () => "test.session",
    startDefault: vi.fn(),
    queueEvent: (item) => events.push(item),
    nowPlaying: vi.fn(),
    listened: vi.fn(),
    prefetch: vi.fn(async () => true),
    report: vi.fn(),
    deviceName: () => "Test PC",
  };

  const player = new PlaybackController(host, {
    now: () => clock.now,
    diagnose: async () => problem.value,
    createEngine: (callbacks) => {
      engine = new FakeEngine(callbacks, clock);
      return engine as unknown as CrossfadeAudioEngine;
    },
    ...options,
  });

  return {
    player,
    host,
    engine,
    radio,
    events,
    notices,
    settings,
    flags,
    problem,
    clock,
    queueIds: () => idsOf(player.state.get().queue.tracks),
    currentId: () => player.state.get().currentTrack?.id ?? null,
  };
}

/** `[event_type, track id]` of every listening event, in order. */
export function listening(events: OutboxItem[]): Array<[string, string]> {
  return events.flatMap((item) =>
    item.type === "event" ? [[item.event.event_type, item.event.track.id] as [string, string]] : []
  );
}
