import * as cadenceApi from "../api/cadenceClient";
import { errorMessage } from "../api/errors";
import * as subsonicApi from "../api/subsonicClient";
import { createStore } from "../lib/store";
import type { AlbumCard, Track } from "../types/cadence";
import type { PlaybackController } from "../playback/playbackController";
import type { ArtistController } from "./artists";
import type { DownloadManager } from "./downloads";
import type { HomeController } from "./home";
import type { LibraryController } from "./library";
import type { SessionController } from "./session";
import type { Settings } from "./settings";
import type { UiController } from "./ui";
import type { Store } from "../lib/store";

export interface FlagsState {
  starredOverrides: Record<string, boolean>;
  albumOverrides: Record<string, boolean>;
  /** Discovery track id to the Navidrome id it was saved under. */
  savedMap: Record<string, string>;
  deletedTrackIds: Set<string>;
  savingTrackIds: Set<string>;
}

const emptyFlags = (): FlagsState => ({
  starredOverrides: {},
  albumOverrides: {},
  savedMap: {},
  deletedTrackIds: new Set(),
  savingTrackIds: new Set(),
});

export interface TrackActionDeps {
  session: SessionController;
  settings: Store<Settings>;
  ui: UiController;
  playback: () => PlaybackController;
  library: LibraryController;
  home: HomeController;
  artists: ArtistController;
  downloads: () => DownloadManager;
}

/** Like, save and delete, with optimistic updates that are rolled back on failure. */
export class TrackActions {
  readonly store = createStore<FlagsState>(emptyFlags());
  private generation = 0;
  private likeSequence: Record<string, number> = {};

  constructor(private readonly deps: TrackActionDeps) {}

  reset(): void {
    this.generation += 1;
    this.likeSequence = {};
    this.store.set(emptyFlags());
  }

  isDeleted = (trackId: string): boolean => this.store.get().deletedTrackIds.has(trackId);

  isStarred = (track: Track): boolean => this.store.get().starredOverrides[track.id] ?? track.is_starred;

  isInLibrary = (track: Track): boolean =>
    track.in_library || Boolean(this.store.get().savedMap[track.id]);

  /** The id Navidrome knows the song by, also for a discovery song that was saved just now. */
  libraryId = (track: Track): string =>
    track.navidrome_id ?? this.store.get().savedMap[track.id] ?? track.id;

  private setStarredFlag(track: Track, starred: boolean): void {
    this.store.set((s) => ({ starredOverrides: { ...s.starredOverrides, [track.id]: starred } }));
    this.deps.playback().setStarred(track.id, starred);
  }

  private setAlbumFlag(albumId: string, liked: boolean): void {
    this.store.set((s) => ({ albumOverrides: { ...s.albumOverrides, [albumId]: liked } }));
  }

  /** `hint` is what the album's own answer says, for an album the liked list does not hold. */
  isAlbumLiked = (albumId: string, hint = false): boolean =>
    this.store.get().albumOverrides[albumId] ??
    (this.deps.library.store.get().likedAlbums.some((a) => a.id === albumId) || hint);

  private markSaved(trackId: string, navidromeId: string): void {
    this.store.set((s) => ({ savedMap: { ...s.savedMap, [trackId]: navidromeId } }));
    this.deps.playback().markSaved(trackId, navidromeId);
  }

  private setSaving(trackId: string, saving: boolean): void {
    this.store.set((s) => {
      const savingTrackIds = new Set(s.savingTrackIds);
      if (saving) savingTrackIds.add(trackId);
      else savingTrackIds.delete(trackId);
      return { savingTrackIds };
    });
  }

  saveToLibrary = async (track: Track, star = false): Promise<void> => {
    const { session, ui, home, library } = this.deps;
    const account = session.account;
    if (!account || this.store.get().savingTrackIds.has(track.id)) return;
    if (!account.isDemo && (!session.capabilities.save_to_library_enabled || !account.bearerToken)) {
      ui.showToast("Saving songs needs a Cadence server with saving turned on");
      return;
    }
    const generation = this.generation;
    this.setSaving(track.id, true);
    try {
      let navidromeId: string | null | undefined = `demo-saved-${track.id}`;
      if (!account.isDemo) {
        navidromeId = (await session.withAuthRetry((acct) => cadenceApi.saveTrack(acct, track.id, star)))
          .navidrome_id;
      }
      if (generation !== this.generation) return;
      if (navidromeId) {
        this.markSaved(track.id, navidromeId);
        if (star) {
          this.setStarredFlag(track, true);
          library.setStarred(track, true);
        }
      }
      ui.showToast(`Saved ${track.title} to your library`);
      home.removeWorthSaving(track.id);
      if (!account.isDemo) void library.load();
    } catch (err) {
      if (generation === this.generation) ui.showToast(errorMessage(err, "Could not save the song"));
    } finally {
      if (generation === this.generation) this.setSaving(track.id, false);
    }
  };

