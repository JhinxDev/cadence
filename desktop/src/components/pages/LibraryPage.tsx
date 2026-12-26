import React, { useDeferredValue, useEffect, useMemo } from "react";
import { Disc3, Download, Heart, ListMusic, Music, Plus, Shuffle, User } from "lucide-react";
import {
  useApp,
  useDownloads,
  useLibrary,
  usePageState,
  useSession,
  useUiActions,
} from "../../state/CadenceContext";
import type { AlbumSort, ArtistSort, SongSort } from "../../state/sort";
import type { CachedTrackRecord, Track } from "../../types/cadence";
import { plural } from "../../lib/format";
import type { SortKey, TableSort } from "../table/tableModel";
import { SongTable } from "../table/SongTable";
import { Button } from "../ui/Button";
import { Segmented, Tabs } from "../ui/controls";
import { EmptyState, Notice } from "../ui/feedback";
import { AlbumTile, ArtistTile, CardGrid, FilterField, MoreOnScroll, PageHeader, PlaylistTile } from "./parts";

export type LibraryTab = "playlists" | "albums" | "artists" | "songs";
type SongSet = "all" | "liked" | "downloaded";

const TABS: Array<{ value: LibraryTab; label: string }> = [
  { value: "playlists", label: "Playlists" },
  { value: "albums", label: "Albums" },
  { value: "artists", label: "Artists" },
  { value: "songs", label: "Songs" },
];
const ALBUM_SORTS: Array<[AlbumSort, string]> = [
  ["name", "Title"],
  ["artist", "Artist"],
  ["year", "Year"],
  ["added", "Recently added"],
  ["played", "Recently played"],
  ["plays", "Most played"],
];

const includes = (needle: string, ...values: Array<string | null | undefined>) =>
  values.some((v) => v?.toLowerCase().includes(needle));

function Sort<T extends string>({
  value,
  options,
  onChange,
}: {
  value: T;
  options: Array<[T, string]>;
  onChange: (value: T) => void;
}) {
  return (
    <label className="sort">
      <span className="faint">Sort by</span>
      <select className="select" value={value} onChange={(e) => onChange(e.target.value as T)}>
        {options.map(([key, label]) => (
          <option key={key} value={key}>
            {label}
          </option>
        ))}
      </select>
    </label>
  );
}

/** A downloaded song as the lists know songs, so it can be shown and played without a server. */
function fromRecord(record: CachedTrackRecord): Track {
  const fromCatalog = record.id.startsWith("ext:");
  return {
    id: record.id,
    title: record.title,
    artist: record.artist,
    album: record.album,
    duration_sec: record.durationSec,
    artwork_url: record.artworkUrl,
    source: fromCatalog ? "discovery" : "library",
    in_library: !fromCatalog,
    is_preview: false,
    is_starred: false,
    gain_db: record.gainDb,
  };
}

function Songs({ filter }: { filter: string }) {
  const app = useApp();
  const { account } = useSession();
  const { songs, songsStatus, loadSongs, starredTracks, songSort, setSongSort } = useLibrary();
  const { cachedTracks } = useDownloads();
  const [set, setSet] = usePageState<SongSet>("set", "all");
  const [reversed, setReversed] = usePageState("reversed", false);

  useEffect(() => {
    void loadSongs();
  }, [loadSongs]);

  const source = useMemo(() => {
    if (set === "liked") return starredTracks;
    if (set === "downloaded") {
      const known = new Map(app.library.store.get().starredTracks.map((t) => [t.id, t]));
      for (const t of app.library.store.get().songs) known.set(t.id, t);
      return cachedTracks.map((c) => known.get(c.id) ?? fromRecord(c));
    }
    return songs;
  }, [app, set, songs, starredTracks, cachedTracks]);
  const needle = useDeferredValue(filter.trim().toLowerCase());
  const shown = useMemo(
    () => (needle ? source.filter((t) => includes(needle, t.title, t.artist, t.album)) : source),
    [source, needle]
  );
  const sort: TableSort = { key: (songSort === "year" ? "album" : songSort) as SortKey, reversed };
  const changeSort = (next: TableSort | null) => {
    if (!next) return;
    setReversed(next.reversed);
    setSongSort(next.key as SongSort);
  };
  const title = set === "liked" ? "Liked songs" : set === "downloaded" ? "Downloads" : "All songs";

  return (
    <>
      <div className="toolbar">
        <Segmented
          label="Which songs"
          options={[
            { value: "all", label: "All songs" },
            { value: "liked", label: "Liked" },
            { value: "downloaded", label: "Downloaded" },
          ]}
          value={set}
          onChange={setSet}
        />
        <span className="faint toolbar-count">{plural(shown.length, "song")}</span>
        <Button
          small
          disabled={!shown.length}
          onClick={() => app.playback.playTracks(shown, 0, { contextTitle: title, shuffle: true })}
        >
          <Shuffle size={14} /> Shuffle
        </Button>
      </div>
      {set === "all" && songsStatus === "error" ? (
        <Notice onRetry={() => void loadSongs(true)}>Could not load your songs.</Notice>
      ) : null}
      {shown.length ? (
        <SongTable
          key={set}
          label={title}
          tracks={shown}
          columns={["album", "plays", "added", "duration"]}
          sort={sort}
          onSortChange={changeSort}
          ownOrder={false}
          context={{ title, kind: "list" }}
        />
      ) : needle ? (
        <EmptyState title="No song matches">Try a shorter word.</EmptyState>
      ) : set === "liked" ? (
        <EmptyState icon={<Heart size={32} />} title="No liked songs yet">
          Press the heart on a song and it appears here.
        </EmptyState>
      ) : set === "downloaded" ? (
        <EmptyState icon={<Download size={32} />} title="Nothing downloaded">
          {account?.isDemo
            ? "Demo mode cannot download songs."
            : "Choose Download in a song's menu to keep it on this computer."}
        </EmptyState>
      ) : (
        <EmptyState icon={<Music size={32} />} title={songsStatus === "loading" ? "Loading your songs" : "No songs yet"}>
          {songsStatus === "loading" ? null : "Add music to your server, then it shows up here."}
        </EmptyState>
      )}
    </>
  );
}

