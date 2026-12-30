import { CadenceHttpError } from "../api/errors";
import { scrubLegacyCoverUrl } from "../api/subsonicClient";
import {
  CrossfadeAudioEngine,
  type CrossfadeControllerCallbacks,
  type PlayerStatusSnapshot,
  type StreamFailure,
} from "../audio/crossfadeEngine";
import {
  QueueEngine,
  type QueueCapture,
  type QueueContextKind,
  type QueueEntry,
  type QueueLoadOptions,
  type QueueStateSnapshot,
} from "../audio/queueEngine";
import { readJson, removeKey, writeJson } from "../lib/storage";
import { createStore } from "../lib/store";
import type {
  PlaybackEventKind,
  RadioBatch,
  RadioMode,
  RemotePlaybackState,
  Track,
  UserAccount,
} from "../types/cadence";
import type { OutboxItem } from "./listeningOutbox";
import { advancePlay, createId, endPlay, newPlay, type PlayRecord } from "./playTracker";
import type { RadioSource } from "./radioSource";
import type { PlaybackReport } from "./stateSync";
import { diagnoseStream, type StreamProblem } from "./streamProblem";

export interface PlaybackSettings {
  crossfadeDuration: number;
  volume: number;
  loudnessLevelling: boolean;
  autoplay: boolean;
  preferredRadioMode: RadioMode;
}

export type PlaybackProblemKind = "offline" | "library_offline" | "unauthorized" | "failed";

export interface PlaybackProblem {
  kind: PlaybackProblemKind;
  message: string;
  trackId: string;
}

export type SleepTimer = { kind: "minutes"; endsAt: number } | { kind: "end_of_song" };
export type SleepTimerRequest = { minutes: number } | { endOfSong: true } | null;

export interface PlaybackState {
  queue: QueueStateSnapshot;
  currentTrack: Track | null;
  isPlaying: boolean;
  isBuffering: boolean;
  isCrossfading: boolean;
  /** Playback stopped and waits for `retry()`. The queue is kept. */
  problem: PlaybackProblem | null;
  /** A radio or album was chosen and its songs are still loading. */
  isStartingContext: boolean;
  isSwitchingRadioMode: boolean;
  /** The queue ran out and the next songs are on their way. */
  isWaitingForRadio: boolean;
  radioError: string | null;
  canUndoQueue: boolean;
  sleepTimer: SleepTimer | null;
}

export interface ProgressState {
  currentTime: number;
  duration: number;
}

export interface PlayOptions {
  radioSessionId?: string | null;
  radioMode?: RadioMode;
  contextTitle?: string | null;
  contextKind?: QueueContextKind;
  /** Keep extending with radio. Implied by `radioSessionId`. */
  radio?: boolean;
  /** Sets shuffle for this and later contexts; without a start row it starts at a random song. */
  shuffle?: boolean;
  /** Start this far into the first song. */
  position?: number;
  /** From `beginStart()`: the start is dropped when a newer one was chosen meanwhile. */
  ticket?: number;
}

export interface PlayRequest {
  tracks: Track[];
  startAt?: number;
  options?: Omit<PlayOptions, "ticket">;
  /** Called once these songs are the queue, with its number for `extendContext`. */
  onStarted?: (context: number) => void;
}

export interface ListenNotice {
  track: Track;
  kind: "started" | "completed" | "skipped";
}

/** Everything the controller needs from the rest of the app. */
export interface PlaybackHost {
  account(): UserAccount | null;
  settings(): PlaybackSettings;
  mood(): string;
  radio(): RadioSource | null;
  /** Network URL of a song, without the offline cache. */
  streamUrl(track: Track): string | null;
  /** Offline cache URL, or null when the song is not downloaded. */
  cachedUrl(trackId: string): string | null;
  artworkUrl(raw?: string | null): string | null;
  isExcluded(trackId: string): boolean;
  reauthenticate(): Promise<boolean>;
  isOnline(): boolean;
  notify(message: string): void;
  /** Where the queue and position are saved, or null when nothing should be. */
  sessionKey(): string | null;
  /** Play was pressed with an empty queue. */
  startDefault(): void;
  queueEvent(item: OutboxItem): void;
  nowPlaying(track: Track): void;
  listened(notice: ListenNotice): void;
  /** False when the request did not get through. */
  prefetch(trackIds: string[]): Promise<boolean>;
  report(report: PlaybackReport): void;
  deviceName(): string;
}

export interface PlaybackControllerOptions {
  now?: () => number;
  diagnose?: (url: string) => Promise<StreamProblem>;
  createEngine?: (callbacks: CrossfadeControllerCallbacks) => CrossfadeAudioEngine;
}

interface SavedSession extends QueueLoadOptions {
  currentTime?: number;
  play?: PlayRecord | null;
}

/** Written every few seconds, apart from the queue. */
interface SavedPosition {
  /** The queue row the time belongs to. */
  entry: number | null;
  currentTime: number;
  play: PlayRecord | null;
}

const positionKey = (sessionKey: string): string => `${sessionKey}.position`;

const RADIO_THRESHOLD = 5;
const RETRY_DELAYS_MS = [2000, 5000, 15000, 30000, 60000];
const MAX_SKIPS = 4;
const UNDO_LIMIT = 20;
const STALL_LIMIT_MS = 8000;
/** Checks of `STALL_LIMIT_MS` each before a song that went silent counts as a dead connection. */
const STALL_CHECKS = 3;
/** Seconds of sound after which a loaded song has proven itself and may be reloaded again. */
const PROVEN_AFTER_SEC = 10;
const REPORT_EVERY_MS = 30_000;
const SLEEP_FADE_SEC = 10;
/** Catalog songs the server is asked to prepare ahead, and how long the queue has to sit still. */
const PREFETCH_AHEAD = 3;
const PREFETCH_DEBOUNCE_MS = 600;

const PROBLEM_MESSAGES: Record<PlaybackProblemKind, string> = {
  offline: "You are offline. Your queue is kept; try again when you are connected.",
  library_offline: "The music library is offline. Your queue is kept; try again in a moment.",
  unauthorized: "Sign in again to keep listening.",
  failed: "Playback failed. Your queue is kept; try again.",
};

