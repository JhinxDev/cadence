import type { RadioMode, RepeatMode, Track } from "../types/cadence";

/** Where an entry came from. A radio mode change only replaces `radio` entries. */
export type QueueOrigin = "context" | "radio" | "user";
export type QueueContextKind = "album" | "playlist" | "mix" | "radio" | "list";
/** `auto` is a song ending by itself; only that honours repeat-one. */
export type AdvanceReason = "auto" | "user" | "error";

export interface QueueEntry {
  /** Stable per queue row, so the same song can be queued twice. */
  key: number;
  track: Track;
  origin: QueueOrigin;
}

export interface QueueStateSnapshot {
  /** In the order they will play. */
  tracks: Track[];
  currentIndex: number;
  radioSessionId: string | null;
  radioMode: RadioMode;
  isRadioActive: boolean;
  isShuffled: boolean;
  repeatMode: RepeatMode;
  contextTitle: string | null;
  contextKind: QueueContextKind;
  keys: number[];
  origins: QueueOrigin[];
  /** Keys in the order used when shuffle is off. */
  originalOrder: number[];
  playedKeys: number[];
}

export interface QueueLoadOptions {
  tracks: Track[];
  startAt?: number;
  currentIndex?: number;
  radioSessionId?: string | null;
  radioMode?: RadioMode;
  contextTitle?: string | null;
  contextKind?: QueueContextKind;
  isShuffled?: boolean;
  repeatMode?: RepeatMode;
  isRadioActive?: boolean;
  keys?: number[];
  origins?: QueueOrigin[];
  originalOrder?: number[];
  playedKeys?: number[];
}

export interface QueueCapture {
  entries: QueueEntry[];
  originalOrder: number[];
  currentIndex: number;
  isRadioActive: boolean;
  radioSessionId: string | null;
}

export function shuffleTracks<T>(items: readonly T[], random: () => number = Math.random): T[] {
  const out = [...items];
  for (let i = out.length - 1; i > 0; i--) {
    const j = Math.floor(random() * (i + 1));
    [out[i], out[j]] = [out[j], out[i]];
  }
  return out;
}

export class QueueEngine {
  currentIndex = 0;
  radioSessionId: string | null = null;
  radioMode: RadioMode = "balanced";
  isRadioActive = false;
  isShuffled = false;
  repeatMode: RepeatMode = "off";
  contextTitle: string | null = null;
  contextKind: QueueContextKind = "list";

  private entries: QueueEntry[] = [];
  private originalOrder: number[] = [];
  private played = new Set<number>();
  private nextKey = 1;
  private random: () => number;

  constructor(random: () => number = Math.random) {
    this.random = random;
  }

  get tracks(): Track[] {
    return this.entries.map((entry) => entry.track);
  }

  get length(): number {
    return this.entries.length;
  }

  get currentEntry(): QueueEntry | null {
    return this.entries[this.currentIndex] ?? null;
  }

  get currentTrack(): Track | null {
    return this.currentEntry?.track ?? null;
  }

  get upNextTracks(): Track[] {
    return this.entries.slice(this.currentIndex + 1).map((entry) => entry.track);
  }

  /** How many entries are left after the current one. */
  get remaining(): number {
    return Math.max(0, this.entries.length - 1 - this.currentIndex);
  }

  load(options: QueueLoadOptions): void {
    const radioActive = options.isRadioActive ?? Boolean(options.radioSessionId);
    const saved = options.keys?.length === options.tracks.length ? options.keys : null;
    this.entries = options.tracks.map((track, index) => ({
      key: saved ? saved[index] : this.nextKey++,
      track,
      origin: options.origins?.[index] ?? (radioActive ? "radio" : "context"),
    }));
    for (const entry of this.entries) this.nextKey = Math.max(this.nextKey, entry.key + 1);

    const start = options.startAt ?? options.currentIndex ?? 0;
    this.currentIndex = Math.max(0, Math.min(start, Math.max(0, this.entries.length - 1)));
    this.radioSessionId = options.radioSessionId ?? null;
    this.radioMode = options.radioMode ?? "balanced";
    this.isRadioActive = radioActive;
    if (options.isShuffled !== undefined) this.isShuffled = options.isShuffled;
    if (options.repeatMode !== undefined) this.repeatMode = options.repeatMode;
    this.contextTitle = options.contextTitle ?? null;
    this.contextKind = options.contextKind ?? (radioActive ? "radio" : "list");
    this.played = new Set(options.playedKeys ?? []);

    const keys = this.entries.map((entry) => entry.key);
    if (saved && options.originalOrder?.length === keys.length) {
      this.originalOrder = [...options.originalOrder];
    } else {
      this.originalOrder = keys;
      const current = this.currentEntry;
      if (this.isShuffled && current) {
        const others = this.entries.filter((entry) => entry.key !== current.key);
        this.entries = [current, ...shuffleTracks(others, this.random)];
        this.currentIndex = 0;
      }
    }
    this.markPlayed();
  }

