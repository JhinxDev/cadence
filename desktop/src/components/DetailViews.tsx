import { ArrowLeft, Download, Play, RefreshCw, Shuffle } from "lucide-react";
import { useCallback, useEffect, useState } from "react";
import {
  useDownloadActions,
  useHome,
  useLibrary,
  useMixes,
  usePlaybackActions,
  useRouter,
  useSession,
  useTrackActions,
} from "../state/CadenceContext";
import type {
  AlbumCard,
  MixCard,
  MixDetail,
  MixStyle,
  PlaylistSummary,
  RadioMode,
  Track,
} from "../types/cadence";
import { Artwork, MixCollage } from "./Artwork";
import { TrackRow } from "./TrackRow";

const BLEND_MODES: Array<{ id: RadioMode; label: string }> = [
  { id: "familiar", label: "Familiar" },
  { id: "balanced", label: "Balanced" },
  { id: "discover", label: "Discover" },
];

const MIX_STYLES: Array<{ id: MixStyle; label: string }> = [
  { id: "natural", label: "Natural Flow" },
  { id: "deep_cuts", label: "Deep Cuts" },
  { id: "upbeat", label: "High Energy" },
  { id: "chill", label: "Chill Down" },
];

function defaultBlendForMix(mixId: string): RadioMode {
  if (mixId === "discover-mix" || mixId === "new-releases") return "discover";
  if (mixId === "replay-mix" || mixId === "forgotten-favorites") return "familiar";
  return "balanced";
}

/** Back through history, or to `fallback` when this is the first page. */
function useBack(fallback: "home" | "library"): () => void {
  const { back, navigate } = useRouter();
  return () => {
    if (!back()) navigate({ view: fallback });
  };
}

function formatMixDuration(tracks: Track[]): string {
  const totalSec = tracks.reduce((sum, t) => sum + Math.max(0, t.duration_sec || 0), 0);
  const mins = Math.max(1, Math.round(totalSec / 60));
  if (mins >= 60) {
    const hrs = Math.floor(mins / 60);
    const rem = mins % 60;
    return rem > 0 ? `${hrs}h ${rem}m` : `${hrs}h`;
  }
  return `${mins}m`;
}

