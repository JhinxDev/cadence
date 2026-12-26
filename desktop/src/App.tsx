import { ConfirmDeleteDialog } from "./components/ConfirmDeleteDialog";
import { AlbumDetailView, MixDetailView, PlaylistDetailView } from "./components/DetailViews";
import { HomeView } from "./components/HomeView";
import { LibraryView } from "./components/LibraryView";
import { LoginScreen } from "./components/LoginScreen";
import { MixesView } from "./components/MixesView";
import { NowPlayingDrawer } from "./components/NowPlayingDrawer";
import { PlayerDock } from "./components/PlayerDock";
import { SearchView } from "./components/SearchView";
import { SettingsDialog } from "./components/SettingsDialog";
import { Sidebar } from "./components/Sidebar";
import { useRef } from "react";
import {
  CadenceProvider,
  useRouter,
  useScrollRestoration,
  useSession,
  useUi,
} from "./state/CadenceContext";

function MainStage() {
  const { route, pageKey } = useRouter();
  const ref = useRef<HTMLElement>(null);
  useScrollRestoration(ref);

  return (
    <main className="main-stage cadence-scroll" ref={ref}>
      {route.view === "home" && <HomeView key={pageKey} />}
      {route.view === "mixes" && <MixesView key={pageKey} />}
      {route.view === "library" && <LibraryView key={pageKey} />}
      {route.view === "search" && <SearchView key={pageKey} />}
      {route.view === "mix" && <MixDetailView key={pageKey} mix={route.mix} />}
      {route.view === "album" && <AlbumDetailView key={pageKey} album={route.album} />}
      {route.view === "playlist" && <PlaylistDetailView key={pageKey} playlist={route.playlist} />}
    </main>
  );
}

function CadenceShell() {
  const { account } = useSession();
  const { activeToast } = useUi();

  if (!account) {
    return (
      <>
        <LoginScreen />
        {activeToast && (
          <div className="toast-banner" role="status" aria-live="polite">
            {activeToast}
          </div>
        )}
      </>
    );
  }

  return (
    <div className="app-shell">
      <Sidebar />

      <MainStage />

      <PlayerDock />
      <NowPlayingDrawer />
      <SettingsDialog />
      <ConfirmDeleteDialog />

      {activeToast && (
        <div className="toast-banner" role="status" aria-live="polite">
          {activeToast}
        </div>
      )}
    </div>
  );
}

export function App() {
  return (
    <CadenceProvider>
      <CadenceShell />
    </CadenceProvider>
  );
}

export default App;