  private markPlayed(): void {
    const current = this.currentEntry;
    if (current) this.played.add(current.key);
  }

  /** The song that will follow by itself. Null under repeat-one, so it is never cross-faded. */
  peekNextTrack(): Track | null {
    if (!this.entries.length || this.repeatMode === "one") return null;
    const next = this.entries[this.currentIndex + 1];
    if (next) return next.track;
    return this.repeatMode === "all" ? this.entries[0].track : null;
  }

  advance(reason: AdvanceReason = "user"): Track | null {
    if (!this.entries.length) return null;
    if (this.repeatMode === "one" && reason === "auto") return this.currentTrack;
    if (this.currentIndex + 1 < this.entries.length) {
      this.currentIndex += 1;
    } else if (this.repeatMode === "all") {
      this.currentIndex = 0;
    } else {
      return null;
    }
    this.markPlayed();
    return this.currentTrack;
  }

  previous(): Track | null {
    if (!this.entries.length) return null;
    if (this.currentIndex > 0) {
      this.currentIndex -= 1;
    } else if (this.repeatMode === "all") {
      this.currentIndex = this.entries.length - 1;
    }
    this.markPlayed();
    return this.currentTrack;
  }

  jump(index: number): Track | null {
    if (index < 0 || index >= this.entries.length) return null;
    if (this.isShuffled && index > this.currentIndex + 1) {
      // Keep the listening history in order: the chosen song comes next, skipped ones stay upcoming.
      const [chosen] = this.entries.splice(index, 1);
      this.currentIndex += 1;
      this.entries.splice(this.currentIndex, 0, chosen);
    } else {
      this.currentIndex = index;
    }
    this.markPlayed();
    return this.currentTrack;
  }

  attachRadio(sessionId: string, mode: RadioMode, upcomingTracks: Track[]): void {
    this.radioSessionId = sessionId;
    this.radioMode = mode;
    this.isRadioActive = true;
    this.appendRadioTracks(upcomingTracks);
  }

  /** Swaps the upcoming radio songs. Songs the listener queued, and the current context, stay. */
  replaceUpcoming(upcomingTracks: Track[], mode: RadioMode): void {
    this.radioMode = mode;
    if (!this.entries.length) {
      this.load({
        tracks: upcomingTracks,
        radioMode: mode,
        radioSessionId: this.radioSessionId,
        isRadioActive: this.isRadioActive,
      });
      return;
    }
    const prefix = this.entries.slice(0, this.currentIndex + 1);
    const kept = this.entries.slice(this.currentIndex + 1).filter((entry) => entry.origin !== "radio");
    this.entries = [...prefix, ...kept];
    this.syncOrder();
    this.appendRadioTracks(upcomingTracks);
  }

  /** Adds songs that are not queued yet and returns how many were new. */
  appendRadioTracks(newTracks: Track[]): QueueEntry[] {
    const seen = new Set(this.entries.map((entry) => entry.track.id));
    const added: QueueEntry[] = [];
    for (const track of newTracks) {
      if (seen.has(track.id)) continue;
      seen.add(track.id);
      added.push({ key: this.nextKey++, track, origin: "radio" });
    }
    this.originalOrder.push(...added.map((entry) => entry.key));
    this.entries.push(...(this.isShuffled ? shuffleTracks(added, this.random) : added));
    return added;
  }

