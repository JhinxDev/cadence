import { readJson, STORAGE_KEYS, writeJson } from "../lib/storage";
import { createStore, type Store } from "../lib/store";
import type { RadioMode } from "../types/cadence";

export const ALL_OPTIONAL_MOODS = [
  "Chill",
  "Energize",
  "Discover",
  "Focus",
  "Late Night",
  "Workout",
  "Rap & Street",
] as const;

export interface Settings {
  crossfadeDuration: number;
  saveOnLike: boolean;
  preferredRadioMode: RadioMode;
  enabledMoods: string[];
  closeToTray: boolean;
  volume: number;
  /** When an album, playlist or mix ends, carry on with radio. */
  autoplay: boolean;
  /** Use `gain_db` so songs play at the same level. */
  loudnessLevelling: boolean;
  /** Chosen audio output; empty is the system default. */
  outputDeviceId: string;
  /** Megabytes for automatic downloads; 0 means no limit. */
  cacheLimitMb: number;
  /** Shown on other devices in "Continue from". */
  deviceName: string;
  checkForUpdates: boolean;
  /** Liked library songs download by themselves, within `cacheLimitMb`. */
  keepLikedOffline: boolean;
}

export const DEFAULT_SETTINGS: Settings = {
  crossfadeDuration: 4,
  // Up to 0.5.1 this was "autoSaveOnLike" and on by default. The new name leaves that behind.
  saveOnLike: false,
  preferredRadioMode: "balanced",
  enabledMoods: ["Chill", "Energize", "Discover"],
  closeToTray: true,
  volume: 0.9,
  autoplay: true,
  loudnessLevelling: true,
  outputDeviceId: "",
  cacheLimitMb: 4096,
  deviceName: "Windows PC",
  checkForUpdates: true,
  keepLikedOffline: false,
};

export function createSettingsStore(): Store<Settings> {
  const store = createStore<Settings>({
    ...DEFAULT_SETTINGS,
    ...readJson<Partial<Settings>>(STORAGE_KEYS.settings, {}),
  });
  store.subscribe(() => writeJson(STORAGE_KEYS.settings, store.get()));
  return store;
}

export function visibleMoods(enabled: string[]): string[] {
  return ["All", ...(enabled.length ? enabled : DEFAULT_SETTINGS.enabledMoods)];
}
