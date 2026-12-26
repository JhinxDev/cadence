import { useEffect, useRef } from "react";
import { Clock3, ListMusic, Play, Search, X } from "lucide-react";
import {
  useApp,
  useHome,
  useLibrary,
  usePageState,
  usePlaybackActions,
  useSearch,
  useUiState,
} from "../../state/CadenceContext";
import type { AlbumCard, ArtistCard, PlaylistSummary, SmartSearchItem, Track } from "../../types/cadence";
import { plural } from "../../lib/format";
import { trackMenu } from "../menus/actions";
import { SongTable } from "../table/SongTable";
import { Button, IconButton } from "../ui/Button";
import { Cover } from "../ui/Cover";
import { EmptyState, Notice } from "../ui/feedback";
import { openMenu } from "../ui/menuStore";
import { AlbumTile, ArtistTile, CardGrid, PageHeader, Section } from "./parts";

type Best =
  | { kind: "artist"; artist: ArtistCard }
  | { kind: "album"; album: AlbumCard }
  | { kind: "song"; track: Track };

/** An artist or album named like the query wins; otherwise the first song. */
export function bestMatch(query: string, songs: Track[], artists: ArtistCard[], albums: AlbumCard[]): Best | null {
  const q = query.trim().toLowerCase();
  const artist = artists.find((a) => a.name.toLowerCase().startsWith(q));
  if (artist) return { kind: "artist", artist };
  const exact = songs.find((t) => t.title.toLowerCase().startsWith(q));
  const album = albums.find((a) => a.title.toLowerCase().startsWith(q));
  if (album && !exact) return { kind: "album", album };
  if (exact ?? songs[0]) return { kind: "song", track: exact ?? songs[0] };
  if (artists[0]) return { kind: "artist", artist: artists[0] };
  return albums[0] ? { kind: "album", album: albums[0] } : null;
}

function BestMatch({ best, onOpen }: { best: Best; onOpen: (kind: string, subtitle: string, art?: string | null) => void }) {
  const app = useApp();
  const { playTracks } = usePlaybackActions();
  const view =
    best.kind === "artist"
      ? { title: best.artist.name, subtitle: "Artist", art: best.artist.artwork_url, round: true }
      : best.kind === "album"
        ? { title: best.album.title, subtitle: `Album by ${best.album.artist}`, art: best.album.artwork_url, round: false }
        : { title: best.track.title, subtitle: `Song by ${best.track.artist}`, art: best.track.artwork_url, round: false };

  const open = () => {
    onOpen(best.kind === "song" ? "Track" : best.kind === "album" ? "Album" : "Artist", view.subtitle, view.art);
    if (best.kind === "artist") app.router.navigate({ view: "artist", name: best.artist.name });
    else if (best.kind === "album") app.router.navigate({ view: "album", album: best.album });
    else playTracks([best.track], 0, { contextTitle: "Search" });
  };
  const play = () => {
    if (best.kind === "artist") void app.playback.startArtistRadio(best.artist.name);
    else if (best.kind === "album") void app.playAlbum(best.album);
    else playTracks([best.track], 0, { contextTitle: "Search" });
  };

  return (
    <div
      className="best"
      onContextMenu={
        best.kind === "song"
          ? (e) => openMenu(e, `Actions for ${best.track.title}`, trackMenu(app, [best.track]))
          : undefined
      }
    >
      <button type="button" className="best-open" onClick={open}>
        <Cover src={view.art} size={80} shape={view.round ? "round" : "card"} kind={best.kind} />
        <span className="best-text">
          <span className="best-title ellipsis">{view.title}</span>
          <span className="muted ellipsis">{view.subtitle}</span>
        </span>
      </button>
      <button type="button" className="best-play" aria-label={`Play ${view.title}`} onClick={play}>
        <Play size={20} fill="currentColor" className="play-glyph" />
      </button>
    </div>
  );
}