  /**
   * Adds songs of the current context that arrived late, before the radio's songs, and mixes them
   * into what is still to come when shuffling. Returns how many were new.
   */
  appendContext(tracks: Track[]): QueueEntry[] {
    const seen = new Set(this.entries.flatMap((e) => [e.track.id, e.track.navidrome_id ?? e.track.id]));
    const added: QueueEntry[] = [];
    for (const track of tracks) {
      if (seen.has(track.id) || seen.has(track.navidrome_id ?? track.id)) continue;
      seen.add(track.id);
      added.push({ key: this.nextKey++, track, origin: "context" });
    }
    if (!added.length) return added;

    const radio = this.entries.findIndex((e, i) => i > this.currentIndex && e.origin === "radio");
    let end = radio < 0 ? this.entries.length : radio;
    const radioKeys = new Set(this.entries.filter((e) => e.origin === "radio").map((e) => e.key));
    const firstRadio = this.originalOrder.findIndex((key) => radioKeys.has(key));
    this.originalOrder.splice(
      firstRadio < 0 ? this.originalOrder.length : firstRadio,
      0,
      ...added.map((entry) => entry.key)
    );
    if (!this.isShuffled) {
      this.entries.splice(end, 0, ...added);
      return added;
    }
    // Songs the listener put next stay next.
    let from = this.currentIndex + 1;
    while (from < end && this.entries[from].origin === "user") from += 1;
    for (const entry of added) {
      this.entries.splice(from + Math.floor(this.random() * (end - from + 1)), 0, entry);
      end += 1;
    }
    return added;
  }

  private createUserEntries(tracks: Track[]): QueueEntry[] {
    return tracks.map((track) => ({ key: this.nextKey++, track, origin: "user" as const }));
  }

  insertNext(tracks: Track[]): void {
    if (!this.entries.length) {
      this.load({ tracks, contextKind: "list" });
      return;
    }
    const added = this.createUserEntries(tracks);
    const current = this.currentEntry as QueueEntry;
    this.entries.splice(this.currentIndex + 1, 0, ...added);
    const at = this.originalOrder.indexOf(current.key);
    this.originalOrder.splice(at + 1, 0, ...added.map((entry) => entry.key));
  }

  append(tracks: Track[]): void {
    if (!this.entries.length) {
      this.load({ tracks, contextKind: "list" });
      return;
    }
    const added = this.createUserEntries(tracks);
    this.entries.push(...added);
    this.originalOrder.push(...added.map((entry) => entry.key));
  }

  move(from: number, to: number): boolean {
    if (from === to || from < 0 || from >= this.entries.length || to < 0 || to >= this.entries.length) {
      return false;
    }
    const current = this.currentEntry;
    const [entry] = this.entries.splice(from, 1);
    this.entries.splice(to, 0, entry);
    this.currentIndex = current ? this.entries.indexOf(current) : 0;
    if (!this.isShuffled) this.originalOrder = this.entries.map((item) => item.key);
    return true;
  }

  removeAt(index: number): QueueEntry | null {
    if (index < 0 || index >= this.entries.length) return null;
    const [removed] = this.entries.splice(index, 1);
    if (index < this.currentIndex) this.currentIndex -= 1;
    this.currentIndex = Math.max(0, Math.min(this.currentIndex, this.entries.length - 1));
    this.syncOrder();
    return removed;
  }

  removeTrack(trackId: string): boolean {
    const before = this.entries.slice(0, this.currentIndex).filter((e) => e.track.id === trackId).length;
    const next = this.entries.filter((entry) => entry.track.id !== trackId);
    if (next.length === this.entries.length) return false;
    this.entries = next;
    this.currentIndex = Math.max(0, Math.min(this.currentIndex - before, this.entries.length - 1));
    this.syncOrder();
    return true;
  }

  clearUpcoming(): void {
    this.entries = this.entries.slice(0, this.currentIndex + 1);
    this.syncOrder();
  }

  /** Drops keys that no longer exist from the natural order. */
  private syncOrder(): void {
    const keys = new Set(this.entries.map((entry) => entry.key));
    this.originalOrder = this.originalOrder.filter((key) => keys.has(key));
  }

  markTrackSaved(extId: string, navidromeId: string): void {
    this.entries = this.entries.map((entry) =>
      entry.track.id === extId
        ? {
            ...entry,
            track: {
              ...entry.track,
              source: "library",
              in_library: true,
              is_preview: false,
              navidrome_id: navidromeId,
            },
          }
        : entry
    );
  }

