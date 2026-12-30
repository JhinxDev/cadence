/* The Songs tab of the library: every song, what was liked, and what is kept on this computer. */
import { useDeferredValue, useEffect, useMemo, useRef } from "react";
import { Download, Heart, Music, Shuffle } from "lucide-react";
import { useApp, useDownloads, useLibrary, usePageState, useSession } from "../../state/CadenceContext";
import type { LikedSort, SongSort } from "../../state/sort";
import type { AlbumCard, CachedTrackRecord, Track } from "../../types/cadence";
import { plural } from "../../lib/format";
import type { SortKey, TableSort } from "../table/tableModel";
import { SongTable } from "../table/SongTable";
import { Button } from "../ui/Button";
import { Segmented } from "../ui/controls";
import { EmptyState, Notice } from "../ui/feedback";
import { AlbumTile, CardGrid, includes, Section, SortSelect, useCardsPerRow } from "./parts";

type SongSet = "all" | "liked" | "downloaded";

const LIKED_SORTS: Array<[LikedSort, string]> = [
  ["recent", "Recently liked"],
  ["title", "Title"],
  ["artist", "Artist"],
  ["album", "Album"],
  ["added", "Recently added"],
  ["plays", "Most played"],
  ["duration", "Length"],
];

const columnOf = (sort: SongSort): SortKey => (sort === "year" ? "album" : sort) as SortKey;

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

/** One row of covers until the rest is asked for. */
function LikedAlbums({ albums }: { albums: AlbumCard[] }) {
  const ref = useRef<HTMLDivElement>(null);
  const fit = useCardsPerRow(ref);
  const [all, setAll] = usePageState("likedAlbums", false);
  return (
    <div ref={ref}>
      <Section
        title="Albums"
        action={
          albums.length > fit ? (
            <Button small variant="ghost" aria-expanded={all} onClick={() => setAll(!all)}>
              {all ? "Show fewer" : `See all ${albums.length}`}
            </Button>
          ) : null
        }
      >
        <CardGrid oneRow={!all} items={albums} render={(a) => <AlbumTile key={a.id} album={a} />} />
      </Section>
    </div>
  );
}

export function LibrarySongs({ filter }: { filter: string }) {
  const app = useApp();
  const { account } = useSession();
  const {
    songs,
    songsStatus,
    loadSongs,
    starredTracks,
    likedAlbums,
    likedSort,
    setLikedSort,
    songSort,
    setSongSort,
    isLoading,
  } = useLibrary();
  const { cachedTracks } = useDownloads();
  const [set, setSet] = usePageState<SongSet>("set", "all");
  const [reversed, setReversed] = usePageState("reversed", false);
  const [likedReversed, setLikedReversed] = usePageState("likedReversed", false);
  const liked = set === "liked";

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
  const albums = useMemo(
    () => (liked ? likedAlbums.filter((a) => !needle || includes(needle, a.title, a.artist)) : []),
    [liked, likedAlbums, needle]
  );

  const sort: TableSort | null = !liked
    ? { key: columnOf(songSort), reversed }
    : likedSort === "recent"
      ? null
      : { key: columnOf(likedSort), reversed: likedReversed };
  const changeSort = (next: TableSort | null) => {
    if (liked) {
      // The third press on a heading goes back to the order of the likes.
      setLikedReversed(next?.reversed ?? false);
      setLikedSort(next ? (next.key as LikedSort) : "recent");
    } else if (next) {
      setReversed(next.reversed);
      setSongSort(next.key as SongSort);
    }
  };
  const title = liked ? "Liked songs" : set === "downloaded" ? "Downloads" : "All songs";

  const table = (
    <SongTable
      key={set}
      label={title}
      tracks={shown}
      columns={["album", "plays", "added", "duration"]}
      sort={sort}
      onSortChange={changeSort}
      ownOrder={liked}
      context={{ title, kind: "list" }}
    />
  );

  // It sorts the songs only, so it stands with them when albums are above.
  const likedSortSelect = liked ? (
    <SortSelect
      value={likedSort}
      options={LIKED_SORTS}
      onChange={(next) => {
        setLikedReversed(false);
        setLikedSort(next);
      }}
    />
  ) : null;

  const empty = needle ? (
    <EmptyState title="Nothing matches">Try a shorter word.</EmptyState>
  ) : liked ? (
    <EmptyState icon={<Heart size={32} />} title={isLoading ? "Loading your likes" : "Nothing liked yet"}>
      {isLoading ? null : "Press the heart on a song or an album and it appears here."}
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
  );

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
        {albums.length ? null : likedSortSelect}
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
      {albums.length ? <LikedAlbums albums={albums} /> : null}
      {!shown.length && !albums.length ? (
        empty
      ) : albums.length ? (
        <Section title="Songs" action={likedSortSelect}>
          {shown.length ? table : <p className="faint">{needle ? "No song matches." : "No liked songs yet."}</p>}
        </Section>
      ) : (
        table
      )}
    </>
  );
}
