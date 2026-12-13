import { ArrowLeft, Download, Play, RefreshCw, Shuffle } from "lucide-react";
import { useCallback, useEffect, useState } from "react";
import { shuffleTracks } from "../audio/queueEngine";
import { useCadence } from "../state/CadenceContext";
import type { AlbumCard, MixCard, PlaylistSummary, Track } from "../types/cadence";
import { Artwork, MixCollage } from "./Artwork";
import { TrackRow } from "./TrackRow";

export function MixDetailView({ mix }: { mix: MixCard }) {
  const {
    selectedMood,
    deletedTrackIds,
    getCachedMixTracks,
    loadMixTracks,
    playTracks,
    playTrackAndStartRadio,
    downloadOffline,
    setRoute,
  } = useCadence();

  const [tracks, setTracks] = useState<Track[]>(
    () => getCachedMixTracks(mix.id, selectedMood) ?? []
  );
  const [loading, setLoading] = useState(tracks.length === 0);
  const [refreshing, setRefreshing] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const retry = useCallback(() => setReloadTick((n) => n + 1), []);
  const forceRefreshMix = useCallback(() => {
    setRefreshing(true);
    void loadMixTracks(mix.id, selectedMood, true)
      .then((list) => setTracks(list))
      .finally(() => setRefreshing(false));
  }, [loadMixTracks, mix.id, selectedMood]);

  useEffect(() => {
    let active = true;
    setError(null);
    const cached = getCachedMixTracks(mix.id, selectedMood);
    if (cached && cached.length) {
      setTracks(cached);
      setLoading(false);
    } else {
      setTracks([]);
      setLoading(true);
    }
    void loadMixTracks(mix.id, selectedMood)
      .then((list) => {
        if (active) setTracks(list);
      })
      .catch((err) => {
        if (active) setError(err instanceof Error ? err.message : "Failed loading mix tracks");
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [mix.id, selectedMood, loadMixTracks, getCachedMixTracks, reloadTick]);

  const displayed = tracks.filter((t) => !deletedTrackIds.has(t.id));

  return (
    <div style={{ "--ambient-tint": mix.accent_hex } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <button
          type="button"
          className="btn-glass"
          style={{ alignSelf: "flex-start" }}
          onClick={() => setRoute({ view: "home" })}
        >
          <ArrowLeft size={16} />
          Back
        </button>

        <section className="hero-banner">
          <div className="hero-scrim" aria-hidden="true" />
          <div className="hero-inner">
            <MixCollage mix={mix} size={150} editorial />
            <div className="hero-text">
              <span className="kicker">{mix.badge}</span>
              <h1 className="hero-title">{mix.title}</h1>
              <p className="hero-subtitle">{mix.reason ?? mix.subtitle}</p>
              {mix.featured_artists && mix.featured_artists.length > 0 && (
                <div className="mood-bar" style={{ marginTop: 10 }}>
                  {mix.featured_artists.slice(0, 3).map((artist) => (
                    <span key={artist} className="chip">
                      {artist}
                    </span>
                  ))}
                </div>
              )}
            </div>
          </div>
          <div className="hero-actions">
            <button
              type="button"
              className="btn-primary"
              disabled={!displayed.length}
              onClick={() => playTracks(displayed, 0, { contextTitle: mix.title })}
            >
              <Play size={16} fill="currentColor" />
              Play Mix
            </button>
            <button
              type="button"
              className="btn-glass"
              disabled={!displayed.length}
              onClick={() =>
                playTracks(shuffleTracks(displayed), 0, {
                  contextTitle: mix.title,
                })
              }
            >
              <Shuffle size={16} />
              Shuffle
            </button>
            <button
              type="button"
              className="btn-glass"
              disabled={!displayed.length}
              onClick={() => void downloadOffline(displayed)}
            >
              <Download size={16} />
              Cache All
            </button>
            <button
              type="button"
              className="btn-glass"
              disabled={refreshing}
              onClick={forceRefreshMix}
            >
              <RefreshCw size={15} className={refreshing ? "spin" : undefined} />
              {refreshing ? "Refreshing..." : "Refresh"}
            </button>
          </div>
        </section>

        {loading ? (
          <p style={{ color: "var(--ink-secondary)" }}>Loading mix tracks...</p>
        ) : error && displayed.length === 0 ? (
          <div style={{ display: "flex", alignItems: "center", gap: 12, color: "#fda4af" }}>
            <span>{error}</span>
            <button type="button" className="btn-glass" onClick={retry}>
              Retry
            </button>
          </div>
        ) : (
          <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
            {displayed.map((track, idx) => (
              <TrackRow
                key={track.id}
                track={track}
                onPlay={() => playTracks(displayed, idx, { contextTitle: mix.title })}
                onStartRadio={() => void playTrackAndStartRadio(track)}
              />
            ))}
          </div>
        )}
      </div>
    </div>
  );
}

export function AlbumDetailView({ album }: { album: AlbumCard }) {
  const {
    deletedTrackIds,
    getCachedAlbumTracks,
    loadAlbumTracks,
    playTracks,
    playTrackAndStartRadio,
    downloadOffline,
    setRoute,
  } = useCadence();

  const [tracks, setTracks] = useState<Track[]>(() => getCachedAlbumTracks(album.id) ?? []);
  const [loading, setLoading] = useState(tracks.length === 0);
  const [error, setError] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const retry = useCallback(() => setReloadTick((n) => n + 1), []);

  useEffect(() => {
    let active = true;
    setError(null);
    const cached = getCachedAlbumTracks(album.id);
    if (cached && cached.length) {
      setTracks(cached);
      setLoading(false);
    } else {
      setTracks([]);
      setLoading(true);
    }
    void loadAlbumTracks(album.id)
      .then((list) => {
        if (active) setTracks(list);
      })
      .catch((err) => {
        if (active) setError(err instanceof Error ? err.message : "Failed loading album tracks");
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [album.id, loadAlbumTracks, getCachedAlbumTracks, reloadTick]);

  const displayed = tracks.filter((t) => !deletedTrackIds.has(t.id));

  return (
    <div style={{ "--ambient-tint": "#FF3B5C" } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <button
          type="button"
          className="btn-glass"
          style={{ alignSelf: "flex-start" }}
          onClick={() => setRoute({ view: "library" })}
        >
          <ArrowLeft size={16} />
          Library
        </button>

        <section className="hero-banner">
          <div className="hero-scrim" aria-hidden="true" />
          <div className="hero-inner">
            <Artwork src={album.artwork_url} alt={album.title} size={150} radius={14} />
            <div className="hero-text">
              <span className="kicker">ALBUM</span>
              <h1 className="hero-title">{album.title}</h1>
              <p className="hero-subtitle">
                {album.year ? `${album.artist} · ${album.year}` : album.artist}
              </p>
            </div>
          </div>
          <div className="hero-actions">
            <button
              type="button"
              className="btn-primary"
              disabled={!displayed.length}
              onClick={() => playTracks(displayed, 0, { contextTitle: album.title })}
            >
              <Play size={16} fill="currentColor" />
              Play Album
            </button>
            <button
              type="button"
              className="btn-glass"
              disabled={!displayed.length}
              onClick={() => void downloadOffline(displayed)}
            >
              <Download size={16} />
              Cache Offline
            </button>
          </div>
        </section>

        {loading ? (
          <p style={{ color: "var(--ink-secondary)" }}>Loading album tracks...</p>
        ) : error && displayed.length === 0 ? (
          <div style={{ display: "flex", alignItems: "center", gap: 12, color: "#fda4af" }}>
            <span>{error}</span>
            <button type="button" className="btn-glass" onClick={retry}>
              Retry
            </button>
          </div>
        ) : (
          <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
            {displayed.map((track, idx) => (
              <TrackRow
                key={track.id}
                track={track}
                onPlay={() => playTracks(displayed, idx, { contextTitle: album.title })}
                onStartRadio={() => void playTrackAndStartRadio(track)}
              />
            ))}
          </div>
        )}
      </div>
    </div>
  );
}

export function PlaylistDetailView({ playlist }: { playlist: PlaylistSummary }) {
  const {
    deletedTrackIds,
    getCachedPlaylistTracks,
    loadPlaylistTracks,
    playTracks,
    playTrackAndStartRadio,
    removeTrackFromPlaylist,
    downloadOffline,
    setRoute,
  } = useCadence();

  const [tracks, setTracks] = useState<Track[]>(() => getCachedPlaylistTracks(playlist.id) ?? []);
  const [loading, setLoading] = useState(tracks.length === 0);
  const [error, setError] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  const retry = useCallback(() => setReloadTick((n) => n + 1), []);

  useEffect(() => {
    let active = true;
    setError(null);
    const cached = getCachedPlaylistTracks(playlist.id);
    if (cached && cached.length) {
      setTracks(cached);
      setLoading(false);
    } else {
      setTracks([]);
      setLoading(true);
    }
    void loadPlaylistTracks(playlist.id)
      .then((list) => {
        if (active) setTracks(list);
      })
      .catch((err) => {
        if (active) setError(err instanceof Error ? err.message : "Failed loading playlist tracks");
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [playlist.id, loadPlaylistTracks, getCachedPlaylistTracks, reloadTick]);

  const displayed = tracks.filter((t) => !deletedTrackIds.has(t.id));

  return (
    <div style={{ "--ambient-tint": "#7C5CFF" } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <button
          type="button"
          className="btn-glass"
          style={{ alignSelf: "flex-start" }}
          onClick={() => setRoute({ view: "library" })}
        >
          <ArrowLeft size={16} />
          Library
        </button>

        <section className="hero-banner">
          <div className="hero-scrim" aria-hidden="true" />
          <div className="hero-inner">
            <Artwork src={playlist.artworkUrl} alt={playlist.name} size={150} radius={14} />
            <div className="hero-text">
              <span className="kicker">PLAYLIST</span>
              <h1 className="hero-title">{playlist.name}</h1>
              <p className="hero-subtitle">{displayed.length || playlist.songCount} tracks</p>
            </div>
          </div>
          <div className="hero-actions">
            <button
              type="button"
              className="btn-primary"
              disabled={!displayed.length}
              onClick={() => playTracks(displayed, 0, { contextTitle: playlist.name })}
            >
              <Play size={16} fill="currentColor" />
              Play
            </button>
            <button
              type="button"
              className="btn-glass"
              disabled={!displayed.length}
              onClick={() =>
                playTracks(shuffleTracks(displayed), 0, {
                  contextTitle: playlist.name,
                })
              }
            >
              <Shuffle size={16} />
              Shuffle
            </button>
            <button
              type="button"
              className="btn-glass"
              disabled={!displayed.length}
              onClick={() => void downloadOffline(displayed)}
            >
              <Download size={16} />
              Cache Offline
            </button>
          </div>
        </section>

        {loading ? (
          <p style={{ color: "var(--ink-secondary)" }}>Loading playlist tracks...</p>
        ) : error && displayed.length === 0 ? (
          <div style={{ display: "flex", alignItems: "center", gap: 12, color: "#fda4af" }}>
            <span>{error}</span>
            <button type="button" className="btn-glass" onClick={retry}>
              Retry
            </button>
          </div>
        ) : (
          <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
            {displayed.map((track, idx) => (
              <TrackRow
                key={track.id}
                track={track}
                onPlay={() => playTracks(displayed, idx, { contextTitle: playlist.name })}
                onStartRadio={() => void playTrackAndStartRadio(track)}
                onRemoveFromPlaylist={() => {
                  const serverIdx = tracks.findIndex((t) => t.id === track.id);
                  void removeTrackFromPlaylist(
                    playlist.id,
                    serverIdx >= 0 ? serverIdx : idx,
                    track
                  ).then((ok) => {
                    if (ok) {
                      setTracks((prev) => prev.filter((t) => t.id !== track.id));
                    }
                  });
                }}
              />
            ))}
          </div>
        )}
      </div>
    </div>
  );
}
