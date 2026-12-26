/** Loudness levelling with the server's `gain_db` (the change to -14 LUFS). */

export function loudnessMultiplier(gainDb: number | null | undefined, enabled: boolean): number {
  if (!enabled || typeof gainDb !== "number" || !Number.isFinite(gainDb)) return 1;
  return Math.pow(10, Math.min(Math.max(gainDb, -40), 20) / 20);
}

/**
 * Element volume for one deck. A positive gain only counts while there is headroom (an audio
 * element cannot go above 1), so nothing clips; the crossfade and sleep fades apply after it.
 */
export function deckVolume(options: {
  volume: number;
  gainDb: number | null | undefined;
  levelling: boolean;
  fade: number;
  sleep: number;
}): number {
  const level = Math.min(1, options.volume * loudnessMultiplier(options.gainDb, options.levelling));
  return Math.min(Math.max(level * options.fade * options.sleep, 0), 1);
}