function Results({ query }: { query: string }) {
  const app = useApp();
  const { results, isSearching, submitted, submit, openResult, error } = useSearch();
  const { playlists } = useLibrary();
  const [all, setAll] = usePageState("allSongs", false);
  const needle = query.toLowerCase();
  const mine: PlaylistSummary[] = playlists.filter((p) => p.name.toLowerCase().includes(needle));
  const songs = [...(results?.library_tracks ?? []), ...(results?.discovery_tracks ?? [])];
  const artists = results?.artists ?? [];
  const albums = results?.library_albums ?? [];
  const best = results ? bestMatch(query, songs, artists, albums) : null;

  if (error) return <Notice onRetry={() => void submit()}>{error}</Notice>;
  if (!results || (!songs.length && !artists.length && !albums.length && !mine.length)) {
    return isSearching || !results ? (
      <p className="faint">Searching</p>
    ) : (
      <EmptyState icon={<Search size={32} />} title={`Nothing found for ${query}`}>
        Check the spelling, or try an artist or album name.
      </EmptyState>
    );
  }

  return (
    <div className="results" aria-busy={isSearching}>
      <div className="results-main">
        {best ? (
          <Section title="Best match">
            <BestMatch best={best} onOpen={(kind, subtitle, artworkUrl) => openResult({ kind, subtitle, artworkUrl })} />
          </Section>
        ) : null}
        {songs.length ? (
          <Section
            title="Songs"
            action={
              songs.length > 5 ? (
                <Button small variant="ghost" onClick={() => setAll(!all)}>
                  {all ? "Show fewer" : `Show all ${songs.length}`}
                </Button>
              ) : null
            }
          >
            <SongTable
              label="Songs"
              tracks={all ? songs : songs.slice(0, 5)}
              columns={["album", "duration"]}
              header={false}
              context={{ title: `Search: ${query}`, kind: "list" }}
              saveButtons
            />
          </Section>
        ) : null}
        {mine.length ? (
          <Section title="Playlists">
            <ul className="rows">
              {mine.slice(0, 3).map((p) => (
                <li key={p.id}>
                  <button type="button" className="row-link" onClick={() => app.router.navigate({ view: "playlist", playlist: p })}>
                    <Cover src={p.artworkUrl} size={40} kind="playlist" />
                    <span className="row-link-text">
                      <span className="ellipsis">{p.name}</span>
                      <span className="faint ellipsis">{plural(p.songCount, "song")}</span>
                    </span>
                  </button>
                </li>
              ))}
            </ul>
          </Section>
        ) : null}
        {!submitted ? <p className="faint results-hint">Press Enter to search the whole catalog.</p> : null}
      </div>
      <div className="results-side">
        {artists.length ? (
          <Section title="Artists">
            <CardGrid oneRow min={96} items={artists} render={(a) => <ArtistTile key={a.id} artist={a} />} />
          </Section>
        ) : null}
        {albums.length ? (
          <Section title="Albums">
            <CardGrid oneRow min={96} items={albums} render={(a) => <AlbumTile key={a.id} album={a} />} />
          </Section>
        ) : null}
      </div>
    </div>
  );
}

