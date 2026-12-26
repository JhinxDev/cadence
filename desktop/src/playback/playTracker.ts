import type { Track } from "../types/cadence";

/** What one play of one song has done so far. Saved with the session, so it survives a restart. */
export interface PlayRecord {
  playId: string;
  track: Track;
  listenedSec: number;
  durationSec: number;
  position: number;
  /** `play_start` was recorded. */
  started: boolean;
  /** Heard enough to count: the scrobble was recorded. */
  counted: boolean;
  /** The one ending was recorded. */
  ended: boolean;
  /** The stream broke and nothing has been heard since. */
  broken?: boolean;
}

export type PlayEnding = "play_complete" | "skip";

export function createId(): string {
  if (typeof crypto !== "undefined" && "randomUUID" in crypto) return crypto.randomUUID();
  return `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`;
}

export function newPlay(track: Track, position = 0, playId: string = createId()): PlayRecord {
  return {
    playId,
    track,
    listenedSec: 0,
    durationSec: track.duration_sec,
    position,
    started: false,
    counted: false,
    ended: false,
  };
}

/** At least half the track or four minutes was heard (docs/API.md). */
export function isComplete(record: PlayRecord): boolean {
  if (record.listenedSec >= 240) return true;
  return record.durationSec > 0 && record.listenedSec >= record.durationSec * 0.5;
}

/**
 * Adds the time actually heard. A step bigger than the clock allows is a seek, not listening.
 * Reports the moments where the play started and where it first counted.
 */
export function advancePlay(
  record: PlayRecord,
  position: number,
  duration: number,
  elapsedSec: number
): { started: boolean; counted: boolean } {
  const step = position - record.position;
  record.position = position;
  if (duration > 0) record.durationSec = duration;
  if (step > 0 && step <= 10 && step <= elapsedSec + 1.5) {
    record.listenedSec += step;
    record.broken = false;
  }

  const started = !record.started && record.listenedSec > 0;
  if (started) record.started = true;
  const counted = !record.counted && record.started && isComplete(record);
  if (counted) record.counted = true;
  return { started, counted };
}

/**
 * The single ending of a play, or null when there is nothing to report. A play that broke off
 * because of the app or the network (`system`, or `broken`) sends no ending (docs/API.md).
 */
export function endPlay(record: PlayRecord, cause: "listener" | "system"): PlayEnding | null {
  if (!record.started || record.ended) return null;
  record.ended = true;
  if (cause === "system" || record.broken) return null;
  return isComplete(record) ? "play_complete" : "skip";
}
