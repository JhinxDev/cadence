import type { DownloadBackend } from "../api/offlineCache";
import { errorMessage } from "../api/errors";
import { createStore } from "../lib/store";
import { createId } from "../playback/playTracker";
import type { CacheStats, CachedTrackRecord, Track, UserAccount } from "../types/cadence";

export type DownloadStatus = "queued" | "downloading" | "done" | "error" | "cancelled";

export interface DownloadJob {
  trackId: string;
  track: Track;
  groupId: string;
  status: DownloadStatus;
  received: number;
  total: number | null;
  error: string | null;
  automatic: boolean;
}

export interface DownloadGroup {
  id: string;
  label: string;
  trackIds: string[];
}

export interface DownloadsState {
  jobs: DownloadJob[];
  groups: DownloadGroup[];
  cachedTracks: CachedTrackRecord[];
  cacheStats: CacheStats;
  cachedIds: Set<string>;
  /** Queued or downloading right now. */
  downloadingTrackIds: Set<string>;
}

const MAX_PARALLEL = 2;
const emptyState = (): DownloadsState => ({
  jobs: [],
  groups: [],
  cachedTracks: [],
  cacheStats: { count: 0, totalBytes: 0, cacheDir: "" },
  cachedIds: new Set(),
  downloadingTrackIds: new Set(),
});

export interface DownloadDeps {
  backend: DownloadBackend;
  account: () => UserAccount | null;
  accountKey: () => string | null;
  streamUrl: (account: UserAccount, track: Track) => string | null;
  notify: (message: string) => void;
}

/** Downloads for offline listening, at most two at a time, with progress, cancel and retry. */
export class DownloadManager {
  readonly store = createStore<DownloadsState>(emptyState());
  private generation = 0;
  private running = new Set<string>();

  constructor(private readonly deps: DownloadDeps) {}

  isDownloaded = (trackId: string): boolean => this.store.get().cachedIds.has(trackId);

  private publish(jobs: DownloadJob[], groups = this.store.get().groups): void {
    this.store.set({
      jobs,
      groups,
      downloadingTrackIds: new Set(
        jobs.filter((j) => j.status === "queued" || j.status === "downloading").map((j) => j.trackId)
      ),
    });
  }

  private patch(trackId: string, change: Partial<DownloadJob>): void {
    this.publish(this.store.get().jobs.map((j) => (j.trackId === trackId ? { ...j, ...change } : j)));
  }

  private job(trackId: string): DownloadJob | undefined {
    return this.store.get().jobs.find((j) => j.trackId === trackId);
  }

  async refresh(): Promise<void> {
    const owner = this.deps.accountKey();
    if (!owner) return;
    const generation = this.generation;
    try {
      const [cachedTracks, cacheStats] = await Promise.all([
        this.deps.backend.list(owner),
        this.deps.backend.stats(owner),
      ]);
      if (generation !== this.generation) return;
      this.store.set({ cachedTracks, cacheStats, cachedIds: new Set(cachedTracks.map((c) => c.id)) });
    } catch {
      // The cache is optional
    }
  }

  /** Queues a song, album or playlist. Returns the group id, or null when nothing was queued. */
  enqueue = (tracks: Track[], options: { label?: string; automatic?: boolean } = {}): string | null => {
    const account = this.deps.account();
    if (!account || account.isDemo) {
      this.deps.notify("Downloading songs needs the Windows app and a signed-in server");
      return null;
    }
    const known = new Map(this.store.get().jobs.map((j) => [j.trackId, j]));
    const fresh: Track[] = [];
    for (const track of tracks) {
      const job = known.get(track.id);
      if (job?.status === "queued" || job?.status === "downloading") {
        // Already on its way by itself: from now on it is the listener's own.
        if (!options.automatic && job.automatic) this.patch(track.id, { automatic: false });
        continue;
      }
      // Asking for an automatic download makes it the listener's own, safe from the size limit.
      const claimable =
        !options.automatic && this.store.get().cachedTracks.some((c) => c.id === track.id && c.automatic);
      if (this.isDownloaded(track.id) && !claimable) continue;
      if (!fresh.some((t) => t.id === track.id)) fresh.push(track);
    }
    if (!fresh.length) {
      if (tracks.length && !options.automatic) this.deps.notify("Already downloaded or downloading");
      return null;
    }
    const groupId = createId();
    const ids = new Set(fresh.map((t) => t.id));
    const jobs: DownloadJob[] = fresh.map((track) => ({
      trackId: track.id,
      track,
      groupId,
      status: "queued",
      received: 0,
      total: null,
      error: null,
      // Trying a failed download again does not take it away from the listener who asked for it.
      automatic:
        Boolean(options.automatic) &&
        !(known.get(track.id)?.status === "error" && known.get(track.id)?.automatic === false),
    }));
    this.publish(
      [...this.store.get().jobs.filter((j) => !ids.has(j.trackId)), ...jobs],
      [...this.store.get().groups, { id: groupId, label: options.label ?? fresh[0].title, trackIds: [...ids] }]
    );
    this.pump();
    return groupId;
  };

  private pump(): void {
    while (this.running.size < MAX_PARALLEL) {
      const next = this.store.get().jobs.find((j) => j.status === "queued" && !this.running.has(j.trackId));
      if (!next) return;
      this.running.add(next.trackId);
      void this.run(next);
    }
  }

