/*
 * The menus of DESIGN.md. They read the app at the moment they open, so rows and cards do not
 * subscribe to anything just to be able to show one.
 */
import {
  Ban,
  CircleCheck,
  Disc3,
  Download,
  Heart,
  ListEnd,
  ListMinus,
  ListMusic,
  ListPlus,
  ListStart,
  Pencil,
  Play,
  Plus,
  Radio,
  Shuffle,
  Trash2,
  User,
} from "lucide-react";
import { hasFeature } from "../../api/cadenceClient";
import { errorMessage } from "../../api/errors";
import { isTauriRuntime } from "../../api/offlineCache";
import type { CadenceApp } from "../../state/app";
import type { AlbumCard, PlaylistSummary, Track } from "../../types/cadence";
import type { MenuEntry, MenuItem } from "../ui/menuStore";

const ICON = 16;

export function canHide(app: CadenceApp): boolean {
  return hasFeature(app.session.capabilities, "feedback");
}

export function canDelete(app: CadenceApp): boolean {
  const account = app.session.account;
  const caps = app.session.capabilities;
  if (!account) return false;
  if (account.isDemo) return true;
  return Boolean(account.bearerToken && (caps.library_delete_enabled ?? caps.save_to_library_enabled));
}

/** A catalog album can only be liked where the server keeps likes itself. */
export function canLikeAlbum(app: CadenceApp, albumId: string): boolean {
  return app.session.account?.isDemo === true || !albumId.startsWith("ext:") || app.library.usesServerLikes();
}

export function canSave(app: CadenceApp): boolean {
  const account = app.session.account;
  if (!account) return false;
  return account.isDemo === true || Boolean(account.bearerToken && app.session.capabilities.save_to_library_enabled);
}

export function albumOf(app: CadenceApp, track: Track): AlbumCard | null {
  const albums = app.library.store.get().albums;
  const found = track.album_id
    ? albums.find((a) => a.id === track.album_id)
    : albums.find((a) => a.title === track.album && a.artist === track.artist);
  if (found) return found;
  return track.album_id
    ? {
        id: track.album_id,
        title: track.album,
        artist: track.artist,
        song_count: 0,
        artwork_url: track.artwork_url,
      }
    : null;
}

/** Artist pages come from the server; plain Navidrome shows what the library holds. */
export function hasArtistPage(app: CadenceApp, name: string): boolean {
  if (hasFeature(app.session.capabilities, "artist_pages")) return true;
  const needle = name.toLowerCase();
  return app.library.store.get().artists.some((a) => a.name.toLowerCase() === needle);
}

export function queued(app: CadenceApp, message: string, steps = 1): void {
  app.ui.showToast(message, {
    label: "Undo",
    run: () => {
      for (let i = 0; i < steps; i += 1) app.playback.undoQueueEdit();
    },
  });
}

type Source = () => Promise<Track[]>;

async function withTracks(app: CadenceApp, source: Source, use: (tracks: Track[]) => void): Promise<void> {
  try {
    const tracks = await source();
    if (tracks.length) use(tracks);
    else app.ui.showToast("There are no songs here");
  } catch (err) {
    app.ui.showToast(errorMessage(err, "Could not load the songs"));
  }
}

function playNextItem(app: CadenceApp, source: Source): MenuItem {
  return {
    label: "Play next",
    icon: <ListStart size={ICON} />,
    onSelect: () =>
      void withTracks(app, source, (tracks) => {
        const playing = app.playback.state.get().currentTrack;
        app.playback.playNext(tracks);
        if (playing) queued(app, tracks.length === 1 ? "Playing it next" : `Playing ${tracks.length} songs next`);
      }),
  };
}

function addToQueueItem(app: CadenceApp, source: Source): MenuItem {
  return {
    label: "Add to queue",
    icon: <ListEnd size={ICON} />,
    onSelect: () =>
      void withTracks(app, source, (tracks) => {
        const playing = app.playback.state.get().currentTrack;
        app.playback.addToQueue(tracks);
        if (playing) queued(app, tracks.length === 1 ? "Added to the queue" : `Added ${tracks.length} songs to the queue`);
      }),
  };
}

function addToPlaylistItem(app: CadenceApp, source: Source): MenuItem {
  const playlists = app.library.store.get().playlists;
  return {
    label: "Add to playlist",
    icon: <ListPlus size={ICON} />,
    submenu: [
      {
        label: "New playlist",
        icon: <Plus size={ICON} />,
        onSelect: () => void withTracks(app, source, (tracks) => app.ui.openDialog({ kind: "new-playlist", tracks })),
      },
      null,
      ...playlists.map((playlist) => ({
        label: playlist.name,
        icon: <ListMusic size={ICON} />,
        onSelect: () =>
          void withTracks(app, source, (tracks) => void app.library.addToPlaylist(playlist.id, tracks)),
      })),
    ],
  };
}

function downloadItem(app: CadenceApp, source: Source): MenuItem {
  return {
    label: "Download",
    icon: <Download size={ICON} />,
    onSelect: () => void withTracks(app, source, (tracks) => void app.downloads.enqueue(tracks)),
  };
}

export interface TrackMenuOptions {
  /** "Remove from queue" or "Remove from this playlist", where the list allows it. */
  remove?: { label: string; run: () => void };
}

