import { isPermanentFailure } from "../api/errors";
import { readJson, removeKey, writeJson } from "../lib/storage";
import type { ListeningEvent } from "../types/cadence";

export type OutboxItem =
  | { type: "event"; event: ListeningEvent }
  | { type: "scrobble"; id: string; songId: string; time: number };

export type LegacyListeningEvent = Omit<ListeningEvent, "event_id" | "occurred_at" | "device">;

export interface OutboxTransport {
  /** The server has `events_batch`. */
  batch: boolean;
  sendBatch(events: ListeningEvent[]): Promise<void>;
  sendEvent(event: ListeningEvent | LegacyListeningEvent): Promise<void>;
  sendScrobble(songId: string, time: number): Promise<void>;
}

const CAPACITY = 2000;
const BATCH_SIZE = 200;

/** Older servers reject fractional seconds, so every event goes out in whole seconds. */
export function wholeSeconds(event: ListeningEvent): ListeningEvent {
  return {
    ...event,
    listened_sec: Math.round(Math.max(0, event.listened_sec)),
    duration_sec: Math.round(Math.max(0, event.duration_sec)),
    track: { ...event.track, duration_sec: Math.round(Math.max(0, event.track.duration_sec)) },
  };
}

function withoutIdentity(event: ListeningEvent): LegacyListeningEvent {
  const { event_id: _id, occurred_at: _at, device: _device, ...rest } = event;
  return rest;
}

/**
 * Listening events and scrobbles, saved until the server takes them. One per account; resending is
 * harmless because every event keeps its `event_id`.
 */
export class ListeningOutbox {
  private items: OutboxItem[] = [];
  private storageKey: string | null = null;
  private flushing: Promise<void> | null = null;
  private failures = 0;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private generation = 0;
  /** Set when something arrived while a drain was running, so it goes round once more. */
  private again = false;

  constructor(private readonly transport: () => OutboxTransport | null) {}

  get size(): number {
    return this.items.length;
  }

  get pending(): readonly OutboxItem[] {
    return this.items;
  }

  open(storageKey: string | null): void {
    if (storageKey === this.storageKey) return;
    this.close();
    this.storageKey = storageKey;
    this.items = storageKey ? readJson<OutboxItem[]>(storageKey, []) : [];
  }

  /** Forgets what is in memory; the saved copy stays for the next sign-in. */
  close(): void {
    this.generation += 1;
    this.clearTimer();
    this.failures = 0;
    this.flushing = null;
    this.items = [];
    this.storageKey = null;
  }

  add(item: OutboxItem): void {
    if (!this.storageKey) return;
    this.items.push(item);
    this.again = true;
    if (this.items.length > CAPACITY) this.items.splice(0, this.items.length - CAPACITY);
    this.save();
    // While backing off, the timer decides when to try again.
    if (!this.timer) void this.flush();
  }

  flush(): Promise<void> {
    if (this.flushing) {
      this.again = true;
      return this.flushing;
    }
    this.clearTimer();
    const generation = this.generation;
    const task = this.drain(generation).finally(() => {
      if (this.flushing === task) this.flushing = null;
    });
    this.flushing = task;
    return task;
  }

  private async drain(generation: number): Promise<void> {
    // Events and scrobbles go separately, so one failing route does not hold back the other.
    let results: Array<"done" | "retry">;
    do {
      this.again = false;
      results = [await this.drainLane("event", generation), await this.drainLane("scrobble", generation)];
    } while (this.again && !results.includes("retry") && generation === this.generation);
    if (generation !== this.generation) return;
    if (results.includes("retry")) {
      this.failures += 1;
      const delay = Math.min(5000 * 2 ** (this.failures - 1), 3_600_000);
      this.clearTimer();
      this.timer = setTimeout(() => {
        this.timer = null;
        void this.flush();
      }, delay);
    } else {
      this.failures = 0;
    }
  }

  private async drainLane(type: OutboxItem["type"], generation: number): Promise<"done" | "retry"> {
    for (;;) {
      if (generation !== this.generation) return "done";
      const transport = this.transport();
      if (!transport) return "done";
      const lane = this.items.filter((item) => item.type === type);
      if (!lane.length) return "done";
      const group = type === "event" && transport.batch ? lane.slice(0, BATCH_SIZE) : [lane[0]];
      try {
        await this.send(transport, group);
        this.drop(group, generation);
      } catch (err) {
        if (!isPermanentFailure(err)) return "retry";
        if (group.length === 1) {
          this.drop(group, generation);
          continue;
        }
        // One bad event must not cost the whole batch: send them singly and drop the rejects.
        for (const item of group) {
          try {
            await this.send(transport, [item]);
          } catch (single) {
            if (!isPermanentFailure(single)) return "retry";
          }
          this.drop([item], generation);
        }
      }
    }
  }

  private async send(transport: OutboxTransport, group: OutboxItem[]): Promise<void> {
    const first = group[0];
    if (first.type === "scrobble") {
      await transport.sendScrobble(first.songId, first.time);
      return;
    }
    const events = group.map((item) =>
      wholeSeconds((item as Extract<OutboxItem, { type: "event" }>).event)
    );
    if (transport.batch) await transport.sendBatch(events);
    else await transport.sendEvent(withoutIdentity(events[0]));
  }

  private drop(sent: OutboxItem[], generation: number): void {
    if (generation !== this.generation) return;
    const gone = new Set(sent);
    this.items = this.items.filter((item) => !gone.has(item));
    this.save();
  }

  private save(): void {
    if (!this.storageKey) return;
    if (this.items.length) writeJson(this.storageKey, this.items);
    else removeKey(this.storageKey);
  }

  private clearTimer(): void {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
  }
}
