import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { idsOf, listening, makePlayer, makeTrack, settle, tracks } from "./helpers";

beforeEach(() => localStorage.clear());
afterEach(() => vi.useRealTimers());

describe("late radio answers", () => {
  it("do not touch a queue that was started afterwards", async () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a"), 0, { radioSessionId: "radio-1" });
    expect(t.radio.nexts).toHaveLength(1);

    t.player.playTracks(tracks("b", "c"), 0, { contextKind: "album" });
    await t.radio.answer(tracks("x", "y"));

    expect(t.queueIds()).toEqual(["b", "c"]);
    expect(t.player.state.get().queue.isRadioActive).toBe(false);
  });

  it("do not replace a context chosen while a mood radio was still loading", async () => {
    const t = makePlayer();
    void t.player.startMoodRadio("Chill");
    t.player.playTracks(tracks("b"), 0, { contextKind: "album" });
    await t.radio.answer(tracks("x", "y"));

    expect(t.queueIds()).toEqual(["b"]);
  });

  it("only the newest mode change is applied", async () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b", "c", "d", "e", "f", "g"), 0, { radioSessionId: "radio-1" });
    void t.player.setRadioMode("discover");
    void t.player.setRadioMode("familiar");
    const [older, newer] = [t.radio.nexts[0], t.radio.nexts[1]];
    expect([older.mode, newer.mode]).toEqual(["discover", "familiar"]);

    // The older answer arrives last-but-one and must be ignored.
    await t.radio.answer(tracks("old1", "old2"), "discover");
    expect(t.queueIds()).not.toContain("old1");
    await t.radio.answer(tracks("new1", "new2"), "familiar");

    expect(t.queueIds()).toEqual(["a", "new1", "new2"]);
    expect(t.player.state.get().isSwitchingRadioMode).toBe(false);
  });

  it("a mode change for the old queue is dropped after a new start", async () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b", "c", "d", "e", "f", "g"), 0, { radioSessionId: "radio-1" });
    void t.player.setRadioMode("discover");
    t.player.playTracks(tracks("z"), 0, { contextKind: "album" });
    await t.radio.answer(tracks("x"), "discover");

    expect(t.queueIds()).toEqual(["z"]);
  });
});

describe("radio refill", () => {
  it("keeps trying after a failed answer and extends on later track changes", async () => {
    vi.useFakeTimers();
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b"), 0, { radioSessionId: "radio-1" });
    await t.radio.fail();
    expect(t.player.state.get().radioError).toBe("radio down");

    await vi.advanceTimersByTimeAsync(2000);
    expect(t.radio.nexts).toHaveLength(2);
    await t.radio.fail();
    await vi.advanceTimersByTimeAsync(5000);
    await t.radio.answer(tracks("c", "d", "e", "f", "g", "h"));

    expect(t.queueIds()).toEqual(["a", "b", "c", "d", "e", "f", "g", "h"]);
    expect(t.player.state.get().radioError).toBeNull();

    t.player.next();
    expect(t.radio.nexts).toHaveLength(3);
    t.engine.end();
    await t.radio.answer(tracks("i"));
    expect(t.queueIds()).toContain("i");
  });

  it("continues by itself when the queue ran out while the server was slow", async () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a"), 0, { radioSessionId: "radio-1" });
    t.engine.end();
    expect(t.player.state.get().isWaitingForRadio).toBe(true);
    await t.radio.answer(tracks("b"));

    expect(t.currentId()).toBe("b");
    expect(t.engine.playing).toBe(true);
  });

  it("also continues when a mode change or an added song brings the next one", async () => {
    const mode = makePlayer();
    mode.player.playTracks(tracks("a"), 0, { radioSessionId: "radio-1" });
    mode.engine.end();
    void mode.player.setRadioMode("discover");
    await mode.radio.answer(tracks("late")); // The refill for the old mode
    expect(mode.queueIds()).not.toContain("late");
    await mode.radio.answer(tracks("n1", "n2"), "discover");
    expect(mode.currentId()).toBe("n1");
    expect(mode.player.state.get().isWaitingForRadio).toBe(false);

    const added = makePlayer();
    added.settings.autoplay = true;
    added.player.playTracks(tracks("a"), 0, { contextKind: "album" });
    added.engine.end();
    added.player.addToQueue(tracks("b"));
    expect(added.currentId()).toBe("b");
    expect(added.engine.playing).toBe(true);
  });

  it("asks again after a mode change failed", async () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a"), 0, { radioSessionId: "radio-1" });
    void t.player.setRadioMode("discover");
    await t.radio.answer(tracks("late")); // The refill for the old mode
    const asked = t.radio.nexts.length;
    await t.radio.fail();
    expect(t.radio.nexts.length).toBe(asked + 1);
  });
});

