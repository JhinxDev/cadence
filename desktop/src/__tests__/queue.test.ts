import { describe, expect, it } from "vitest";
import { QueueEngine } from "../audio/queueEngine";
import { idsOf, tracks } from "./helpers";

/** A repeatable stand-in for Math.random. */
function seeded(seed = 7): () => number {
  let state = seed;
  return () => {
    state = (state * 16807) % 2147483647;
    return state / 2147483647;
  };
}

const ALL = ["a", "b", "c", "d", "e", "f", "g", "h"];

function engine(): QueueEngine {
  const queue = new QueueEngine(seeded());
  queue.load({ tracks: tracks(...ALL), contextKind: "album" });
  return queue;
}

describe("shuffle", () => {
  it("is a real order: every song once, shown exactly as it will play", () => {
    const queue = engine();
    queue.toggleShuffle();
    const order = idsOf(queue.tracks);
    expect(order).not.toEqual(ALL);
    expect([...order].sort()).toEqual(ALL);
    expect(order[0]).toBe("a");

    const played = [queue.currentTrack!.id];
    for (;;) {
      const promised = queue.upNextTracks[0]?.id;
      expect(queue.peekNextTrack()?.id).toBe(promised);
      if (!queue.advance("auto")) break;
      expect(queue.currentTrack!.id).toBe(promised);
      played.push(queue.currentTrack!.id);
    }
    expect(played).toEqual(order);
  });

  it("goes back through what was heard", () => {
    const queue = engine();
    queue.toggleShuffle();
    const first = queue.currentTrack!.id;
    const second = queue.advance()!.id;
    queue.advance();

    expect(queue.previous()!.id).toBe(second);
    expect(queue.previous()!.id).toBe(first);
  });

  it("returns to the original order when turned off, without changing the song", () => {
    const queue = engine();
    queue.toggleShuffle();
    queue.advance();
    queue.advance();
    const current = queue.currentTrack!.id;
    queue.toggleShuffle();

    expect(idsOf(queue.tracks)).toEqual(ALL);
    expect(queue.currentTrack!.id).toBe(current);
  });

  it("keeps songs added while shuffled and restores them too", () => {
    const queue = engine();
    queue.toggleShuffle();
    queue.insertNext(tracks("n"));
    expect(queue.upNextTracks[0].id).toBe("n");
    queue.append(tracks("z"));
    queue.toggleShuffle();

    expect(idsOf(queue.tracks)).toEqual(["a", "n", "b", "c", "d", "e", "f", "g", "h", "z"]);
  });
});

describe("repeat", () => {
  it("one repeats only an ending song, and is never cross-faded", () => {
    const queue = engine();
    queue.repeatMode = "one";
    expect(queue.peekNextTrack()).toBeNull();
    expect(queue.advance("auto")!.id).toBe("a");
    expect(queue.advance("user")!.id).toBe("b");
    expect(queue.advance("error")!.id).toBe("c");
  });
});
