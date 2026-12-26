import { STORAGE_KEYS } from "../lib/storage";
import { createStore } from "../lib/store";
import type { RemotePlaybackState, Track } from "../types/cadence";
import { createId } from "./playTracker";

export interface PlaybackReport {
  queue: Track[];
  index: number;
  positionSec: number;
  isPlaying: boolean;
  contextLabel: string | null;
  radioSessionId: string | null;
}

export interface PlaybackStateTransport {
  get(): Promise<RemotePlaybackState | null>;
  put(state: RemotePlaybackState): Promise<void>;
}

const MAX_QUEUE = 200;
const OFFER_MAX_AGE_SEC = 12 * 60 * 60;

/** Stable per install. */
export function getDeviceId(): string {
  try {
    const saved = localStorage.getItem(STORAGE_KEYS.device);
    if (saved) return saved;
    const id = createId().slice(0, 80);
    localStorage.setItem(STORAGE_KEYS.device, id);
    return id;
  } catch {
    return createId().slice(0, 80);
  }
}

/** At most 200 tracks around the current one, with the index moved to match. */
export function buildPlaybackState(
  report: PlaybackReport,
  device: { id: string; name: string },
  nowMs: number
): RemotePlaybackState {
  const start = Math.max(0, Math.min(report.index - 20, report.queue.length - MAX_QUEUE));
  const queue = report.queue.slice(start, start + MAX_QUEUE).map((track) => ({
    ...track,
    duration_sec: Math.round(track.duration_sec),
  }));
  return {
    device_id: device.id,
    device_name: (device.name.trim() || "Windows PC").slice(0, 60),
    queue,
    index: Math.max(0, report.index - start),
    position_sec: Math.max(0, report.positionSec),
    is_playing: report.isPlaying,
    context_label: report.contextLabel?.slice(0, 120) ?? null,
    radio_session_id: report.radioSessionId?.slice(0, 64) ?? null,
    updated_at: Math.floor(nowMs / 1000),
  };
}

export function isOfferable(state: RemotePlaybackState, deviceId: string, nowMs: number): boolean {
  return (
    state.device_id !== deviceId &&
    state.queue.length > 0 &&
    nowMs / 1000 - state.updated_at < OFFER_MAX_AGE_SEC
  );
}

/** "Carry on from another device": reports what plays here and offers what played elsewhere. */
export class PlaybackStateSync {
  readonly offer = createStore<{ remote: RemotePlaybackState | null }>({ remote: null });
  private sending = false;
  private next: RemotePlaybackState | null = null;
  private dismissedAt = 0;
  private generation = 0;

  constructor(
    private readonly options: {
      /** Null unless the server has `playback_state`. */
      transport: () => PlaybackStateTransport | null;
      deviceId: string;
      deviceName: () => string;
      now?: () => number;
    }
  ) {}

  private now(): number {
    return (this.options.now ?? Date.now)();
  }

  report(report: PlaybackReport): void {
    if (!this.options.transport() || !report.queue.length) return;
    this.next = buildPlaybackState(
      report,
      { id: this.options.deviceId, name: this.options.deviceName() },
      this.now()
    );
    void this.pump();
  }

  /** One request at a time; only the newest report waits. */
  private async pump(): Promise<void> {
    if (this.sending) return;
    this.sending = true;
    try {
      while (this.next) {
        const state = this.next;
        this.next = null;
        const transport = this.options.transport();
        if (!transport) break;
        try {
          await transport.put(state);
        } catch {
          // The next report replaces this one
        }
      }
    } finally {
      this.sending = false;
    }
  }

  async refresh(): Promise<void> {
    const transport = this.options.transport();
    if (!transport) {
      this.offer.set({ remote: null });
      return;
    }
    const generation = this.generation;
    try {
      const state = await transport.get();
      if (generation !== this.generation) return;
      const usable =
        state &&
        isOfferable(state, this.options.deviceId, this.now()) &&
        state.updated_at > this.dismissedAt;
      this.offer.set({ remote: usable ? state : null });
    } catch {
      // Keep the last offer
    }
  }

  dismiss(): void {
    this.dismissedAt = this.offer.get().remote?.updated_at ?? this.dismissedAt;
    this.offer.set({ remote: null });
  }

  reset(): void {
    this.generation += 1;
    this.next = null;
    this.dismissedAt = 0;
    this.offer.set({ remote: null });
  }
}