describe("radio mode and autoplay", () => {
  it("changing the mode while an album plays keeps the album", async () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b", "c"), 0, { contextKind: "album", contextTitle: "LP" });
    await t.player.setRadioMode("discover");

    expect(t.queueIds()).toEqual(["a", "b", "c"]);
    expect(t.radio.starts).toHaveLength(0);
    expect(t.radio.nexts).toHaveLength(0);
    expect(t.player.state.get().queue.radioMode).toBe("discover");
    expect(t.player.state.get().queue.contextTitle).toBe("LP");
  });

  it("continues with radio from the last song when autoplay is on", async () => {
    const t = makePlayer();
    t.settings.autoplay = true;
    t.player.playTracks(tracks("a", "b"), 0, { contextKind: "album" });
    expect(t.radio.starts).toHaveLength(0);
    t.engine.end();
    expect(t.radio.starts[0].seedTrack?.id).toBe("b");
    await t.radio.answer(tracks("r1", "r2"));
    t.engine.end();

    expect(t.currentId()).toBe("r1");
  });

  it("stops at the end of a playlist when autoplay is off", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a"), 0, { contextKind: "playlist" });
    t.engine.end();

    expect(t.radio.starts).toHaveLength(0);
    expect(t.player.state.get().isPlaying).toBe(false);
    expect(t.queueIds()).toEqual(["a"]);
  });
});

describe("repeat one", () => {
  it("applies to a song that ends by itself, not to Next", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b"), 0);
    t.player.cycleRepeat();
    t.player.cycleRepeat();
    expect(t.player.state.get().queue.repeatMode).toBe("one");

    t.engine.end();
    expect(t.currentId()).toBe("a");
    t.player.next();
    expect(t.currentId()).toBe("b");
  });
});

