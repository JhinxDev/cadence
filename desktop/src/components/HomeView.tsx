import { ChevronLeft, ChevronRight, Play, Radio, RefreshCw } from "lucide-react";
import { useRef } from "react";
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
    artworkUrlFor,
  } = useCadence();

  const isDirectMode = !capabilities.discovery_enabled && !account?.isDemo;
  const ambientHex = MOOD_ACCENTS[selectedMood] ?? "#FF3B5C";
  const featuredMix = homeFeed?.made_for_you[0] ?? null;
  const featuredArt = featuredMix?.artwork_urls[0]
    ? artworkUrlFor(featuredMix.artwork_urls[0])
    : homeFeed?.listen_again[0]?.artwork_url
      ? artworkUrlFor(homeFeed.listen_again[0].artwork_url)
      : null;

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
                  onClick={() => selectMood(mood)}
                >
                  {mood}
                </button>
              ))}
            </div>
          )}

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

        {/* Featured Hero inspired by desktop music workspaces in Cadence Obsidian */}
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
            {featuredMix && <MixCollage mix={featuredMix} size={116} />}
            <div className="hero-text">
              <span className="kicker">
                {isDirectMode
                  ? "DIRECT NAVIDROME"
                  : selectedMood === "All"
                    ? "VIBE-AWARE HOME"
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
                  ? featuredMix.subtitle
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

        {homeFeed && homeFeed.speed_dial.length > 0 && (
          <section>
            <div className="section-head">
              <div>
                <div className="kicker">JUMP BACK IN</div>
                <h2 className="section-title">Speed dial</h2>
              </div>
            </div>
            <div className="speed-dial-grid">
              {homeFeed.speed_dial.slice(0, 8).map((item) => (
                <button
                  key={item.id}
                  type="button"
                  className="speed-dial-tile"
                  onClick={() => void playSpeedDial(item)}
                >
                  <Artwork src={item.artwork_url} alt={item.title} size={56} radius={10} />
                  <div className="speed-dial-meta">
                    <div className="speed-dial-title">{item.title}</div>
                    <div className="speed-dial-sub">{item.subtitle}</div>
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
                <div className="kicker">START RADIO FROM A SONG</div>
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
                  <MixCollage mix={mix} size={162} />
                  <span className="card-play-overlay" aria-hidden="true">
                    <Play size={16} fill="currentColor" />
                  </span>
                </div>
                <div className="media-card-title">{mix.title}</div>
                <div className="media-card-sub">{mix.subtitle}</div>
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
    </div>
  );
}
