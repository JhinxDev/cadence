import { Play, Radio } from "lucide-react";
import { useCadence } from "../state/CadenceContext";
import type { MixCard, RadioMode } from "../types/cadence";
import { MixCollage } from "./Artwork";

const RADIO_MODES: Array<{ id: RadioMode; label: string }> = [
  { id: "familiar", label: "Familiar" },
  { id: "balanced", label: "Balanced" },
  { id: "discover", label: "Discover" },
];

export function MixesView() {
  const {
    account,
    capabilities,
    homeFeed,
    selectedMood,
    visibleMoods,
    selectMood,
    settings,
    updateSettings,
    playMoodMix,
    loadMixTracks,
    playTracks,
    setRoute,
  } = useCadence();

  const isDirectMode = !capabilities.discovery_enabled && !account?.isDemo;
  const mixes = homeFeed?.made_for_you ?? [];
  const editorialMixes = mixes.filter((m) => (m.kind ?? "editorial") === "editorial");
  const adaptiveMixes = mixes.filter((m) => m.kind === "time" || m.kind === "artist");

  const playMixNow = async (mix: MixCard) => {
    const tracks = await loadMixTracks(mix.id, selectedMood);
    if (tracks.length > 0) {
      playTracks(tracks, 0, { contextTitle: mix.title });
    }
  };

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
                {isDirectMode ? "LIBRARY RADIO" : "ADAPTIVE STREAM"}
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
          {!isDirectMode && (
            <div className="mood-bar">
              {RADIO_MODES.map((m) => (
                <button
                  key={m.id}
                  type="button"
                  className={`chip${settings.preferredRadioMode === m.id ? " active" : ""}`}
                  onClick={() => updateSettings({ preferredRadioMode: m.id })}
                >
                  {m.label}
                </button>
              ))}
            </div>
          )}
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

        {mixes.length === 0 ? (
          <div className="empty-state-card">
            <div className="kicker">NO MIXES YET</div>
            <p className="empty-state-copy">
              Add songs or playlists in Navidrome, then press Refresh to generate mixes from your collection.
            </p>
          </div>
        ) : (
          <>
            <section>
              <div className="section-head">
                <div>
                  <div className="kicker">
                    {isDirectMode ? "LIBRARY MIXES" : "UPDATED LIVE"}
                  </div>
                  <h2 className="section-title">
                    {isDirectMode ? "Built from your library" : "Personalized mixes"}
                  </h2>
                </div>
              </div>
              <div className="catalog-grid">
                {(editorialMixes.length ? editorialMixes : mixes).map((mix) => (
                  <div key={mix.id} className="mix-grid-item">
                    <button
                      type="button"
                      className="media-card"
                      style={{ flex: "unset", width: "100%" }}
                      onClick={() => setRoute({ view: "mix", mix })}
                    >
                      <div className="media-card-art">
                        <MixCollage mix={mix} size={172} editorial />
                        <span className="card-play-overlay" aria-hidden="true">
                          <Play size={16} fill="currentColor" />
                        </span>
                      </div>
                      <div className="media-card-title">{mix.title}</div>
                      <div className="media-card-sub">{mix.reason ?? mix.subtitle}</div>
                    </button>
                    <button
                      type="button"
                      className="mix-quick-play"
                      aria-label={`Play ${mix.title}`}
                      onClick={() => void playMixNow(mix)}
                    >
                      <Play size={14} fill="currentColor" />
                    </button>
                  </div>
                ))}
              </div>
            </section>

            {adaptiveMixes.length > 0 && (
              <section>
                <div className="section-head">
                  <div>
                    <div className="kicker">ADAPTED TO YOU</div>
                    <h2 className="section-title">Built around your artists &amp; time</h2>
                  </div>
                </div>
                <div className="adaptive-mix-grid">
                  {adaptiveMixes.map((mix) => (
                    <div
                      key={mix.id}
                      className="adaptive-mix-card"
                      style={{ borderColor: `${mix.accent_hex}44` }}
                    >
                      <button
                        type="button"
                        className="adaptive-mix-main"
                        onClick={() => setRoute({ view: "mix", mix })}
                      >
                        <MixCollage mix={mix} size={74} />
                        <div className="adaptive-mix-meta">
                          <span className="kicker" style={{ color: mix.accent_hex }}>
                            {mix.badge}
                          </span>
                          <div className="media-card-title">{mix.title}</div>
                          <div className="media-card-sub">{mix.reason ?? mix.subtitle}</div>
                        </div>
                      </button>
                      <button
                        type="button"
                        className="play-pill-btn"
                        style={{ background: mix.accent_hex, color: "#fff" }}
                        aria-label={`Play ${mix.title}`}
                        onClick={() => void playMixNow(mix)}
                      >
                        <Play size={15} fill="currentColor" />
                      </button>
                    </div>
                  ))}
                </div>
              </section>
            )}
          </>
        )}
      </div>
    </div>
  );
}