describe("a stream that fails", () => {
  it("is retried once, then stops with the queue kept", async () => {
    const t = makePlayer();
    t.problem.value = "server_error";
    t.player.playTracks(tracks("a", "b"), 0);
    t.engine.fail();
    await settle();
    expect(t.engine.log).toEqual(["play a", "play a"]);

    t.engine.fail();
    await settle();
    expect(t.currentId()).toBe("a");
    expect(t.queueIds()).toEqual(["a", "b"]);
    expect(t.player.state.get().problem?.kind).toBe("failed");
    expect(t.player.state.get().isPlaying).toBe(false);
  });

  it.each(["unauthorized", "server_error"] as const)(
    "moves on from a catalog song that keeps answering %s",
    async (problem) => {
      const t = makePlayer();
      t.problem.value = problem;
      const lost = { ...tracks("lost")[0], in_library: false, navidrome_id: null };
      t.player.playTracks([lost, ...tracks("b")], 0);
      t.engine.fail();
      await settle();
      expect(t.engine.log).toEqual(["play lost", "play lost"]);

      t.engine.fail();
      await settle();
      expect(t.currentId()).toBe("b");
      expect(t.player.state.get().problem).toBeNull();
      expect(t.host.reauthenticate).toHaveBeenCalledTimes(problem === "unauthorized" ? 1 : 0);
    }
  );

  it("signs in again on 401 and retries the same song", async () => {
    const t = makePlayer();
    t.problem.value = "unauthorized";
    t.player.playTracks(tracks("a", "b"), 0);
    t.engine.fail();
    await settle();

    expect(t.host.reauthenticate).toHaveBeenCalledTimes(1);
    expect(t.engine.log).toEqual(["play a", "play a"]);
    t.engine.fail();
    await settle();
    expect(t.host.reauthenticate).toHaveBeenCalledTimes(1);
    expect(t.player.state.get().problem?.kind).toBe("unauthorized");
    expect(t.currentId()).toBe("a");
  });

  it("skips unavailable tracks with one message and never more than four in a row", async () => {
    const t = makePlayer();
    t.problem.value = "track_unavailable";
    t.player.playTracks(tracks("a", "b", "c", "d", "e", "f", "g"), 0);
    for (let i = 0; i < 4; i++) {
      t.engine.fail();
      await settle();
    }
    expect(t.currentId()).toBe("e");
    expect(t.notices).toEqual(["This track isn't available right now."]);

    t.engine.fail();
    await settle();
    expect(t.currentId()).toBe("e");
    expect(t.engine.playing).toBe(false);
    expect(t.player.state.get().problem?.kind).toBe("failed");
    expect(listening(t.events)).toEqual([]);
  });

  it.each(["library_offline", "offline"] as const)(
    "stops on %s, keeps the queue and resumes on retry",
    async (problem) => {
      const t = makePlayer();
      t.problem.value = problem;
      t.player.playTracks(tracks("a", "b"), 0);
      t.engine.listen(30);
      t.engine.fail();
      await settle();

      expect(t.player.state.get().problem?.kind).toBe(problem);
      expect(t.queueIds()).toEqual(["a", "b"]);
      expect(t.player.state.get().isPlaying).toBe(false);

      // Play is the retry button.
      t.player.togglePlayPause();
      expect(t.engine.log.at(-1)).toBe("play a");
      expect(t.engine.position).toBe(30);
      expect(t.player.state.get().problem).toBeNull();
    }
  );

  it("stops without asking the server when there is no network", async () => {
    const diagnose = vi.fn(async () => "playable" as const);
    const t = makePlayer({ diagnose });
    t.player.playTracks(tracks("a", "b"), 0);
    t.flags.online = false;
    t.engine.fail();
    await settle();

    expect(diagnose).not.toHaveBeenCalled();
    expect(t.player.state.get().problem?.kind).toBe("offline");
    expect(t.currentId()).toBe("a");
  });

  describe("when the data stops without an error", () => {
    beforeEach(() => vi.useFakeTimers());
    afterEach(() => vi.useRealTimers());

    it("loads the song again at the same place, also a second time", async () => {
      const t = makePlayer();
      t.player.playTracks(tracks("a", "b"), 0);
      for (const position of [40, 60]) {
        t.engine.listen(position - t.engine.position);
        t.engine.stall();
        await vi.advanceTimersByTimeAsync(20_000);
        expect(t.engine.log.at(-1)).toBe("play a");
        const loads = t.engine.log.length;
        await vi.advanceTimersByTimeAsync(5_000);
        expect(t.engine.log.length).toBe(loads + 1);
        expect(t.engine.position).toBe(position);
      }
      expect(t.currentId()).toBe("a");
      expect(t.notices).toEqual([]);
    });

    it("moves on when the song dies again right after that", async () => {
      const t = makePlayer();
      t.player.playTracks(tracks("a", "b"), 0);
      t.engine.listen(40);
      t.engine.stall();
      await vi.advanceTimersByTimeAsync(25_000);
      t.engine.listen(4);
      t.engine.stall();
      await vi.advanceTimersByTimeAsync(25_000);
      expect(t.currentId()).toBe("b");
    });

    it("stops with a message when the server is gone", async () => {
      const t = makePlayer();
      t.problem.value = "offline";
      t.player.playTracks(tracks("a", "b"), 0);
      t.engine.listen(40);
      t.engine.stall();
      await vi.advanceTimersByTimeAsync(25_000);
      expect(t.player.state.get().problem?.kind).toBe("offline");
      expect(t.engine.position).toBe(40);
    });

    it("waits for a song that is slow to start", async () => {
      const t = makePlayer();
      t.player.playTracks(tracks("a", "b"), 0);
      t.engine.stall();
      await vi.advanceTimersByTimeAsync(120_000);
      expect(t.engine.log).toEqual(["play a"]);
      expect(t.player.state.get().problem).toBeNull();
    });

    it("does nothing when the sound comes back", async () => {
      const t = makePlayer();
      t.player.playTracks(tracks("a", "b"), 0);
      t.engine.listen(40);
      t.engine.stall();
      await vi.advanceTimersByTimeAsync(15_000);
      t.engine.listen(1);
      await vi.advanceTimersByTimeAsync(60_000);
      expect(t.engine.log).toEqual(["play a"]);
    });
  });

  it("falls back to the server when the downloaded file is broken", async () => {
    const t = makePlayer();
    t.flags.cached.set("a", "http://cadence-cache.localhost/a");
    t.player.playTracks(tracks("a"), 0);
    t.engine.fail("http://cadence-cache.localhost/a");
    await settle();

    expect(t.engine.callbacks.resolveUrl(makeTrack("a"))).toBe("https://srv.test/stream/a");
    expect(t.engine.log).toEqual(["play a", "play a"]);
  });
});

