import { useState } from "react";
import { Ellipsis, Play, Radio, User } from "lucide-react";
import { useApp, useCompanion, usePageState } from "../../state/CadenceContext";
import type { AlbumCard, ArtistProfile, Release, Track } from "../../types/cadence";
import { plural } from "../../lib/format";
import { collectionMenu } from "../menus/actions";
import { SongTable } from "../table/SongTable";
import { Button, IconButton } from "../ui/Button";
import { EmptyState, Notice } from "../ui/feedback";
import { openMenu } from "../ui/menuStore";
import { ArtistTile, AlbumTile, CardGrid, CollectionHeader, ReleaseTile, Section } from "./parts";
import { useLoad } from "./useLoad";

/** Plain Navidrome has no artist pages: the library's own songs and albums stand in. */
async function fromLibrary(app: ReturnType<typeof useApp>, name: string): Promise<ArtistProfile> {
  await app.library.loadSongs();
  const needle = name.toLowerCase();
  const mine = app.library.store.get().songs.filter((t) => t.artist.toLowerCase() === needle);
  const card = app.library.store.get().artists.find((a) => a.name.toLowerCase() === needle);
  return {
    name,
    picture_url: card?.artwork_url ?? null,
    genres: [],
    fans: 0,
    in_library: mine.length > 0,
    blocked: false,
    plays: mine.reduce((sum, t) => sum + (t.play_count ?? 0), 0),
    library_tracks: mine,
    top_tracks: [],
    releases: [],
    related_artists: [],
  };
}

/** On the artist's own page an album says what it is and when, like the releases beside it. */
const dated = (album: AlbumCard) => (album.year ? `Album, ${album.year}` : "Album");

/** Says whether a library song is one of these, whatever id each list knows it by. */
function among(songs: Track[]): (track: Track) => boolean {
  const ids = new Set(songs.flatMap((t) => [t.id, t.navidrome_id ?? t.id]));
  const titles = new Set(songs.map((t) => t.title.trim().toLowerCase()));
  return (t) =>
    ids.has(t.id) || ids.has(t.navidrome_id ?? t.id) || titles.has(t.title.trim().toLowerCase());
}

/** Five songs of one list, or all of it. `skip` keeps the five from repeating another list. */
function Songs({ title, tracks, skip }: { title: string; tracks: Track[]; skip?: (track: Track) => boolean }) {
  const app = useApp();
  const [all, setAll] = usePageState(`all:${title}`, false);
  const first = (skip ? tracks.filter((t) => !skip(t)) : tracks).slice(0, 5);
  const shown = all ? tracks : first;
  // Playing carries on past what is shown, without repeating it.
  const order = all ? tracks : [...first, ...tracks.filter((t) => !first.includes(t))];
  return (
    <Section
      title={title}
      action={
        all || tracks.length > first.length ? (
          <Button small variant="ghost" onClick={() => setAll(!all)}>
            {all ? "Show fewer" : `Show all ${tracks.length}`}
          </Button>
        ) : null
      }
    >
      {shown.length ? (
        <SongTable
          label={title}
          tracks={shown}
          secondLine="album"
          columns={["plays", "duration"]}
          header={false}
          saveButtons={tracks.some((t) => !app.actions.isInLibrary(t))}
          onPlay={(position) => app.playback.playTracks(order, position, { contextTitle: title })}
        />
      ) : (
        <p className="faint">These are all among the top songs.</p>
      )}
    </Section>
  );
}

export function ArtistPage({ name }: { name: string }) {
  const app = useApp();
  const { has, artist } = useCompanion();
  const [profile, setProfile] = useState<ArtistProfile | null>(null);
  const { error, loading, reload } = useLoad(name, async () => {
    const found = has("artist_pages") ? await artist(name) : await fromLibrary(app, name);
    setProfile(found);
    return found;
  });

  const mine = profile?.library_tracks ?? [];
  const top = profile?.top_tracks ?? [];
  const songs = mine.length ? mine : top;
  const releases: Release[] = profile?.releases ?? [];
  const albums = app.library.store.get().albums.filter((a) => a.artist.toLowerCase() === name.toLowerCase());
  const radio = () => void app.playback.startArtistRadio(name);
  const play = (shuffle: boolean) => {
    if (songs.length) app.playback.playTracks(songs, 0, { contextTitle: name, shuffle });
    else radio();
  };
  const meta = [
    profile?.genres.slice(0, 3).join(", "),
    profile?.fans ? `${profile.fans.toLocaleString("en-CA")} fans` : null,
    profile?.plays ? `${plural(profile.plays, "play")} by you` : null,
    profile?.blocked ? "Hidden: never played by itself" : null,
  ].filter(Boolean);

  return (
    <div className="page artist-page">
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
            <Button variant="primary" onClick={() => play(false)} disabled={!profile}>
              <Play size={16} fill="currentColor" /> Play
            </Button>
            <Button onClick={radio} disabled={!profile}>
              <Radio size={16} /> Radio
            </Button>
            <IconButton
              label="More for this artist"
              aria-haspopup="menu"
              onClick={(event) =>
                openMenu(
                  event,
                  `Actions for ${name}`,
                  collectionMenu(app, { tracks: async () => songs, play, radio, hideArtist: name })
                )
              }
            >
              <Ellipsis size={18} />
            </IconButton>
          </>
        }
      />
      {error ? <Notice onRetry={reload}>{error}</Notice> : null}
      {!profile ? (
        loading ? <p className="faint">Loading</p> : null
      ) : (
        <>
          {top.length || mine.length ? (
            <div className={`artist-songs${top.length && mine.length ? " is-pair" : ""}`}>
              {top.length ? <Songs title="Top songs" tracks={top} /> : null}
              {mine.length ? (
                <Songs title="In your library" tracks={mine} skip={top.length ? among(top) : undefined} />
              ) : null}
            </div>
          ) : null}
          {releases.length ? (
            <Section title="Releases">
              <CardGrid items={releases} render={(r) => {
                const owned = albums.find((a) => a.id === r.id);
                return owned ? (
                  <AlbumTile key={r.id} album={owned} subtitle={dated(owned)} />
                ) : (
                  <ReleaseTile key={r.id} release={r} />
                );
              }} />
            </Section>
          ) : albums.length ? (
            <Section title="Albums">
              <CardGrid items={albums} render={(a) => <AlbumTile key={a.id} album={a} subtitle={dated(a)} />} />
            </Section>
          ) : null}
          {profile.related_artists.length ? (
            <Section title="Similar artists">
              <CardGrid oneRow items={profile.related_artists} render={(a) => <ArtistTile key={a.id} artist={a} subtitle={a.reason} />} />
            </Section>
          ) : null}
          {!top.length && !mine.length && !releases.length && !albums.length ? (
            <EmptyState icon={<User size={32} />} title={`Nothing by ${name} yet`}>
              None of their songs are in your library.
            </EmptyState>
          ) : null}
        </>
      )}
    </div>
  );
}
