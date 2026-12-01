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
import { CadenceProvider, useCadence } from "./state/CadenceContext";

function CadenceShell() {
  const { account, route, activeToast } = useCadence();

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

      <main className="main-stage cadence-scroll">
        {route.view === "home" && <HomeView />}
        {route.view === "mixes" && <MixesView />}
        {route.view === "library" && <LibraryView />}
        {route.view === "search" && <SearchView />}
        {route.view === "mix" && <MixDetailView mix={route.mix} />}
        {route.view === "album" && <AlbumDetailView album={route.album} />}
        {route.view === "playlist" && <PlaylistDetailView playlist={route.playlist} />}
      </main>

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
