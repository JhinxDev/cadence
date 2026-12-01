import { ArrowLeft, Download, Play, Shuffle } from "lucide-react";
import { useEffect, useState } from "react";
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

  useEffect(() => {
    let active = true;
    const cached = getCachedMixTracks(mix.id, selectedMood);
    if (cached && cached.length) {
      setTracks(cached);
      setLoading(false);
    } else {
      setLoading(true);
    }
    void loadMixTracks(mix.id, selectedMood)
      .then((list) => {
        if (active) setTracks(list);
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [mix.id, selectedMood, getCachedMixTracks, loadMixTracks]);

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
            <MixCollage mix={mix} size={150} />
            <div className="hero-text">
              <span className="kicker">{mix.badge}</span>
              <h1 className="hero-title">{mix.title}</h1>
              <p className="hero-subtitle">{mix.subtitle}</p>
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
                playTracks([...displayed].sort(() => Math.random() - 0.5), 0, {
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
          </div>
        </section>

        {loading ? (
          <p style={{ color: "var(--ink-secondary)" }}>Loading mix tracks...</p>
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

  useEffect(() => {
    let active = true;
    const cached = getCachedAlbumTracks(album.id);
    if (cached && cached.length) {
      setTracks(cached);
      setLoading(false);
    } else {
      setLoading(true);
    }
    void loadAlbumTracks(album.id)
      .then((list) => {
        if (active) setTracks(list);
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [album.id, getCachedAlbumTracks, loadAlbumTracks]);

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

  useEffect(() => {
    let active = true;
    const cached = getCachedPlaylistTracks(playlist.id);
    if (cached && cached.length) {
      setTracks(cached);
      setLoading(false);
    } else {
      setLoading(true);
    }
    void loadPlaylistTracks(playlist.id)
      .then((list) => {
        if (active) setTracks(list);
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [playlist.id, getCachedPlaylistTracks, loadPlaylistTracks]);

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
                playTracks([...displayed].sort(() => Math.random() - 0.5), 0, {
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