const EMPTY_PROGRESS: ProgressState = { currentTime: 0, duration: 0 };

function initialState(queue: QueueEngine): PlaybackState {
  return {
    queue: queue.snapshot(),
    currentTrack: null,
    isPlaying: false,
    isBuffering: false,
    isCrossfading: false,
    problem: null,
    isStartingContext: false,
    isSwitchingRadioMode: false,
    isWaitingForRadio: false,
    radioError: null,
    canUndoQueue: false,
    sleepTimer: null,
  };
}

/**
 * Playback, queue and radio, without React.
 *
 * One rule covers async work: every start of a new playback context gets a number, and every
 * answer that arrives with an older number is dropped.
 */
export class PlaybackController {
  private queue = new QueueEngine();
  readonly state = createStore<PlaybackState>(initialState(this.queue));
  /** Changes about four times a second, so only the widgets that show time subscribe to it. */
  readonly progress = createStore<ProgressState>(EMPTY_PROGRESS);
  readonly engine: CrossfadeAudioEngine;

  /** The number of the newest start the listener asked for. */
  private startSeq = 0;
  /** The number of the context that is in the queue now. */
  private generation = 0;
  private extendSeq = 0;
  private extendPending: number | null = null;
  private modeSeq = 0;
  private retryTimer: ReturnType<typeof setTimeout> | null = null;
  private retryCount = 0;
  private radioModes: Record<string, Partial<Record<RadioMode, Track[]>>> = {};
  private undoStack: QueueCapture[] = [];
  private autoplayBlocked = false;
  /** A new number whenever the queue becomes a different one, also when it is cleared. */
  private contextId = 0;
  private prefetched = new Set<string>();
  private prefetchTimer: ReturnType<typeof setTimeout> | null = null;
  /** The queue is large, so it is written only when it changed; the position goes beside it. */
  private queueDirty = false;

  private currentPlay: PlayRecord | null = null;
  private lastTickAt = 0;
  /** Bumped for every load, so a late diagnosis of an older load is ignored. */
  private loadId = 0;
  private engineKey: number | null = null;
  private attempt = { retried: false, reauthed: false };
  /** `listenedSec` of the play when its stream was last loaded. */
  private listenedAtLoad = 0;
  private skipStreak = 0;
  private badCache = new Set<string>();

  private sleepInterval: ReturnType<typeof setInterval> | null = null;
  private stallTimer: ReturnType<typeof setTimeout> | null = null;
  private persistBucket = -1;
  private reportedKey: number | null = null;
  private lastReportAt = 0;
  private resetting = false;
  private autoplaySetting: boolean | null = null;

  private readonly now: () => number;
  private readonly diagnose: (url: string) => Promise<StreamProblem>;

  constructor(
    private readonly host: PlaybackHost,
    options: PlaybackControllerOptions = {}
  ) {
    this.now = options.now ?? Date.now;
    this.diagnose = options.diagnose ?? ((url) => diagnoseStream(url));
    const callbacks: CrossfadeControllerCallbacks = {
      resolveUrl: (track) => this.resolveUrl(track),
      resolveArtworkUrl: (raw) => host.artworkUrl(raw),
      peekNextTrack: () => (this.stopsAfterSong() ? null : this.queue.peekNextTrack()),
      onAdvanceFromAuto: () => this.advanceFromAuto(),
      onStatusChange: (status) => this.onStatus(status),
      onTrackStarted: (track) => this.onTrackStarted(track),
      onProgress: (track, position, duration) => this.onProgress(track, position, duration),
      onStreamError: (track, position, failure) => void this.onStreamError(track, position, failure),
      onEndedNoNext: () => this.onEndedNoNext(),
      onPlaybackError: (message) => host.notify(message),
      onControlNext: () => this.next(),
      onControlPrev: () => this.previous(),
      onControlToggle: () => this.togglePlayPause(),
      onControlPlay: () => this.play(),
      onControlPause: () => this.pause(),
    };
    this.engine = options.createEngine?.(callbacks) ?? new CrossfadeAudioEngine(callbacks);
  }

  /* ---------------------------------------------------------------- settings */

  applySettings(): void {
    const settings = this.host.settings();
    this.engine.setCrossfadeDuration(settings.crossfadeDuration);
    this.engine.setVolume(settings.volume);
    this.engine.setLoudnessLevelling(settings.loudnessLevelling);
    const autoplayTurnedOn = this.autoplaySetting === false && settings.autoplay;
    this.autoplaySetting = settings.autoplay;
    if (autoplayTurnedOn) this.ensureUpcoming();
  }

  /* ---------------------------------------------------------------- starting */

  /** Call before any request that leads to a new queue, and pass the result on to `playTracks`. */
  beginStart(): number {
    return ++this.startSeq;
  }

  isLatest(ticket: number): boolean {
    return ticket === this.startSeq;
  }

  playTracks(tracks: Track[], startAt?: number, options: PlayOptions = {}): boolean {
    const ticket = options.ticket ?? this.beginStart();
    if (!this.isLatest(ticket)) return false;
    const usable = tracks.filter((track) => !this.host.isExcluded(track.id));
    if (!usable.length) return false;
    let index: number;
    if (startAt === undefined) {
      index = options.shuffle ? Math.floor(Math.random() * usable.length) : 0;
    } else {
      // Excluded songs before the chosen row move it up; a song listed twice keeps its own row.
      index = tracks.slice(0, startAt).filter((track) => !this.host.isExcluded(track.id)).length;
    }

    this.enterContext(ticket);
    if (options.shuffle !== undefined) this.queue.isShuffled = options.shuffle;
    const radio = options.radio ?? Boolean(options.radioSessionId);
    this.queue.load({
      tracks: usable,
      startAt: index,
      radioSessionId: options.radioSessionId ?? null,
      radioMode: options.radioMode ?? this.host.settings().preferredRadioMode,
      isRadioActive: radio,
      contextTitle: options.contextTitle ?? null,
      contextKind: options.contextKind ?? (radio ? "radio" : "list"),
    });
    this.publishQueue();
    this.playCurrent(options.position ?? 0);
    this.ensureUpcoming();
    return true;
  }