describe("listening events", () => {
  it("records one ending per play and whether it counted", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b", "c", "d"), 0);
    t.engine.listen(100);
    t.player.next();
    t.engine.listen(5);
    t.player.next();
    t.engine.listen(180);
    t.engine.end();
    t.player.pause();
    t.player.play();

    expect(listening(t.events)).toEqual([
      ["play_start", "a"],
      ["play_complete", "a"],
      ["play_start", "b"],
      ["skip", "b"],
      ["play_start", "c"],
      ["play_complete", "c"],
    ]);
    const events = t.events.flatMap((i) => (i.type === "event" ? [i.event] : []));
    expect(events[1].event_id).toBe(events[0].event_id.replace(/:start$/, ":end"));
    expect(new Set(events.map((e) => e.event_id)).size).toBe(events.length);
    expect(events.every((e) => e.event_id.length <= 64 && e.device === "Test PC")).toBe(true);
    expect(t.events.filter((i) => i.type === "scrobble").map((i) => i.type === "scrobble" && i.songId))
      .toEqual(["a", "c"]);
  });

  it("sends no ending for a play that broke off, but does once it plays again", async () => {
    const t = makePlayer();
    t.problem.value = "library_offline";
    t.player.playTracks(tracks("a", "b", "c"), 0);
    t.engine.listen(100);
    t.engine.fail();
    await settle();
    t.player.next();
    expect(listening(t.events)).toEqual([["play_start", "a"]]);

    t.engine.listen(10);
    t.engine.fail();
    await settle();
    t.player.retry();
    t.engine.listen(5);
    t.player.next();
    expect(listening(t.events)).toEqual([
      ["play_start", "a"],
      ["play_start", "b"],
      ["skip", "b"],
    ]);
  });

  it("does not count a seek as listening", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b"), 0);
    t.engine.listen(2);
    t.player.seek(170);
    t.engine.listen(2);
    t.player.next();

    expect(listening(t.events)).toEqual([
      ["play_start", "a"],
      ["skip", "a"],
    ]);
  });

  it("keeps one play across a restart", () => {
    const first = makePlayer();
    first.player.playTracks(tracks("a", "b"), 0, { contextTitle: "Saved" });
    first.engine.listen(100);
    first.player.pause();

    const second = makePlayer();
    second.player.restore();
    expect(second.queueIds()).toEqual(["a", "b"]);
    expect(second.player.state.get().queue.contextTitle).toBe("Saved");
    expect(second.engine.log).toEqual(["load a"]);
    expect(second.engine.playing).toBe(false);
    expect(second.engine.position).toBe(100);

    second.player.play();
    second.engine.listen(10);
    second.player.next();
    expect(listening(second.events)).toEqual([
      ["play_complete", "a"],
    ]);
  });
});

describe("deleting the current song", () => {
  it("while paused loads the next one instead of the deleted one", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b"), 0);
    t.player.pause();
    t.player.removeTrackEverywhere("a");

    expect(t.queueIds()).toEqual(["b"]);
    expect(t.engine.track?.id).toBe("b");
    expect(t.engine.playing).toBe(false);
    t.player.play();
    expect(t.engine.track?.id).toBe("b");
  });

  it("unloads the player when it was the only song", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a"), 0);
    t.player.pause();
    t.player.removeTrackEverywhere("a");

    expect(t.queueIds()).toEqual([]);
    expect(t.engine.track).toBeNull();
    expect(localStorage.getItem("test.session")).toBeNull();
  });
});

describe("choosing a row", () => {
  it("starts that row, also when the song is listed twice or an earlier one was deleted", () => {
    const t = makePlayer();
    const twice = makeTrack("dup");
    t.flags.excluded.add("gone");
    t.player.playTracks([makeTrack("gone"), twice, makeTrack("b"), twice], 3);

    expect(t.queueIds()).toEqual(["dup", "b", "dup"]);
    expect(t.player.state.get().queue.currentIndex).toBe(2);
  });
});

