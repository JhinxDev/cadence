import {
  Activity,
  CheckCircle2,
  ChevronLeft,
  ChevronRight,
  HardDriveDownload,
  Play,
  PlusCircle,
  Radio,
  RefreshCw,
  X,
} from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { useCadence } from "../state/CadenceContext";
import { Artwork, MixCollage } from "./Artwork";
import { TrackRow } from "./TrackRow";

const MOOD_ACCENTS: Record<string, string> = {
  All: "#FF3B5C",
  Energize: "#FF5E3A",
  Chill: "#3B82F6",
  Focus: "#14B8A6",
  Workout: "#F59E0B",
  "Late Night": "#8B5CF6",
  Discover: "#EC4899",
};

function ScrollShelf({
  kicker,
  title,
  children,
}: {
  kicker: string;
  title: string;
  children: React.ReactNode;
}) {
  const scrollerRef = useRef<HTMLDivElement>(null);

  const nudge = (dir: number) => {
    const reduced =
      typeof window !== "undefined" &&
      window.matchMedia?.("(prefers-reduced-motion: reduce)")?.matches;
    scrollerRef.current?.scrollBy({
      left: dir * 520,
      behavior: reduced ? "auto" : "smooth",
    });
  };

  return (
    <section>
      <div className="section-head">
        <div>
          <div className="kicker">{kicker}</div>
          <h2 className="section-title">{title}</h2>
        </div>
        <div className="shelf-controls">
          <button
            type="button"
            className="icon-btn"
            aria-label={`Scroll ${title} left`}
            onClick={() => nudge(-1)}
          >
            <ChevronLeft size={17} />
          </button>
          <button
            type="button"
            className="icon-btn"
            aria-label={`Scroll ${title} right`}
            onClick={() => nudge(1)}
          >
            <ChevronRight size={17} />
          </button>
        </div>
      </div>
      <div className="card-shelf cadence-scroll" ref={scrollerRef}>
        {children}
      </div>
    </section>
  );
}

