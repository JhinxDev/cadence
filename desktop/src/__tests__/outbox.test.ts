import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { CadenceHttpError, SubsonicError } from "../api/errors";
import { ListeningOutbox, type OutboxItem, type OutboxTransport } from "../playback/listeningOutbox";
import type { ListeningEvent } from "../types/cadence";
import { makeTrack, settle } from "./helpers";

function event(id: string): OutboxItem {
  return {
    type: "event",
    event: {
      track: makeTrack("t", { duration_sec: 201.6 }),
      event_type: "play_complete",
      listened_sec: 150.4,
      duration_sec: 201.6,
      local_hour: 9,
      mood: "All",
      event_id: id,
      occurred_at: 1_800_000_000,
      device: "PC",
    },
  };
}

function server(batch = true) {
  const sent: ListeningEvent[][] = [];
  const singles: object[] = [];
  const scrobbles: Array<[string, number]> = [];
  const failure: { value: unknown } = { value: null };
  const check = () => {
    if (failure.value) throw failure.value;
  };
  const transport: OutboxTransport = {
    batch,
    sendBatch: async (events) => {
      check();
      if (events.some((e) => e.event_id === "bad")) throw new CadenceHttpError(422, "bad event");
      sent.push(events);
    },
    sendEvent: async (value) => {
      check();
      singles.push(value);
    },
    sendScrobble: async (songId, time) => {
      check();
      scrobbles.push([songId, time]);
    },
  };
  return { transport, sent, singles, scrobbles, failure };
}

beforeEach(() => localStorage.clear());
afterEach(() => vi.useRealTimers());

describe("listening outbox", () => {
  it("sends a batch with whole seconds and keeps each event id", async () => {
    const s = server();
    let online = false;
    const outbox = new ListeningOutbox(() => (online ? s.transport : null));
    outbox.open("box");
    outbox.add(event("one"));
    outbox.add(event("two"));
    await settle();
    online = true;
    await outbox.flush();

    expect(s.sent).toHaveLength(1);
    expect(s.sent[0].map((e) => e.event_id)).toEqual(["one", "two"]);
    expect(s.sent[0][0]).toMatchObject({ listened_sec: 150, duration_sec: 202 });
    expect(s.sent[0][0].track.duration_sec).toBe(202);
    expect(outbox.size).toBe(0);
  });

  it("sends one at a time, without the new fields, to an older server", async () => {
    const s = server(false);
    const outbox = new ListeningOutbox(() => s.transport);
    outbox.open("box");
    outbox.add(event("one"));
    await outbox.flush();

    expect(s.singles).toHaveLength(1);
    expect(s.singles[0]).not.toHaveProperty("event_id");
    expect(s.singles[0]).toMatchObject({ duration_sec: 202 });
  });

  it("survives a restart and retries with backoff", async () => {
    vi.useFakeTimers();
    const s = server();
    s.failure.value = new TypeError("offline");
    const first = new ListeningOutbox(() => s.transport);
    first.open("box");
    first.add(event("one"));
    first.add({ type: "scrobble", id: "s1", songId: "song", time: 123 });
    await settle();
    first.close();

    const second = new ListeningOutbox(() => s.transport);
    second.open("box");
    expect(second.size).toBe(2);
    await second.flush();
    s.failure.value = null;
    await vi.advanceTimersByTimeAsync(4000);
    expect(s.sent).toHaveLength(0);
    await vi.advanceTimersByTimeAsync(1100);

    expect(s.sent[0][0].event_id).toBe("one");
    expect(s.scrobbles).toEqual([["song", 123]]);
    expect(second.size).toBe(0);
    expect(localStorage.getItem("box")).toBeNull();
  });

  it("drops only the event the server rejects for good", async () => {
    const s = server();
    let online = false;
    const outbox = new ListeningOutbox(() => (online ? s.transport : null));
    outbox.open("box");
    outbox.add(event("one"));
    outbox.add(event("bad"));
    outbox.add(event("two"));
    online = true;
    await outbox.flush();

    expect(s.sent.flat().map((e) => e.event_id)).toEqual(["one", "two"]);
    expect(outbox.size).toBe(0);
  });

  it("does not let a failing scrobble hold back events", async () => {
    vi.useFakeTimers();
    const s = server();
    s.transport.sendScrobble = async () => {
      throw new SubsonicError("busy", null, 503);
    };
    const outbox = new ListeningOutbox(() => s.transport);
    outbox.open("box");
    outbox.add({ type: "scrobble", id: "s1", songId: "song", time: 1 });
    outbox.add(event("one"));
    await outbox.flush();
    await vi.advanceTimersByTimeAsync(10_000);

    expect(s.sent.flat().map((e) => e.event_id)).toEqual(["one"]);
    expect(outbox.size).toBe(1);
    outbox.close();
  });

  it("keeps each account's events apart", () => {
    const outbox = new ListeningOutbox(() => null);
    outbox.open("box.a");
    outbox.add(event("mine"));
    outbox.open("box.b");
    expect(outbox.size).toBe(0);
    outbox.open("box.a");
    expect(outbox.size).toBe(1);
  });
});
