/*
 * "Keep liked songs on this computer": liked library songs download by themselves, newest likes
 * first, within the size limit and only while online. Unliking removes the copy the app made;
 * a copy the listener asked for is never touched.
 */
import type { Store } from "../lib/store";
import type { CachedTrackRecord, Track } from "../types/cadence";
import type { DownloadManager } from "./downloads";
import type { LibraryController } from "./library";
import type { Settings } from "./settings";

/** A generous guess for a song of unknown size (320 kbit/s). */
const BYTES_PER_SECOND = 40_000;

export interface LikedOfflineInput {
  enabled: boolean;
  online: boolean;
  /** The liked list came from the server in this run, so a missing song is really unliked. */
  likedIsCurrent: boolean;
  liked: Track[];
  cached: CachedTrackRecord[];
  /** Songs that are queued or downloading. */
  busy: ReadonlySet<string>;
  /** Songs already tried in this run: a failed or evicted one is not fetched again. */
  tried: ReadonlySet<string>;
  /** 0 means no limit. */
  limitBytes: number;
}

export interface LikedOfflinePlan {
  /** One song at a time, so the size limit is checked again after each. */
  download: Track | null;
  remove: string[];
}

const likedAt = (track: Track): number => Date.parse(track.starred_at ?? "") || 0;

/** Newest like first. Songs without a date keep the order they came in, in which new likes lead. */
export function newestLikesFirst(liked: Track[]): Track[] {
  const undated = liked.filter((t) => !likedAt(t));
  const dated = liked.filter((t) => likedAt(t)).sort((a, b) => likedAt(b) - likedAt(a));
  return [...undated, ...dated];
}

export function planLikedOffline(input: LikedOfflineInput): LikedOfflinePlan {
  const plan: LikedOfflinePlan = { download: null, remove: [] };
  if (!input.likedIsCurrent) return plan;

  const likedIds = new Set<string>();
  for (const track of input.liked) {
    likedIds.add(track.id);
    if (track.navidrome_id) likedIds.add(track.navidrome_id);
  }
  plan.remove = input.cached.filter((c) => c.automatic && !likedIds.has(c.id)).map((c) => c.id);

  if (!input.enabled || !input.online || input.busy.size > 0) return plan;

  const cachedIds = new Set(input.cached.map((c) => c.id));
  const used = input.cached
    .filter((c) => !plan.remove.includes(c.id))
    .reduce((sum, c) => sum + (c.byteSize || 0), 0);
  const next = newestLikesFirst(input.liked).find(
    (t) => (t.in_library || t.navidrome_id) && !cachedIds.has(t.id) && !input.tried.has(t.id)
  );
  if (!next) return plan;
  // Stop before the limit: going over it would push out a newer like.
  if (input.limitBytes > 0 && used + next.duration_sec * BYTES_PER_SECOND > input.limitBytes) return plan;
  plan.download = next;
  return plan;
}

export interface LikedOfflineDeps {
  settings: Store<Settings>;
  connectivity: Store<{ online: boolean }>;
  library: LibraryController;
  downloads: DownloadManager;
  /** Null when signed out and in Demo Mode. */
  accountKey: () => string | null;
}

/** Acts on the plan whenever something it depends on changes. Returns the function that stops it. */
export function watchLikedOffline(deps: LikedOfflineDeps): () => void {
  const tried = new Set<string>();
  const removing = new Set<string>();
  let account: string | null = null;
  let wasOnline = deps.connectivity.get().online;
  let scheduled = false;
  let stopped = false;

  const check = () => {
    scheduled = false;
    if (stopped) return;
    const key = deps.accountKey();
    if (key !== account) {
      account = key;
      tried.clear();
    }
    if (!key) return;
    const settings = deps.settings.get();
    const library = deps.library.store.get();
    const downloads = deps.downloads.store.get();
    const { online } = deps.connectivity.get();
    if (online && !wasOnline) {
      // What failed may only have failed because the connection was gone.
      for (const job of downloads.jobs) if (job.status === "error") tried.delete(job.trackId);
    }
    wasOnline = online;
    const plan = planLikedOffline({
      enabled: settings.keepLikedOffline,
      online,
      likedIsCurrent: library.likedLoaded,
      liked: library.starredTracks,
      cached: downloads.cachedTracks,
      busy: downloads.downloadingTrackIds,
      tried,
      limitBytes: settings.cacheLimitMb * 1024 * 1024,
    });
    for (const id of plan.remove) {
      if (removing.has(id)) continue;
      removing.add(id);
      // Unliked: a later like may fetch it again.
      tried.delete(id);
      void deps.downloads.remove(id, { quiet: true }).finally(() => removing.delete(id));
    }
    if (plan.download) {
      tried.add(plan.download.id);
      deps.downloads.enqueue([plan.download], { automatic: true, label: "Liked songs" });
    }
  };

  const schedule = () => {
    if (scheduled) return;
    scheduled = true;
    queueMicrotask(check);
  };

  const stops = [
    deps.settings.subscribe(schedule),
    deps.connectivity.subscribe(schedule),
    deps.library.store.subscribe(schedule),
    deps.downloads.store.subscribe(schedule),
  ];
  schedule();
  return () => {
    stopped = true;
    stops.forEach((stop) => stop());
  };
}