function Start() {
  const app = useApp();
  const { searchHome, loadSearchHome, clearSearchHistory } = useHome();
  const { setQuery, submit } = useSearch();
  const { albums } = useLibrary();

  useEffect(() => {
    void loadSearchHome();
  }, [loadSearchHome]);

  const run = (item: SmartSearchItem) => {
    if (item.track) app.playback.playTracks([item.track], 0, { contextTitle: item.title });
    else if (item.kind === "artist" && item.artist_name) app.router.navigate({ view: "artist", name: item.artist_name });
    else {
      setQuery(item.query);
      void submit(item.query);
    }
  };
  const genres = [...new Set(albums.map((a) => a.genre).filter((g): g is string => Boolean(g)))].sort().slice(0, 24);
  const recent = searchHome?.recent_searches ?? [];
  const suggested = searchHome?.suggested_queries ?? [];
  const moods = searchHome?.vibe_tiles ?? [];

  if (!recent.length && !suggested.length && !moods.length && !genres.length) {
    return (
      <EmptyState icon={<Search size={32} />} title="Search your music">
        Songs, artists, albums and playlists, all in one place.
      </EmptyState>
    );
  }

  return (
    <div className="search-start">
      {recent.length ? (
        <Section
          title="Recent searches"
          action={
            <Button small variant="ghost" onClick={() => void clearSearchHistory()}>
              Clear
            </Button>
          }
        >
          <ul className="rows">
            {recent.slice(0, 8).map((item) => (
              <li key={item.id} className="row-with-action">
                <button type="button" className="row-link" onClick={() => run(item)}>
                  <Clock3 size={16} className="faint" aria-hidden="true" />
                  <span className="ellipsis">{item.title}</span>
                </button>
                <IconButton label={`Remove ${item.title} from recent searches`} onClick={() => void clearSearchHistory(item.query)}>
                  <X size={14} />
                </IconButton>
              </li>
            ))}
          </ul>
        </Section>
      ) : null}
      {suggested.length ? (
        <Section title="Suggestions">
          <ul className="rows">
            {suggested.slice(0, 8).map((item) => (
              <li key={item.id}>
                <button type="button" className="row-link" onClick={() => run(item)}>
                  <Cover src={item.artwork_url} size={40} shape={item.kind === "artist" ? "round" : "row"} />
                  <span className="row-link-text">
                    <span className="ellipsis">{item.title}</span>
                    <span className="faint ellipsis">{item.subtitle}</span>
                  </span>
                </button>
              </li>
            ))}
          </ul>
        </Section>
      ) : null}
      {moods.length || genres.length ? (
        <div>
          {moods.length ? (
            <Section title="Moods">
              <div className="pills">
                {moods.map((item) => (
                  <button key={item.id} type="button" className="pill" onClick={() => void app.playMoodMix(item.title)}>
                    <ListMusic size={14} aria-hidden="true" /> {item.title}
                  </button>
                ))}
              </div>
            </Section>
          ) : null}
          {genres.length ? (
            <Section title="Genres">
              <div className="pills">
                {genres.map((genre) => (
                  <button
                    key={genre}
                    type="button"
                    className="pill"
                    onClick={() => app.router.navigate({ view: "library" }, { state: { tab: "albums", filter: genre } })}
                  >
                    {genre}
                  </button>
                ))}
              </div>
            </Section>
          ) : null}
        </div>
      ) : null}
    </div>
  );
}

export function SearchPage() {
  const { query, setQuery, submit, clear, suggestions } = useSearch();
  const tick = useUiState((s) => s.searchTriggerTick);
  const input = useRef<HTMLInputElement>(null);

  useEffect(() => {
    input.current?.focus();
    if (tick) input.current?.select();
  }, [tick]);

  return (
    <div className="page">
      <PageHeader title="Search">
        <form
          className="search-form"
          role="search"
          onSubmit={(event) => {
            event.preventDefault();
            void submit();
          }}
        >
          <div className="field">
            <Search size={16} aria-hidden="true" />
            <input
              ref={input}
              type="search"
              aria-label="Search songs, artists and albums"
              placeholder="Songs, artists, albums"
              value={query}
              list="search-suggestions"
              onChange={(event) => setQuery(event.target.value)}
              onKeyDown={(event) => {
                if (event.key === "Escape" && query) {
                  event.preventDefault();
                  clear();
                }
              }}
            />
            {query ? (
              <IconButton
                label="Clear search"
                onClick={() => {
                  clear();
                  input.current?.focus();
                }}
              >
                <X size={14} />
              </IconButton>
            ) : null}
          </div>
          <datalist id="search-suggestions">
            {suggestions.map((s) => (
              <option key={s} value={s} />
            ))}
          </datalist>
        </form>
      </PageHeader>
      {query.trim() ? <Results query={query.trim()} /> : <Start />}
    </div>
  );
}
