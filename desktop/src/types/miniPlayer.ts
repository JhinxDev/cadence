import type { Track } from "./cadence";

export interface MiniPlayerTrack {
  id: string;
  title: string;
  artist: string;
  album: string;
  artworkUrl: string | null;
  inLibrary: boolean;
  isStarred: boolean;
  durationSec: number;
}

export interface MiniPlayerStatePayload {
  track: MiniPlayerTrack | null;
  isPlaying: boolean;
  isBuffering: boolean;
  currentTime: number;
  duration: number;
  volume: number;
  canSave: boolean;
  isSaving: boolean;
  contextTitle: string | null;
  hasAccount: boolean;
}

export type MiniPlayerActionPayload =
  | { action: "toggle" | "prev" | "next" | "toggle_mute" | "like" | "save" | "expand" }
  | { action: "seek"; value: number }
  | { action: "volume"; value: number };

export function clampMiniVolume(value: number): number {
  if (!Number.isFinite(value)) return 0.9;
  return Math.min(1, Math.max(0, Math.round(value * 100) / 100));
}

export function buildMiniPlayerState(params: {
  track: Track | null;
  artworkUrl: string | null;
  isPlaying: boolean;
  isBuffering: boolean;
  currentTime: number;
  duration: number;
  volume: number;
  canSave: boolean;
  isSaving: boolean;
  contextTitle: string | null;
  hasAccount: boolean;
}): MiniPlayerStatePayload {
  const { track, artworkUrl } = params;
  return {
    track: track
      ? {
          id: track.id,
          title: track.title,
          artist: track.artist,
          album: track.album,
          artworkUrl,
          inLibrary: track.in_library,
          isStarred: track.is_starred,
          durationSec: track.duration_sec,
        }
      : null,
    isPlaying: params.isPlaying,
    isBuffering: params.isBuffering,
    currentTime: Math.max(0, params.currentTime),
    duration: Math.max(0, params.duration),
    volume: clampMiniVolume(params.volume),
    canSave: params.canSave,
    isSaving: params.isSaving,
    contextTitle: params.contextTitle,
    hasAccount: params.hasAccount,
  };
}