export function MixDetailView({ mix }: { mix: MixCard }) {
  const { account, capabilities } = useSession();
  const { selectedMood } = useHome();
  const { deletedTrackIds } = useTrackActions();
  const { getCachedMixDetail, loadMixDetail } = useMixes();
  const { playTracks, playTrackAndStartRadio } = usePlaybackActions();
  const { downloadOffline } = useDownloadActions();
  const goBack = useBack("home");

  const isCompanionAvailable = Boolean(capabilities.discovery_enabled || account?.isDemo);
  const [selectedMode, setSelectedMode] = useState<RadioMode | undefined>(undefined);
  const [selectedStyle, setSelectedStyle] = useState<MixStyle>("natural");
  const [detail, setDetail] = useState<MixDetail | null>(() =>
    getCachedMixDetail(mix.id, selectedMood, { mode: undefined, style: "natural" })
  );
  const [tracks, setTracks] = useState<Track[]>(() => detail?.tracks ?? []);
  const [loading, setLoading] = useState(tracks.length === 0);
  const [refreshing, setRefreshing] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);

  useEffect(() => {
    setSelectedMode(undefined);
    setSelectedStyle("natural");
  }, [mix.id]);

  const retry = useCallback(() => setReloadTick((n) => n + 1), []);
  const forceRefreshMix = useCallback(() => {
    setRefreshing(true);
    void loadMixDetail(mix.id, selectedMood, {
      mode: selectedMode,
      style: selectedStyle,
      forceRefresh: true,
    })
      .then((res) => {
        setDetail(res);
        setTracks(res.tracks);
      })
      .finally(() => setRefreshing(false));
  }, [loadMixDetail, mix.id, selectedMood, selectedMode, selectedStyle]);

  useEffect(() => {
    let active = true;
    setError(null);
    const cached = getCachedMixDetail(mix.id, selectedMood, {
      mode: selectedMode,
      style: selectedStyle,
    });
    if (cached && cached.tracks.length) {
      setDetail(cached);
      setTracks(cached.tracks);
      setLoading(false);
    } else {
      setLoading(tracks.length === 0);
    }
    void loadMixDetail(mix.id, selectedMood, {
      mode: selectedMode,
      style: selectedStyle,
      forceRefresh: reloadTick > 0,
    })
      .then((res) => {
        if (active) {
          setDetail(res);
          setTracks(res.tracks);
        }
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
  }, [mix.id, selectedMood, selectedMode, selectedStyle, loadMixDetail, getCachedMixDetail, reloadTick]);

  const displayed = tracks.filter((t) => !deletedTrackIds.has(t.id));
  const activeMode = selectedMode ?? detail?.mode ?? defaultBlendForMix(mix.id);
  const libPct = Math.round((detail?.library_ratio ?? (isCompanionAvailable ? 0.5 : 1)) * 100);

  return (
    <div style={{ "--ambient-tint": mix.accent_hex } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <button
          type="button"
          className="btn-glass"
          style={{ alignSelf: "flex-start" }}
          onClick={goBack}
        >
          <ArrowLeft size={16} />
          Back
        </button>

        <section className="hero-banner" style={{ flexDirection: "column", alignItems: "stretch" }}>
          <div className="hero-scrim" aria-hidden="true" />
          <div style={{ position: "relative", zIndex: 1, display: "flex", alignItems: "center", justifyContent: "space-between", gap: 24, flexWrap: "wrap" }}>
            <div className="hero-inner">
              <MixCollage mix={mix} size={150} editorial />
              <div className="hero-text">
                <span className="kicker">{mix.badge}</span>
                <h1 className="hero-title">{mix.title}</h1>
                <p className="hero-subtitle">{mix.reason ?? mix.subtitle}</p>
                {displayed.length > 0 && (
                  <div style={{ fontSize: 12, fontWeight: 600, color: "var(--ink-muted)" }}>
                    {displayed.length} tracks · {formatMixDuration(displayed)}
                  </div>
                )}
                {mix.featured_artists && mix.featured_artists.length > 0 && (
                  <div className="mood-bar" style={{ marginTop: 6 }}>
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
                onClick={() =>
                  playTracks(displayed, 0, {
                    contextTitle: mix.title,
                    contextKind: "mix",
                    radioMode: activeMode,
                  })
                }
              >
                <Play size={16} fill="currentColor" />
                Play Mix
              </button>
              <button
                type="button"
                className="btn-glass"
                disabled={refreshing}
                onClick={forceRefreshMix}
              >
                <RefreshCw size={15} className={refreshing ? "spin" : undefined} />
                {refreshing ? "Remixing..." : "Remix"}
              </button>
              <button
                type="button"
                className="btn-glass"
                disabled={!displayed.length}
                onClick={() =>
                  playTracks(displayed, undefined, {
                    contextTitle: mix.title,
                    contextKind: "mix",
                    radioMode: activeMode,
                    shuffle: true,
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
                onClick={() => downloadOffline(displayed, { label: mix.title })}
              >
                <Download size={16} />
                Cache All
              </button>
            </div>
          </div>

          <div className="mix-tuner">
            {isCompanionAvailable && (
              <div className="mix-tuner-row">
                <span className="mix-tuner-label">Blend</span>
                <div className="mood-bar">
                  {BLEND_MODES.map((m) => (
                    <button
                      key={m.id}
                      type="button"
                      className={`chip${activeMode === m.id ? " active" : ""}`}
                      onClick={() => setSelectedMode(m.id)}
                    >
                      {m.label}
                    </button>
                  ))}
                </div>
              </div>
            )}

            <div className="mix-tuner-row">
              <span className="mix-tuner-label">Flow</span>
              <div className="mood-bar">
                {MIX_STYLES.map((s) => (
                  <button
                    key={s.id}
                    type="button"
                    className={`chip${selectedStyle === s.id ? " active" : ""}`}
                    onClick={() => setSelectedStyle(s.id)}
                  >
                    {s.label}
                  </button>
                ))}
              </div>
            </div>

            {detail?.insights_note && (
              <div className="mix-intel-bar">
                <div className="mix-ratio-track" aria-hidden="true">
                  <div className="mix-ratio-lib" style={{ width: `${Math.min(100, Math.max(0, libPct))}%` }} />
                </div>
                <span className="mix-intel-text">{detail.insights_note}</span>
              </div>
            )}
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
                onPlay={() => playTracks(displayed, idx, { contextTitle: mix.title, contextKind: "mix" })}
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
  const { albumTracks, loadAlbumTracks } = useLibrary();
  const { deletedTrackIds } = useTrackActions();
  const { playTracks, playTrackAndStartRadio } = usePlaybackActions();
  const { downloadOffline } = useDownloadActions();
  const goBack = useBack("library");

  const cached = albumTracks[album.id];
  const tracks = cached ?? [];
  const [pending, setPending] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);
  const loading = pending && !cached?.length;

  const retry = useCallback(() => setReloadTick((n) => n + 1), []);

  useEffect(() => {
    let active = true;
    setError(null);
    setPending(true);
    void loadAlbumTracks(album.id)
      .catch((err) => {
        if (active) setError(err instanceof Error ? err.message : "Failed loading album tracks");
      })
      .finally(() => {
        if (active) setPending(false);
      });
    return () => {
      active = false;
    };
  }, [album.id, loadAlbumTracks, reloadTick]);

  const displayed = tracks.filter((t) => !deletedTrackIds.has(t.id));

  return (
    <div style={{ "--ambient-tint": "#FF3B5C" } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <button
          type="button"
          className="btn-glass"
          style={{ alignSelf: "flex-start" }}
          onClick={goBack}
        >
          <ArrowLeft size={16} />
          Back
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
              onClick={() => playTracks(displayed, 0, { contextTitle: album.title, contextKind: "album" })}
            >
              <Play size={16} fill="currentColor" />
              Play Album
            </button>
            <button
              type="button"
              className="btn-glass"
              disabled={!displayed.length}
              onClick={() => downloadOffline(displayed, { label: album.title })}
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
                onPlay={() => playTracks(displayed, idx, { contextTitle: album.title, contextKind: "album" })}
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
  const { playlistTracks, loadPlaylistTracks, removeFromPlaylist } = useLibrary();
  const { deletedTrackIds } = useTrackActions();
  const { playTracks, playTrackAndStartRadio } = usePlaybackActions();
  const { downloadOffline } = useDownloadActions();
  const goBack = useBack("library");

  // Rows in server order: removing one passes its index, so a duplicate keeps its other copy.
  const cached = playlistTracks[playlist.id];
  const tracks = cached ?? [];
  const [pending, setPending] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [reloadTick, setReloadTick] = useState(0);
  const loading = pending && !cached?.length;

  const retry = useCallback(() => setReloadTick((n) => n + 1), []);

  useEffect(() => {
    let active = true;
    setError(null);
    setPending(true);
    void loadPlaylistTracks(playlist.id)
      .catch((err) => {
        if (active) setError(err instanceof Error ? err.message : "Failed loading playlist tracks");
      })
      .finally(() => {
        if (active) setPending(false);
      });
    return () => {
      active = false;
    };
  }, [playlist.id, loadPlaylistTracks, reloadTick]);

  const rows = tracks
    .map((track, index) => ({ track, index }))
    .filter((row) => !deletedTrackIds.has(row.track.id));
  const displayed = rows.map((row) => row.track);
  const options = { contextTitle: playlist.name, contextKind: "playlist" as const };

  return (
    <div style={{ "--ambient-tint": "#7C5CFF" } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <button
          type="button"
          className="btn-glass"
          style={{ alignSelf: "flex-start" }}
          onClick={goBack}
        >
          <ArrowLeft size={16} />
          Back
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
              onClick={() => playTracks(displayed, 0, options)}
            >
              <Play size={16} fill="currentColor" />
              Play
            </button>
            <button
              type="button"
              className="btn-glass"
              disabled={!displayed.length}
              onClick={() => playTracks(displayed, undefined, { ...options, shuffle: true })}
            >
              <Shuffle size={16} />
              Shuffle
            </button>
            <button
              type="button"
              className="btn-glass"
              disabled={!displayed.length}
              onClick={() => downloadOffline(displayed, { label: playlist.name })}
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
            {rows.map(({ track, index }, shown) => (
              <TrackRow
                key={`${track.id}-${index}`}
                track={track}
                onPlay={() => playTracks(displayed, shown, options)}
                onStartRadio={() => void playTrackAndStartRadio(track)}
                onRemoveFromPlaylist={() => void removeFromPlaylist(playlist.id, index)}
              />
            ))}
          </div>
        )}
      </div>
    </div>
  );
}