/** Right-click and the menu button of one song or of a selection. */
export function trackMenu(app: CadenceApp, tracks: Track[], options: TrackMenuOptions = {}): MenuEntry[] {
  const source: Source = async () => tracks;
  const one = tracks.length === 1 ? tracks[0] : null;
  const inLibrary = (t: Track) => app.actions.isInLibrary(t);
  const items: MenuEntry[] = [playNextItem(app, source), addToQueueItem(app, source)];

  if (one) {
    items.push({
      label: "Start radio",
      icon: <Radio size={ICON} />,
      onSelect: () =>
        app.playback.startRadio(one, app.settings.get().preferredRadioMode, `${one.title} radio`),
    });
  }
  items.push(addToPlaylistItem(app, source), null);

  if (one) {
    const album = albumOf(app, one);
    if (album) {
      items.push({
        label: "Go to album",
        icon: <Disc3 size={ICON} />,
        onSelect: () => app.router.navigate({ view: "album", album }),
      });
    }
    if (hasArtistPage(app, one.artist)) {
      items.push({
        label: "Go to artist",
        icon: <User size={ICON} />,
        onSelect: () => app.router.navigate({ view: "artist", name: one.artist }),
      });
    }
    items.push(null);
  }

  const toSave = tracks.filter((t) => !inLibrary(t));
  if (toSave.length && canSave(app)) {
    items.push({
      label: "Save to library",
      icon: <CircleCheck size={ICON} />,
      onSelect: () => toSave.forEach((t) => void app.actions.saveToLibrary(t)),
    });
  }
  const owned = tracks.filter(inLibrary);
  if (owned.length) {
    if (one && app.downloads.isDownloaded(one.id)) {
      items.push({
        label: "Remove download",
        icon: <Download size={ICON} />,
        onSelect: () => void app.downloads.remove(one.id),
      });
    } else if (isTauriRuntime() || app.session.account?.isDemo) {
      items.push(downloadItem(app, async () => owned));
    }
  }
  if (options.remove) {
    items.push({ label: options.remove.label, icon: <ListMinus size={ICON} />, onSelect: options.remove.run });
  }
  items.push(null);

  if (one && canHide(app)) {
    items.push({
      label: "Don't play again",
      icon: <Ban size={ICON} />,
      onSelect: () => void hideTrack(app, one),
    });
  }
  if (one && inLibrary(one) && canDelete(app)) {
    items.push({
      label: "Delete from library",
      icon: <Trash2 size={ICON} />,
      danger: true,
      onSelect: () => app.ui.requestDelete(one),
    });
  }
  return items;
}

export async function hideTrack(app: CadenceApp, track: Track): Promise<void> {
  try {
    await app.companion.blockTrack(track);
    app.ui.showToast(`${track.title} will not be played again`, {
      label: "Undo",
      run: () => void app.companion.unblock({ kind: "track", key: track.id }),
    });
  } catch (err) {
    app.ui.showToast(errorMessage(err, "Could not hide the song"));
  }
}

export async function hideArtist(app: CadenceApp, name: string): Promise<void> {
  try {
    const items = await app.companion.blockArtist(name);
    const item = items.find((i) => i.kind === "artist" && i.label.toLowerCase() === name.toLowerCase());
    app.ui.showToast(`${name} will not be played again`, {
      label: "Undo",
      run: () => void app.companion.unblock({ kind: "artist", key: item?.key ?? name.toLowerCase() }),
    });
  } catch (err) {
    app.ui.showToast(errorMessage(err, "Could not hide the artist"));
  }
}

export interface CollectionMenu {
  /** The songs, loaded when an item is chosen. */
  tracks: Source;
  play: (shuffle: boolean) => void;
  radio?: () => void;
  artist?: string;
  playlist?: PlaylistSummary;
  hideArtist?: string;
  album?: AlbumCard;
  /** What the album's own answer says about it, see `TrackActions.isAlbumLiked`. */
  albumHint?: boolean;
}

/** Albums, artists, mixes and playlists, with what applies to each. */
export function collectionMenu(app: CadenceApp, target: CollectionMenu): MenuEntry[] {
  const items: MenuEntry[] = [
    { label: "Play", icon: <Play size={ICON} />, onSelect: () => target.play(false) },
    { label: "Shuffle", icon: <Shuffle size={ICON} />, onSelect: () => target.play(true) },
    playNextItem(app, target.tracks),
    addToQueueItem(app, target.tracks),
  ];
  if (target.radio) items.push({ label: "Start radio", icon: <Radio size={ICON} />, onSelect: target.radio });
  items.push(addToPlaylistItem(app, target.tracks));
  const { album, albumHint } = target;
  if (album && canLikeAlbum(app, album.id)) {
    const liked = app.actions.isAlbumLiked(album.id, albumHint);
    items.push({
      label: liked ? "Unlike" : "Like",
      icon: <Heart size={ICON} fill={liked ? "currentColor" : "none"} />,
      onSelect: () => void app.actions.toggleAlbumStar(album, albumHint),
    });
  }
  items.push(null);
  if (target.artist && hasArtistPage(app, target.artist)) {
    const name = target.artist;
    items.push({
      label: "Go to artist",
      icon: <User size={ICON} />,
      onSelect: () => app.router.navigate({ view: "artist", name }),
    });
  }
  if (isTauriRuntime() || app.session.account?.isDemo) items.push(downloadItem(app, target.tracks));
  items.push(null);
  if (target.hideArtist && canHide(app)) {
    const name = target.hideArtist;
    items.push({ label: "Don't play again", icon: <Ban size={ICON} />, onSelect: () => void hideArtist(app, name) });
  }
  if (target.playlist) {
    const playlist = target.playlist;
    items.push(
      {
        label: "Rename",
        icon: <Pencil size={ICON} />,
        onSelect: () => app.ui.openDialog({ kind: "rename-playlist", playlist }),
      },
      {
        label: "Delete playlist",
        icon: <Trash2 size={ICON} />,
        danger: true,
        onSelect: () => app.ui.openDialog({ kind: "delete-playlist", playlist }),
      }
    );
  }
  return items;
}
