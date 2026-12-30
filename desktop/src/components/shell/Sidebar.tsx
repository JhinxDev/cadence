import React, { useState } from "react";
import {
  ChartColumn,
  ChevronLeft,
  ChevronRight,
  CircleArrowUp,
  CircleUser,
  Compass,
  House,
  Library,
  ListMusic,
  LogOut,
  Plus,
  Search,
  Settings,
} from "lucide-react";
import {
  useApp,
  useCompanion,
  useRouter,
  useSession,
  useUiActions,
  useUpdateNotice,
} from "../../state/CadenceContext";
import { useStoreSelector } from "../../lib/store";
import type { PlaylistSummary } from "../../types/cadence";
import { collectionMenu } from "../menus/actions";
import { draggedSongs } from "../table/drag";
import { IconButton } from "../ui/Button";
import { useMediaQuery } from "../ui/hooks";
import { openMenu } from "../ui/menuStore";

export function useHasDiscover(): boolean {
  const { account, capabilities } = useSession();
  return capabilities.discovery_enabled && Boolean(account?.bearerToken || account?.isDemo);
}

function PlaylistLink({ playlist, current, tip }: { playlist: PlaylistSummary; current: boolean; tip: boolean }) {
  const app = useApp();
  const [over, setOver] = useState(false);
  const open = () => app.router.navigate({ view: "playlist", playlist });
  return (
    <li>
      <button
        type="button"
        className={`nav-item${over ? " is-drop" : ""}`}
        aria-current={current ? "page" : undefined}
        data-tip={tip ? playlist.name : undefined}
        onClick={open}
        onContextMenu={(event) =>
          openMenu(
            event,
            `Actions for ${playlist.name}`,
            collectionMenu(app, {
              tracks: () => app.library.loadPlaylistTracks(playlist.id),
              play: (shuffle) => void app.playPlaylist(playlist, shuffle),
              playlist,
            })
          )
        }
        onDragOver={(event) => {
          if (!draggedSongs(event)) return;
          event.preventDefault();
          event.dataTransfer.dropEffect = "copy";
          setOver(true);
        }}
        onDragLeave={() => setOver(false)}
        onDrop={(event) => {
          const drag = draggedSongs(event);
          setOver(false);
          if (!drag) return;
          event.preventDefault();
          void app.library.addToPlaylist(playlist.id, drag.tracks);
        }}
      >
        <ListMusic size={18} aria-hidden="true" />
        <span className="nav-label ellipsis">{playlist.name}</span>
      </button>
    </li>
  );
}

export function Sidebar() {
  const { route, navigate, back, forward, canGoBack, canGoForward } = useRouter();
  const { account, signOut } = useSession();
  const playlists = useStoreSelector(useApp().library.store, (s) => s.playlists);
  const { has } = useCompanion();
  const { notice, open } = useUpdateNotice();
  const ui = useUiActions();
  const hasDiscover = useHasDiscover();
  const narrow = useMediaQuery("(max-width: 899px)");

  const item = (view: "home" | "discover" | "library" | "search" | "stats" | "settings", label: string, icon: React.ReactNode) => (
    <li>
      <button
        type="button"
        className="nav-item"
        aria-current={route.view === view ? "page" : undefined}
        data-tip={narrow ? label : undefined}
        onClick={() => {
          navigate({ view });
          if (view === "search") ui.triggerSearchFocus();
        }}
      >
        {icon}
        <span className="nav-label">{label}</span>
      </button>
    </li>
  );

  return (
    <nav className="sidebar" aria-label="Main">
      <div className="sidebar-top">
        <img src="/cadence-icon.png" alt="" width={28} height={28} className="brand-icon" />
        <span className="brand-name nav-label">Cadence</span>
        <span className="history">
          <IconButton label="Back" onClick={back} disabled={!canGoBack}>
            <ChevronLeft size={18} />
          </IconButton>
          <IconButton label="Forward" onClick={forward} disabled={!canGoForward}>
            <ChevronRight size={18} />
          </IconButton>
        </span>
      </div>

      <ul className="nav-list">
        {item("home", "Home", <House size={18} aria-hidden="true" />)}
        {hasDiscover ? item("discover", "Discover", <Compass size={18} aria-hidden="true" />) : null}
        {item("library", "Library", <Library size={18} aria-hidden="true" />)}
        {item("search", "Search", <Search size={18} aria-hidden="true" />)}
        {has("stats") ? item("stats", "Stats", <ChartColumn size={18} aria-hidden="true" />) : null}
      </ul>

      <div className="nav-group">
        <span className="nav-label">Playlists</span>
        <IconButton label="New playlist" onClick={() => ui.openDialog({ kind: "new-playlist", tracks: [] })}>
          <Plus size={18} />
        </IconButton>
      </div>
      <ul className="nav-list nav-playlists">
        {playlists.map((playlist) => (
          <PlaylistLink
            key={playlist.id}
            playlist={playlist}
            current={route.view === "playlist" && route.playlist.id === playlist.id}
            tip={narrow}
          />
        ))}
      </ul>

      <ul className="nav-list nav-bottom">
        {notice ? (
          <li>
            <button type="button" className="nav-item is-update" data-tip={narrow ? "Update available" : undefined} onClick={() => void open(notice.url)}>
              <CircleArrowUp size={18} aria-hidden="true" />
              <span className="nav-label ellipsis">Version {notice.version} is out</span>
            </button>
          </li>
        ) : null}
        {item("settings", "Settings", <Settings size={18} aria-hidden="true" />)}
        <li>
          <button
            type="button"
            className="nav-item"
            aria-haspopup="menu"
            aria-label={`Account: ${account?.username ?? ""}`}
            data-tip={narrow ? account?.username : undefined}
            onClick={(event) =>
              openMenu(event, "Account", [
                { label: "Settings", icon: <Settings size={16} />, onSelect: () => navigate({ view: "settings" }) },
                {
                  label: account?.isDemo ? "Leave demo mode" : "Sign out",
                  icon: <LogOut size={16} />,
                  onSelect: signOut,
                },
              ])
            }
          >
            <CircleUser size={18} aria-hidden="true" />
            <span className="nav-label ellipsis">{account?.username}</span>
          </button>
        </li>
      </ul>
    </nav>
  );
}
