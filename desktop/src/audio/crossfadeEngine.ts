import type { Track } from "../types/cadence";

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
}

export interface CrossfadeControllerCallbacks {
  resolveUrl: (track: Track) => string | null;
  peekNextTrack: () => Track | null;
  onAdvanceFromAuto: () => Track | null;
  onStatusChange: (status: PlayerStatusSnapshot) => void;
  onScrobble: (track: Track, submission: boolean) => void;
  onRequestMoreRadio: () => void;
  onEndedNoNext: () => void;
  onPlaybackError?: (message: string) => void;
  onControlNext: () => void;
  onControlPrev: () => void;
  onControlToggle: () => void;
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
  private activeTrack: Track | null = null;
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
    const slot: DeckSlot = { audio, trackId: null, ready: false, fadeLevel: key === "a" ? 1 : 0 };
    audio.volume = slot.fadeLevel * this.volume;

    audio.addEventListener("canplay", () => {
      slot.ready = true;
      if (key === this.activeKey) {
        this.consecutiveErrors = 0;
        this.emitStatus();
      }
    });

    audio.addEventListener("loadedmetadata", () => {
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
    if (!preserveErrorStreak) {
      this.consecutiveErrors = 0;
    }
    this.activeTrack = track;
    this.scrobbleSubmittedId = null;

    const url = this.callbacks.resolveUrl(track);
    if (!url || !this.deckA || !this.deckB) {
      this.emitStatus(false);
      this.callbacks.onPlaybackError?.(`No playable audio source for ${track.title}`);
      return;
    }

    const active = this.activeDeck();
    active.trackId = track.id;
    active.ready = false;
    active.audio.src = url;
    if (startSeconds > 0.25) {
      active.audio.currentTime = startSeconds;
    }
    this.setDeckGain(active, 1);
    this.emitStatus(true);

    try {
      await active.audio.play();
      this.callbacks.onScrobble(track, false);
    } catch (err) {
      const msg = err instanceof Error ? err.message : "Playback blocked";
      this.callbacks.onPlaybackError?.(`Playback could not start: ${msg}`);
    }
    this.syncMediaSession(track, false);
    this.emitStatus();
  }

  async resume(): Promise<void> {
    this.ensureDecks();
    if (!this.deckA) return;
    const active = this.activeDeck();
    if (!active.audio.getAttribute("src") && this.activeTrack) {
      await this.playTrack(this.activeTrack);
      return;
    }
    try {
      await active.audio.play();
    } catch (err) {
      const msg = err instanceof Error ? err.message : "Unable to resume playback";
      this.callbacks.onPlaybackError?.(msg);
    }
    if (this.activeTrack) this.syncMediaSession(this.activeTrack, false);
    this.emitStatus();
  }

  pause(): void {
    this.cancelCrossfadeAndStandby();
    if (!this.deckA) return;
    this.activeDeck().audio.pause();
    if (this.activeTrack) this.syncMediaSession(this.activeTrack, true);
    this.emitStatus(false);
  }

  toggle(): void {
    if (!this.deckA) return;
    if (this.activeDeck().audio.paused) {
      void this.resume();
    } else {
      this.pause();
    }
  }

  seek(seconds: number): void {
    this.cancelCrossfadeAndStandby();
    if (!this.deckA) return;
    const clamped = Math.max(0, seconds);
    if (Number.isFinite(clamped)) {
      this.activeDeck().audio.currentTime = clamped;
    }
    this.emitStatus();
  }

  restoreMetadataOnly(track: Track, currentTime: number, duration: number): void {
    this.activeTrack = track;
    this.callbacks.onStatusChange({
      isPlaying: false,
      isBuffering: false,
      currentTime,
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
    nextSlot.audio.src = url;
    nextSlot.audio.currentTime = 0;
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

    this.emitStatus();
  }

  private onActiveEnded(): void {
    const next = this.callbacks.peekNextTrack();
    if (this.standbyKey && next) {
      const standby = this.deckFor(this.standbyKey);
      if (standby.trackId === next.id) {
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

    this.standbyKey = null;
    this.preparingTrackId = null;
    this.activeKey = incomingKey;
    this.activeTrack = advanced;
    this.scrobbleSubmittedId = null;

    if (fadeSeconds > 0.2) {
      this.isCrossfading = true;
      this.setDeckGain(incoming, 0);
      void incoming.audio.play().catch(() => {});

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
      void incoming.audio.play().catch(() => {});
    }

    this.callbacks.onScrobble(advanced, false);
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
      navigator.mediaSession.metadata = new MediaMetadata({
        title: track.title,
        artist: track.artist,
        album: track.album || "Cadence",
      });
      navigator.mediaSession.playbackState = paused ? "paused" : "playing";
      navigator.mediaSession.setActionHandler("play", () => this.callbacks.onControlToggle());
      navigator.mediaSession.setActionHandler("pause", () => this.callbacks.onControlToggle());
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
