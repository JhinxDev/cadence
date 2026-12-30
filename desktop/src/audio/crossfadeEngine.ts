import type { Track } from "../types/cadence";
import { deckVolume } from "./loudness";

export interface CrossfadeGains {
  outgoing: number;
  incoming: number;
}

/** Equal-power cosine/sine crossfade gains so combined power stays constant (cos^2 + sin^2 = 1). */
export function crossfadeGains(progress: number): CrossfadeGains {
  const clamped = Math.min(Math.max(progress, 0), 1);
  const angle = clamped * (Math.PI / 2);
  return {
    outgoing: Math.cos(angle),
    incoming: Math.sin(angle),
  };
}

export interface PlayerStatusSnapshot {
  isPlaying: boolean;
  isBuffering: boolean;
  currentTime: number;
  duration: number;
  isCrossfading: boolean;
}

export interface StreamFailure {
  /** Null when the song has no playable source at all. */
  url: string | null;
  mediaCode: number | null;
  message: string;
}

interface DeckSlot {
  audio: HTMLAudioElement;
  trackId: string | null;
  gainDb: number | null;
  url: string | null;
  failed: boolean;
  ready: boolean;
  fadeLevel: number;
  pendingSeekSeconds: number | null;
}

export interface CrossfadeControllerCallbacks {
  resolveUrl: (track: Track) => string | null;
  resolveArtworkUrl?: (raw?: string | null) => string | null;
  /** The song that follows by itself, or null. Must agree with `onAdvanceFromAuto`. */
  peekNextTrack: () => Track | null;
  /** The current song finished; move the queue and return what to play. */
  onAdvanceFromAuto: () => Track | null;
  onStatusChange: (status: PlayerStatusSnapshot) => void;
  /** A song is now audible on the active deck (also after a resume from a saved position). */
  onTrackStarted?: (track: Track) => void;
  onProgress?: (track: Track, position: number, duration: number) => void;
  /** The active deck could not play. The engine stays paused and decides nothing. */
  onStreamError?: (track: Track, position: number, failure: StreamFailure) => void;
  onEndedNoNext: () => void;
  onPlaybackError?: (message: string) => void;
  onControlNext: () => void;
  onControlPrev: () => void;
  onControlToggle: () => void;
  onControlPlay?: () => void;
  onControlPause?: () => void;
}

type SinkAudio = HTMLAudioElement & { setSinkId?: (sinkId: string) => Promise<void> };

/** Seconds of unbroken playback before the next song is fetched into the idle deck. */
export const PRELOAD_AFTER_SEC = 3;
/** A queue that is being edited settles before the next song is fetched again. */
export const PRELOAD_DEBOUNCE_MS = 800;

function isAbortError(err: unknown): boolean {
  return (
    (err instanceof DOMException && err.name === "AbortError") ||
    (err instanceof Error && err.name === "AbortError")
  );
}

function isUnsupportedSource(err: unknown): boolean {
  return (err as { name?: string } | null)?.name === "NotSupportedError";
}

export class CrossfadeAudioEngine {
  private deckA: DeckSlot | null = null;
  private deckB: DeckSlot | null = null;
  private activeKey: "a" | "b" = "a";
  private preparingTrackId: string | null = null;
  private standbyKey: "a" | "b" | null = null;
  private standbyFailedId: string | null = null;
  /** Unbroken playback of the active deck, so preloading never competes with a slow start. */
  private steadySeconds = 0;
  private lastPosition = 0;
  private preloadNotBefore = 0;
  private isCrossfading = false;
  private fadeTimer: number | null = null;
  private activeTrack: Track | null = null;
  private restoredStartSeconds = 0;
  private playToken = 0;
  private volume = 0.9;
  private crossfadeDuration = 4;
  private levelling = true;
  private sleepLevel = 1;
  private sinkId = "";
  private callbacks: CrossfadeControllerCallbacks;
  private isBrowserDom: boolean;

  constructor(callbacks: CrossfadeControllerCallbacks) {
    this.callbacks = callbacks;
    this.isBrowserDom = typeof window !== "undefined" && typeof Audio !== "undefined";
  }

  setVolume(vol: number): void {
    this.volume = Math.min(Math.max(vol, 0), 1);
    this.applyVolumes();
  }

  getVolume(): number {
    return this.volume;
  }