  /** Puts a queue in place, paused at the start. */
  preload(tracks: Track[], options: PlayOptions = {}): void {
    this.enterContext(this.beginStart());
    this.queue.load({
      tracks,
      radioSessionId: options.radioSessionId ?? null,
      radioMode: options.radioMode,
      contextTitle: options.contextTitle ?? null,
      contextKind: options.contextKind,
    });
    this.currentPlay = null;
    this.loadPaused(options.position ?? 0);
    this.publishQueue();
  }

  /** For a start that has to load its songs first. `isCurrent` turns false once another start was chosen. */
  async startFrom(load: (isCurrent: () => boolean) => Promise<PlayRequest | null>): Promise<void> {
    const ticket = this.beginStart();
    this.state.set({ isStartingContext: true });
    try {
      const request = await load(() => this.isLatest(ticket));
      if (!this.isLatest(ticket) || !request) return;
      if (this.playTracks(request.tracks, request.startAt, { ...request.options, ticket })) {
        request.onStarted?.(this.context);
      }
    } catch (err) {
      if (this.isLatest(ticket)) {
        this.host.notify(err instanceof Error ? err.message : "Unable to start playback");
      }
    } finally {
      if (this.isLatest(ticket)) this.state.set({ isStartingContext: false });
    }
  }

  get context(): number {
    return this.contextId;
  }

  /** Adds songs that arrived late to the queue they belong to. False once that queue is gone. */
  extendContext(context: number, tracks: Track[]): boolean {
    if (context !== this.contextId || !this.queue.length) return false;
    const added = this.queue.appendContext(this.usable(tracks));
    if (added.length) {
      this.keepThroughUndo(added);
      this.publishQueue();
      this.engine.recheckStandby();
      this.continueAfterWait();
      this.ensureUpcoming();
    }
    return true;
  }

  /** Plays one song now and continues with radio from it. */
  startRadio(track: Track, mode?: RadioMode, contextTitle?: string): void {
    const radioMode = mode ?? this.host.settings().preferredRadioMode;
    const options: PlayOptions = {
      radio: true,
      radioMode,
      contextTitle: contextTitle ?? `${track.title} Mix`,
      contextKind: "radio",
    };
    if (this.queue.currentTrack?.id === track.id && this.engine.isAudible()) {
      // Already playing: keep it going and only change what comes next.
      this.enterContext(this.beginStart(), true);
      this.queue.load({
        tracks: [this.queue.currentTrack],
        radioMode,
        isRadioActive: true,
        contextTitle: options.contextTitle,
        contextKind: "radio",
      });
      this.engineKey = this.queue.currentEntry?.key ?? null;
      this.engine.cancelCrossfadeAndStandby();
      this.publishQueue();
      this.ensureUpcoming();
      return;
    }
    this.playTracks([track], 0, options);
  }

  startArtistRadio(artistName: string, mode?: RadioMode): Promise<void> {
    return this.startFromRadio(
      { seedArtist: artistName, mood: this.host.mood(), mode },
      `${artistName} Mix`
    );
  }

  startMoodRadio(mood: string): Promise<void> {
    return this.startFromRadio({ mood }, mood === "All" ? "Personal Radio" : `${mood} Radio`);
  }

  private startFromRadio(
    seed: { seedArtist?: string; mood?: string; mode?: RadioMode },
    fallbackTitle: string
  ): Promise<void> {
    const source = this.host.radio();
    if (!source) return Promise.resolve();
    const mode = seed.mode ?? this.host.settings().preferredRadioMode;
    return this.startFrom(async () => {
      const batch = await source.start({
        seedArtist: seed.seedArtist,
        mood: seed.mood,
        mode,
        count: 22,
      });
      this.cacheBatch(batch);
      return {
        tracks: batch.tracks,
        options: {
          radioSessionId: batch.session_id,
          radioMode: batch.mode,
          contextTitle: batch.seed_label || fallbackTitle,
          contextKind: "radio",
        },
      };
    });
  }

  /** Continue what another device was playing. */
  continueFrom(remote: RemotePlaybackState): void {
    this.playTracks(remote.queue, remote.index, {
      radio: Boolean(remote.radio_session_id),
      radioSessionId: remote.radio_session_id ?? null,
      contextTitle: remote.context_label ?? `From ${remote.device_name}`,
      position: remote.position_sec,
    });
  }

  private enterContext(ticket: number, keepPlay = false): void {
    this.generation = ticket;
    this.contextId += 1;
    this.extendSeq += 1;
    this.modeSeq += 1;
    this.clearRadioRetry();
    this.retryCount = 0;
    this.undoStack = [];
    this.autoplayBlocked = false;
    this.skipStreak = 0;
    if (!keepPlay) this.clearStall();
    this.state.set({
      problem: null,
      radioError: null,
      isWaitingForRadio: false,
      isSwitchingRadioMode: false,
      isStartingContext: false,
      canUndoQueue: false,
    });
  }

  /* ---------------------------------------------------------------- transport */

  togglePlayPause(): void {
    if (!this.queue.currentTrack) {
      this.host.startDefault();
      return;
    }
    if (!this.state.get().problem && (this.engine.isAudible() || this.state.get().isPlaying)) {
      this.pause();
    } else {
      this.play();
    }
  }

  play(): void {
    const entry = this.queue.currentEntry;
    if (!entry) {
      this.host.startDefault();
      return;
    }
    if (this.state.get().problem) {
      this.retry();
      return;
    }
    if (this.engineKey !== entry.key) {
      this.playCurrent(0);
      return;
    }
    void this.engine.resume();
  }

  pause(): void {
    this.state.set({ isWaitingForRadio: false });
    this.engine.pause();
    this.persist();
    this.report();
  }

