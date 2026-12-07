import { Search } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import * as cadenceApi from "../api/cadenceClient";
import * as subsonicApi from "../api/subsonicClient";
import { DEMO_ALBUMS, DEMO_ARTISTS, DEMO_DISCOVERY_TRACKS, DEMO_LIBRARY_TRACKS } from "../api/demoCatalog";
import { useCadence } from "../state/CadenceContext";
import type { SearchResponse, SearchSuggestResponse } from "../types/cadence";
import { Artwork } from "./Artwork";
import { TrackRow } from "./TrackRow";

export function SearchView() {
  const {
    account,
    capabilities,
    deletedTrackIds,
    searchTriggerTick,
    playTracks,
    playTrackAndStartRadio,
    playArtistRadio,
    setRoute,
  } = useCadence();

  const [query, setQuery] = useState("");
  const [suggest, setSuggest] = useState<SearchSuggestResponse | null>(null);
  const [results, setResults] = useState<SearchResponse | null>(null);
  const [searching, setSearching] = useState(false);
  const inputRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    inputRef.current?.focus();
  }, [searchTriggerTick]);

  useEffect(() => {
    const trimmed = query.trim();
    if (!trimmed) {
      setSuggest(null);
      setResults(null);
      setSearching(false);
      return;
    }
    let cancelled = false;
    const timer = window.setTimeout(async () => {
      if (!account || cancelled) return;
      if (account.isDemo) {
        const ql = trimmed.toLowerCase();
        setResults({
          query: trimmed,
          library_tracks: DEMO_LIBRARY_TRACKS.filter(
            (t) => t.title.toLowerCase().includes(ql) || t.artist.toLowerCase().includes(ql)
          ),
          discovery_tracks: DEMO_DISCOVERY_TRACKS.filter(
            (t) => t.title.toLowerCase().includes(ql) || t.artist.toLowerCase().includes(ql)
          ),
          library_albums: DEMO_ALBUMS.filter(
            (a) => a.title.toLowerCase().includes(ql) || a.artist.toLowerCase().includes(ql)
          ),
          artists: DEMO_ARTISTS.filter((a) => a.name.toLowerCase().includes(ql)),
        });
        return;
      }
      if (!capabilities.discovery_enabled || !account.bearerToken) {
        setSearching(true);
        setSuggest(null);
        try {
          const directRes = await subsonicApi.searchSubsonic(account, trimmed);
          if (!cancelled) setResults(directRes);
        } catch {
          if (!cancelled) {
            setResults({
              query: trimmed,
              library_tracks: [],
              discovery_tracks: [],
              library_albums: [],
              artists: [],
            });
          }
        } finally {
          if (!cancelled) setSearching(false);
        }
        return;
      }
      setSearching(true);
      try {
        const [sugg, full] = await Promise.all([
          cadenceApi.searchSuggest(account, trimmed),
          cadenceApi.searchCatalog(account, trimmed),
        ]);
        if (cancelled) return;
        setSuggest(sugg);
        setResults(full);
      } catch {
        // Ignore canceled/transient search error
      } finally {
        if (!cancelled) setSearching(false);
      }
    }, 220);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [account, capabilities.discovery_enabled, query]);

  const libTracks = (results?.library_tracks ?? []).filter((t) => !deletedTrackIds.has(t.id));
  const discTracks = (results?.discovery_tracks ?? []).filter((t) => !deletedTrackIds.has(t.id));
  const hasDiscovery = Boolean(capabilities.discovery_enabled || account?.isDemo);
  const hasAnyResults =
    libTracks.length > 0 ||
    discTracks.length > 0 ||
    (results?.artists.length ?? 0) > 0 ||
    (results?.library_albums.length ?? 0) > 0;

  return (
    <div style={{ "--ambient-tint": "#7C5CFF" } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <div role="search">
          <div className="kicker">
            {hasDiscovery ? "LIBRARY & OPEN CATALOG" : "NAVIDROME LIBRARY SEARCH"}
          </div>
          <h1 style={{ margin: "4px 0 14px", fontSize: 32, letterSpacing: -0.6 }}>Search</h1>
          <div className="search-input-wrap">
            <Search size={18} color="var(--ink-muted)" aria-hidden="true" />
            <input
              ref={inputRef}
              type="search"
              className="search-input"
              aria-label="Search music"
              placeholder={
                hasDiscovery
                  ? "Search songs, artists, albums, or new discoveries..."
                  : "Search songs, artists, and albums in Navidrome..."
              }
              value={query}
              onChange={(e) => setQuery(e.target.value)}
            />
          </div>
        </div>

        {suggest && suggest.suggestions.length > 0 && (
          <div className="mood-bar">
            {suggest.suggestions.slice(0, 6).map((term) => (
              <button
                key={term}
                type="button"
                className="chip"
                onClick={() => setQuery(term)}
              >
                {term}
              </button>
            ))}
          </div>
        )}

        {searching && <p style={{ color: "var(--ink-secondary)" }}>Searching...</p>}

        {!query.trim() && (
          <div className="empty-state-card">
            <div className="kicker">READY TO SEARCH</div>
            <p className="empty-state-copy">
              {hasDiscovery
                ? "Type a song, artist, or album to search both your Navidrome library and open discovery catalog."
                : "Type a song, artist, or album to search your connected Navidrome library."}
            </p>
          </div>
        )}

        {query.trim() && !searching && results && !hasAnyResults && (
          <div className="empty-state-card">
            <div className="kicker">NO MATCHES</div>
            <p className="empty-state-copy">
              No tracks, artists, or albums matched &ldquo;{query.trim()}&rdquo;.
            </p>
          </div>
        )}

        {libTracks.length > 0 && (
          <section>
            <div className="section-head">
              <div>
                <div className="kicker">NAVIDROME</div>
                <h2 className="section-title">From your library</h2>
              </div>
            </div>
            <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
              {libTracks.map((track, idx) => (
                <TrackRow
                  key={track.id}
                  track={track}
                  onPlay={() => playTracks(libTracks, idx, { contextTitle: "Library Search" })}
                  onStartRadio={() => void playTrackAndStartRadio(track)}
                />
              ))}
            </div>
          </section>
        )}

        {discTracks.length > 0 && (
          <section>
            <div className="section-head">
              <div>
                <div className="kicker">DISCOVERY</div>
                <h2 className="section-title">New tracks outside your library</h2>
              </div>
            </div>
            <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
              {discTracks.map((track) => (
                <TrackRow
                  key={track.id}
                  track={track}
                  onPlay={() => void playTrackAndStartRadio(track)}
                  onStartRadio={() => void playTrackAndStartRadio(track)}
                />
              ))}
            </div>
          </section>
        )}

        {results && results.artists.length > 0 && (
          <section>
            <div className="section-head">
              <div>
                <div className="kicker">ARTISTS</div>
                <h2 className="section-title">Artists</h2>
              </div>
            </div>
            <div className="catalog-grid">
              {results.artists.map((art) => (
                <button
                  key={art.id}
                  type="button"
                  className="artist-card"
                  style={{ flex: "unset" }}
                  onClick={() => void playArtistRadio(art.name, "discover")}
                >
                  <Artwork src={art.artwork_url} alt={art.name} size={108} circle />
                  <div className="media-card-title" style={{ width: "100%" }}>
                    {art.name}
                  </div>
                  <div className="media-card-sub">{art.reason}</div>
                </button>
              ))}
            </div>
          </section>
        )}

        {results && results.library_albums.length > 0 && (
          <section>
            <div className="section-head">
              <div>
                <div className="kicker">ALBUMS</div>
                <h2 className="section-title">Albums</h2>
              </div>
            </div>
            <div className="catalog-grid">
              {results.library_albums.map((alb) => (
                <button
                  key={alb.id}
                  type="button"
                  className="media-card"
                  style={{ flex: "unset" }}
                  onClick={() => setRoute({ view: "album", album: alb })}
                >
                  <Artwork src={alb.artwork_url} alt={alb.title} size={162} radius={12} />
                  <div className="media-card-title">{alb.title}</div>
                  <div className="media-card-sub">{alb.artist}</div>
                </button>
              ))}
            </div>
          </section>
        )}
      </div>
    </div>
  );
}
