import React, { useEffect, useRef } from "react";
import {
  useApp,
  useConnectivity,
  useRouter,
  useScrollRestoration,
  useUiActions,
  useUiState,
} from "../../state/CadenceContext";
import { NowPlaying } from "../nowplaying/NowPlaying";
import { AlbumPage, ReleasePage } from "../pages/AlbumPage";
import { ArtistPage } from "../pages/ArtistPage";
import { DiscoverPage } from "../pages/DiscoverPage";
import { HomePage } from "../pages/HomePage";
import { LibraryPage } from "../pages/LibraryPage";
import { MixPage } from "../pages/MixPage";
import { PlaylistPage } from "../pages/PlaylistPage";
import { SearchPage } from "../pages/SearchPage";
import { SettingsPage } from "../pages/SettingsPage";
import { StatsPage } from "../pages/StatsPage";
import { Panel, type PanelMode } from "../panel/Panel";
import { PlayerBar } from "../player/PlayerBar";
import { Notice } from "../ui/feedback";
import { useMediaQuery } from "../ui/hooks";
import { Sidebar } from "./Sidebar";

function Page() {
  const { route } = useRouter();
  switch (route.view) {
    case "home":
      return <HomePage />;
    case "discover":
      return <DiscoverPage />;
    case "library":
      return <LibraryPage />;
    case "search":
      return <SearchPage />;
    case "stats":
      return <StatsPage />;
    case "settings":
      return <SettingsPage />;
    case "mix":
      return <MixPage mix={route.mix} />;
    case "album":
      return <AlbumPage album={route.album} />;
    case "release":
      return <ReleasePage release={route.release} />;
    case "artist":
      return <ArtistPage name={route.name} />;
    case "playlist":
      return <PlaylistPage playlist={route.playlist} />;
  }
}

/** Beside the page on a wide window, over it on a narrow one, below it on a tall one. */
function usePanelMode(): PanelMode {
  const wide = useMediaQuery("(min-width: 1100px)");
  const tall = useMediaQuery("(orientation: portrait)");
  return wide ? "side" : tall ? "below" : "over";
}

export function Shell() {
  const app = useApp();
  const ui = useUiActions();
  const { pageKey } = useRouter();
  const { online } = useConnectivity();
  const isPanelOpen = useUiState((s) => s.isPanelOpen);
  const fullScreen = useUiState((s) => s.isNowPlayingOpen);
  const mode = usePanelMode();
  const page = useRef<HTMLElement>(null);
  const player = useRef<HTMLDivElement>(null);
  useScrollRestoration(page);

  // Toasts sit just above the player bar, whatever its height.
  useEffect(() => {
    const element = player.current;
    if (!element || typeof ResizeObserver !== "function") return;
    const observer = new ResizeObserver(() =>
      document.documentElement.style.setProperty("--player-height", `${element.offsetHeight}px`)
    );
    observer.observe(element);
    return () => observer.disconnect();
  }, []);

  // A panel lying over the page closes once the listener opens something else.
  useEffect(() => {
    let key = app.router.store.get().entry.key;
    return app.router.store.subscribe(() => {
      const next = app.router.store.get().entry.key;
      if (next !== key && window.innerWidth < 1100 && !window.matchMedia?.("(orientation: portrait)").matches) {
        ui.setPanelOpen(false);
      }
      key = next;
    });
  }, [app, ui]);

  return (
    <div className="app">
      <div className={`app-body${isPanelOpen ? ` has-panel-${mode}` : ""}`} inert={fullScreen}>
        <Sidebar />
        <main className="page-scroll" data-scroll="" ref={page}>
          {online ? null : (
            <div className="offline-notice">
              <Notice info>You are offline. Downloaded songs still play.</Notice>
            </div>
          )}
          <React.Fragment key={pageKey}>
            <Page />
          </React.Fragment>
        </main>
        {isPanelOpen ? <Panel mode={mode} /> : null}
      </div>
      <div ref={player} inert={fullScreen}>
        <PlayerBar />
      </div>
      {fullScreen ? <NowPlaying /> : null}
    </div>
  );
}