  next(): void {
    if (!this.queue.currentEntry) return;
    if (this.queue.advance("user")) {
      this.publishQueue();
      this.playCurrent(0);
      this.ensureUpcoming();
      return;
    }
    if (this.queue.isRadioActive || this.canAutoplay()) {
      this.finishPlay("listener");
      this.engine.pause();
      this.state.set({ isWaitingForRadio: true });
      this.ensureUpcoming();
      return;
    }
    this.engine.pause();
  }

  previous(): void {
    if (!this.queue.currentEntry) return;
    const atStart = this.queue.currentIndex === 0 && this.queue.repeatMode !== "all";
    if (this.progress.get().currentTime > 4 || atStart) {
      this.seek(0);
      return;
    }
    this.queue.previous();
    this.publishQueue();
    this.playCurrent(0);
  }

  jumpTo(index: number): void {
    if (!this.queue.jump(index)) return;
    this.publishQueue();
    this.playCurrent(0);
    this.ensureUpcoming();
  }

  seek(seconds: number): void {
    this.engine.seek(seconds);
    if (this.currentPlay) this.currentPlay.position = Math.max(0, seconds);
    this.lastTickAt = this.now();
  }

  retry(): void {
    if (!this.state.get().problem || !this.queue.currentEntry) return;
    this.skipStreak = 0;
    this.attempt = { retried: false, reauthed: false };
    this.load(this.progress.get().currentTime);
  }

  toggleShuffle(): void {
    this.queue.toggleShuffle();
    this.publishQueue();
    this.engine.recheckStandby();
    this.ensureUpcoming();
  }

  cycleRepeat(): void {
    this.queue.cycleRepeat();
    this.publishQueue();
    this.engine.recheckStandby();
    this.ensureUpcoming();
  }

  private playCurrent(position: number): void {
    const entry = this.queue.currentEntry;
    if (!entry) return;
    this.beginPlay(entry.track, position);
    this.attempt = { retried: false, reauthed: false };
    this.load(position);
  }

  /** Loads the current entry into the engine without starting a new play record. */
  private load(position: number): void {
    const entry = this.queue.currentEntry;
    if (!entry) return;
    this.loadId += 1;
    this.engineKey = entry.key;
    this.listenedAtLoad = this.currentPlay?.listenedSec ?? 0;
    this.clearStall();
    if (this.state.get().sleepTimer?.kind === "end_of_song") this.engine.setSleepLevel(1);
    this.state.set({ problem: null, isWaitingForRadio: false });
    void this.engine.playTrack(entry.track, position);
  }

  /** Shows the current entry as loaded and paused. */
  private loadPaused(position: number): void {
    const entry = this.queue.currentEntry;
    if (!entry) return;
    this.loadId += 1;
    this.engineKey = entry.key;
    this.listenedAtLoad = this.currentPlay?.listenedSec ?? 0;
    this.engine.restoreMetadataOnly(entry.track, position, entry.track.duration_sec);
  }

  private resolveUrl(track: Track): string | null {
    if (!this.badCache.has(track.id)) {
      const cached = this.host.cachedUrl(track.id);
      if (cached) return cached;
    }
    return this.host.streamUrl(track);
  }

  /* ---------------------------------------------------------------- engine */

  private advanceFromAuto(): Track | null {
    if (this.stopsAfterSong()) return null;
    const track = this.queue.advance("auto");
    if (!track) return null;
    this.beginPlay(track, 0);
    this.listenedAtLoad = 0;
    this.attempt = { retried: false, reauthed: false };
    this.engineKey = this.queue.currentEntry?.key ?? null;
    this.loadId += 1;
    this.publishQueue();
    this.ensureUpcoming();
    return track;
  }

  private onEndedNoNext(): void {
    if (this.stopsAfterSong()) {
      this.endOfSongSleep();
      return;
    }
    this.finishPlay("listener");
    if (this.queue.isRadioActive || this.canAutoplay()) {
      this.state.set({ isWaitingForRadio: true });
      this.ensureUpcoming();
    }
  }

  private onStatus(status: PlayerStatusSnapshot): void {
    const wasPlaying = this.state.get().isPlaying;
    this.progress.set({ currentTime: status.currentTime, duration: status.duration });
    this.state.set({
      isPlaying: status.isPlaying,
      isBuffering: status.isBuffering,
      isCrossfading: status.isCrossfading,
    });
    if (status.isBuffering) this.watchStall();
    else this.clearStall();

    const bucket = Math.floor(status.currentTime / 5);
    if (bucket !== this.persistBucket || wasPlaying !== status.isPlaying) {
      this.persistBucket = bucket;
      this.persist();
    }
    if (status.isPlaying && this.now() - this.lastReportAt >= REPORT_EVERY_MS) this.report();
  }

  private onTrackStarted(track: Track): void {
    if (!this.currentPlay || this.currentPlay.track.id !== track.id || this.currentPlay.ended) {
      this.beginPlay(track, this.progress.get().currentTime);
    }
    this.lastTickAt = this.now();
    this.host.nowPlaying(track);
    this.ensureUpcoming();
  }

  private onProgress(track: Track, position: number, duration: number): void {
    const now = this.now();
    const elapsed = Math.max(0, (now - this.lastTickAt) / 1000);
    this.lastTickAt = now;

    const sleep = this.state.get().sleepTimer;
    if (sleep?.kind === "end_of_song" && duration > 0) {
      // Full level outside the fade, also after jumping back out of it.
      this.engine.setSleepLevel(Math.min(1, Math.max(0.05, (duration - position) / SLEEP_FADE_SEC)));
    }

    const play = this.currentPlay;
    if (!play || play.ended || play.track.id !== track.id) return;
    const { started, counted } = advancePlay(play, position, duration, elapsed);
    if (play.listenedSec >= 1) this.skipStreak = 0;
    if (play.listenedSec >= this.listenedAtLoad + PROVEN_AFTER_SEC) {
      this.attempt = { retried: false, reauthed: false };
    }
    if (started) {
      this.queueListeningEvent("play_start", play);
      this.host.listened({ track: play.track, kind: "started" });
    }
    if (counted) this.queueScrobble(play.track);
  }

