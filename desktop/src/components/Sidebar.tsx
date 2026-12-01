import { Home, Library, Radio, RefreshCw, Search, Settings } from "lucide-react";
import { useCadence } from "../state/CadenceContext";
import { Artwork } from "./Artwork";

export function Sidebar() {
  const {
    account,
    route,
    setRoute,
    playlists,
    setIsSettingsOpen,
    triggerSearchFocus,
    refreshAll,
  } = useCadence();

  return (
    <aside className="sidebar" aria-label="Primary navigation">
      <div className="sidebar-brand">
        <div className="brand-lockup">
          <img src="/cadence-icon.png" alt="Cadence" />
          <span className="brand-name">Cadence</span>
        </div>
        <button
          type="button"
          className="icon-btn"
          title="Refresh library and mixes"
          aria-label="Refresh library and mixes"
          onClick={() => void refreshAll(true)}
        >
          <RefreshCw size={15} />
        </button>
      </div>

      <button
        type="button"
        className="search-trigger-btn"
        onClick={() => {
          setRoute({ view: "search" });
          triggerSearchFocus();
        }}
      >
        <span style={{ display: "inline-flex", alignItems: "center", gap: 8 }}>
          <Search size={15} />
          Search music...
        </span>
        <span className="kbd-hint">Ctrl+K</span>
      </button>

      <nav className="sidebar-nav">
        <button
          type="button"
          className={`nav-item${route.view === "home" ? " active" : ""}`}
          onClick={() => setRoute({ view: "home" })}
        >
          <Home size={18} />
          Home
        </button>
        <button
          type="button"
          className={`nav-item${route.view === "mixes" ? " active" : ""}`}
          onClick={() => setRoute({ view: "mixes" })}
        >
          <Radio size={18} />
          Mixes &amp; Radio
        </button>
        <button
          type="button"
          className={`nav-item${route.view === "library" ? " active" : ""}`}
          onClick={() => setRoute({ view: "library" })}
        >
          <Library size={18} />
          Library
        </button>
      </nav>

      <div className="sidebar-section-label">Playlists</div>
      <div className="sidebar-playlists cadence-scroll">
        {playlists.map((pl) => {
          const active = route.view === "playlist" && route.playlist.id === pl.id;
          return (
            <button
              key={pl.id}
              type="button"
              className={`playlist-nav-item${active ? " active" : ""}`}
              onClick={() => setRoute({ view: "playlist", playlist: pl })}
            >
              <Artwork src={pl.artworkUrl} alt={pl.name} size={34} radius={6} />
              <div className="playlist-nav-meta">
                <div className="playlist-nav-name">{pl.name}</div>
                <div className="playlist-nav-count">{pl.songCount} tracks</div>
              </div>
            </button>
          );
        })}
      </div>

      <div className="sidebar-footer">
        <button
          type="button"
          className="nav-item"
          onClick={() => setIsSettingsOpen(true)}
        >
          <Settings size={17} />
          <span>Settings</span>
          <span
            style={{
              marginLeft: "auto",
              fontSize: 11,
              color: "var(--ink-muted)",
              maxWidth: 88,
              overflow: "hidden",
              textOverflow: "ellipsis",
              whiteSpace: "nowrap",
            }}
          >
            {account?.username}
          </span>
        </button>
      </div>
    </aside>
  );
}