  private async run(job: DownloadJob): Promise<void> {
    const generation = this.generation;
    const { trackId, track } = job;
    this.patch(trackId, { status: "downloading", received: 0, total: null, error: null });
    try {
      const account = this.deps.account();
      const owner = this.deps.accountKey();
      if (!account || !owner) throw new Error("Not signed in");
      if (!account.bearerToken && !track.in_library) {
        throw new Error("Only songs in your library can be downloaded from Navidrome");
      }
      const url = this.deps.streamUrl(account, track);
      if (!url) throw new Error(`No downloadable source for ${track.title}`);
      const options = {
        bearerToken: account.bearerToken,
        owner,
        automatic: job.automatic,
        onProgress: ({ received, total }: { received: number; total: number | null }) => {
          if (generation === this.generation) this.patch(trackId, { received, total });
        },
      };
      await this.deps.backend.download(track, url, options);
      if (generation === this.generation && job.automatic && this.job(trackId)?.automatic === false) {
        // Asked for while it was running. The file is here, so this only changes whose it is.
        await this.deps.backend.download(track, url, { ...options, automatic: false });
      }
      if (generation !== this.generation) return;
      if (this.job(trackId)?.status === "cancelled") {
        await this.deps.backend.remove(owner, trackId);
      } else {
        this.patch(trackId, { status: "done" });
      }
      await this.refresh();
    } catch (err) {
      if (generation !== this.generation) return;
      if (this.job(trackId)?.status !== "cancelled") {
        const message = typeof err === "string" ? err : errorMessage(err, `Could not download ${track.title}`);
        this.patch(trackId, { status: "error", error: message });
      }
    } finally {
      if (generation === this.generation) {
        this.running.delete(trackId);
        this.reportGroup(job.groupId);
        this.pump();
      }
    }
  }

  private reportGroup(groupId: string): void {
    const jobs = this.store.get().jobs.filter((j) => j.groupId === groupId);
    if (!jobs.length || jobs.some((j) => j.status === "queued" || j.status === "downloading")) return;
    // What the app downloads by itself is not announced; failures show under Downloads.
    if (jobs.every((j) => j.automatic)) return;
    const done = jobs.filter((j) => j.status === "done").length;
    const failed = jobs.filter((j) => j.status === "error");
    const songs = (n: number) => `${n} song${n === 1 ? "" : "s"}`;
    if (done && !failed.length) this.deps.notify(`Downloaded ${songs(done)}`);
    else if (done) this.deps.notify(`Downloaded ${songs(done)}, ${failed.length} failed`);
    else if (failed.length === 1) this.deps.notify(failed[0].error ?? "Download failed");
    else if (failed.length) this.deps.notify(`Could not download ${songs(failed.length)}`);
  }

  cancel = (trackId: string): void => {
    const job = this.job(trackId);
    if (!job || (job.status !== "queued" && job.status !== "downloading")) return;
    this.patch(trackId, { status: "cancelled" });
    if (this.running.has(trackId)) void this.deps.backend.cancel(trackId).catch(() => {});
  };

  cancelGroup = (groupId: string): void => {
    for (const job of this.store.get().jobs.filter((j) => j.groupId === groupId)) this.cancel(job.trackId);
  };

  retry = (trackId: string): void => {
    const job = this.job(trackId);
    if (!job || (job.status !== "error" && job.status !== "cancelled") || this.running.has(trackId)) return;
    this.patch(trackId, { status: "queued", error: null, received: 0 });
    this.pump();
  };

  retryFailed = (groupId?: string): void => {
    for (const job of this.store.get().jobs) {
      if (job.status === "error" && (!groupId || job.groupId === groupId)) this.retry(job.trackId);
    }
  };

  clearFinished = (): void => {
    const jobs = this.store.get().jobs.filter((j) => j.status === "queued" || j.status === "downloading");
    const live = new Set(jobs.map((j) => j.groupId));
    this.publish(jobs, this.store.get().groups.filter((g) => live.has(g.id)));
  };

  remove = async (trackId: string, options: { quiet?: boolean } = {}): Promise<void> => {
    this.cancel(trackId);
    const owner = this.deps.accountKey();
    try {
      if (owner) await this.deps.backend.remove(owner, trackId);
    } catch (err) {
      this.deps.notify(typeof err === "string" ? err : errorMessage(err, "Could not remove the download"));
      return;
    }
    this.publish(this.store.get().jobs.filter((j) => j.trackId !== trackId));
    await this.refresh();
    if (!options.quiet) this.deps.notify("Removed the download");
  };

  clearAll = async (): Promise<void> => {
    const owner = this.deps.accountKey();
    if (!owner) return;
    for (const job of this.store.get().jobs) this.cancel(job.trackId);
    try {
      await this.deps.backend.clear(owner);
    } catch (err) {
      this.deps.notify(typeof err === "string" ? err : errorMessage(err, "Could not clear the downloads"));
      return;
    }
    this.publish([], []);
    await this.refresh();
    this.deps.notify("Cleared the downloads");
  };

  /** 0 means no limit. Only automatic downloads are ever removed to stay under it. */
  setLimitMb(megabytes: number): void {
    void this.deps.backend
      .setLimit(Math.max(0, Math.round(megabytes)) * 1024 * 1024)
      .then(() => this.refresh())
      .catch(() => {});
  }

  touch(trackId: string): void {
    if (this.isDownloaded(trackId)) void this.deps.backend.touch(trackId).catch(() => {});
  }

  /** Stops every transfer and forgets this account's list. Files stay on disk. */
  reset(): void {
    for (const trackId of this.running) void this.deps.backend.cancel(trackId).catch(() => {});
    this.generation += 1;
    this.running.clear();
    this.store.set(emptyState());
  }
}