  setLoudnessLevelling(enabled: boolean): void {
    this.levelling = enabled;
    this.applyVolumes();
  }

  /** Extra fade used by the sleep timer: 1 is normal, 0 is silent. */
  setSleepLevel(level: number): void {
    this.sleepLevel = Math.min(Math.max(level, 0), 1);
    this.applyVolumes();
  }

  setCrossfadeDuration(seconds: number): void {
    this.crossfadeDuration = Math.max(0, Math.min(seconds, 12));
  }

  /** Empty string is the system default. Rejects when the device cannot be used. */
  async setSinkId(sinkId: string): Promise<void> {
    this.sinkId = sinkId;
    const decks = [this.deckA, this.deckB].filter((deck): deck is DeckSlot => Boolean(deck));
    for (const deck of decks) {
      await (deck.audio as SinkAudio).setSinkId?.(sinkId);
    }
  }

  private ensureDecks(): void {
    if (!this.isBrowserDom) return;
    if (!this.deckA) {
      this.deckA = this.createDeck("a");
    }
    if (!this.deckB) {
      this.deckB = this.createDeck("b");
    }
  }

  private createDeck(key: "a" | "b"): DeckSlot {
    const audio = new Audio();
    audio.preload = "auto";
    const slot: DeckSlot = {
      audio,
      trackId: null,
      gainDb: null,
      url: null,
      failed: false,
      ready: false,
      fadeLevel: key === "a" ? 1 : 0,
      pendingSeekSeconds: null,
    };
    this.applyDeckVolume(slot);
    if (this.sinkId) {
      void (audio as SinkAudio).setSinkId?.(this.sinkId)?.catch(() => {});
    }

    audio.addEventListener("canplay", () => {
      slot.ready = true;
      if (key === this.activeKey) {
        this.emitStatus(false);
      }
    });

    audio.addEventListener("loadedmetadata", () => {
      if (slot.pendingSeekSeconds !== null) {
        const target = slot.pendingSeekSeconds;
        slot.pendingSeekSeconds = null;
        if (Number.isFinite(target) && target >= 0) {
          const maxSeek =
            Number.isFinite(audio.duration) && audio.duration > 0
              ? Math.max(0, audio.duration - 0.5)
              : target;
          audio.currentTime = Math.min(target, maxSeek);
        }
      }
      if (key === this.activeKey) {
        this.emitStatus();
      }
    });

    audio.addEventListener("waiting", () => {
      if (key === this.activeKey) {
        this.steadySeconds = 0;
        this.emitStatus(true);
      }
    });

    audio.addEventListener("playing", () => {
      if (key === this.activeKey) {
        this.emitStatus(false);
      }
    });

    audio.addEventListener("pause", () => {
      if (key === this.activeKey) {
        this.emitStatus(false);
      }
    });

    audio.addEventListener("timeupdate", () => {
      if (key !== this.activeKey) return;
      this.onActiveTimeUpdate();
    });

    audio.addEventListener("ended", () => {
      if (key !== this.activeKey) return;
      this.onActiveEnded();
    });

    audio.addEventListener("error", () => {
      // Clearing src="" triggers a benign error event on reset; ignore unless a track was loaded
      if (!audio.getAttribute("src") || !slot.trackId) {
        return;
      }
      if (key !== this.activeKey) {
        this.standbyFailedId = slot.trackId;
        slot.trackId = null;
        slot.ready = false;
        this.preparingTrackId = null;
        if (this.standbyKey === key) this.standbyKey = null;
        return;
      }
      this.reportFailure(slot);
    });

    return slot;
  }

  private reportFailure(slot: DeckSlot): void {
    const track = this.activeTrack;
    if (slot.failed || !track) return;
    slot.failed = true;
    const position =
      slot.audio.currentTime > 0 ? slot.audio.currentTime : (slot.pendingSeekSeconds ?? 0);
    const mediaError = slot.audio.error;
    this.cancelCrossfadeAndStandby();
    slot.audio.pause();
    this.emitStatus(false);
    this.callbacks.onStreamError?.(track, position, {
      url: slot.url,
      mediaCode: mediaError?.code ?? null,
      message: mediaError?.message || "The audio could not be played",
    });
  }

  private activeDeck(): DeckSlot {
    return this.activeKey === "a" ? (this.deckA as DeckSlot) : (this.deckB as DeckSlot);
  }

