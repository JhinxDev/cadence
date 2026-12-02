import { describe, expect, it } from "vitest";
import { md5 } from "../api/md5";
import { crossfadeGains } from "../audio/crossfadeEngine";
import { QueueEngine } from "../audio/queueEngine";
import type { Track } from "../types/cadence";
import { buildMiniPlayerState, clampMiniVolume } from "../types/miniPlayer";

function makeTrack(id: string, inLibrary = true): Track {
  return {
    id,
    title: `Track ${id}`,
    artist: "Artist",
    album: "Album",
    duration_sec: 180,
    source: inLibrary ? "library" : "discovery",
    in_library: inLibrary,
    is_preview: false,
    is_starred: false,
  };
}

describe("md5 RFC 1321", () => {
  it("matches official RFC 1321 vectors for Subsonic token hashing", () => {
    expect(md5("")).toBe("d41d8cd98f00b204e9800998ecf8427e");
    expect(md5("abc")).toBe("900150983cd24fb0d6963f7d28e17f72");
    expect(md5("message digest")).toBe("f96b697d7cb7938d525a2f31aaf161d0");
  });
});

describe("crossfadeGains equal-power curve", () => {
  it("preserves unit power across progress and clamps boundaries", () => {
    const start = crossfadeGains(0);
    expect(start.outgoing).toBeCloseTo(1, 4);
    expect(start.incoming).toBeCloseTo(0, 4);

    const mid = crossfadeGains(0.5);
    expect(mid.outgoing ** 2 + mid.incoming ** 2).toBeCloseTo(1, 4);

    const end = crossfadeGains(1);
    expect(end.outgoing).toBeCloseTo(0, 4);
    expect(end.incoming).toBeCloseTo(1, 4);

    expect(crossfadeGains(-1).outgoing).toBeCloseTo(1, 4);
    expect(crossfadeGains(2).incoming).toBeCloseTo(1, 4);
  });
});

describe("QueueEngine", () => {
  it("advances, peeks next, wraps on repeat-all, and removes tracks safely", () => {
    const engine = new QueueEngine();
    engine.load({
      tracks: [makeTrack("1"), makeTrack("2"), makeTrack("3", false)],
      startAt: 2,
      radioSessionId: "rad-1",
      radioMode: "discover",
    });

    expect(engine.currentTrack?.id).toBe("3");
    expect(engine.peekNextTrack()).toBeNull();

    engine.repeatMode = "all";
    expect(engine.peekNextTrack()?.id).toBe("1");

    // Removing before currentIndex keeps currentIndex anchored on track 3
    expect(engine.removeTrack("1")).toBe(true);
    expect(engine.tracks.map((t) => t.id)).toEqual(["2", "3"]);
    expect(engine.currentIndex).toBe(1);
    expect(engine.currentTrack?.id).toBe("3");

    // Replacing upcoming keeps history intact and swaps future tracks cleanly
    engine.replaceUpcoming([makeTrack("3", false), makeTrack("4", false)], "discover");
    expect(engine.tracks.map((t) => t.id)).toEqual(["2", "3", "4"]);
    expect(engine.upNextTracks.map((t) => t.id)).toEqual(["4"]);
  });
});

describe("Mini-player state helpers", () => {
  it("clamps volume between 0 and 1 and falls back cleanly on non-finite input", () => {
    expect(clampMiniVolume(-0.4)).toBe(0);
    expect(clampMiniVolume(1.5)).toBe(1);
    expect(clampMiniVolume(0.754)).toBe(0.75);
    expect(clampMiniVolume(Number.NaN)).toBe(0.9);
  });

  it("maps active discovery track and null track snapshots cleanly", () => {
    const discoveryTrack = makeTrack("disc-1", false);
    const active = buildMiniPlayerState({
      track: discoveryTrack,
      artworkUrl: "https://example.invalid/art.jpg",
      isPlaying: true,
      isBuffering: false,
      currentTime: 42.3,
      duration: 180,
      volume: 1.2,
      canSave: true,
      isSaving: false,
      contextTitle: "Discover Mix",
      hasAccount: true,
    });
    expect(active.track?.id).toBe("disc-1");
    expect(active.track?.inLibrary).toBe(false);
    expect(active.track?.artworkUrl).toBe("https://example.invalid/art.jpg");
    expect(active.volume).toBe(1);
    expect(active.canSave).toBe(true);

    const empty = buildMiniPlayerState({
      track: null,
      artworkUrl: null,
      isPlaying: false,
      isBuffering: false,
      currentTime: -5,
      duration: 0,
      volume: 0,
      canSave: false,
      isSaving: false,
      contextTitle: null,
      hasAccount: false,
    });
    expect(empty.track).toBeNull();
    expect(empty.currentTime).toBe(0);
  });
});