  /* ---------------------------------------------------------------- listening */

  private beginPlay(track: Track, position: number): void {
    this.finishPlay("listener");
    this.currentPlay = newPlay(track, position);
    this.lastTickAt = this.now();
  }

  private finishPlay(cause: "listener" | "system"): void {
    const play = this.currentPlay;
    if (!play) return;
    const ending = endPlay(play, cause);
    if (!ending) return;
    this.queueListeningEvent(ending, play);
    this.host.listened({ track: play.track, kind: ending === "skip" ? "skipped" : "completed" });
  }

  private queueListeningEvent(type: PlaybackEventKind, play: PlayRecord): void {
    const account = this.host.account();
    if (!account || account.isDemo || !account.bearerToken) return;
    const now = this.now();
    this.host.queueEvent({
      type: "event",
      event: {
        track: play.track,
        event_type: type,
        listened_sec: type === "play_start" ? 0 : play.listenedSec,
        duration_sec: play.durationSec,
        local_hour: new Date(now).getHours(),
        mood: this.host.mood(),
        // An id belongs to one event, so the start and the ending of a play each have their own.
        event_id: `${play.playId}:${type === "play_start" ? "start" : "end"}`,
        occurred_at: Math.floor(now / 1000),
        device: this.host.deviceName().slice(0, 60),
      },
    });
  }

  private queueScrobble(track: Track): void {
    const account = this.host.account();
    const songId = track.navidrome_id ?? (track.in_library ? track.id : null);
    if (!account || account.isDemo || !songId) return;
    this.host.queueEvent({ type: "scrobble", id: createId(), songId, time: this.now() });
  }

  /* ---------------------------------------------------------------- failures */

  private async onStreamError(track: Track, position: number, failure: StreamFailure): Promise<void> {
    if (this.queue.currentTrack?.id !== track.id) return;
    const loadId = this.loadId;
    const cached = this.host.cachedUrl(track.id);
    if (failure.url && failure.url === cached && !this.badCache.has(track.id)) {
      // A broken download must not block a song the server still has.
      this.badCache.add(track.id);
      this.load(position);
      return;
    }
    if (this.host.account()?.isDemo) {
      this.halt("failed", position, "Demo Mode has no audio. Connect your server to listen.");
      return;
    }
    if (!this.host.isOnline()) {
      this.halt("offline", position);
      return;
    }
    if (!failure.url) {
      this.skipFailed("This song has no playable source.");
      return;
    }
    const problem = await this.diagnose(failure.url);
    if (loadId !== this.loadId) return;
    // One catalog song that won't play says nothing about the songs after it.
    const fromCatalog = !track.in_library && !track.navidrome_id;
    switch (problem) {
      case "unauthorized": {
        if (!this.attempt.reauthed) {
          this.attempt.reauthed = true;
          const signedIn = await this.host.reauthenticate();
          if (loadId !== this.loadId) return;
          if (signedIn) {
            this.load(position);
            return;
          }
        } else if (fromCatalog) {
          // The sign-in works: a v0.5 server passes on the catalog's refusal of an old link.
          this.skipFailed("This track isn't available right now.");
          return;
        }
        this.halt("unauthorized", position);
        return;
      }
      case "track_unavailable":
        this.skipFailed("This track isn't available right now.");
        return;
      case "library_offline":
        this.halt(problem, position);
        return;
      case "offline":
        // This computer is online, so it is the server that doesn't answer.
        this.halt(problem, position, "Your music server can't be reached. Your queue is kept.");
        return;
      case "server_error":
      case "playable":
        if (!this.attempt.retried) {
          this.attempt.retried = true;
          this.load(position);
          return;
        }
        if (problem === "playable" || fromCatalog) this.skipFailed(`Could not play ${track.title}.`);
        else this.halt("failed", position);
    }
  }

  private skipFailed(message: string): void {
    this.skipStreak += 1;
    if (this.skipStreak > MAX_SKIPS) {
      this.halt("failed", 0, "Several songs in a row would not play. Your queue is kept.");
      return;
    }
    if (this.skipStreak === 1) this.host.notify(message);
    this.finishPlay("system");
    if (this.queue.advance("error")) {
      this.publishQueue();
      this.playCurrent(0);
      this.ensureUpcoming();
    } else if (this.queue.isRadioActive || this.canAutoplay()) {
      this.engine.pause();
      this.state.set({ isWaitingForRadio: true });
      this.ensureUpcoming();
    } else {
      this.halt("failed", 0, message);
    }
  }

  /** Stops, keeps the queue and position, and waits for `retry()`. */
  private halt(kind: PlaybackProblemKind, position: number, message = PROBLEM_MESSAGES[kind]): void {
    const track = this.queue.currentTrack;
    if (!track) return;
    this.clearStall();
    // Giving up on a dead stream is not the listener skipping the song.
    if (this.currentPlay) this.currentPlay.broken = true;
    this.loadPaused(position);
    this.state.set({
      problem: { kind, message, trackId: track.id },
      isPlaying: false,
      isBuffering: false,
      isWaitingForRadio: false,
    });
    this.persist();
    this.host.notify(message);
  }

  /**
   * A connection can die without an error, and the player then waits forever. A song that is slow to
   * start is left alone: the server may still be fetching it.
   */
  private watchStall(check = 1): void {
    if (this.stallTimer) return;
    this.stallTimer = setTimeout(() => {
      this.stallTimer = null;
      const track = this.queue.currentTrack;
      if (!track || !this.state.get().isBuffering) return;
      const position = this.progress.get().currentTime;
      const wasHeard = (this.currentPlay?.listenedSec ?? 0) >= this.listenedAtLoad + 1;
      if (!this.host.isOnline()) {
        this.halt("offline", position);
      } else if (check < STALL_CHECKS || !wasHeard) {
        this.watchStall(check + 1);
      } else {
        const url = this.resolveUrl(track);
        void this.onStreamError(track, position, { url, mediaCode: null, message: "No more data" });
      }
    }, STALL_LIMIT_MS);
  }

