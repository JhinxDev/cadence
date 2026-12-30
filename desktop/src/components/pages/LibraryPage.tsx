import React, { useDeferredValue, useMemo } from "react";
import { Disc3, ListMusic, Plus, User } from "lucide-react";
import { useLibrary, usePageState, useUiActions } from "../../state/CadenceContext";
import { sortAlbums, sortArtists, type AlbumSort, type ArtistSort } from "../../state/sort";
import { plural } from "../../lib/format";
import { Button } from "../ui/Button";
import { Tabs } from "../ui/controls";
import { EmptyState } from "../ui/feedback";
import { LibrarySongs } from "./LibrarySongs";
import {
  AlbumTile,
  ArtistTile,
  CardGrid,
  FilterField,
  includes,
  MoreOnScroll,
  PageHeader,
  PlaylistTile,
  SortSelect,
} from "./parts";

export type LibraryTab = "playlists" | "albums" | "artists" | "songs";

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

export function LibraryPage() {
  const library = useLibrary();
  const ui = useUiActions();
  const [tab, setTab] = usePageState<LibraryTab>("tab", "playlists");
  const [filter, setFilter] = usePageState("filter", "");
  const needle = useDeferredValue(filter.trim().toLowerCase());

  const sortedAlbums = useMemo(() => sortAlbums(library.albums, library.albumSort), [library.albums, library.albumSort]);
  const sortedArtists = useMemo(
    () => sortArtists(library.artists, library.artistSort),
    [library.artists, library.artistSort]
  );
  const playlists = library.playlists.filter((p) => !needle || includes(needle, p.name));
  const albums = sortedAlbums.filter((a) => !needle || includes(needle, a.title, a.artist, a.genre));
  const artists = sortedArtists.filter((a) => !needle || includes(needle, a.name));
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
              <SortSelect value={library.albumSort} options={ALBUM_SORTS} onChange={library.setAlbumSort} />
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
              <SortSelect<ArtistSort>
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
          <LibrarySongs filter={filter} />
        )}
      </div>
    </div>
  );
}
