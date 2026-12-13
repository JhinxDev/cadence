import {
  Clock,
  Compass,
  Flame,
  Headphones,
  Moon,
  Music2,
  Search,
  Sparkles,
  Zap,
} from "lucide-react";
import { useEffect, useRef, useState } from "react";
import * as cadenceApi from "../api/cadenceClient";
import * as subsonicApi from "../api/subsonicClient";
import {
  DEMO_ALBUMS,
  DEMO_ARTISTS,
  DEMO_DISCOVERY_TRACKS,
  DEMO_LIBRARY_TRACKS,
} from "../api/demoCatalog";
import { useCadence } from "../state/CadenceContext";
import type { SearchResponse, SearchSuggestResponse, SmartSearchItem } from "../types/cadence";
import { Artwork } from "./Artwork";
import { TrackRow } from "./TrackRow";

function SmartIcon({ name, size = 16 }: { name?: string | null; size?: number }) {
  switch (name?.toLowerCase()) {
    case "moon":
      return <Moon size={size} />;
    case "clock":
      return <Clock size={size} />;
    case "compass":
      return <Compass size={size} />;
    case "bolt":
      return <Zap size={size} />;
    case "headphones":
      return <Headphones size={size} />;
    case "flame":
      return <Flame size={size} />;
    case "music":
      return <Music2 size={size} />;
    default:
      return <Sparkles size={size} />;
  }
}

