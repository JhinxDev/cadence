import { Ellipsis, Play, Radio, Shuffle } from "lucide-react";
import { useApp, useLibrary } from "../../state/CadenceContext";
import type { AlbumCard, AlbumDetail, Release, Track } from "../../types/cadence";
import { formatDate, formatTotal, plural } from "../../lib/format";
import { collectionMenu, hasArtistPage } from "../menus/actions";
import { SongTable } from "../table/SongTable";
import { Button, IconButton } from "../ui/Button";
import { EmptyState, Notice } from "../ui/feedback";
import { openMenu } from "../ui/menuStore";
import { AlbumHeart, CollectionHeader, releaseCard } from "./parts";
import { useLoad } from "./useLoad";

interface Shown {
  title: string;
  artist: string;
  artwork: string | null | undefined;
  year?: number | null;
  genre?: string | null;
  released?: string | null;
}

/** One album or release: its header and its songs. */
function Record({
  shown,
  album,
  likedHint,
  tracks,
  loading,
  error,
  reload,
}: {
  shown: Shown;
  /** As the liked list holds it. */
  album: AlbumCard;
  likedHint?: boolean;
  tracks: Track[] | null;
  loading: boolean;
  error: string | null;
  reload: () => void;
}) {
  const app = useApp();
  const songs = tracks ?? [];
  const play = (shuffle: boolean) => {
    if (songs.length) app.playback.playTracks(songs, 0, { contextTitle: shown.title, contextKind: "album", shuffle });
  };
  const radio = () => {
    if (songs.length) app.playback.startRadio(songs[0], app.settings.get().preferredRadioMode, `${shown.title} radio`);
  };
  const seconds = songs.reduce((sum, t) => sum + t.duration_sec, 0);
  const discs = new Set(songs.map((t) => t.disc_number ?? 1)).size;
  const missing = songs.filter((t) => !app.actions.isInLibrary(t)).length;

  return (
    <div className="page">
      <CollectionHeader
        cover={shown.artwork}
        kind="album"
        title={shown.title}
        meta={
          <>
            {hasArtistPage(app, shown.artist) ? (
              <button type="button" className="link strong" onClick={() => app.router.navigate({ view: "artist", name: shown.artist })}>
                {shown.artist}
              </button>
            ) : (
              <strong>{shown.artist}</strong>
            )}
            {[
              shown.released ? formatDate(shown.released) : shown.year,
              songs.length ? plural(songs.length, "song") : null,
              seconds ? formatTotal(seconds) : null,
              shown.genre,
              missing && missing === songs.length ? "Not in your library" : null,
            ]
              .filter(Boolean)
              .map((part) => (
                <span key={String(part)}>{part}</span>
              ))}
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
            <AlbumHeart album={album} hint={likedHint} />
            <IconButton
              label="More for this album"
              aria-haspopup="menu"
              onClick={(event) =>
                openMenu(
                  event,
                  `Actions for ${shown.title}`,
                  collectionMenu(app, {
                    tracks: async () => songs,
                    play,
                    artist: shown.artist,
                    album,
                    albumHint: likedHint,
                  })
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
          label={shown.title}
          tracks={songs}
          lead="number"
          numberOf={(t, i) => (t.track_number ? (discs > 1 ? (t.disc_number ?? 1) * 100 + t.track_number : t.track_number) : i + 1)}
          columns={["plays", "duration"]}
          ownArtist={shown.artist}
          splitAt={1000}
          context={{ title: shown.title, kind: "album" }}
          saveButtons={missing > 0}
        />
      ) : loading ? (
        <p className="faint">Loading the songs</p>
      ) : error ? null : (
        <EmptyState title="No songs here">The server lists no songs for this album.</EmptyState>
      )}
    </div>
  );
}

export function AlbumPage({ album }: { album: AlbumCard }) {
  const { loadAlbumTracks, getCachedAlbumTracks, albums } = useLibrary();
  const { data, error, loading, reload } = useLoad<Track[]>(
    album.id,
    () => loadAlbumTracks(album.id),
    () => getCachedAlbumTracks(album.id)
  );
  // A card made from a song only knows the title; the library knows the rest.
  const full = albums.find((a) => a.id === album.id) ?? album;
  return (
    <Record
      album={{ ...full, song_count: full.song_count || (data?.length ?? 0), year: full.year ?? data?.[0]?.year }}
      shown={{
        title: full.title,
        artist: full.artist,
        artwork: full.artwork_url,
        year: full.year ?? data?.[0]?.year,
        genre: full.genre ?? data?.[0]?.genre,
      }}
      tracks={data}
      loading={loading}
      error={error}
      reload={reload}
    />
  );
}

export function ReleasePage({ release }: { release: Release }) {
  const app = useApp();
  const {
    data: detail,
    error,
    loading,
    reload,
  } = useLoad<AlbumDetail>(
    release.id,
    () => app.library.loadRelease(release.id),
    () => app.library.getCachedRelease(release.id)
  );
  return (
    <Record
      album={releaseCard(release, detail?.artwork_url ?? release.artwork_url)}
      likedHint={detail?.is_starred}
      shown={{
        title: release.title,
        artist: release.artist,
        artwork: detail?.artwork_url ?? release.artwork_url,
        released: release.release_date,
        genre: detail?.genre,
      }}
      tracks={detail?.tracks ?? null}
      loading={loading}
      error={error}
      reload={reload}
    />
  );
}
