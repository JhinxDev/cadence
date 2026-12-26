import * as subsonicApi from "../api/subsonicClient";
import * as cadenceApi from "../api/cadenceClient";
import { DEMO_DISCOVERY_TRACKS, DEMO_LIBRARY_TRACKS } from "../api/demoCatalog";
import { shuffleTracks } from "../audio/queueEngine";
import type { RadioBatch, RadioMode, Track, UserAccount } from "../types/cadence";

export interface RadioSeed {
  seedTrack?: Track | null;
  seedArtist?: string | null;
  mood?: string | null;
  mode: RadioMode;
  count: number;
}

export interface RadioSource {
  start(seed: RadioSeed): Promise<RadioBatch>;
  /** More of an existing session; `replace` asks for a fresh list after a mode change. */
  next(sessionId: string, mode: RadioMode, replace: boolean, count: number): Promise<RadioBatch>;
}

/** Cadence Companion. `call` runs a request and signs in again after a 401. */
export function companionRadio(
  call: <T>(run: (account: UserAccount) => Promise<T>) => Promise<T>
): RadioSource {
  return {
    start: (seed) => call((account) => cadenceApi.startRadio(account, seed)),
    next: (sessionId, mode, replace, count) =>
      call((account) => cadenceApi.nextRadio(account, sessionId, mode, replace, count)),
  };
}

/** Plain Navidrome: similar songs and random picks stand in for radio. */
export function navidromeRadio(account: () => UserAccount, starred: () => Track[]): RadioSource {
  const batch = (mode: RadioMode, label: string, tracks: Track[]): RadioBatch => ({
    session_id: "subsonic-radio",
    mode,
    seed_label: label,
    tracks,
  });
  return {
    async start({ seedTrack, seedArtist, mode, count }) {
      const acct = account();
      if (seedTrack) {
        const seedId = seedTrack.navidrome_id ?? seedTrack.id;
        let similar = await subsonicApi.fetchSimilarSongs(acct, seedId, 18);
        if (similar.length < 8) {
          const extra = await subsonicApi.fetchRandomSongs(acct, 18, seedTrack.genre ?? undefined);
          const seen = new Set([seedTrack.id, ...similar.map((t) => t.id)]);
          similar = [...similar, ...extra.filter((t) => !seen.has(t.id))];
        }
        return batch(mode, `${seedTrack.title} Mix`, similar.filter((t) => t.id !== seedTrack.id));
      }
      if (seedArtist) {
        const found = (await subsonicApi.searchSubsonic(acct, seedArtist)).library_tracks;
        const tracks = found.length ? found : await subsonicApi.fetchRandomSongs(acct, 20);
        if (!tracks.length) throw new Error(`No library tracks found for ${seedArtist}`);
        return batch(mode, `${seedArtist} Mix`, tracks);
      }
      const random = await subsonicApi.fetchRandomSongs(acct, count);
      const tracks = random.length ? random : starred();
      if (!tracks.length) throw new Error("No playable tracks found in your Navidrome library yet");
      return batch(mode, "Library Radio", tracks);
    },
    async next(_sessionId, mode, replace) {
      const random = await subsonicApi.fetchRandomSongs(account(), replace ? 18 : 12);
      const liked = mode === "familiar" ? shuffleTracks(starred()).slice(0, 12) : [];
      return batch(mode, "Library Radio", [...liked, ...random]);
    },
  };
}

export function demoRadio(): RadioSource {
  const pool = (mode: RadioMode): Track[] =>
    mode === "discover"
      ? DEMO_DISCOVERY_TRACKS
      : mode === "familiar"
        ? DEMO_LIBRARY_TRACKS
        : [...DEMO_DISCOVERY_TRACKS, ...DEMO_LIBRARY_TRACKS];
  const batch = (mode: RadioMode, label: string, tracks: Track[]): RadioBatch => ({
    session_id: "demo-radio",
    mode,
    seed_label: label,
    tracks,
  });
  return {
    async start({ seedTrack, seedArtist, mood, mode }) {
      if (seedTrack) return batch(mode, `${seedTrack.title} Mix`, DEMO_DISCOVERY_TRACKS);
      if (seedArtist) {
        return batch(mode, `${seedArtist} Mix`, [...DEMO_DISCOVERY_TRACKS, ...DEMO_LIBRARY_TRACKS]);
      }
      const label = !mood || mood === "All" ? "Personal Radio" : `${mood} Radio`;
      return batch(mode, label, [...DEMO_LIBRARY_TRACKS, ...DEMO_DISCOVERY_TRACKS]);
    },
    async next(_sessionId, mode) {
      return batch(mode, "Personal Radio", pool(mode));
    },
  };
}