export function HomeView() {
  const {
    account,
    capabilities,
    visibleMoods,
    selectedMood,
    selectMood,
    homeFeed,
    isLoadingHome,
    refreshAll,
    setRoute,
    playTracks,
    playSpeedDial,
    playTrackAndStartRadio,
    playArtistRadio,
    playMoodMix,
    saveToLibrary,
    savingTrackIds,
    isTrackInLibrary,
    cachedTracks,
    artworkUrlFor,
  } = useCadence();

  const [speedDialPage, setSpeedDialPage] = useState(0);
  const [pulseOpen, setPulseOpen] = useState(false);
  const pulseDialogRef = useRef<HTMLDialogElement>(null);

  useEffect(() => {
    const dialog = pulseDialogRef.current;
    if (!dialog) return;
    if (pulseOpen) {
      if (!dialog.open) dialog.showModal?.();
    } else if (dialog.open) {
      dialog.close?.();
    }
  }, [pulseOpen]);

  const isDirectMode = !capabilities.discovery_enabled && !account?.isDemo;
  const canSave = Boolean(capabilities.save_to_library_enabled || account?.isDemo);
  const ambientHex = MOOD_ACCENTS[selectedMood] ?? "#FF3B5C";
  const featuredMix = homeFeed?.made_for_you[0] ?? null;
  const featuredArt = featuredMix?.artwork_urls[0]
    ? artworkUrlFor(featuredMix.artwork_urls[0])
    : homeFeed?.listen_again[0]?.artwork_url
      ? artworkUrlFor(homeFeed.listen_again[0].artwork_url)
      : null;

  const dialItems = homeFeed?.speed_dial ?? [];
  const dialPageCount = Math.max(1, Math.ceil(Math.min(dialItems.length, 16) / 8));
  const safeDialPage = Math.min(speedDialPage, dialPageCount - 1);
  const visibleDialItems = dialItems.slice(safeDialPage * 8, safeDialPage * 8 + 8);

  const worthSavingTracks = (homeFeed?.worth_saving ?? []).filter((t) => !isTrackInLibrary(t));
  const pulse = homeFeed?.listening_pulse ?? null;

  const showColdSkeleton = isLoadingHome && !homeFeed;

  return (
    <div style={{ "--ambient-tint": ambientHex } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        {showColdSkeleton ? (
          <div className="home-skeleton" aria-busy="true" aria-label="Loading Cadence home feed">
            <div className="top-bar">
              <div className="mood-bar">
                <div className="skeleton-block skeleton-pill" />
                <div className="skeleton-block skeleton-pill" />
                <div className="skeleton-block skeleton-pill" />
                <div className="skeleton-block skeleton-pill" />
              </div>
              <div className="skeleton-block skeleton-pill" style={{ width: 96 }} />
            </div>

            <div className="skeleton-block skeleton-hero" />

            <section>
              <div className="skeleton-block skeleton-heading" />
              <div className="speed-dial-grid">
                {Array.from({ length: 8 }).map((_, idx) => (
                  <div key={idx} className="skeleton-block skeleton-tile" />
                ))}
              </div>
            </section>

            <section>
              <div className="skeleton-block skeleton-heading" />
              <div className="skeleton-shelf">
                {Array.from({ length: 5 }).map((_, idx) => (
                  <div key={idx} className="skeleton-block skeleton-card" />
                ))}
              </div>
            </section>
          </div>
        ) : (
          <>
            <div className="top-bar">
              {isDirectMode ? (
                <div className="mode-pill direct">
                  <span className="mode-dot direct" aria-hidden="true" />
                  Direct Navidrome Mode
                </div>
              ) : (
                <div className="mood-bar" role="tablist" aria-label="Home Vibes">
                  {visibleMoods.map((mood) => (
                    <button
                      key={mood}
                      type="button"
                      role="tab"
                      aria-selected={selectedMood === mood}
                      className={`chip${selectedMood === mood ? " active" : ""}`}
                      onClick={() => {
                        setSpeedDialPage(0);
                        selectMood(mood);
                      }}
                    >
                      {mood}
                    </button>
                  ))}
                </div>
              )}

              <div className="top-bar-actions">
                <button
                  type="button"
                  className="btn-glass"
                  onClick={() => setRoute({ view: "library" })}
                  title="View offline downloads in Library"
                >
                  <HardDriveDownload size={15} />
                  {cachedTracks.length > 0 ? `${cachedTracks.length} Offline` : "Offline"}
                </button>
                <button
                  type="button"
                  className="btn-glass"
                  onClick={() => void refreshAll(true)}
                  disabled={isLoadingHome}
                >
                  <RefreshCw size={15} className={isLoadingHome ? "spin" : undefined} />
                  {isLoadingHome ? "Refreshing..." : "Refresh"}
                </button>
              </div>
            </div>

            <section className="hero-banner">
              {featuredArt && (
                <div
                  className="hero-bg-art"
                  style={{ backgroundImage: `url(${featuredArt})` }}
                  aria-hidden="true"
                />
              )}
              <div className="hero-scrim" aria-hidden="true" />

              <div className="hero-inner">
                {featuredMix && <MixCollage mix={featuredMix} size={116} editorial />}
                <div className="hero-text">
                  <span className="kicker">
                    {isDirectMode
                      ? "DIRECT NAVIDROME"
                      : selectedMood === "All"
                        ? "LIVE ADAPTIVE HOME"
                        : `${selectedMood.toUpperCase()} VIBE`}
                  </span>
                  <h1 className="hero-title">
                    {featuredMix
                      ? featuredMix.title
                      : isDirectMode
                        ? "Navidrome Library Radio"
                        : "Personal Discovery Radio"}
                  </h1>
                  <p className="hero-subtitle">
                    {featuredMix
                      ? featuredMix.reason || featuredMix.subtitle
                      : isDirectMode
                        ? "Stream your self-hosted collection with instant library mixes, offline caching, and crossfade."
                        : "Blend heavy rotation with fresh discoveries and instant Navidrome saving."}
                  </p>
                </div>
              </div>

              <div className="hero-actions">
                {featuredMix && (
                  <button
                    type="button"
                    className="btn-primary"
                    onClick={() => setRoute({ view: "mix", mix: featuredMix })}
                  >
                    <Play size={16} fill="currentColor" />
                    Open Mix
                  </button>
                )}
                <button
                  type="button"
                  className="btn-glass"
                  onClick={() => void playMoodMix(selectedMood)}
                >
                  <Radio size={16} />
                  {isDirectMode
                    ? "Play Library Radio"
                    : `Play ${selectedMood === "All" ? "Personal Radio" : `${selectedMood} Radio`}`}
                </button>
              </div>
            </section>

            {visibleDialItems.length > 0 && (
              <section>
                <div className="section-head">
                  <div>
                    <div className="kicker">JUMP BACK IN · UPDATED LIVE</div>
                    <h2 className="section-title">Speed dial</h2>
                  </div>
                  {dialPageCount > 1 && (
                    <div className="shelf-controls">
                      <span className="pager-label">
                        {safeDialPage + 1} / {dialPageCount}
                      </span>
                      <button
                        type="button"
                        className="icon-btn"
                        aria-label="Previous Speed dial page"
                        disabled={safeDialPage === 0}
                        onClick={() => setSpeedDialPage((p) => Math.max(0, p - 1))}
                      >
                        <ChevronLeft size={17} />
                      </button>
                      <button
                        type="button"
                        className="icon-btn"
                        aria-label="Next Speed dial page"
                        disabled={safeDialPage >= dialPageCount - 1}
                        onClick={() => setSpeedDialPage((p) => Math.min(dialPageCount - 1, p + 1))}
                      >
                        <ChevronRight size={17} />
                      </button>
                    </div>
                  )}
                </div>
                <div className="speed-dial-grid">
                  {visibleDialItems.map((item) => (
                    <button
                      key={item.id}
                      type="button"
                      className="speed-dial-tile"
                      onClick={() => void playSpeedDial(item)}
                    >
                      <Artwork src={item.artwork_url} alt={item.title} size={56} radius={10} />
                      <div className="speed-dial-meta">
                        <div className="speed-dial-title-row">
                          <span className="speed-dial-title">{item.title}</span>
                          {item.badge && (
                            <span className="speed-dial-badge">{item.badge}</span>
                          )}
                        </div>
                        <div className="speed-dial-sub">
                          {item.reason ? `${item.subtitle} · ${item.reason}` : item.subtitle}
                        </div>
                      </div>
                      <span className="card-play-overlay" aria-hidden="true">
                        <Play size={16} fill="currentColor" />
                      </span>
                    </button>
                  ))}
                </div>
              </section>
            )}

            {homeFeed && homeFeed.quick_picks.length > 0 && (
              <section>
                <div className="section-head">
                  <div>
                    <div className="kicker">ADAPTIVE PICKS</div>
                    <h2 className="section-title">Quick picks</h2>
                  </div>
                  <button
                    type="button"
                    className="btn-glass"
                    onClick={() =>
                      playTracks(homeFeed.quick_picks, 0, { contextTitle: "Quick Picks" })
                    }
                  >
                    <Play size={14} fill="currentColor" />
                    Play all
                  </button>
                </div>
                <div className="quick-picks-grid">
                  {homeFeed.quick_picks.slice(0, 10).map((track) => (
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

            {canSave && worthSavingTracks.length > 0 && (
              <ScrollShelf kicker="WORTH SAVING" title="Ready for your library">
                {worthSavingTracks.map((track) => {
                  const isSaving = savingTrackIds.has(track.id);
                  return (
                    <div key={track.id} className="worth-saving-card">
                      <button
                        type="button"
                        className="worth-saving-main"
                        onClick={() => void playTrackAndStartRadio(track)}
                      >
                        <Artwork src={track.artwork_url} alt={track.title} size={58} radius={10} />
                        <div className="worth-saving-meta">
                          {track.affinity_label && (
                            <span className="worth-saving-kicker">{track.affinity_label}</span>
                          )}
                          <div className="media-card-title">{track.title}</div>
                          <div className="media-card-sub">{track.reason ?? track.artist}</div>
                        </div>
                      </button>
                      <button
                        type="button"
                        className="worth-saving-btn"
                        disabled={isSaving}
                        onClick={() => void saveToLibrary(track, false)}
                      >
                        {isSaving ? (
                          "Saving..."
                        ) : (
                          <>
                            <PlusCircle size={15} />
                            Save to Library
                          </>
                        )}
                      </button>
                    </div>
                  );
                })}
              </ScrollShelf>
            )}

            {pulse && (
              <section>
                <button
                  type="button"
                  className="pulse-banner"
                  onClick={() => setPulseOpen(true)}
                >
                  <div className="pulse-avatars">
                    {pulse.top_artists.slice(0, 3).map((artist) => (
                      <div key={artist.id} className="pulse-avatar-wrap">
                        <Artwork src={artist.artwork_url} alt={artist.name} size={40} circle />
                      </div>
                    ))}
                  </div>
                  <div className="pulse-text">
                    <span className="kicker">
                      <Activity size={12} style={{ verticalAlign: "-2px", marginRight: 5 }} />
                      LISTENING PULSE · {pulse.time_label.toUpperCase()}
                    </span>
                    <div className="pulse-title">{pulse.headline}</div>
                    <div className="pulse-sub">{pulse.subheadline}</div>
                  </div>
                  <span className="btn-glass">
                    View insights
                    <ChevronRight size={15} />
                  </span>
                </button>
              </section>
            )}

            {homeFeed && homeFeed.made_for_you.length > 0 && (
              <ScrollShelf kicker="PERSONALIZED MIXES" title="Made for you">
                {homeFeed.made_for_you.map((mix) => (
                  <button
                    key={mix.id}
                    type="button"
                    className="media-card"
                    onClick={() => setRoute({ view: "mix", mix })}
                  >
                    <div className="media-card-art">
                      <MixCollage mix={mix} size={168} editorial />
                      <span className="card-play-overlay" aria-hidden="true">
                        <Play size={16} fill="currentColor" />
                      </span>
                    </div>
                    <div className="media-card-title">{mix.title}</div>
                    <div className="media-card-sub">{mix.reason ?? mix.subtitle}</div>
                  </button>
                ))}
              </ScrollShelf>
            )}

            {homeFeed && homeFeed.recommended_artists.length > 0 && (
              <ScrollShelf kicker="OUTSIDE YOUR LIBRARY" title="Discover new artists">
                {homeFeed.recommended_artists.map((artist) => (
                  <button
                    key={artist.id}
                    type="button"
                    className="artist-card"
                    onClick={() => void playArtistRadio(artist.name, "discover")}
                  >
                    <Artwork src={artist.artwork_url} alt={artist.name} size={110} circle />
                    <div className="media-card-title" style={{ width: "100%" }}>
                      {artist.name}
                    </div>
                    <div className="media-card-sub">{artist.reason}</div>
                  </button>
                ))}
              </ScrollShelf>
            )}

            {homeFeed && homeFeed.listen_again.length > 0 && (
              <ScrollShelf kicker="RECENTLY PLAYED" title="Listen again">
                {homeFeed.listen_again.map((album) => (
                  <button
                    key={album.id}
                    type="button"
                    className="media-card"
                    onClick={() => setRoute({ view: "album", album })}
                  >
                    <div className="media-card-art">
                      <Artwork src={album.artwork_url} alt={album.title} size={162} radius={12} />
                      <span className="card-play-overlay" aria-hidden="true">
                        <Play size={16} fill="currentColor" />
                      </span>
                    </div>
                    <div className="media-card-title">{album.title}</div>
                    <div className="media-card-sub">{album.artist}</div>
                  </button>
                ))}
              </ScrollShelf>
            )}

            {homeFeed && homeFeed.new_in_library.length > 0 && (
              <ScrollShelf kicker="FRESHLY ADDED" title="New in Navidrome">
                {homeFeed.new_in_library.map((album) => (
                  <button
                    key={album.id}
                    type="button"
                    className="media-card"
                    onClick={() => setRoute({ view: "album", album })}
                  >
                    <div className="media-card-art">
                      <Artwork src={album.artwork_url} alt={album.title} size={162} radius={12} />
                      <span className="card-play-overlay" aria-hidden="true">
                        <Play size={16} fill="currentColor" />
                      </span>
                    </div>
                    <div className="media-card-title">{album.title}</div>
                    <div className="media-card-sub">
                      {album.year ? `${album.artist} · ${album.year}` : album.artist}
                    </div>
                  </button>
                ))}
              </ScrollShelf>
            )}
          </>
        )}
      </div>

      <dialog
        ref={pulseDialogRef}
        className="cadence-dialog"
        aria-labelledby="pulse-dialog-title"
        onCancel={(e) => {
          e.preventDefault();
          setPulseOpen(false);
        }}
        onClick={(e) => {
          if (e.target === pulseDialogRef.current) setPulseOpen(false);
        }}
      >
        {pulse && pulseOpen && (
          <div className="pulse-dialog-body cadence-scroll">
            <div className="pulse-dialog-head">
              <div>
                <div className="kicker">LISTENING PULSE · {pulse.time_label.toUpperCase()}</div>
                <h2 id="pulse-dialog-title" style={{ margin: "4px 0 0", fontSize: 22 }}>
                  {pulse.headline}
                </h2>
                <p style={{ margin: "4px 0 0", color: "var(--ink-secondary)", fontSize: 13 }}>
                  {pulse.subheadline}
                </p>
              </div>
              <button
                type="button"
                className="icon-btn"
                aria-label="Close Listening Pulse"
                onClick={() => setPulseOpen(false)}
              >
                <X size={18} />
              </button>
            </div>

            <div className="pulse-stats-grid">
              <div className="pulse-stat-card">
                <div className="pulse-stat-val">{pulse.total_plays_7d}</div>
                <div className="pulse-stat-label">Plays (7d)</div>
              </div>
              <div className="pulse-stat-card">
                <div className="pulse-stat-val">{pulse.minutes_listened_7d}m</div>
                <div className="pulse-stat-label">Listened</div>
              </div>
              <div className="pulse-stat-card">
                <div className="pulse-stat-val">
                  {Math.round(pulse.completion_rate * 100)}%
                </div>
                <div className="pulse-stat-label">
                  <CheckCircle2 size={12} style={{ verticalAlign: "-2px", marginRight: 4 }} />
                  Finished
                </div>
              </div>
            </div>

            {pulse.top_artists.length > 0 && (
              <div>
                <div className="kicker" style={{ marginBottom: 10 }}>TOP ARTISTS</div>
                <div className="pulse-artists-row">
                  {pulse.top_artists.map((artist) => (
                    <button
                      key={artist.id}
                      type="button"
                      className="artist-card"
                      style={{ flex: "0 0 112px" }}
                      onClick={() => {
                        setPulseOpen(false);
                        void playArtistRadio(artist.name, "familiar");
                      }}
                    >
                      <Artwork src={artist.artwork_url} alt={artist.name} size={74} circle />
                      <div className="media-card-title" style={{ width: "100%" }}>{artist.name}</div>
                      <div className="media-card-sub">{artist.reason}</div>
                    </button>
                  ))}
                </div>
              </div>
            )}

            {pulse.top_genres.length > 0 && (
              <div>
                <div className="kicker" style={{ marginBottom: 8 }}>TOP GENRES</div>
                <div className="mood-bar">
                  {pulse.top_genres.map((g) => (
                    <span key={g} className="chip">{g}</span>
                  ))}
                </div>
              </div>
            )}

            {pulse.top_tracks.length > 0 && (
              <div>
                <div className="kicker" style={{ marginBottom: 8 }}>MOST REPLAYED</div>
                <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
                  {pulse.top_tracks.map((track, idx) => (
                    <TrackRow
                      key={track.id}
                      track={track}
                      onPlay={() => {
                        setPulseOpen(false);
                        playTracks(pulse.top_tracks, idx, { contextTitle: "Most Replayed" });
                      }}
                      onStartRadio={() => {
                        setPulseOpen(false);
                        void playTrackAndStartRadio(track);
                      }}
                    />
                  ))}
                </div>
              </div>
            )}
          </div>
        )}
      </dialog>
    </div>
  );
}
