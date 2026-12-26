import { useEffect, useRef, useState } from "react";
import { ChevronDown, Heart, Music } from "lucide-react";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { isTauriRuntime } from "../../api/offlineCache";
import { useApp, useArtworkUrl, usePlayback, useTrackFlags, useUiActions } from "../../state/CadenceContext";
import type { Track } from "../../types/cadence";
import { LyricsView } from "../panel/LyricsView";
import { Scrubber } from "../player/Scrubber";
import { Transport } from "../player/Transport";
import { Volume } from "../player/Volume";
import { IconButton } from "../ui/Button";
import { Cover } from "../ui/Cover";

const REST_MS = 3000;

/** True once the mouse and keyboard have been left alone for a moment. */
function useResting(): boolean {
  const [resting, setResting] = useState(false);
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout>;
    const wake = () => {
      setResting(false);
      clearTimeout(timer);
      timer = setTimeout(() => setResting(true), REST_MS);
    };
    wake();
    const events = ["pointermove", "pointerdown", "keydown", "wheel"] as const;
    events.forEach((type) => window.addEventListener(type, wake, { passive: true }));
    return () => {
      clearTimeout(timer);
      events.forEach((type) => window.removeEventListener(type, wake));
    };
  }, []);
  return resting;
}

/** In the installed app the window itself fills the screen while this is open. */
function useWindowFullscreen() {
  useEffect(() => {
    if (!isTauriRuntime()) return;
    let restore: (() => void) | null = null;
    let closed = false;
    void (async () => {
      const current = getCurrentWindow();
      if (closed || (await current.isFullscreen())) return;
      await current.setFullscreen(true);
      restore = () => void current.setFullscreen(false).catch(() => {});
      if (closed) restore();
    })().catch(() => {});
    return () => {
      closed = true;
      restore?.();
    };
  }, []);
}

function Like({ track }: { track: Track }) {
  const app = useApp();
  const { starred } = useTrackFlags(track);
  return (
    <IconButton
      label={starred ? "Unlike" : "Like"}
      className={starred ? "is-liked" : ""}
      aria-pressed={starred}
      onClick={() => void app.actions.toggleStar(track)}
    >
      <Heart size={20} fill={starred ? "currentColor" : "none"} />
    </IconButton>
  );
}

export function NowPlaying() {
  const ui = useUiActions();
  const { currentTrack } = usePlayback();
  const resolve = useArtworkUrl();
  const resting = useResting();
  const root = useRef<HTMLDivElement>(null);
  useWindowFullscreen();

  useEffect(() => {
    const before = document.activeElement as HTMLElement | null;
    root.current?.focus();
    return () => {
      if (before?.isConnected) before.focus();
    };
  }, []);

  const art = resolve(currentTrack?.artwork_url);

  return (
    <div
      ref={root}
      className={`now-playing${resting ? " is-resting" : ""}`}
      role="dialog"
      aria-modal="true"
      aria-label="Now playing"
      tabIndex={-1}
      onKeyDown={(event) => {
        // Focus stays inside while this covers the window.
        if (event.key !== "Tab") return;
        const items = [...(root.current?.querySelectorAll<HTMLElement>("button:not(:disabled), input") ?? [])];
        const first = items[0];
        const last = items[items.length - 1];
        if (event.shiftKey && (document.activeElement === first || document.activeElement === root.current)) {
          event.preventDefault();
          last?.focus();
        } else if (!event.shiftKey && document.activeElement === last) {
          event.preventDefault();
          first?.focus();
        }
      }}
    >
      {art ? <div className="np-wash" aria-hidden="true" style={{ backgroundImage: `url("${art}")` }} /> : null}
      <div className="np-close">
        <IconButton label="Close full screen" onClick={() => ui.setNowPlayingOpen(false)}>
          <ChevronDown size={22} />
        </IconButton>
      </div>
      <div className="np-stage">
        <div className="np-track">
          <div className="np-cover">
            {currentTrack ? <Cover src={currentTrack.artwork_url} shape="large" /> : <Music size={64} aria-hidden="true" />}
          </div>
          <div className="np-title-row">
            <div className="np-titles">
              <h1 className="ellipsis">{currentTrack?.title ?? "Nothing playing"}</h1>
              <p className="ellipsis muted">{currentTrack?.artist}</p>
            </div>
            {currentTrack ? <Like track={currentTrack} /> : null}
          </div>
          <div className="np-controls">
            <Scrubber disabled={!currentTrack} />
            <Transport />
            <Volume />
          </div>
        </div>
        <div className="np-lyrics">
          <LyricsView track={currentTrack} />
        </div>
      </div>
    </div>
  );
}