  private otherKey(): "a" | "b" {
    return this.activeKey === "a" ? "b" : "a";
  }

  private deckFor(key: "a" | "b"): DeckSlot {
    return key === "a" ? (this.deckA as DeckSlot) : (this.deckB as DeckSlot);
  }

  private applyVolumes(): void {
    if (this.deckA) this.applyDeckVolume(this.deckA);
    if (this.deckB) this.applyDeckVolume(this.deckB);
  }

  private applyDeckVolume(slot: DeckSlot): void {
    slot.audio.volume = deckVolume({
      volume: this.volume,
      gainDb: slot.gainDb,
      levelling: this.levelling,
      fade: slot.fadeLevel,
      sleep: this.sleepLevel,
    });
  }

  private setDeckGain(slot: DeckSlot, value: number): void {
    slot.fadeLevel = Math.min(Math.max(value, 0), 1);
    this.applyDeckVolume(slot);
  }

  private assignDeck(slot: DeckSlot, track: Track, url: string): void {
    slot.trackId = track.id;
    slot.gainDb = track.gain_db ?? null;
    slot.url = url;
    slot.failed = false;
    slot.ready = false;
    slot.pendingSeekSeconds = null;
  }

  private clearDeck(slot: DeckSlot): void {
    slot.trackId = null;
    slot.url = null;
    slot.ready = false;
    slot.pendingSeekSeconds = null;
    slot.audio.pause();
    slot.audio.removeAttribute("src");
    slot.audio.load();
    this.setDeckGain(slot, 0);
  }

  private clearStandby(): void {
    this.preparingTrackId = null;
    if (this.standbyKey) this.clearDeck(this.deckFor(this.standbyKey));
    this.standbyKey = null;
  }

  /**
   * The queue, shuffle, repeat or radio mode changed. A prepared song that no longer comes next
   * makes way, and the right one is fetched once the changes stop.
   */
  recheckStandby(): void {
    if (this.isCrossfading) return;
    const next = this.callbacks.peekNextTrack()?.id;
    if (this.standbyKey && this.deckFor(this.standbyKey).trackId === next) return;
    this.clearStandby();
    this.preloadNotBefore = Date.now() + PRELOAD_DEBOUNCE_MS;
  }

  /** Ends a running crossfade on the new song. A prepared next song stays ready. */
  private stopFade(): void {
    if (this.isCrossfading) this.cancelCrossfadeAndStandby();
  }

  cancelCrossfadeAndStandby(): void {
    if (this.fadeTimer !== null) {
      window.clearInterval(this.fadeTimer);
      this.fadeTimer = null;
    }
    this.isCrossfading = false;
    this.preparingTrackId = null;
    if (this.deckA && this.deckB) {
      this.clearDeck(this.deckFor(this.otherKey()));
      this.setDeckGain(this.activeDeck(), 1);
    }
    this.standbyKey = null;
  }

  /** Makes the prepared deck the active one when it already holds `track`. */
  private takeStandby(track: Track): boolean {
    if (!this.standbyKey || !this.deckA || !this.deckB) return false;
    const standby = this.deckFor(this.standbyKey);
    // The same song again is a reload after a failure: that one starts over.
    if (standby.trackId !== track.id || this.activeDeck().trackId === track.id) return false;
    if (standby.audio.error || !standby.audio.getAttribute("src")) return false;
    this.activeKey = this.standbyKey;
    this.standbyKey = null;
    return true;
  }

  private seekDeck(slot: DeckSlot, seconds: number): void {
    if (slot.audio.readyState >= 1) {
      slot.pendingSeekSeconds = null;
      slot.audio.currentTime = seconds;
    } else {
      slot.pendingSeekSeconds = seconds;
    }
  }

