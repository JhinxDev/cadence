import type { PlaybackEventKind, Track } from "../types/cadence";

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

interface DeckSlot {
  audio: HTMLAudioElement;
  trackId: string | null;
  ready: boolean;
  fadeLevel: number;
  pendingSeekSeconds: number | null;
}

export interface CrossfadeControllerCallbacks {
  resolveUrl: (track: Track) => string | null;
  resolveArtworkUrl?: (raw?: string | null) => string | null;
  peekNextTrack: () => Track | null;
  onAdvanceFromAuto: () => Track | null;
  onStatusChange: (status: PlayerStatusSnapshot) => void;
  onScrobble: (track: Track, submission: boolean) => void;
  onPlaybackEvent?: (
    track: Track,
    eventType: PlaybackEventKind,
    listenedSec: number,
    durationSec: number
  ) => void;
  onRequestMoreRadio: () => void;
  onEndedNoNext: () => void;
  onPlaybackError?: (message: string) => void;
  onControlNext: () => void;
  onControlPrev: () => void;
  onControlToggle: () => void;
  onControlPlay?: () => void;
  onControlPause?: () => void;
}

function isAbortError(err: unknown): boolean {
  return (
    (err instanceof DOMException && err.name === "AbortError") ||
    (err instanceof Error && err.name === "AbortError")
  );
}

export class CrossfadeAudioEngine {
  private deckA: DeckSlot | null = null;
  private deckB: DeckSlot | null = null;
  private activeKey: "a" | "b" = "a";
  private preparingTrackId: string | null = null;
  private standbyKey: "a" | "b" | null = null;
  private isCrossfading = false;
  private fadeTimer: number | null = null;
  private scrobbleSubmittedId: string | null = null;
  private completionSubmittedId: string | null = null;
  private activeTrack: Track | null = null;
  private restoredStartSeconds = 0;
  private playToken = 0;
  private volume = 0.9;
  private crossfadeDuration = 4;
  private consecutiveErrors = 0;
  private callbacks: CrossfadeControllerCallbacks;
  private isBrowserDom: boolean;

  constructor(callbacks: CrossfadeControllerCallbacks) {
    this.callbacks = callbacks;
    this.isBrowserDom = typeof window !== "undefined" && typeof Audio !== "undefined";
  }

  setVolume(vol: number): void {
    this.volume = Math.min(Math.max(vol, 0), 1);
    if (this.deckA && this.deckB) {
      this.applyDeckVolume(this.deckA);
      this.applyDeckVolume(this.deckB);
    }
  }

  getVolume(): number {
    return this.volume;
  }

  setCrossfadeDuration(seconds: number): void {
    this.crossfadeDuration = Math.max(0, Math.min(seconds, 12));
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
      ready: false,
      fadeLevel: key === "a" ? 1 : 0,
      pendingSeekSeconds: null,
    };
    audio.volume = slot.fadeLevel * this.volume;

    audio.addEventListener("canplay", () => {
      slot.ready = true;
      if (key === this.activeKey) {
        this.consecutiveErrors = 0;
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
        this.emitStatus(true);
      }
    });

    audio.addEventListener("playing", () => {
      if (key === this.activeKey) {
        this.consecutiveErrors = 0;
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
        slot.trackId = null;
        slot.ready = false;
        this.preparingTrackId = null;
        if (this.standbyKey === key) this.standbyKey = null;
        return;
      }
      const mediaErr = audio.error;
      this.consecutiveErrors += 1;
      if (this.consecutiveErrors <= 2) {
        const next = this.callbacks.onAdvanceFromAuto();
        if (next) {
          void this.playTrack(next, 0, true);
          return;
        }
      }
      this.emitStatus(false);
      this.callbacks.onEndedNoNext();
      const reason = mediaErr?.message || `Audio error (code ${mediaErr?.code ?? 4})`;
      this.callbacks.onPlaybackError?.(
        `Could not play ${this.activeTrack?.title ?? "track"}: ${reason}`
      );
    });

    return slot;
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

  private applyDeckVolume(slot: DeckSlot): void {
    slot.audio.volume = Math.min(Math.max(slot.fadeLevel * this.volume, 0), 1);
  }

  private setDeckGain(slot: DeckSlot, value: number): void {
    slot.fadeLevel = Math.min(Math.max(value, 0), 1);
    this.applyDeckVolume(slot);
  }

