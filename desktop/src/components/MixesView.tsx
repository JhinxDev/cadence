import { Play, Radio } from "lucide-react";
import { useCadence } from "../state/CadenceContext";
import { MixCollage } from "./Artwork";

export function MixesView() {
  const {
    account,
    capabilities,
    homeFeed,
    selectedMood,
    visibleMoods,
    selectMood,
    playMoodMix,
    setRoute,
  } = useCadence();

  const isDirectMode = !capabilities.discovery_enabled && !account?.isDemo;
  const mixes = homeFeed?.made_for_you ?? [];

  return (
    <div style={{ "--ambient-tint": "#7C5CFF" } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <div className="top-bar">
          <div>
            <div className="kicker">
              {isDirectMode ? "NAVIDROME COLLECTION" : "INFINITE DISCOVERY"}
            </div>
            <h1 style={{ margin: "4px 0 0", fontSize: 32, letterSpacing: -0.6 }}>
              Mixes &amp; Radio
            </h1>
          </div>
          {isDirectMode ? (
            <div className="mode-pill direct">
              <span className="mode-dot direct" aria-hidden="true" />
              Direct Navidrome Mode
            </div>
          ) : (
            <div className="mood-bar" role="tablist" aria-label="Mix Vibes">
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
        </div>

        <section className="hero-banner">
          <div className="hero-scrim" aria-hidden="true" />
          <div className="hero-inner">
            <div className="hero-text">
              <span className="kicker">
                {isDirectMode ? "LIBRARY RADIO" : "ENDLESS STREAM"}
              </span>
              <h2 className="hero-title" style={{ fontSize: 26 }}>
                {isDirectMode ? "Instant Library Radio" : "Personal Radio"}
              </h2>
              <p className="hero-subtitle">
                {isDirectMode
                  ? "Stream continuous mixes drawn directly from your Navidrome tracks, liked songs, and recent albums with equal-power crossfades."
                  : "Switch live between Familiar (80/20), Balanced (50/50), and Discover (100% outside your library) with instant crossfades."}
              </p>
            </div>
          </div>
          <div className="hero-actions">
            <button
              type="button"
              className="btn-primary"
              onClick={() => void playMoodMix(selectedMood)}
            >
              <Radio size={16} />
              {isDirectMode
                ? "Start Library Radio"
                : `Start ${selectedMood === "All" ? "Personal Radio" : `${selectedMood} Radio`}`}
            </button>
          </div>
        </section>

        <section>
          <div className="section-head">
            <div>
              <div className="kicker">
                {isDirectMode ? "LIBRARY MIXES" : "TAILORED QUEUES"}
              </div>
              <h2 className="section-title">
                {isDirectMode ? "Built from your library" : "Personalized mixes"}
              </h2>
            </div>
          </div>

          {mixes.length === 0 ? (
            <div className="empty-state-card">
              <div className="kicker">NO MIXES YET</div>
              <p className="empty-state-copy">
                Add songs or playlists in Navidrome, then press Refresh to generate mixes from your collection.
              </p>
            </div>
          ) : (
            <div className="catalog-grid">
              {mixes.map((mix) => (
                <button
                  key={mix.id}
                  type="button"
                  className="media-card"
                  style={{ flex: "unset" }}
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
            </div>
          )}
        </section>
      </div>
    </div>
  );
}