  async playTrack(track: Track, startSeconds = 0): Promise<void> {
    this.ensureDecks();
    const prepared = this.takeStandby(track);
    // Clears the other deck: the song that was playing, or one that was prepared for nothing.
    this.cancelCrossfadeAndStandby();
    const token = ++this.playToken;
    this.activeTrack = track;
    this.restoredStartSeconds = 0;
    this.standbyFailedId = null;
    this.steadySeconds = 0;

    const url = prepared ? null : this.callbacks.resolveUrl(track);
    if (!this.deckA || !this.deckB || (!prepared && !url)) {
      if (this.deckA && this.deckB) this.clearDeck(this.activeDeck());
      this.emitStatus(false);
      this.callbacks.onStreamError?.(track, startSeconds, {
        url: null,
        mediaCode: null,
        message: `No playable audio source for ${track.title}`,
      });
      return;
    }

    const active = this.activeDeck();
    if (url) {
      this.assignDeck(active, track, url);
      active.pendingSeekSeconds = startSeconds > 0.25 ? startSeconds : null;
      active.audio.src = url;
      active.audio.load();
    } else if (startSeconds > 0.25) {
      this.seekDeck(active, startSeconds);
    }
    this.setDeckGain(active, 1);
    this.emitStatus(active.audio.readyState < 3);

    try {
      await active.audio.play();
      if (token !== this.playToken) return;
      this.callbacks.onTrackStarted?.(track);
    } catch (err) {
      if (token !== this.playToken || (isAbortError(err) && active.audio.paused)) {
        return;
      }
      if (active.audio.error || isUnsupportedSource(err)) {
        this.reportFailure(active);
        return;
      }
      const msg = err instanceof Error ? err.message : "Playback blocked";
      this.callbacks.onPlaybackError?.(`Playback could not start: ${msg}`);
    }
    if (token !== this.playToken) return;
    this.syncMediaSession(track, active.audio.paused);
    this.emitStatus();
  }

  async resume(): Promise<void> {
    this.ensureDecks();
    if (!this.deckA) return;
    const active = this.activeDeck();
    const unloaded = !active.audio.getAttribute("src");
    if (this.activeTrack && (unloaded || active.audio.error !== null)) {
      const startAt =
        unloaded || this.restoredStartSeconds > 0
          ? this.restoredStartSeconds
          : Number.isFinite(active.audio.currentTime)
            ? active.audio.currentTime
            : 0;
      await this.playTrack(this.activeTrack, startAt);
      return;
    }
    if (active.audio.ended) {
      active.audio.currentTime = 0;
    }
    const token = ++this.playToken;
    try {
      await active.audio.play();
      if (token !== this.playToken) return;
      if (this.activeTrack) this.callbacks.onTrackStarted?.(this.activeTrack);
    } catch (err) {
      if (token !== this.playToken || (isAbortError(err) && active.audio.paused)) {
        return;
      }
      if (active.audio.error || isUnsupportedSource(err)) {
        this.reportFailure(active);
        return;
      }
      const msg = err instanceof Error ? err.message : "Unable to resume playback";
      this.callbacks.onPlaybackError?.(msg);
    }
    if (token !== this.playToken) return;
    if (this.activeTrack) this.syncMediaSession(this.activeTrack, active.audio.paused);
    this.emitStatus();
  }

  pause(): void {
    this.playToken += 1;
    this.stopFade();
    if (!this.deckA) return;
    this.activeDeck().audio.pause();
    if (this.activeTrack) this.syncMediaSession(this.activeTrack, true);
    this.emitStatus(false);
  }

  reset(): void {
    this.playToken += 1;
    this.cancelCrossfadeAndStandby();
    this.activeTrack = null;
    this.restoredStartSeconds = 0;
    this.standbyFailedId = null;
    if (this.deckA) this.clearDeck(this.deckA);
    if (this.deckB) this.clearDeck(this.deckB);
    this.activeKey = "a";
    if (typeof navigator !== "undefined" && "mediaSession" in navigator) {
      try {
        navigator.mediaSession.metadata = null;
        navigator.mediaSession.playbackState = "none";
      } catch {
        // MediaSession unavailable
      }
    }
    this.callbacks.onStatusChange({
      isPlaying: false,
      isBuffering: false,
      currentTime: 0,
      duration: 0,
      isCrossfading: false,
    });
  }

  toggle(): void {
    if (!this.deckA) {
      if (this.activeTrack) {
        void this.resume();
      } else {
        this.ensureDecks();
      }
      return;
    }
    if (this.activeDeck().audio.paused) {
      void this.resume();
    } else {
      this.pause();
    }
  }

  /** True while the active deck is meant to be sounding. */
  isAudible(): boolean {
    if (!this.deckA || !this.deckB) return false;
    const audio = this.activeDeck().audio;
    return !audio.paused && !audio.ended && !audio.error;
  }