export function LibraryPage() {
  const library = useLibrary();
  const ui = useUiActions();
  const [tab, setTab] = usePageState<LibraryTab>("tab", "playlists");
  const [filter, setFilter] = usePageState("filter", "");
  const needle = useDeferredValue(filter.trim().toLowerCase());

  const playlists = library.playlists.filter((p) => !needle || includes(needle, p.name));
  const albums = library.sortedAlbums.filter((a) => !needle || includes(needle, a.title, a.artist, a.genre));
  const artists = library.sortedArtists.filter((a) => !needle || includes(needle, a.name));
  const waiting = library.isLoading ? "Loading your library" : null;

  const nothing = (icon: React.ReactNode, title: string, text: string) =>
    needle ? (
      <EmptyState title="Nothing matches">Try a shorter word.</EmptyState>
    ) : (
      <EmptyState icon={icon} title={waiting ?? title}>
        {waiting ? null : text}
      </EmptyState>
    );

  return (
    <div className="page">
      <PageHeader title="Library">
        <FilterField value={filter} onChange={setFilter} label={`Filter ${tab}`} />
      </PageHeader>
      <Tabs label="Library" options={TABS} value={tab} onChange={setTab} />

      <div className="tab-panel" role="tabpanel">
        {tab === "playlists" ? (
          <>
            <div className="toolbar">
              <span className="faint toolbar-count">{plural(playlists.length, "playlist")}</span>
              <Button small onClick={() => ui.openDialog({ kind: "new-playlist", tracks: [] })}>
                <Plus size={14} /> New playlist
              </Button>
            </div>
            {playlists.length ? (
              <CardGrid items={playlists} render={(p) => <PlaylistTile key={p.id} playlist={p} />} />
            ) : (
              nothing(<ListMusic size={32} />, "No playlists yet", "Make one, then drag songs onto it.")
            )}
          </>
        ) : tab === "albums" ? (
          <>
            <div className="toolbar">
              <span className="faint toolbar-count">{plural(albums.length, "album")}</span>
              <Sort value={library.albumSort} options={ALBUM_SORTS} onChange={library.setAlbumSort} />
            </div>
            {albums.length ? (
              <MoreOnScroll
                items={albums}
                render={(shown) => <CardGrid items={shown} render={(a) => <AlbumTile key={a.id} album={a} />} />}
              />
            ) : (
              nothing(<Disc3 size={32} />, "No albums yet", "Add music to your server, then it shows up here.")
            )}
          </>
        ) : tab === "artists" ? (
          <>
            <div className="toolbar">
              <span className="faint toolbar-count">{plural(artists.length, "artist")}</span>
              <Sort<ArtistSort>
                value={library.artistSort}
                options={[
                  ["name", "Name"],
                  ["albums", "Most albums"],
                ]}
                onChange={library.setArtistSort}
              />
            </div>
            {artists.length ? (
              <MoreOnScroll
                items={artists}
                render={(shown) => <CardGrid items={shown} render={(a) => <ArtistTile key={a.id} artist={a} />} />}
              />
            ) : (
              nothing(<User size={32} />, "No artists yet", "Add music to your server, then it shows up here.")
            )}
          </>
        ) : (
          <Songs filter={filter} />
        )}
      </div>
    </div>
  );
}