describe("queue editing", () => {
  it("plays next, adds, moves, removes, clears and undoes", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b", "c"), 0, { contextKind: "album" });
    t.player.playNext(tracks("n"));
    t.player.addToQueue(tracks("z"));
    expect(t.queueIds()).toEqual(["a", "n", "b", "c", "z"]);

    t.player.moveInQueue(4, 1);
    expect(t.queueIds()).toEqual(["a", "z", "n", "b", "c"]);
    t.player.removeFromQueue(2);
    expect(t.queueIds()).toEqual(["a", "z", "b", "c"]);
    t.player.undoQueueEdit();
    expect(t.queueIds()).toEqual(["a", "z", "n", "b", "c"]);

    t.player.clearUpcoming();
    expect(t.queueIds()).toEqual(["a"]);
    t.player.undoQueueEdit();
    expect(t.queueIds()).toEqual(["a", "z", "n", "b", "c"]);
    expect(t.currentId()).toBe("a");
    expect(t.engine.log).toEqual(["play a"]);
  });

  it("keeps songs the listener queued when the radio mode changes", async () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b", "c", "d", "e", "f", "g"), 0, { radioSessionId: "radio-1" });
    t.player.playNext(tracks("mine"));
    void t.player.setRadioMode("discover");
    await t.radio.answer(tracks("x", "y"), "discover");

    expect(t.queueIds()).toEqual(["a", "mine", "x", "y"]);
  });

  it("stays cleared instead of refilling", () => {
    const t = makePlayer();
    t.settings.autoplay = true;
    t.player.playTracks(tracks("a", "b"), 0, { radioSessionId: "radio-1" });
    const asked = t.radio.nexts.length;
    t.player.clearUpcoming();
    t.engine.end();

    expect(t.queueIds()).toEqual(["a"]);
    expect(t.radio.nexts.length).toBe(asked);
    expect(t.radio.starts).toHaveLength(0);
  });
});

describe("sleep timer", () => {
  it("fades over the last seconds and pauses", () => {
    vi.useFakeTimers();
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b"), 0);
    t.player.setSleepTimer({ minutes: 1 });
    t.clock.now += 55_000;
    vi.advanceTimersByTime(250);
    expect(t.engine.sleepLevel).toBeCloseTo(0.5, 1);
    expect(t.engine.playing).toBe(true);

    t.clock.now += 5_000;
    vi.advanceTimersByTime(250);
    expect(t.engine.playing).toBe(false);
    expect(t.engine.sleepLevel).toBe(1);
    expect(t.player.state.get().sleepTimer).toBeNull();
  });

  it("stops at the end of the song with the next one ready", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b"), 0);
    t.player.setSleepTimer({ endOfSong: true });
    expect(t.engine.callbacks.peekNextTrack()).toBeNull();
    t.engine.listen(175);
    expect(t.engine.sleepLevel).toBeLessThan(1);
    t.engine.seek(30);
    t.engine.listen(1);
    expect(t.engine.sleepLevel).toBe(1);
    t.engine.listen(145);
    expect(t.engine.sleepLevel).toBeLessThan(1);
    t.engine.end();

    expect(t.currentId()).toBe("b");
    expect(t.engine.playing).toBe(false);
    expect(t.engine.sleepLevel).toBe(1);
    expect(t.player.state.get().sleepTimer).toBeNull();
  });
});

describe("carrying on from another device", () => {
  it("starts the other queue at its position", () => {
    const t = makePlayer();
    t.player.continueFrom({
      device_id: "phone",
      device_name: "Phone",
      queue: tracks("a", "b"),
      index: 1,
      position_sec: 42,
      is_playing: false,
      context_label: "Road trip",
      radio_session_id: null,
      updated_at: 1,
    });

    expect(idsOf(t.player.state.get().queue.tracks)).toEqual(["a", "b"]);
    expect(t.currentId()).toBe("b");
    expect(t.engine.position).toBe(42);
    expect(t.player.state.get().queue.contextTitle).toBe("Road trip");
  });
});

describe("catalog songs ahead", () => {
  const catalog = (id: string) => makeTrack(`ext:${id}`, { in_library: false, source: "discovery" });

  it("asks the server to prepare the next three, once each, after the queue sits still", () => {
    vi.useFakeTimers();
    const t = makePlayer();
    const list = [makeTrack("a"), catalog("1"), makeTrack("b"), catalog("2"), catalog("3"), catalog("4")];
    t.player.playTracks(list, 0);
    expect(t.host.prefetch).not.toHaveBeenCalled();
    vi.advanceTimersByTime(1000);
    expect(vi.mocked(t.host.prefetch).mock.calls).toEqual([[["ext:1", "ext:2", "ext:3"]]]);

    // Skipping fast asks only for what was not asked for yet.
    t.player.next();
    t.player.next();
    t.player.next();
    vi.advanceTimersByTime(1000);
    expect(vi.mocked(t.host.prefetch).mock.calls).toEqual([[["ext:1", "ext:2", "ext:3"]], [["ext:4"]]]);
  });
});