  private clearStall(): void {
    if (this.stallTimer) clearTimeout(this.stallTimer);
    this.stallTimer = null;
  }

  onConnectivityChange(online: boolean): void {
    if (!online) {
      if (this.state.get().isBuffering) this.watchStall();
      return;
    }
    this.clearStall();
    if (this.state.get().isBuffering) this.watchStall();
    if (this.state.get().radioError || this.state.get().isWaitingForRadio) {
      this.clearRadioRetry();
      this.retryCount = 0;
      this.ensureUpcoming();
    }
  }

  /* ---------------------------------------------------------------- radio */

  private canAutoplay(): boolean {
    return (
      this.host.settings().autoplay &&
      !this.autoplayBlocked &&
      !this.queue.isRadioActive &&
      this.queue.repeatMode === "off" &&
      this.queue.contextKind !== "radio"
    );
  }

  private needsMore(): boolean {
    if (!this.queue.currentEntry) return false;
    if (this.queue.isRadioActive) return this.queue.remaining <= RADIO_THRESHOLD;
    return this.canAutoplay() && this.queue.remaining === 0;
  }

  /** The one place that extends the queue. Safe to call on every change. */
  private ensureUpcoming(): void {
    if (!this.needsMore() || this.extendPending === this.extendSeq || this.retryTimer) return;
    void this.extend();
  }

  private async extend(): Promise<void> {
    const source = this.host.radio();
    const current = this.queue.currentTrack;
    if (!source || !current) return;
    const seq = this.extendSeq;
    const generation = this.generation;
    const stale = () => seq !== this.extendSeq || generation !== this.generation;
    this.extendPending = seq;
    const active = this.queue.isRadioActive;
    const sessionId = active ? this.queue.radioSessionId : null;
    const mode = active ? this.queue.radioMode : this.host.settings().preferredRadioMode;
    const fromCurrent = () =>
      source.start({ seedTrack: current, mood: this.host.mood(), mode, count: 22 });
    try {
      let batch: RadioBatch;
      if (sessionId) {
        try {
          batch = await source.next(sessionId, mode, false, 15);
        } catch (err) {
          // The server forgot the session (restart): begin a new one from what is playing.
          if (!(err instanceof CadenceHttpError && err.status === 404)) throw err;
          batch = await fromCurrent();
        }
      } else {
        batch = await fromCurrent();
      }
      if (stale()) return;
      this.cacheBatch(batch);
      const usable = batch.tracks.filter((track) => !this.host.isExcluded(track.id));
      this.queue.radioSessionId = batch.session_id;
      this.queue.radioMode = mode;
      this.queue.isRadioActive = true;
      const added = this.queue.appendRadioTracks(usable);
      this.keepThroughUndo(added);
      this.retryCount = 0;
      this.state.set({ radioError: null });
      this.publishQueue();
      if (!added.length && this.state.get().isWaitingForRadio) this.scheduleRadioRetry();
      this.continueAfterWait();
    } catch (err) {
      if (stale()) return;
      this.state.set({ radioError: err instanceof Error ? err.message : "Radio is unavailable" });
      this.scheduleRadioRetry();
    } finally {
      if (this.extendPending === seq) this.extendPending = null;
    }
  }

  private continueAfterWait(): void {
    if (!this.state.get().isWaitingForRadio || !this.queue.remaining) return;
    this.state.set({ isWaitingForRadio: false });
    this.queue.advance("user");
    this.publishQueue();
    this.playCurrent(0);
  }

  private scheduleRadioRetry(): void {
    this.clearRadioRetry();
    const delay = RETRY_DELAYS_MS[Math.min(this.retryCount, RETRY_DELAYS_MS.length - 1)];
    this.retryCount += 1;
    this.retryTimer = setTimeout(() => {
      this.retryTimer = null;
      this.ensureUpcoming();
    }, delay);
  }

  private clearRadioRetry(): void {
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.retryTimer = null;
  }

  /** Familiar, Balanced or Discover. Only the radio part of the queue changes. */
  async setRadioMode(mode: RadioMode): Promise<void> {
    const seq = ++this.modeSeq;
    this.queue.radioMode = mode;
    this.publishQueue();
    if (!this.queue.isRadioActive) {
      this.state.set({ isSwitchingRadioMode: false });
      return;
    }
    // A fetch for the previous mode that is still running must not land afterwards.
    this.extendSeq += 1;
    this.clearRadioRetry();
    const sessionId = this.queue.radioSessionId;
    const cached = sessionId ? this.radioModes[sessionId]?.[mode] : undefined;
    if (cached?.length) {
      this.applyModeTracks(sessionId as string, mode, cached);
      this.state.set({ isSwitchingRadioMode: false });
      return;
    }
    const source = this.host.radio();
    const current = this.queue.currentTrack;
    if (!source || !current) return;
    const generation = this.generation;
    const stale = () => seq !== this.modeSeq || generation !== this.generation;
    this.state.set({ isSwitchingRadioMode: true });
    const fromCurrent = () =>
      source.start({ seedTrack: current, mood: this.host.mood(), mode, count: 22 });
    try {
      let batch: RadioBatch;
      if (sessionId) {
        try {
          batch = await source.next(sessionId, mode, true, 18);
        } catch (err) {
          if (!(err instanceof CadenceHttpError && err.status === 404)) throw err;
          batch = await fromCurrent();
        }
      } else {
        batch = await fromCurrent();
      }
      if (stale()) return;
      this.cacheBatch(batch);
      this.applyModeTracks(batch.session_id, mode, batch.tracks);
    } catch (err) {
      if (!stale()) {
        this.host.notify(err instanceof Error ? err.message : "Failed switching radio mode");
      }
    } finally {
      if (!stale()) {
        this.state.set({ isSwitchingRadioMode: false });
        // A failed switch dropped the fetch that was running, so ask again if songs are short.
        this.ensureUpcoming();
      }
    }
  }

