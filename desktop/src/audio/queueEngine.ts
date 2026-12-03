import type { RadioMode, RepeatMode, Track } from "../types/cadence";

export interface QueueStateSnapshot {
  tracks: Track[];
  currentIndex: number;
  radioSessionId: string | null;
  radioMode: RadioMode;
  isRadioActive: boolean;
  isShuffled: boolean;
  repeatMode: RepeatMode;
  contextTitle: string | null;
}

export function shuffleTracks<T>(items: readonly T[]): T[] {
  const out = [...items];
  for (let i = out.length - 1; i > 0; i--) {
    const j = Math.floor(Math.random() * (i + 1));
    [out[i], out[j]] = [out[j], out[i]];
  }
  return out;
}

export class QueueEngine {
  tracks: Track[] = [];
  currentIndex = 0;
  radioSessionId: string | null = null;
  radioMode: RadioMode = "balanced";
  isRadioActive = false;
  isShuffled = false;
  repeatMode: RepeatMode = "off";
  contextTitle: string | null = null;

  get currentTrack(): Track | null {
    if (!this.tracks.length || this.currentIndex < 0 || this.currentIndex >= this.tracks.length) {
      return null;
    }
    return this.tracks[this.currentIndex];
  }

  get upNextTracks(): Track[] {
    if (this.currentIndex + 1 >= this.tracks.length) return [];
    return this.tracks.slice(this.currentIndex + 1);
  }

  load(options: {
    tracks: Track[];
    startAt?: number;
    currentIndex?: number;
    radioSessionId?: string | null;
    radioMode?: RadioMode;
    contextTitle?: string | null;
    isShuffled?: boolean;
    repeatMode?: RepeatMode;
    isRadioActive?: boolean;
  }): void {
    this.tracks = [...options.tracks];
    const start = options.startAt ?? options.currentIndex ?? 0;
    this.currentIndex = Math.max(0, Math.min(start, Math.max(0, this.tracks.length - 1)));
    this.radioSessionId = options.radioSessionId ?? null;
    this.radioMode = options.radioMode ?? "balanced";
    this.isRadioActive = options.isRadioActive ?? Boolean(options.radioSessionId);
    if (options.isShuffled !== undefined) this.isShuffled = options.isShuffled;
    if (options.repeatMode !== undefined) this.repeatMode = options.repeatMode;
    this.contextTitle = options.contextTitle ?? null;
  }

  peekNextTrack(): Track | null {
    if (!this.tracks.length || this.isShuffled || this.repeatMode === "one") {
      return null;
    }
    const nextIdx = this.currentIndex + 1;
    if (nextIdx < this.tracks.length) {
      return this.tracks[nextIdx];
    }
    if (this.repeatMode === "all") {
      return this.tracks[0];
    }
    return null;
  }

  advance(): Track | null {
    if (!this.tracks.length) return null;
    if (this.repeatMode === "one") {
      return this.currentTrack;
    }
    if (this.isShuffled && this.tracks.length > 1) {
      const candidates = this.tracks.map((_, idx) => idx).filter((i) => i !== this.currentIndex);
      const picked = candidates[Math.floor(Math.random() * candidates.length)];
      this.currentIndex = picked;
      return this.currentTrack;
    }
    if (this.currentIndex + 1 < this.tracks.length) {
      this.currentIndex += 1;
      return this.currentTrack;
    }
    if (this.repeatMode === "all") {
      this.currentIndex = 0;
      return this.currentTrack;
    }
    return null;
  }

  previous(): Track | null {
    if (!this.tracks.length) return null;
    if (this.currentIndex > 0) {
      this.currentIndex -= 1;
    } else if (this.repeatMode === "all") {
      this.currentIndex = this.tracks.length - 1;
    }
    return this.currentTrack;
  }

  jump(index: number): Track | null {
    if (index < 0 || index >= this.tracks.length) return null;
    this.currentIndex = index;
    return this.currentTrack;
  }

  attachRadio(sessionId: string, mode: RadioMode, upcomingTracks: Track[]): void {
    this.radioSessionId = sessionId;
    this.radioMode = mode;
    this.isRadioActive = true;
    this.appendRadioTracks(upcomingTracks);
  }

  replaceUpcoming(upcomingTracks: Track[], mode: RadioMode): void {
    this.radioMode = mode;
    if (!this.tracks.length) {
      this.tracks = [...upcomingTracks];
      this.currentIndex = 0;
      return;
    }
    const prefix = this.tracks.slice(0, this.currentIndex + 1);
    const seen = new Set(prefix.map((t) => t.id));
    const filtered = upcomingTracks.filter((t) => {
      if (seen.has(t.id)) return false;
      seen.add(t.id);
      return true;
    });
    this.tracks = [...prefix, ...filtered];
  }

  appendRadioTracks(newTracks: Track[]): void {
    const existing = new Set(this.tracks.map((t) => t.id));
    for (const track of newTracks) {
      if (!existing.has(track.id)) {
        existing.add(track.id);
        this.tracks.push(track);
      }
    }
  }

  removeTrack(trackId: string): boolean {
    const removedIndices: number[] = [];
    const nextTracks: Track[] = [];
    this.tracks.forEach((t, idx) => {
      if (t.id === trackId) {
        removedIndices.push(idx);
      } else {
        nextTracks.push(t);
      }
    });
    if (!removedIndices.length) return false;
    const beforeCurrent = removedIndices.filter((i) => i < this.currentIndex).length;
    this.tracks = nextTracks;
    if (!this.tracks.length) {
      this.currentIndex = 0;
    } else {
      this.currentIndex = Math.max(0, Math.min(this.currentIndex - beforeCurrent, this.tracks.length - 1));
    }
    return true;
  }

  markTrackSaved(extId: string, navidromeId: string): void {
    this.tracks = this.tracks.map((t) =>
      t.id === extId
        ? { ...t, source: "library", in_library: true, is_preview: false, navidrome_id: navidromeId }
        : t
    );
  }

  setStarred(trackId: string, starred: boolean): void {
    this.tracks = this.tracks.map((t) => (t.id === trackId ? { ...t, is_starred: starred } : t));
  }

  toggleShuffle(): void {
    this.isShuffled = !this.isShuffled;
  }

  cycleRepeat(): void {
    if (this.repeatMode === "off") this.repeatMode = "all";
    else if (this.repeatMode === "all") this.repeatMode = "one";
    else this.repeatMode = "off";
  }

  shouldFetchMoreRadio(threshold = 5): boolean {
    if (!this.isRadioActive || !this.tracks.length) return false;
    return this.tracks.length - 1 - this.currentIndex <= threshold;
  }

  snapshot(): QueueStateSnapshot {
    return {
      tracks: [...this.tracks],
      currentIndex: this.currentIndex,
      radioSessionId: this.radioSessionId,
      radioMode: this.radioMode,
      isRadioActive: this.isRadioActive,
      isShuffled: this.isShuffled,
      repeatMode: this.repeatMode,
      contextTitle: this.contextTitle,
    };
  }
}
