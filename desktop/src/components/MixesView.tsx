import { Play, Radio } from "lucide-react";
import { useCadence } from "../state/CadenceContext";
import { MixCollage } from "./Artwork";

export function MixesView() {
  const { homeFeed, selectedMood, visibleMoods, selectMood, playMoodMix, setRoute } = useCadence();

  return (
    <div style={{ "--ambient-tint": "#7C5CFF" } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <div className="top-bar">
          <div>
            <div className="kicker">INFINITE DISCOVERY</div>
            <h1 style={{ margin: "4px 0 0", fontSize: 32, letterSpacing: -0.6 }}>Mixes &amp; Radio</h1>
          </div>
          <div className="mood-bar">
            {visibleMoods.map((mood) => (
              <button
                key={mood}
                type="button"
                className={`chip${selectedMood === mood ? " active" : ""}`}
                onClick={() => selectMood(mood)}
              >
                {mood}
              </button>
            ))}
          </div>
        </div>

        <section className="hero-banner">
          <div className="hero-scrim" aria-hidden="true" />
          <div className="hero-inner">
            <div className="hero-text">
              <span className="kicker">ENDLESS STREAM</span>
              <h2 className="hero-title" style={{ fontSize: 26 }}>
                Personal Radio
              </h2>
              <p className="hero-subtitle">
                Switch live between Familiar (80/20), Balanced (50/50), and Discover (100% outside your library) with instant crossfades.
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
              Start {selectedMood === "All" ? "Personal Radio" : `${selectedMood} Radio`}
            </button>
          </div>
        </section>

        <section>
          <div className="section-head">
            <div>
              <div className="kicker">TAILORED QUEUES</div>
              <h2 className="section-title">Personalized mixes</h2>
            </div>
          </div>
          <div className="catalog-grid">
            {(homeFeed?.made_for_you ?? []).map((mix) => (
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
        </section>
      </div>
    </div>
  );
}