  private applyModeTracks(sessionId: string, mode: RadioMode, tracks: Track[]): void {
    const usable = tracks.filter((track) => !this.host.isExcluded(track.id));
    this.queue.radioSessionId = sessionId;
    this.queue.replaceUpcoming(usable, mode);
    this.publishQueue();
    this.engine.recheckStandby();
    this.continueAfterWait();
    this.ensureUpcoming();
  }

  cachedRadioTracks(mode: RadioMode): Track[] | null {
    const sessionId = this.queue.radioSessionId;
    return (sessionId ? this.radioModes[sessionId]?.[mode] : undefined) ?? null;
  }

  private cacheBatch(batch: RadioBatch): void {
    if (!batch.mode_tracks) return;
    this.radioModes[batch.session_id] = {
      ...this.radioModes[batch.session_id],
      ...batch.mode_tracks,
      [batch.mode]: batch.tracks,
    };
  }

  private schedulePrefetch(): void {
    if (this.prefetchTimer) clearTimeout(this.prefetchTimer);
    this.prefetchTimer = setTimeout(() => {
      this.prefetchTimer = null;
      this.prefetchUpcoming();
    }, PREFETCH_DEBOUNCE_MS);
  }

  /** The server fetches a catalog song before it can play it: the next few are asked for early. */
  private prefetchUpcoming(): void {
    const ids = this.queue.upNextTracks
      .filter((track) => track.id.startsWith("ext:") && !track.in_library)
      .slice(0, PREFETCH_AHEAD)
      .map((track) => track.id)
      .filter((id) => !this.prefetched.has(id));
    if (!ids.length) return;
    for (const id of ids) this.prefetched.add(id);
    const account = this.host.sessionKey();
    void this.host.prefetch(ids).then((arrived) => {
      if (arrived || account !== this.host.sessionKey()) return;
      for (const id of ids) this.prefetched.delete(id);
    });
  }

  /* ---------------------------------------------------------------- queue edits */

  private edit(change: () => boolean | void): void {
    const before = this.queue.capture();
    if (change() === false) return;
    this.undoStack.push(before);
    if (this.undoStack.length > UNDO_LIMIT) this.undoStack.shift();
    this.afterEdit();
  }

  private keepThroughUndo(added: QueueEntry[]): void {
    if (!added.length) return;
    this.undoStack = this.undoStack.map((capture) => QueueEngine.withLateEntries(capture, added));
  }

  private afterEdit(): void {
    this.extendSeq += 1;
    this.publishQueue();
    this.engine.recheckStandby();
    this.continueAfterWait();
    this.ensureUpcoming();
  }

  private usable(tracks: Track[]): Track[] {
    return tracks.filter((track) => !this.host.isExcluded(track.id));
  }

  playNext(tracks: Track[]): void {
    if (!this.queue.currentEntry) {
      this.playTracks(tracks, 0);
      return;
    }
    const list = this.usable(tracks);
    if (list.length) this.edit(() => this.queue.insertNext(list));
  }

  addToQueue(tracks: Track[]): void {
    if (!this.queue.currentEntry) {
      this.playTracks(tracks, 0);
      return;
    }
    const list = this.usable(tracks);
    if (list.length) this.edit(() => this.queue.append(list));
  }

  moveInQueue(from: number, to: number): void {
    this.edit(() => this.queue.move(from, to));
  }

  removeFromQueue(index: number): void {
    if (index !== this.queue.currentIndex) {
      this.edit(() => Boolean(this.queue.removeAt(index)));
      return;
    }
    const playing = this.engine.isAudible() || this.state.get().isBuffering;
    const hasNext = this.queue.remaining > 0;
    this.finishPlay("listener");
    this.undoStack.push(this.queue.capture());
    this.queue.removeAt(index);
    this.showAfterRemoval(playing && hasNext);
    this.afterEdit();
  }

  /** Removes everything after the current song and keeps the queue from refilling. */
  clearUpcoming(): void {
    this.edit(() => {
      if (!this.queue.remaining && !this.queue.isRadioActive) return false;
      this.queue.clearUpcoming();
      this.contextId += 1;
      this.queue.isRadioActive = false;
      this.autoplayBlocked = true;
      this.clearRadioRetry();
      this.state.set({ isWaitingForRadio: false, radioError: null });
      return true;
    });
  }

  undoQueueEdit(): void {
    const capture = this.undoStack.pop();
    if (!capture) return;
    this.autoplayBlocked = false;
    this.queue.restoreCapture(capture);
    this.afterEdit();
  }

  private showAfterRemoval(play: boolean): void {
    if (!this.queue.currentEntry) {
      this.loadId += 1;
      this.engineKey = null;
      this.currentPlay = null;
      const key = this.host.sessionKey();
      if (key) {
        removeKey(key);
        removeKey(positionKey(key));
      }
      this.engine.reset();
    } else if (play) {
      this.playCurrent(0);
    } else {
      this.currentPlay = null;
      this.loadPaused(0);
    }
  }

  /** A song was deleted from the library: it leaves the queue, the engine and the undo history. */
  removeTrackEverywhere(trackId: string): void {
    this.undoStack = this.undoStack.map((capture) => ({
      ...capture,
      entries: capture.entries.filter((entry) => entry.track.id !== trackId),
    }));
    const wasCurrent = this.queue.currentTrack?.id === trackId;
    const playing = this.engine.isAudible() || this.state.get().isBuffering;
    const hasNext = this.queue.upNextTracks.some((track) => track.id !== trackId);
    if (wasCurrent) this.finishPlay("listener");
    if (!this.queue.removeTrack(trackId)) return;
    if (wasCurrent) {
      this.state.set({ problem: null });
      this.showAfterRemoval(playing && hasNext);
    }
    this.publishQueue();
    this.engine.recheckStandby();
    this.ensureUpcoming();
  }

  markSaved(trackId: string, navidromeId: string): void {
    this.queue.markTrackSaved(trackId, navidromeId);
    this.publishQueue();
  }

  setStarred(trackId: string, starred: boolean): void {
    this.queue.setStarred(trackId, starred);
    this.publishQueue();
  }