  private clearDeck(slot: DeckSlot): void {
    slot.trackId = null;
    slot.ready = false;
    slot.pendingSeekSeconds = null;
    slot.audio.pause();
    slot.audio.removeAttribute("src");
    slot.audio.load();
    this.setDeckGain(slot, 0);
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

  async playTrack(track: Track, startSeconds = 0, preserveErrorStreak = false): Promise<void> {
    this.ensureDecks();
    this.cancelCrossfadeAndStandby();
    const token = ++this.playToken;
    if (!preserveErrorStreak) {
      this.consecutiveErrors = 0;
    }
    this.activeTrack = track;
    this.scrobbleSubmittedId = null;
    this.completionSubmittedId = null;
    this.restoredStartSeconds = 0;

    const url = this.callbacks.resolveUrl(track);
    if (!url || !this.deckA || !this.deckB) {
      this.emitStatus(false);
      this.callbacks.onPlaybackError?.(`No playable audio source for ${track.title}`);
      return;
    }

    const active = this.activeDeck();
    active.trackId = track.id;
    active.ready = false;
    active.pendingSeekSeconds = startSeconds > 0.25 ? startSeconds : null;
    active.audio.src = url;
    active.audio.load();
    this.setDeckGain(active, 1);
    this.emitStatus(true);

    try {
      await active.audio.play();
      if (token !== this.playToken) return;
      this.callbacks.onScrobble(track, false);
      if (startSeconds < 1) {
        this.callbacks.onPlaybackEvent?.(track, "play_start", 0, track.duration_sec);
      }
    } catch (err) {
      if (token !== this.playToken || (isAbortError(err) && active.audio.paused)) {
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
    if (
      this.activeTrack &&
      (!active.audio.getAttribute("src") || active.audio.error !== null)
    ) {
      const startAt =
        this.restoredStartSeconds > 0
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
    } catch (err) {
      if (token !== this.playToken || (isAbortError(err) && active.audio.paused)) {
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
    this.cancelCrossfadeAndStandby();
    if (!this.deckA) return;
    this.activeDeck().audio.pause();
    if (this.activeTrack) this.syncMediaSession(this.activeTrack, true);
    this.emitStatus(false);
  }

  reset(): void {
    this.playToken += 1;
    this.cancelCrossfadeAndStandby();
    this.activeTrack = null;
    this.scrobbleSubmittedId = null;
    this.restoredStartSeconds = 0;
    this.consecutiveErrors = 0;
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

  seek(seconds: number): void {
    this.cancelCrossfadeAndStandby();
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
    const active = this.activeDeck();
    if (active.audio.readyState >= 1) {
      active.pendingSeekSeconds = null;
      active.audio.currentTime = clamped;
    } else {
      active.pendingSeekSeconds = clamped;
    }
    this.emitStatus();
  }

  restoreMetadataOnly(track: Track, currentTime: number, duration: number): void {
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
    if (!next) return;
    if (this.preparingTrackId === next.id) return;
    const nextSlotKey = this.otherKey();
    const nextSlot = this.deckFor(nextSlotKey);
    if (nextSlot.trackId === next.id) return;

    const url = this.callbacks.resolveUrl(next);
    if (!url) return;

    this.preparingTrackId = next.id;
    nextSlot.trackId = next.id;
    nextSlot.ready = false;
    nextSlot.pendingSeekSeconds = null;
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

    if (dur > 0) {
      const remaining = dur - current;
      const lead = Math.max(18, this.crossfadeDuration + 10);
      if (remaining > 0.5 && remaining <= lead) {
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

    if (
      this.activeTrack &&
      this.scrobbleSubmittedId !== this.activeTrack.id &&
      dur > 0 &&
      current >= Math.min(30, Math.max(10, dur * 0.45))
    ) {
      this.scrobbleSubmittedId = this.activeTrack.id;
      this.callbacks.onScrobble(this.activeTrack, true);
    }

    if (
      this.activeTrack &&
      this.completionSubmittedId !== this.activeTrack.id &&
      dur > 10 &&
      current >= Math.max(15, dur * 0.75)
    ) {
      this.completionSubmittedId = this.activeTrack.id;
      this.callbacks.onPlaybackEvent?.(this.activeTrack, "play_complete", current, dur);
    }

    this.emitStatus();
  }

  private onActiveEnded(): void {
    if (this.activeTrack && this.completionSubmittedId !== this.activeTrack.id) {
      this.completionSubmittedId = this.activeTrack.id;
      const dur = this.activeTrack.duration_sec || 0;
      this.callbacks.onPlaybackEvent?.(this.activeTrack, "play_complete", dur, dur);
    }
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
      this.callbacks.onEndedNoNext();
      this.emitStatus(false);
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
    this.activeKey = incomingKey;
    this.activeTrack = advanced;
    this.scrobbleSubmittedId = null;
    this.completionSubmittedId = null;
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

    this.callbacks.onScrobble(advanced, false);
    this.callbacks.onPlaybackEvent?.(advanced, "play_start", 0, advanced.duration_sec);
    this.callbacks.onRequestMoreRadio();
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
    this.callbacks.onStatusChange({
      isPlaying: !active.audio.paused && !active.audio.ended,
      isBuffering:
        forcedBuffering !== undefined
          ? forcedBuffering
          : !active.audio.paused && active.audio.readyState < 3,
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