describe("catalog songs that could not be asked for", () => {
  it("are asked for again with the next change", async () => {
    vi.useFakeTimers();
    const t = makePlayer();
    vi.mocked(t.host.prefetch).mockResolvedValueOnce(false);
    const catalog = (id: string) => makeTrack(`ext:${id}`, { in_library: false, source: "discovery" });
    t.player.playTracks([makeTrack("a"), catalog("1"), catalog("2")], 0);
    await vi.advanceTimersByTimeAsync(1000);
    t.player.addToQueue(tracks("mine"));
    await vi.advanceTimersByTimeAsync(1000);
    t.player.addToQueue(tracks("more"));
    await vi.advanceTimersByTimeAsync(1000);

    expect(vi.mocked(t.host.prefetch).mock.calls).toEqual([[["ext:1", "ext:2"]], [["ext:1", "ext:2"]]]);
  });
});

describe("saving the queue", () => {
  it("saves the queue later when the storage was full", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b"), 0);
    const save = Storage.prototype.setItem;
    const full = vi.spyOn(Storage.prototype, "setItem").mockImplementation(function (this: Storage, key, value) {
      if (key === "test.session") throw new DOMException("full", "QuotaExceededError");
      save.call(this, key, value);
    });
    t.player.addToQueue(tracks("c"));
    full.mockRestore();

    t.engine.listen(30);

    const saved = JSON.parse(localStorage.getItem("test.session") as string);
    expect(idsOf(saved.tracks)).toEqual(["a", "b", "c"]);
  });

  it("writes the position every few seconds and the queue only when it changes", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b"), 0);
    const writes = vi.spyOn(Storage.prototype, "setItem");

    t.engine.listen(30);

    const keys = writes.mock.calls.map(([key]) => key);
    expect(keys.filter((key) => key === "test.session")).toEqual([]);
    expect(keys.filter((key) => key === "test.session.position").length).toBeGreaterThan(3);
    t.player.addToQueue(tracks("c"));
    expect(writes.mock.calls.map(([key]) => key)).toContain("test.session");
    writes.mockRestore();
  });

  it("opens a queue saved by the version before, which held the position itself", () => {
    localStorage.setItem(
      "test.session",
      JSON.stringify({ tracks: tracks("a", "b"), currentIndex: 1, currentTime: 42 })
    );
    const t = makePlayer();
    t.player.restore();

    expect(t.currentId()).toBe("b");
    expect(t.engine.position).toBe(42);
  });
});

describe("songs that arrive late", () => {
  it("join the queue they belong to, before the radio and without repeats", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b"), 0, { contextKind: "list" });
    const context = t.player.context;

    expect(t.player.extendContext(context, tracks("b", "c", "d"))).toBe(true);
    expect(t.queueIds()).toEqual(["a", "b", "c", "d"]);

    t.player.playTracks(tracks("z"), 0);
    expect(t.player.extendContext(context, tracks("e"))).toBe(false);
    expect(t.queueIds()).toEqual(["z"]);
  });

  it("stay when an edit from before is undone", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b"), 0, { contextKind: "list" });
    t.player.addToQueue(tracks("mine"));
    t.player.extendContext(t.player.context, tracks("c", "d"));
    expect(t.queueIds()).toEqual(["a", "b", "mine", "c", "d"]);

    t.player.undoQueueEdit();

    expect(t.queueIds()).toEqual(["a", "b", "c", "d"]);
  });

  it("leave the songs that were put next in their place when shuffling", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b", "c"), 0, { shuffle: true });
    t.player.playNext(tracks("x", "y"));

    t.player.extendContext(t.player.context, tracks("d", "e", "f", "g", "h"));

    expect(t.queueIds().slice(1, 3)).toEqual(["x", "y"]);
  });

  it("are mixed into what is still to come when shuffling", () => {
    const t = makePlayer();
    t.player.playTracks(tracks("a", "b", "c"), 0, { shuffle: true });
    const first = t.currentId();

    t.player.extendContext(t.player.context, tracks("d", "e", "f"));

    expect(t.currentId()).toBe(first);
    expect([...t.queueIds()].sort()).toEqual(["a", "b", "c", "d", "e", "f"]);
    expect(t.queueIds()[0]).toBe(first);
  });
});