  toggleStar = async (track: Track): Promise<void> => {
    const { session, settings, ui, home, library } = this.deps;
    const account = session.account;
    if (!account) return;
    const previous = this.isStarred(track);
    const next = !previous;
    const generation = this.generation;
    const sequence = (this.likeSequence[track.id] ?? 0) + 1;
    this.likeSequence[track.id] = sequence;
    this.setStarredFlag(track, next);
    const undoList = library.setStarred(track, next);
    const autoSave = settings.get().saveOnLike;
    const waitsForSaving = !autoSave && !this.isInLibrary(track);
    if (waitsForSaving) home.setLikedForLater(track, next);

    if (account.isDemo) {
      if (next && !track.in_library && autoSave) {
        this.markSaved(track.id, `demo-saved-${track.id}`);
        ui.showToast("Liked and saved to your library");
      }
      return;
    }
    try {
      if (session.capabilities.discovery_enabled && account.bearerToken) {
        const result = await session.withAuthRetry((acct) =>
          cadenceApi.starTrack(acct, track.id, next, autoSave)
        );
        if (generation !== this.generation) return;
        if (result.saved_navidrome_id) {
          this.markSaved(track.id, result.saved_navidrome_id);
          if (next && !track.in_library) ui.showToast("Liked and saved to your library");
        }
      } else {
        const songId =
          track.navidrome_id ??
          this.store.get().savedMap[track.id] ??
          (track.in_library ? track.id : null);
        if (songId) await subsonicApi.starTrackSubsonic(account, songId, next);
      }
    } catch (err) {
      // Only the newest click may undo; an older failure must not overwrite a later choice.
      if (generation !== this.generation || sequence !== this.likeSequence[track.id]) return;
      this.setStarredFlag(track, previous);
      undoList();
      if (waitsForSaving) home.setLikedForLater(track, previous);
      ui.showToast(errorMessage(err, "Could not change the like"));
    }
  };

  toggleAlbumStar = async (album: AlbumCard, hint = false): Promise<void> => {
    const { session, ui, library } = this.deps;
    const account = session.account;
    if (!account) return;
    const previous = this.isAlbumLiked(album.id, hint);
    const next = !previous;
    const generation = this.generation;
    const key = `album:${album.id}`;
    const sequence = (this.likeSequence[key] ?? 0) + 1;
    this.likeSequence[key] = sequence;
    this.setAlbumFlag(album.id, next);
    const undoList = library.setAlbumStarred(album, next);
    if (account.isDemo) return;
    try {
      if (library.usesServerLikes()) {
        await session.withAuthRetry((acct) => cadenceApi.starAlbum(acct, album.id, next));
      } else {
        await subsonicApi.starAlbumSubsonic(account, album.id, next);
      }
    } catch (err) {
      if (generation !== this.generation || sequence !== this.likeSequence[key]) return;
      this.setAlbumFlag(album.id, previous);
      undoList();
      ui.showToast(errorMessage(err, "Could not change the like"));
    }
  };

  confirmDelete = async (track: Track): Promise<void> => {
    const { session, ui, home, library } = this.deps;
    ui.cancelDelete();
    const account = session.account;
    if (!account) return;
    const caps = session.capabilities;
    const allowed =
      account.isDemo ||
      Boolean(account.bearerToken && (caps.library_delete_enabled ?? caps.save_to_library_enabled));
    if (!allowed) {
      ui.showToast("Deleting files needs a Cadence server");
      return;
    }
    const generation = this.generation;
    const libraryId = this.libraryId(track);
    const ids = new Set([track.id, libraryId]);
    if (!account.isDemo) {
      try {
        ids.add((await session.withAuthRetry((acct) => cadenceApi.deleteTrack(acct, libraryId))).track_id);
      } catch (err) {
        ui.showToast(errorMessage(err, "Could not delete the file"));
        return;
      }
    }
    if (generation !== this.generation) return;
    this.store.set((s) => ({ deletedTrackIds: new Set([...s.deletedTrackIds, ...ids]) }));
    for (const id of ids) {
      this.deps.playback().removeTrackEverywhere(id);
      library.removeTrack(id);
      home.removeTrack(id);
      this.deps.artists.removeTrack(id);
    }
    await this.deps.downloads().remove(track.id, { quiet: true });
    ui.showToast(`Deleted ${track.title} from your library`);
    if (!account.isDemo) void library.load();
  };
}
