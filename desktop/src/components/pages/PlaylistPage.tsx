import { Ellipsis, ListMusic, Play, Radio, Shuffle } from "lucide-react";
import { useApp, useLibrary } from "../../state/CadenceContext";
import type { PlaylistSummary, Track } from "../../types/cadence";
import { formatTotal, plural } from "../../lib/format";
import { collectionMenu } from "../menus/actions";
import { SongTable } from "../table/SongTable";
import { Button, IconButton } from "../ui/Button";
import { EmptyState, Notice } from "../ui/feedback";
import { openMenu } from "../ui/menuStore";
import { CollectionHeader } from "./parts";
import { useLoad } from "./useLoad";

export function PlaylistPage({ playlist }: { playlist: PlaylistSummary }) {
  const app = useApp();
  const { playlists, playlistTracks, loadPlaylistTracks, reorderPlaylist, removeFromPlaylist, addToPlaylist } =
    useLibrary();
  const { error, loading, reload } = useLoad<Track[]>(playlist.id, () => loadPlaylistTracks(playlist.id));
  const current = playlists.find((p) => p.id === playlist.id) ?? playlist;
  const songs = playlistTracks[playlist.id] ?? [];
  const context = { title: current.name, kind: "playlist" as const };

  const play = (shuffle: boolean) => {
    if (songs.length) app.playback.playTracks(songs, 0, { contextTitle: current.name, contextKind: "playlist", shuffle });
  };
  const radio = () => {
    const seed = songs[Math.floor(Math.random() * songs.length)];
    if (seed) app.playback.startRadio(seed, app.settings.get().preferredRadioMode, `${current.name} radio`);
  };

  const reorder = (from: number, to: number) => {
    const next = [...songs];
    const [moved] = next.splice(from, 1);
    next.splice(to, 0, moved);
    void reorderPlaylist(playlist.id, next);
  };

  const remove = async (indexes: number[]) => {
    const before = songs;
    // From the end, so the earlier rows keep their numbers on the server.
    let removed = 0;
    for (const index of [...indexes].sort((a, b) => b - a)) {
      if (!(await removeFromPlaylist(playlist.id, index))) break;
      removed += 1;
    }
    if (!removed) return;
    const what = removed === 1 ? before[indexes[0]]?.title ?? "the song" : `${removed} songs`;
    app.ui.showToast(`Removed ${what} from the playlist`, {
      label: "Undo",
      run: () => void reorderPlaylist(playlist.id, before),
    });
  };

  return (
    <div className="page">
      <CollectionHeader
        cover={current.artworkUrl}
        kind="playlist"
        title={current.name}
        meta={
          <>
            <span>{plural(songs.length || current.songCount, "song")}</span>
            <span>{formatTotal(songs.length ? songs.reduce((s, t) => s + t.duration_sec, 0) : current.durationSec)}</span>
          </>
        }
        actions={
          <>
            <Button variant="primary" onClick={() => play(false)} disabled={!songs.length}>
              <Play size={16} fill="currentColor" /> Play
            </Button>
            <Button onClick={() => play(true)} disabled={!songs.length}>
              <Shuffle size={16} /> Shuffle
            </Button>
            <Button onClick={radio} disabled={!songs.length}>
              <Radio size={16} /> Radio
            </Button>
            <IconButton
              label="More for this playlist"
              aria-haspopup="menu"
              onClick={(event) =>
                openMenu(
                  event,
                  `Actions for ${current.name}`,
                  collectionMenu(app, { tracks: async () => songs, play, playlist: current })
                )
              }
            >
              <Ellipsis size={18} />
            </IconButton>
          </>
        }
      />
      {error ? <Notice onRetry={reload}>{error}</Notice> : null}
      {songs.length ? (
        <SongTable
          label={current.name}
          tracks={songs}
          columns={["album", "plays", "added", "duration"]}
          context={context}
          onReorder={reorder}
          onRemove={(indexes) => void remove(indexes)}
          removeLabel="Remove from this playlist"
          onDropSongs={(tracks) => void addToPlaylist(playlist.id, tracks)}
        />
      ) : loading ? (
        <p className="faint">Loading the songs</p>
      ) : error ? null : (
        <EmptyState icon={<ListMusic size={32} />} title="This playlist is empty">
          Drag songs onto it in the sidebar, or use Add to playlist in a song's menu.
        </EmptyState>
      )}
    </div>
  );
}
