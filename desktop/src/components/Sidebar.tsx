import { Home, Library, Radio, RefreshCw, Search, Settings } from "lucide-react";
import pkg from "../../package.json";
import { useHome, useLibrary, useRouter, useSession, useUi } from "../state/CadenceContext";
import { Artwork } from "./Artwork";

export function Sidebar() {
  const { account, capabilities } = useSession();
  const { route, navigate } = useRouter();
  const { playlists, isLoading: isLoadingLibrary } = useLibrary();
  const { isLoadingHome, refreshAll } = useHome();
  const { setIsSettingsOpen, triggerSearchFocus } = useUi();

  const isRefreshing = isLoadingHome || isLoadingLibrary;
  const modeLabel = account?.isDemo
    ? "Demo Mode"
    : capabilities.discovery_enabled
      ? "Companion"
      : "Direct Navidrome";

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
          disabled={isRefreshing}
          onClick={() => void refreshAll(true)}
        >
          <RefreshCw size={15} className={isRefreshing ? "spin" : undefined} />
        </button>
      </div>

      <button
        type="button"
        className="search-trigger-btn"
        onClick={() => {
          navigate({ view: "search" });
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
          onClick={() => navigate({ view: "home" })}
        >
          <Home size={18} />
          Home
        </button>
        <button
          type="button"
          className={`nav-item${route.view === "mixes" ? " active" : ""}`}
          onClick={() => navigate({ view: "mixes" })}
        >
          <Radio size={18} />
          Mixes &amp; Radio
        </button>
        <button
          type="button"
          className={`nav-item${route.view === "library" ? " active" : ""}`}
          onClick={() => navigate({ view: "library" })}
        >
          <Library size={18} />
          Library
        </button>
      </nav>

      <div className="sidebar-section-label">Playlists</div>
      <div className="sidebar-playlists cadence-scroll">
        {isLoadingLibrary && playlists.length === 0 ? (
          <div className="sidebar-skeleton-list" aria-busy="true" aria-label="Loading playlists">
            {Array.from({ length: 5 }).map((_, idx) => (
              <div key={idx} className="sidebar-playlist-skeleton">
                <div className="skeleton-block sidebar-skeleton-art" />
                <div className="sidebar-skeleton-lines">
                  <div className="skeleton-block sidebar-skeleton-line" />
                  <div className="skeleton-block sidebar-skeleton-line short" />
                </div>
              </div>
            ))}
          </div>
        ) : playlists.length === 0 ? (
          <div style={{ padding: "8px 10px", fontSize: 12, color: "var(--ink-muted)" }}>
            No playlists in Navidrome yet
          </div>
        ) : (
          playlists.map((pl) => {
            const active = route.view === "playlist" && route.playlist.id === pl.id;
            return (
              <button
                key={pl.id}
                type="button"
                className={`playlist-nav-item${active ? " active" : ""}`}
                onClick={() => navigate({ view: "playlist", playlist: pl })}
              >
                <Artwork src={pl.artworkUrl} alt={pl.name} size={34} radius={6} />
                <div className="playlist-nav-meta">
                  <div className="playlist-nav-name">{pl.name}</div>
                  <div className="playlist-nav-count">{pl.songCount} tracks</div>
                </div>
              </button>
            );
          })
        )}
      </div>

      <div className="sidebar-footer">
        <div className="sidebar-mode-row">
          <span
            className={`mode-dot ${
              account?.isDemo
                ? "companion"
                : capabilities.discovery_enabled
                  ? "companion"
                  : "direct"
            }`}
            aria-hidden="true"
          />
          <span>{modeLabel}</span>
          <button
            type="button"
            className="sidebar-version-pill"
            title="Open Settings & version details"
            onClick={() => setIsSettingsOpen(true)}
          >
            v{pkg.version}
          </button>
        </div>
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