  seek(seconds: number): void {
    this.stopFade();
    this.steadySeconds = 0;
    const clamped = Number.isFinite(seconds) ? Math.max(0, seconds) : 0;
    if (!this.deckA || !this.activeDeck().audio.getAttribute("src")) {
      this.restoredStartSeconds = clamped;
      if (this.activeTrack) {
        this.callbacks.onStatusChange({
          isPlaying: false,
          isBuffering: false,
          currentTime: clamped,
          duration: Math.max(0, this.activeTrack.duration_sec),
          isCrossfading: false,
        });
      }
      return;
    }
    this.seekDeck(this.activeDeck(), clamped);
    this.emitStatus();
  }

  /** Shows a song as loaded and paused at a position without fetching any audio yet. */
  restoreMetadataOnly(track: Track, currentTime: number, duration: number): void {
    this.playToken += 1;
    this.cancelCrossfadeAndStandby();
    if (this.deckA && this.deckB) this.clearDeck(this.activeDeck());
    this.activeTrack = track;
    this.restoredStartSeconds = Number.isFinite(currentTime) ? Math.max(0, currentTime) : 0;
    this.callbacks.onStatusChange({
      isPlaying: false,
      isBuffering: false,
      currentTime: this.restoredStartSeconds,
      duration: Math.max(0, duration),
      isCrossfading: false,
    });
    this.syncMediaSession(track, true);
  }

  private prepareStandbyNext(): void {
    if (!this.deckA || !this.deckB || this.isCrossfading) return;
    const next = this.callbacks.peekNextTrack();
    if (!next || next.id === this.standbyFailedId) return;
    if (this.preparingTrackId === next.id) return;
    const nextSlotKey = this.otherKey();
    const nextSlot = this.deckFor(nextSlotKey);
    if (nextSlot.trackId === next.id) return;

    const url = this.callbacks.resolveUrl(next);
    if (!url) return;

    this.preparingTrackId = next.id;
    this.assignDeck(nextSlot, next, url);
    nextSlot.audio.src = url;
    this.setDeckGain(nextSlot, 0);
    nextSlot.audio.load();
    this.standbyKey = nextSlotKey;
  }

  private onActiveTimeUpdate(): void {
    const active = this.activeDeck();
    const current = active.audio.currentTime || 0;
    const dur =
      Number.isFinite(active.audio.duration) && active.audio.duration > 0
        ? active.audio.duration
        : this.activeTrack?.duration_sec ?? 0;

    if (this.activeTrack) this.callbacks.onProgress?.(this.activeTrack, current, dur);

    const step = current - this.lastPosition;
    this.lastPosition = current;
    if (!active.audio.paused && step > 0 && step < 2) this.steadySeconds += step;

    if (dur > 0 && !active.failed) {
      const remaining = dur - current;
      const lead = Math.max(18, this.crossfadeDuration + 10);
      const settled = this.steadySeconds >= PRELOAD_AFTER_SEC && Date.now() >= this.preloadNotBefore;
      if (remaining > 0.5 && (settled || remaining <= lead)) {
        this.prepareStandbyNext();
      }

      const effectiveFade =
        this.crossfadeDuration > 0.25 && dur > this.crossfadeDuration * 2.5
          ? Math.min(this.crossfadeDuration, Math.max(0, (dur - 6) / 3))
          : 0;

      const next = this.callbacks.peekNextTrack();
      if (
        effectiveFade > 0.25 &&
        !active.audio.paused &&
        !this.isCrossfading &&
        remaining <= effectiveFade &&
        remaining > 0.25 &&
        this.standbyKey &&
        next
      ) {
        const standby = this.deckFor(this.standbyKey);
        if (standby.trackId === next.id && standby.ready) {
          this.promoteStandby(effectiveFade);
          return;
        }
      }
    }

    this.emitStatus();
  }

  private onActiveEnded(): void {
    const next = this.callbacks.peekNextTrack();
    if (this.standbyKey && next) {
      const standby = this.deckFor(this.standbyKey);
      if (
        standby.trackId === next.id &&
        !standby.audio.error &&
        Boolean(standby.audio.getAttribute("src"))
      ) {
        this.promoteStandby(0);
        return;
      }
    }
    const advanced = this.callbacks.onAdvanceFromAuto();
    if (advanced) {
      void this.playTrack(advanced);
    } else {
      this.emitStatus(false);
      this.callbacks.onEndedNoNext();
    }
  }

