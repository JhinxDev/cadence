import { useEffect } from "react";
import { Ellipsis, Play, Radio, Shuffle, User } from "lucide-react";
import { useApp, usePageState } from "../../state/CadenceContext";
import type { ArtistSongs } from "../../state/artists";
import type { AlbumCard, ArtistProfile, Release, Track } from "../../types/cadence";
import { useStoreSelector } from "../../lib/store";
import { plural } from "../../lib/format";
import { collectionMenu } from "../menus/actions";
import { SongTable } from "../table/SongTable";
import { Button, IconButton } from "../ui/Button";
import { EmptyState, Notice } from "../ui/feedback";
import { openMenu } from "../ui/menuStore";
import { ArtistTile, AlbumTile, CardGrid, CollectionHeader, ReleaseTile, Section } from "./parts";
import { useLoad } from "./useLoad";

/** Songs shown before the rest is asked for. */
const FIRST_SONGS = 10;

/** On the artist's own page an album says what it is and when, like the releases beside it. */
const dated = (album: AlbumCard) => (album.year ? `Album, ${album.year}` : "Album");

/** Every song by the artist: a first few, or the whole list. */
function Songs({ name, list }: { name: string; list: ArtistSongs | undefined }) {
  const app = useApp();
  const [all, setAll] = usePageState("allSongs", false);
  const songs = list?.songs ?? [];
  const shown = all ? songs : songs.slice(0, FIRST_SONGS);
  if (!songs.length) {
    return list?.loading ? <p className="faint section">Finding their songs</p> : null;
  }

  // Playing carries on past the rows that are shown.
  const play = (position: number, ordered: Track[]) =>
    app.playArtistSongs(name, all ? ordered : [...ordered, ...songs.slice(ordered.length)], position);

  return (
    <Section
      title="Songs"
      action={
        <div className="section-actions">
          {list?.loading ? (
            <span className="faint" role="status">
              Finding more songs
            </span>
          ) : null}
          {songs.length > FIRST_SONGS ? (
            <Button small variant="ghost" aria-expanded={all} onClick={() => setAll(!all)}>
              {all ? "Show fewer" : `See all ${songs.length}`}
            </Button>
          ) : null}
        </div>
      }
    >
      <SongTable
        key={all ? "all" : "first"}
        label="Songs"
        tracks={shown}
        // A bare play count needs its heading, which only the whole list has.
        columns={all ? ["album", "plays", "duration"] : ["album", "duration"]}
        header={all}
        ownArtist={name}
        saveButtons={songs.some((t) => !app.actions.isInLibrary(t))}
        onPlay={play}
      />
    </Section>
  );
}

export function ArtistPage({ name }: { name: string }) {
  const app = useApp();
  const list = useStoreSelector(app.artists.store, () => app.artists.getSongs(name));
  const {
    data: profile,
    error,
    loading,
    reload,
  } = useLoad<ArtistProfile>(
    name,
    () => app.artists.loadProfile(name),
    () => app.artists.getProfile(name)
  );
  // The store keeps what arrives, and the error when nothing does.
  const loadSongs = () => void app.artists.refresh(name).catch(() => {});
  useEffect(loadSongs, [app, name]);

  const songs = list?.songs ?? [];
  const releases: Release[] = profile?.releases ?? [];
  const related = profile?.related_artists ?? [];
  const albums = useStoreSelector(app.library.store, (s) => s.albums).filter(
    (a) => a.artist.toLowerCase() === name.toLowerCase()
  );
  const plays = profile?.plays || songs.reduce((sum, t) => sum + (t.play_count ?? 0), 0);
  const play = (shuffle: boolean) => void app.playArtist(name, shuffle);
  const radio = () => void app.playback.startArtistRadio(name);
  const meta = [
    profile?.genres.slice(0, 3).join(", "),
    profile?.fans ? `${profile.fans.toLocaleString("en-CA")} fans` : null,
    plays ? `${plural(plays, "play")} by you` : null,
    profile?.blocked ? "Hidden: never played by itself" : null,
  ].filter(Boolean);
  const problem = error ?? (songs.length ? null : list?.error);
  const retry = () => {
    reload();
    loadSongs();
  };

  return (
    <div className="page">
      <CollectionHeader
        cover={profile?.picture_url}
        kind="artist"
        round
        title={name}
        meta={meta.map((part) => (
          <span key={String(part)}>{part}</span>
        ))}
        actions={
          <>
            <Button variant="primary" onClick={() => play(false)}>
              <Play size={16} fill="currentColor" /> Play
            </Button>
            <Button onClick={() => play(true)}>
              <Shuffle size={16} /> Shuffle
            </Button>
            <Button onClick={radio}>
              <Radio size={16} /> Radio
            </Button>
            <IconButton
              label="More for this artist"
              aria-haspopup="menu"
              onClick={(event) =>
                openMenu(
                  event,
                  `Actions for ${name}`,
                  collectionMenu(app, {
                    tracks: () => app.artists.allSongs(name),
                    play,
                    radio,
                    hideArtist: name,
                  })
                )
              }
            >
              <Ellipsis size={18} />
            </IconButton>
          </>
        }
      />
      {problem ? <Notice onRetry={retry}>{problem}</Notice> : null}
      <Songs name={name} list={list} />
      {releases.length ? (
        <Section title="Releases">
          <CardGrid
            items={releases}
            render={(r) => {
              const owned = albums.find((a) => a.id === r.id);
              return owned ? (
                <AlbumTile key={r.id} album={owned} subtitle={dated(owned)} />
              ) : (
                <ReleaseTile key={r.id} release={r} />
              );
            }}
          />
        </Section>
      ) : albums.length ? (
        <Section title="Albums">
          <CardGrid items={albums} render={(a) => <AlbumTile key={a.id} album={a} subtitle={dated(a)} />} />
        </Section>
      ) : null}
      {related.length ? (
        <Section title="Similar artists">
          <CardGrid oneRow items={related} render={(a) => <ArtistTile key={a.id} artist={a} subtitle={a.reason} />} />
        </Section>
      ) : null}
      {!songs.length && !releases.length && !albums.length && !loading && !list?.loading && !problem ? (
        <EmptyState icon={<User size={32} />} title={`Nothing by ${name} yet`}>
          None of their songs are in your library.
        </EmptyState>
      ) : null}
    </div>
  );
}