  setStarred(trackId: string, starred: boolean): void {
    this.entries = this.entries.map((entry) =>
      entry.track.id === trackId ? { ...entry, track: { ...entry.track, is_starred: starred } } : entry
    );
  }

  toggleShuffle(): void {
    this.isShuffled = !this.isShuffled;
    const current = this.currentEntry;
    if (!current) return;
    if (this.isShuffled) {
      const history = this.entries.slice(0, this.currentIndex).filter((e) => this.played.has(e.key));
      const kept = new Set([...history.map((e) => e.key), current.key]);
      const rest = this.entries.filter((entry) => !kept.has(entry.key));
      this.entries = [...history, current, ...shuffleTracks(rest, this.random)];
      this.currentIndex = history.length;
    } else {
      const byKey = new Map(this.entries.map((entry) => [entry.key, entry]));
      this.entries = this.originalOrder
        .map((key) => byKey.get(key))
        .filter((entry): entry is QueueEntry => Boolean(entry));
      this.currentIndex = this.entries.findIndex((entry) => entry.key === current.key);
    }
  }

  cycleRepeat(): void {
    if (this.repeatMode === "off") this.repeatMode = "all";
    else if (this.repeatMode === "all") this.repeatMode = "one";
    else this.repeatMode = "off";
  }

  shouldFetchMoreRadio(threshold = 5): boolean {
    if (!this.isRadioActive || !this.entries.length) return false;
    return this.remaining <= threshold;
  }

  capture(): QueueCapture {
    return {
      entries: [...this.entries],
      originalOrder: [...this.originalOrder],
      currentIndex: this.currentIndex,
      isRadioActive: this.isRadioActive,
      radioSessionId: this.radioSessionId,
    };
  }

  /** Puts an earlier queue back while the song that is playing stays the current one. */
  /** A saved state with songs that joined the queue since. Undo takes back an edit, not those. */
  static withLateEntries(capture: QueueCapture, added: QueueEntry[]): QueueCapture {
    const known = new Set(capture.entries.map((entry) => entry.track.id));
    const late = added.filter((entry) => !known.has(entry.track.id));
    if (!late.length) return capture;
    const entries = [...capture.entries];
    const originalOrder = [...capture.originalOrder];
    const radio = late[0].origin === "radio" ? -1 : entries.findIndex((e, i) => i > capture.currentIndex && e.origin === "radio");
    const radioKeys = new Set(entries.filter((e) => e.origin === "radio").map((e) => e.key));
    const firstRadio = late[0].origin === "radio" ? -1 : originalOrder.findIndex((key) => radioKeys.has(key));
    entries.splice(radio < 0 ? entries.length : radio, 0, ...late);
    originalOrder.splice(firstRadio < 0 ? originalOrder.length : firstRadio, 0, ...late.map((entry) => entry.key));
    return { ...capture, entries, originalOrder };
  }

  restoreCapture(capture: QueueCapture): void {
    const playing = this.currentEntry;
    this.entries = [...capture.entries];
    this.originalOrder = [...capture.originalOrder];
    this.isRadioActive = capture.isRadioActive;
    this.radioSessionId = capture.radioSessionId;
    const found = playing ? this.entries.findIndex((entry) => entry.key === playing.key) : -1;
    if (found >= 0) {
      this.currentIndex = found;
    } else if (playing) {
      this.currentIndex = Math.min(capture.currentIndex, this.entries.length);
      this.entries.splice(this.currentIndex, 0, playing);
      this.originalOrder.splice(this.currentIndex, 0, playing.key);
    } else {
      this.currentIndex = capture.currentIndex;
    }
  }

  snapshot(): QueueStateSnapshot {
    return {
      tracks: this.tracks,
      currentIndex: this.currentIndex,
      radioSessionId: this.radioSessionId,
      radioMode: this.radioMode,
      isRadioActive: this.isRadioActive,
      isShuffled: this.isShuffled,
      repeatMode: this.repeatMode,
      contextTitle: this.contextTitle,
      contextKind: this.contextKind,
      keys: this.entries.map((entry) => entry.key),
      origins: this.entries.map((entry) => entry.origin),
      originalOrder: [...this.originalOrder],
      playedKeys: [...this.played],
    };
  }
}