  private promoteStandby(fadeSeconds: number): void {
    if (!this.standbyKey) return;
    const incomingKey = this.standbyKey;
    const incoming = this.deckFor(incomingKey);
    const outgoing = this.activeDeck();
    const advanced = this.callbacks.onAdvanceFromAuto();
    if (!advanced) return;

    const token = ++this.playToken;
    this.standbyKey = null;
    this.preparingTrackId = null;
    this.steadySeconds = 0;
    this.activeKey = incomingKey;
    this.activeTrack = advanced;
    this.restoredStartSeconds = 0;

    const handleStandbyPlayFailure = () => {
      if (token !== this.playToken) return;
      this.cancelCrossfadeAndStandby();
      void this.playTrack(advanced);
    };

    if (fadeSeconds > 0.2) {
      this.isCrossfading = true;
      this.setDeckGain(incoming, 0);
      void incoming.audio.play().catch(handleStandbyPlayFailure);

      const started = performance.now();
      const durationMs = fadeSeconds * 1000;
      if (this.fadeTimer !== null) {
        window.clearInterval(this.fadeTimer);
      }
      this.fadeTimer = window.setInterval(() => {
        const progress = Math.min(1, (performance.now() - started) / durationMs);
        const gains = crossfadeGains(progress);
        this.setDeckGain(outgoing, gains.outgoing);
        this.setDeckGain(incoming, gains.incoming);
        if (progress >= 1) {
          if (this.fadeTimer !== null) {
            window.clearInterval(this.fadeTimer);
            this.fadeTimer = null;
          }
          this.clearDeck(outgoing);
          this.setDeckGain(incoming, 1);
          this.isCrossfading = false;
          this.emitStatus();
        }
      }, 33);
    } else {
      this.clearDeck(outgoing);
      this.setDeckGain(incoming, 1);
      void incoming.audio.play().catch(handleStandbyPlayFailure);
    }

    this.callbacks.onTrackStarted?.(advanced);
    this.syncMediaSession(advanced, false);
    this.emitStatus();
  }

  private emitStatus(forcedBuffering?: boolean): void {
    if (!this.deckA || !this.deckB) return;
    const active = this.activeDeck();
    const dur =
      Number.isFinite(active.audio.duration) && active.audio.duration > 0
        ? active.audio.duration
        : this.activeTrack?.duration_sec ?? 0;
    // A deck that failed to load reports `paused: false`, so the error has to be checked too.
    const sounding = !active.audio.paused && !active.audio.ended && !active.audio.error;
    this.callbacks.onStatusChange({
      isPlaying: sounding,
      isBuffering:
        forcedBuffering !== undefined ? forcedBuffering : sounding && active.audio.readyState < 3,
      currentTime: Number.isFinite(active.audio.currentTime) ? active.audio.currentTime : 0,
      duration: Math.max(0, dur),
      isCrossfading: this.isCrossfading,
    });
  }

  private syncMediaSession(track: Track, paused: boolean): void {
    if (typeof navigator === "undefined" || !("mediaSession" in navigator)) return;
    try {
      const artUrl = this.callbacks.resolveArtworkUrl?.(track.artwork_url);
      navigator.mediaSession.metadata = new MediaMetadata({
        title: track.title,
        artist: track.artist,
        album: track.album || "Cadence",
        ...(artUrl ? { artwork: [{ src: artUrl }] } : {}),
      });
      navigator.mediaSession.playbackState = paused ? "paused" : "playing";
      navigator.mediaSession.setActionHandler("play", () => {
        if (this.callbacks.onControlPlay) {
          this.callbacks.onControlPlay();
        } else {
          void this.resume();
        }
      });
      navigator.mediaSession.setActionHandler("pause", () => {
        if (this.callbacks.onControlPause) {
          this.callbacks.onControlPause();
        } else {
          this.pause();
        }
      });
      navigator.mediaSession.setActionHandler("previoustrack", () => this.callbacks.onControlPrev());
      navigator.mediaSession.setActionHandler("nexttrack", () => this.callbacks.onControlNext());
      navigator.mediaSession.setActionHandler("seekto", (details) => {
        if (details.seekTime !== undefined) this.seek(details.seekTime);
      });
    } catch {
      // MediaSession unavailable
    }
  }
}