  /* ---------------------------------------------------------------- sleep timer */

  setSleepTimer(request: SleepTimerRequest): void {
    this.clearSleep();
    if (!request) return;
    if ("endOfSong" in request) {
      this.state.set({ sleepTimer: { kind: "end_of_song" } });
      this.engine.cancelCrossfadeAndStandby();
      return;
    }
    const endsAt = this.now() + Math.max(0, request.minutes) * 60_000;
    this.state.set({ sleepTimer: { kind: "minutes", endsAt } });
    this.sleepInterval = setInterval(() => {
      const left = (endsAt - this.now()) / 1000;
      if (left <= 0) {
        this.pause();
        this.clearSleep();
      } else if (left <= SLEEP_FADE_SEC) {
        this.engine.setSleepLevel(left / SLEEP_FADE_SEC);
      }
    }, 250);
  }

  private clearSleep(): void {
    if (this.sleepInterval) clearInterval(this.sleepInterval);
    this.sleepInterval = null;
    this.engine.setSleepLevel(1);
    this.state.set({ sleepTimer: null });
  }

  private stopsAfterSong(): boolean {
    return this.state.get().sleepTimer?.kind === "end_of_song";
  }

  /** The song ended under an "end of song" timer: stop, with the next one ready. */
  private endOfSongSleep(): void {
    this.finishPlay("listener");
    this.currentPlay = null;
    const moved = this.queue.advance("user");
    this.publishQueue();
    this.loadPaused(0);
    this.clearSleep();
    if (!moved) this.state.set({ isPlaying: false });
    this.persist();
    this.report();
  }

  /* ---------------------------------------------------------------- persistence */

  private publishQueue(): void {
    this.state.set({
      queue: this.queue.snapshot(),
      currentTrack: this.queue.currentTrack,
      canUndoQueue: this.undoStack.length > 0,
    });
    this.queueDirty = true;
    this.persist();
    this.schedulePrefetch();
    const key = this.queue.currentEntry?.key ?? null;
    if (key !== this.reportedKey) {
      this.reportedKey = key;
      // Reported after the new song has been handed to the engine.
      queueMicrotask(() => this.report());
    }
  }

  private report(): void {
    const account = this.host.account();
    if (!account || account.isDemo || !this.queue.length) return;
    this.lastReportAt = this.now();
    this.host.report({
      queue: this.queue.tracks,
      index: this.queue.currentIndex,
      positionSec: this.progress.get().currentTime,
      isPlaying: this.state.get().isPlaying,
      contextLabel: this.queue.contextTitle,
      radioSessionId: this.queue.radioSessionId,
    });
  }

  persist(): void {
    const key = this.host.sessionKey();
    // An empty queue never overwrites the saved one; removing the last song does that itself.
    if (!key || this.resetting || !this.queue.length) return;
    if (this.queueDirty) {
      // Tried again with the next change or position when the storage is full.
      this.queueDirty = !writeJson(key, this.queue.snapshot());
    }
    const position: SavedPosition = {
      entry: this.queue.currentEntry?.key ?? null,
      currentTime: this.progress.get().currentTime,
      play: this.currentPlay && !this.currentPlay.ended ? this.currentPlay : null,
    };
    writeJson(positionKey(key), position);
  }

  /** Brings back the saved queue and position without starting playback. */
  restore(): void {
    const key = this.host.sessionKey();
    const saved = key ? readJson<SavedSession | null>(key, null) : null;
    if (!key || !saved?.tracks?.length) return;
    // A queue saved by an earlier version carries the position itself.
    const position = readJson<SavedPosition | null>(positionKey(key), null);
    this.contextId += 1;
    this.queue.load({
      ...saved,
      tracks: saved.tracks.map((track) =>
        track.artwork_url ? { ...track, artwork_url: scrubLegacyCoverUrl(track.artwork_url) } : track
      ),
    });
    const track = this.queue.currentTrack;
    if (!track) return;
    this.generation = this.beginStart();
    const play = position ? position.play : saved.play;
    if (play) {
      this.currentPlay = play;
      // The app stopped between two songs: the old play broke off and sends no ending.
      if (play.track.id !== track.id) this.finishPlay("system");
    }
    const sameSong = !position || position.entry === this.queue.currentEntry?.key;
    const time = position ? position.currentTime : saved.currentTime;
    const duration = track.duration_sec;
    const at =
      sameSong && typeof time === "number" && Number.isFinite(time) && time > 0 && (duration <= 0 || time < duration - 3)
        ? time
        : 0;
    this.reportedKey = this.queue.currentEntry?.key ?? null;
    this.loadPaused(at);
    this.publishQueue();
  }

  /** Stops everything and forgets the queue. The saved copy stays for the next sign-in. */
  reset(): void {
    this.finishPlay("listener");
    this.persist();
    this.startSeq += 1;
    this.generation = this.startSeq;
    this.extendSeq += 1;
    this.modeSeq += 1;
    this.loadId += 1;
    this.clearRadioRetry();
    this.clearStall();
    this.clearSleep();
    this.currentPlay = null;
    this.engineKey = null;
    this.undoStack = [];
    this.radioModes = {};
    this.badCache.clear();
    this.contextId += 1;
    this.clearPrefetch();
    this.prefetched.clear();
    this.queueDirty = false;
    this.skipStreak = 0;
    this.retryCount = 0;
    this.autoplayBlocked = false;
    this.persistBucket = -1;
    this.reportedKey = null;
    this.lastReportAt = 0;
    this.resetting = true;
    this.queue = new QueueEngine();
    this.engine.reset();
    this.resetting = false;
    this.state.set(initialState(this.queue));
    this.progress.set(EMPTY_PROGRESS);
  }

  private clearPrefetch(): void {
    if (this.prefetchTimer) clearTimeout(this.prefetchTimer);
    this.prefetchTimer = null;
  }

  dispose(): void {
    this.clearRadioRetry();
    this.clearStall();
    this.clearPrefetch();
    if (this.sleepInterval) clearInterval(this.sleepInterval);
    this.sleepInterval = null;
  }
}
