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
  source: MediaElementAudioSourceNode | null;
  gain: GainNode | null;
  trackId: string | null;
  ready: boolean;
}

export interface CrossfadeControllerCallbacks {
  resolveUrl: (track: Track) => string | null;
  peekNextTrack: () => Track | null;
  onAdvanceFromAuto: () => Track | null;
  onStatusChange: (status: PlayerStatusSnapshot) => void;
  onScrobble: (track: Track, submission: boolean) => void;
  onRequestMoreRadio: () => void;
  onEndedNoNext: () => void;
  onControlNext: () => void;
  onControlPrev: () => void;
  onControlToggle: () => void;
}

export class CrossfadeAudioEngine {
  private ctx: AudioContext | null = null;
  private masterGain: GainNode | null = null;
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
  private callbacks: CrossfadeControllerCallbacks;
  private isBrowserDom: boolean;

  constructor(callbacks: CrossfadeControllerCallbacks) {
    this.callbacks = callbacks;
    this.isBrowserDom = typeof window !== "undefined" && typeof Audio !== "undefined";
  }

  setVolume(vol: number): void {
    this.volume = Math.min(Math.max(vol, 0), 1);
    if (this.masterGain && this.ctx) {
      this.masterGain.gain.setValueAtTime(this.volume, this.ctx.currentTime);
    } else if (!this.isCrossfading && this.deckA && this.deckB) {
      this.activeDeck().audio.volume = this.volume;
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
    if (!this.ctx && typeof AudioContext !== "undefined") {
      try {
        const ctx = new AudioContext();
        const master = ctx.createGain();
        master.gain.value = this.volume;
        master.connect(ctx.destination);
        this.ctx = ctx;
        this.masterGain = master;
        this.connectDeckWebAudio(this.deckA, ctx, master);
        this.connectDeckWebAudio(this.deckB, ctx, master);
      } catch {
        this.ctx = null;
        this.masterGain = null;
      }
    }
  }

  private connectDeckWebAudio(slot: DeckSlot, ctx: AudioContext, master: GainNode): void {
    try {
      const source = ctx.createMediaElementSource(slot.audio);
      const gain = ctx.createGain();
      gain.gain.value = slot === this.deckA ? 1 : 0;
      source.connect(gain);
      gain.connect(master);
      slot.source = source;
      slot.gain = gain;
    } catch {
      slot.source = null;
      slot.gain = null;
    }
  }

  private createDeck(key: "a" | "b"): DeckSlot {
    const audio = new Audio();
    audio.crossOrigin = "anonymous";
    audio.preload = "auto";
    const slot: DeckSlot = { audio, source: null, gain: null, trackId: null, ready: false };

    audio.addEventListener("canplay", () => {
      slot.ready = true;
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
      if (key !== this.activeKey) {
        // Invalid standby prep; reset cleanly
        slot.trackId = null;
        slot.ready = false;
        this.preparingTrackId = null;
        if (this.standbyKey === key) this.standbyKey = null;
        return;
      }
      const next = this.callbacks.onAdvanceFromAuto();
      if (next) {
        void this.playTrack(next);
      } else {
        this.emitStatus(false);
        this.callbacks.onEndedNoNext();
      }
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

  private setDeckGain(slot: DeckSlot, value: number): void {
    const g = Math.min(Math.max(value, 0), 1);
    if (slot.gain && this.ctx) {
      slot.gain.gain.setValueAtTime(g, this.ctx.currentTime);
    } else {
      slot.audio.volume = g * this.volume;
    }
  }

  cancelCrossfadeAndStandby(): void {
    if (this.fadeTimer !== null) {
      window.clearInterval(this.fadeTimer);
      this.fadeTimer = null;
    }
    this.isCrossfading = false;
    this.preparingTrackId = null;
    if (this.deckA && this.deckB) {
      const inactive = this.deckFor(this.otherKey());
      inactive.audio.pause();
      inactive.audio.removeAttribute("src");
      inactive.audio.load();
      inactive.trackId = null;
      inactive.ready = false;
      this.setDeckGain(inactive, 0);
      this.setDeckGain(this.activeDeck(), 1);
    }
    this.standbyKey = null;
  }

  async playTrack(track: Track, startSeconds = 0): Promise<void> {
    this.ensureDecks();
    this.cancelCrossfadeAndStandby();
    this.activeTrack = track;
    this.scrobbleSubmittedId = null;

    const url = this.callbacks.resolveUrl(track);
    if (!url || !this.deckA || !this.deckB) {
      this.emitStatus(false);
      return;
    }

    if (this.ctx && this.ctx.state === "suspended") {
      try {
        await this.ctx.resume();
      } catch {
        // Continue with native audio if suspended
      }
    }

    const active = this.activeDeck();
    active.trackId = track.id;
    active.ready = false;
    active.audio.src = url;
    if (startSeconds > 0.25) {
      active.audio.currentTime = startSeconds;
    }
    this.setDeckGain(active, 1);

    try {
      await active.audio.play();
      this.callbacks.onScrobble(track, false);
    } catch {
      // Autoplay blocked or transient network hiccup
    }
    this.syncMediaSession(track, false);
    this.emitStatus();
  }

  async resume(): Promise<void> {
    this.ensureDecks();
    if (!this.deckA) return;
    if (this.ctx && this.ctx.state === "suspended") {
      await this.ctx.resume().catch(() => {});
    }
    const active = this.activeDeck();
    if (!active.audio.src && this.activeTrack) {
      await this.playTrack(this.activeTrack);
      return;
    }
    await active.audio.play().catch(() => {});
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
      duration,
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
    const dur = Number.isFinite(active.audio.duration) && active.audio.duration > 0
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
          outgoing.audio.pause();
          outgoing.audio.removeAttribute("src");
          outgoing.audio.load();
          outgoing.trackId = null;
          outgoing.ready = false;
          this.setDeckGain(outgoing, 0);
          this.setDeckGain(incoming, 1);
          this.isCrossfading = false;
          this.emitStatus();
        }
      }, 33);
    } else {
      outgoing.audio.pause();
      outgoing.audio.removeAttribute("src");
      outgoing.audio.load();
      outgoing.trackId = null;
      outgoing.ready = false;
      this.setDeckGain(outgoing, 0);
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
      duration: Math.max(1, dur),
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
