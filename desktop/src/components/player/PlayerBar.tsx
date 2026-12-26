import { useEffect, useState } from "react";
import { Ellipsis, Heart, ListMusic, Maximize2, Mic, Moon, PictureInPicture2, Speaker } from "lucide-react";
import {
  useApp,
  useMiniPlayer,
  usePlayback,
  useTrackFlags,
  useUiActions,
  useUiState,
} from "../../state/CadenceContext";
import type { Track } from "../../types/cadence";
import { albumOf, hasArtistPage, trackMenu } from "../menus/actions";
import { IconButton } from "../ui/Button";
import { Cover } from "../ui/Cover";
import { Notice } from "../ui/feedback";
import { openMenu } from "../ui/menuStore";
import { moreControlsMenu, outputMenu, sleepMenu } from "./playerMenus";
import { Scrubber } from "./Scrubber";
import { Transport } from "./Transport";
import { Volume } from "./Volume";

function NowPlayingSummary({ track }: { track: Track }) {
  const app = useApp();
  const ui = useUiActions();
  const { starred } = useTrackFlags(track);
  const openSong = () => {
    const album = albumOf(app, track);
    if (album) app.router.navigate({ view: "album", album });
    else app.router.navigate({ view: "artist", name: track.artist });
  };
  return (
    <>
      <button type="button" className="pb-cover" aria-label="Open full screen" onClick={() => ui.setNowPlayingOpen(true)}>
        <Cover src={track.artwork_url} size={56} />
      </button>
      <div className="pb-titles">
        <span className="pb-title ellipsis">
          <button type="button" className="link" onClick={openSong}>
            {track.title}
          </button>
        </span>
        <span className="pb-artist ellipsis">
          {hasArtistPage(app, track.artist) ? (
            <button type="button" className="link" onClick={() => app.router.navigate({ view: "artist", name: track.artist })}>
              {track.artist}
            </button>
          ) : (
            track.artist
          )}
        </span>
      </div>
      <IconButton
        label={starred ? "Unlike" : "Like"}
        className={starred ? "is-liked" : ""}
        aria-pressed={starred}
        onClick={() => void app.actions.toggleStar(track)}
      >
        <Heart size={18} fill={starred ? "currentColor" : "none"} />
      </IconButton>
      <IconButton
        label="More for this song"
        aria-haspopup="menu"
        onClick={(event) => openMenu(event, `Actions for ${track.title}`, trackMenu(app, [track]))}
      >
        <Ellipsis size={18} />
      </IconButton>
    </>
  );
}

/** Says how long the sleep timer still runs, checked twice a minute. */
function useSleepLabel(timer: ReturnType<typeof usePlayback>["sleepTimer"]): string {
  const [, tick] = useState(0);
  useEffect(() => {
    if (timer?.kind !== "minutes") return;
    const id = setInterval(() => tick((n) => n + 1), 30_000);
    return () => clearInterval(id);
  }, [timer]);
  if (!timer) return "Sleep timer";
  if (timer.kind === "end_of_song") return "Stops after this song";
  return `Stops in ${Math.max(1, Math.ceil((timer.endsAt - Date.now()) / 60_000))} min`;
}

export function PlayerBar() {
  const app = useApp();
  const ui = useUiActions();
  const { currentTrack, problem, retry, sleepTimer } = usePlayback();
  const { openMiniPlayer } = useMiniPlayer();
  const panel = useUiState((s) => (s.isPanelOpen ? s.panelTab : null));
  const sleepLabel = useSleepLabel(sleepTimer);

  return (
    <footer className="player" aria-label="Player">
      {problem ? (
        <div className="pb-problem">
          <Notice onRetry={() => void retry()}>{problem.message}</Notice>
        </div>
      ) : null}
      <div className="pb-grid">
        <div className="pb-now">
          {currentTrack ? (
            <NowPlayingSummary track={currentTrack} />
          ) : (
            <>
              <Cover size={56} />
              <span className="faint">Nothing playing</span>
            </>
          )}
        </div>
        <div
          className="pb-center"
          onDoubleClick={(event) => event.stopPropagation()}
        >
          <Transport />
          <Scrubber disabled={!currentTrack} />
        </div>
        <div className="pb-extra">
          <IconButton
            label="Lyrics"
            className="pb-lyrics"
            aria-pressed={panel === "lyrics"}
            onClick={() => ui.togglePanel("lyrics")}
          >
            <Mic size={18} />
          </IconButton>
          <IconButton
            label="Queue"
            aria-pressed={panel === "queue"}
            onClick={() => ui.togglePanel("queue")}
          >
            <ListMusic size={18} />
          </IconButton>
          <IconButton
            label="Play on"
            className="pb-wide"
            aria-haspopup="menu"
            onClick={(event) => {
              void app.outputs.refresh();
              openMenu(event, "Play on", outputMenu(app));
            }}
          >
            <Speaker size={18} />
          </IconButton>
          <IconButton
            label={sleepLabel}
            className={`pb-wide${sleepTimer ? " is-on" : ""}`}
            aria-haspopup="menu"
            onClick={(event) => openMenu(event, "Sleep timer", sleepMenu(app))}
          >
            <Moon size={18} />
          </IconButton>
          <Volume />
          <IconButton label="Mini player" className="pb-wide" onClick={openMiniPlayer}>
            <PictureInPicture2 size={18} />
          </IconButton>
          <IconButton label="Full screen" className="pb-wide" onClick={() => ui.setNowPlayingOpen(true)}>
            <Maximize2 size={18} />
          </IconButton>
          <IconButton
            label="More controls"
            className="pb-narrow"
            aria-haspopup="menu"
            onClick={(event) => {
              void app.outputs.refresh();
              openMenu(event, "More controls", moreControlsMenu(app, openMiniPlayer));
            }}
          >
            <Ellipsis size={18} />
          </IconButton>
        </div>
      </div>
    </footer>
  );
}