export function SearchView() {
  const {
    account,
    capabilities,
    deletedTrackIds,
    searchTriggerTick,
    searchHome,
    loadSearchHome,
    clearSearchHistory,
    artists,
    homeFeed,
    starredTracks,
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
    void loadSearchHome();
  }, [loadSearchHome]);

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
        void loadSearchHome(true);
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
  }, [account, capabilities.discovery_enabled, loadSearchHome, query]);

  const libTracks = (results?.library_tracks ?? []).filter((t) => !deletedTrackIds.has(t.id));
  const discTracks = (results?.discovery_tracks ?? []).filter((t) => !deletedTrackIds.has(t.id));
  const hasDiscovery = Boolean(capabilities.discovery_enabled || account?.isDemo);
  const hasAnyResults =
    libTracks.length > 0 ||
    discTracks.length > 0 ||
    (results?.artists.length ?? 0) > 0 ||
    (results?.library_albums.length ?? 0) > 0;

  const recentSearches = searchHome?.recent_searches ?? [];
  const forYouArtists =
    searchHome?.for_you_artists && searchHome.for_you_artists.length > 0
      ? searchHome.for_you_artists
      : [...artists, ...(homeFeed?.recommended_artists ?? [])].slice(0, 6);
  const suggestedQueries: SmartSearchItem[] =
    searchHome?.suggested_queries && searchHome.suggested_queries.length > 0
      ? searchHome.suggested_queries
      : (homeFeed?.quick_picks ?? starredTracks).slice(0, 4).map((t) => ({
          id: `local-sq-${t.id}`,
          kind: "track" as const,
          title: t.title,
          subtitle: t.artist,
          query: `${t.artist} ${t.title}`,
          artwork_url: t.artwork_url,
          icon_name: "sparkles",
          track: t,
        }));
  const vibeTiles: SmartSearchItem[] =
    searchHome?.vibe_tiles && searchHome.vibe_tiles.length > 0
      ? searchHome.vibe_tiles
      : [
          {
            id: "v-1",
            kind: "vibe",
            title: "Energize",
            subtitle: "High-tempo favorites",
            query: "Energize",
            icon_name: "bolt",
            accent_hex: "#FF5E3A",
          },
          {
            id: "v-2",
            kind: "vibe",
            title: "Chill",
            subtitle: "Laid-back rotation",
            query: "Chill",
            icon_name: "headphones",
            accent_hex: "#3B82F6",
          },
          {
            id: "v-3",
            kind: "vibe",
            title: "Late Night",
            subtitle: "After-hours mood",
            query: "Late Night",
            icon_name: "moon",
            accent_hex: "#8B5CF6",
          },
          {
            id: "v-4",
            kind: "vibe",
            title: "Focus",
            subtitle: "Deep work sounds",
            query: "Focus",
            icon_name: "sparkles",
            accent_hex: "#14B8A6",
          },
        ];

  return (
    <div style={{ "--ambient-tint": "#7C5CFF" } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <div role="search">
          <div className="kicker">
            {hasDiscovery ? "SMART SEARCH · LIBRARY & CATALOG" : "NAVIDROME LIBRARY SEARCH"}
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
          <div className="smart-search-hub">
            {recentSearches.length > 0 && (
              <section>
                <div className="section-head">
                  <div>
                    <div className="kicker">HISTORY</div>
                    <h2 className="section-title">Recent searches</h2>
                  </div>
                  <button
                    type="button"
                    className="btn-glass"
                    onClick={() => void clearSearchHistory()}
                  >
                    Clear
                  </button>
                </div>
                <div className="mood-bar">
                  {recentSearches.map((item) => (
                    <button
                      key={item.id}
                      type="button"
                      className="recent-search-chip"
                      onClick={() => setQuery(item.query)}
                    >
                      {item.artwork_url ? (
                        <Artwork src={item.artwork_url} alt={item.title} size={24} radius={6} />
                      ) : (
                        <SmartIcon name={item.icon_name} size={14} />
                      )}
                      <span>{item.title}</span>
                    </button>
                  ))}
                </div>
              </section>
            )}

            {forYouArtists.length > 0 && (
              <section>
                <div className="section-head">
                  <div>
                    <div className="kicker">ADAPTED TO YOU</div>
                    <h2 className="section-title">Picked from your listening</h2>
                  </div>
                </div>
                <div className="card-shelf cadence-scroll">
                  {forYouArtists.map((artist) => (
                    <button
                      key={artist.id}
                      type="button"
                      className="artist-card"
                      onClick={() => setQuery(artist.name)}
                    >
                      <Artwork src={artist.artwork_url} alt={artist.name} size={96} circle />
                      <div className="media-card-title" style={{ width: "100%" }}>
                        {artist.name}
                      </div>
                      <div className="media-card-sub">{artist.reason}</div>
                    </button>
                  ))}
                </div>
              </section>
            )}

            {suggestedQueries.length > 0 && (
              <section>
                <div className="section-head">
                  <div>
                    <div className="kicker">SMART SUGGESTIONS</div>
                    <h2 className="section-title">Try searching</h2>
                  </div>
                </div>
                <div className="smart-suggestions-grid">
                  {suggestedQueries.map((item) => (
                    <button
                      key={item.id}
                      type="button"
                      className="smart-suggest-card"
                      onClick={() => {
                        if (item.track) {
                          void playTrackAndStartRadio(item.track);
                        } else {
                          setQuery(item.query);
                        }
                      }}
                    >
                      {item.artwork_url ? (
                        <Artwork src={item.artwork_url} alt={item.title} size={46} radius={8} />
                      ) : (
                        <span className="smart-suggest-icon">
                          <SmartIcon name={item.icon_name} size={18} />
                        </span>
                      )}
                      <div className="speed-dial-meta">
                        <div className="speed-dial-title">{item.title}</div>
                        <div className="speed-dial-sub">{item.subtitle}</div>
                      </div>
                    </button>
                  ))}
                </div>
              </section>
            )}

            {vibeTiles.length > 0 && (
              <section>
                <div className="section-head">
                  <div>
                    <div className="kicker">EXPLORE BY MOOD &amp; GENRE</div>
                    <h2 className="section-title">Browse vibes</h2>
                  </div>
                </div>
                <div className="vibe-tiles-grid">
                  {vibeTiles.map((tile) => {
                    const accent = tile.accent_hex ?? "#7C5CFF";
                    return (
                      <button
                        key={tile.id}
                        type="button"
                        className="vibe-tile-card"
                        style={{
                          background: `linear-gradient(135deg, ${accent}55 0%, #12121b 82%)`,
                          borderColor: `${accent}50`,
                        }}
                        onClick={() => setQuery(tile.query)}
                      >
                        <span className="vibe-tile-icon" style={{ background: accent }}>
                          <SmartIcon name={tile.icon_name} size={16} />
                        </span>
                        <div className="vibe-tile-title">{tile.title}</div>
                        <div className="vibe-tile-sub">{tile.subtitle}</div>
                        {tile.artwork_url && (
                          <div className="vibe-tile-art" aria-hidden="true">
                            <Artwork src={tile.artwork_url} alt="" size={64} radius={10} />
                          </div>
                        )}
                      </button>
                    );
                  })}
                </div>
              </section>
            )}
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
