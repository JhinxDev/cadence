import React, { useEffect, useRef, useState } from "react";
import { emit, listen } from "@tauri-apps/api/event";
import {
  CirclePlus,
  Heart,
  LoaderCircle,
  Maximize2,
  Music,
  Pause,
  Pin,
  PinOff,
  Play,
  SkipBack,
  SkipForward,
  Volume2,
  VolumeX,
} from "lucide-react";
import {
  closeMiniPlayerWindow,
  getMiniAlwaysOnTop,
  setMiniAlwaysOnTop,
  startMiniWindowDragging,
} from "../../api/miniWindow";
import { demoCover } from "../../api/demoCatalog";
import { isTauriRuntime } from "../../api/offlineCache";
import { formatDuration } from "../../lib/format";
import { spaceTogglesPlayback } from "../../state/keyboard";
import type { MiniPlayerActionPayload, MiniPlayerStatePayload } from "../../types/miniPlayer";
import { IconButton } from "../ui/Button";
import { Slider } from "../ui/controls";
import { TooltipHost } from "../ui/Tooltip";

/** `?window=mini&demo=1` shows the mini player on its own, with made-up music. */
const DEMO_MINI_STATE: MiniPlayerStatePayload = {
  track: {
    id: "demo-mini-1",
    title: "Lighthouse Keeper",
    artist: "The Quiet Harbours",
    album: "Harbour Lights",
    artworkUrl: demoCover("Harbour Lights"),
    inLibrary: false,
    isStarred: false,
    durationSec: 263,
  },
  isPlaying: true,
  isBuffering: false,
  currentTime: 54,
  duration: 263,
  volume: 0.86,
  canSave: true,
  isSaving: false,
  contextTitle: "Supermix",
  hasAccount: true,
};

const EMPTY_MINI_STATE: MiniPlayerStatePayload = {
  track: null,
  isPlaying: false,
  isBuffering: false,
  currentTime: 0,
  duration: 0,
  volume: 0.9,
  canSave: false,
  isSaving: false,
  contextTitle: null,
  hasAccount: false,
};

export function MiniPlayerApp() {
  const isDemoPreview = new URLSearchParams(window.location.search).get("demo") === "1";
  const [state, setState] = useState<MiniPlayerStatePayload>(isDemoPreview ? DEMO_MINI_STATE : EMPTY_MINI_STATE);
  const [alwaysOnTop, setAlwaysOnTop] = useState(true);
  const [failedArt, setFailedArt] = useState<string | null>(null);
  const [scrubDraft, setScrubDraft] = useState<number | null>(null);
  const lastVolume = useRef(0.9);
  if (state.volume > 0.02) lastVolume.current = state.volume;
  // For a moment after a change, ignore the main window's older numbers.
  const seekLock = useRef(0);
  const volumeLock = useRef(0);

  useEffect(() => {
    if (!isTauriRuntime()) return;
    let cancelled = false;
    let unlisten: (() => void) | null = null;
    void getMiniAlwaysOnTop().then((pinned) => !cancelled && setAlwaysOnTop(pinned));
    void listen<MiniPlayerStatePayload>("cadence://mini-state", (event) => {
      const incoming = event.payload;
      if (!incoming) return;
      const now = Date.now();
      setState((prev) => ({
        ...incoming,
        currentTime: now < seekLock.current ? prev.currentTime : incoming.currentTime,
        volume: now < volumeLock.current ? prev.volume : incoming.volume,
      }));
    }).then((stop) => {
      if (cancelled) stop();
      else {
        unlisten = stop;
        void emit("cadence://mini-request-state");
      }
    });
    return () => {
      cancelled = true;
      unlisten?.();
    };
  }, []);

  const send = (payload: MiniPlayerActionPayload) => {
    if (!isDemoPreview && isTauriRuntime()) {
      void emit("cadence://mini-action", payload);
      return;
    }
    // Outside the app the buttons act on the picture itself.
    setState((prev) => {
      const track = prev.track;
      if (payload.action === "toggle") return { ...prev, isPlaying: !prev.isPlaying };
      if (payload.action === "seek") return { ...prev, currentTime: payload.value };
      if (payload.action === "volume") return { ...prev, volume: payload.value };
      if (payload.action === "toggle_mute") return { ...prev, volume: prev.volume === 0 ? lastVolume.current : 0 };
      if (payload.action === "like" && track) return { ...prev, track: { ...track, isStarred: !track.isStarred } };
      if (payload.action === "save" && track) return { ...prev, track: { ...track, inLibrary: true } };
      return prev;
    });
  };
  const sendRef = useRef(send);
  sendRef.current = send;

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.code === "Space" && spaceTogglesPlayback(event.target)) {
        event.preventDefault();
        if (!event.repeat) sendRef.current({ action: "toggle" });
      } else if (event.key === "Escape") {
        void closeMiniPlayerWindow();
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, []);

  const drag = (event: React.MouseEvent) => {
    if (event.button !== 0 || (event.target as HTMLElement).closest("button, input")) return;
    void startMiniWindowDragging();
  };
  const togglePin = async () => {
    const next = !alwaysOnTop;
    setAlwaysOnTop(next);
    if (isTauriRuntime()) setAlwaysOnTop(await setMiniAlwaysOnTop(next));
  };

  const { track } = state;
  const art = track?.artworkUrl && track.artworkUrl !== failedArt ? track.artworkUrl : null;
  const shownTime = scrubDraft ?? state.currentTime;
  const volume = state.volume;

  return (
    <main className="mini" aria-label="Cadence mini player" data-tauri-drag-region onMouseDown={drag}>
      {art ? <div className="mini-wash" aria-hidden="true" style={{ backgroundImage: `url("${art}")` }} /> : null}
      <div className="mini-top">
        <div className="cover mini-art">
          <Music size={20} aria-hidden="true" />
          {art ? <img src={art} alt="" draggable={false} onError={() => setFailedArt(art)} /> : null}
        </div>
        <div className="mini-meta">
          <span className="ellipsis mini-title">{track ? track.title : "Nothing playing"}</span>
          <span className="ellipsis muted">{track ? track.artist : "Pick a song in Cadence"}</span>
        </div>
        <IconButton label={alwaysOnTop ? "Stop keeping on top" : "Keep on top"} aria-pressed={alwaysOnTop} onClick={() => void togglePin()}>
          {alwaysOnTop ? <Pin size={16} /> : <PinOff size={16} />}
        </IconButton>
        <IconButton label="Open the main window" onClick={() => void closeMiniPlayerWindow()}>
          <Maximize2 size={16} />
        </IconButton>
      </div>

      <div className="mini-scrub">
        <span>{formatDuration(shownTime)}</span>
        <Slider
          label="Position in the song"
          value={shownTime}
          max={Math.floor(state.duration)}
          disabled={!track}
          valueText={`${formatDuration(shownTime)} of ${formatDuration(state.duration)}`}
          onChange={setScrubDraft}
          onCommit={() => {
            if (scrubDraft === null) return;
            seekLock.current = Date.now() + 250;
            setState((prev) => ({ ...prev, currentTime: scrubDraft }));
            send({ action: "seek", value: scrubDraft });
            setScrubDraft(null);
          }}
        />
        <span>{formatDuration(state.duration)}</span>
      </div>

      <div className="mini-controls">
        <div className="mini-side">
          <IconButton
            label={track?.isStarred ? "Unlike" : "Like"}
            className={track?.isStarred ? "is-liked" : ""}
            aria-pressed={Boolean(track?.isStarred)}
            disabled={!track}
            onClick={() => send({ action: "like" })}
          >
            <Heart size={16} fill={track?.isStarred ? "currentColor" : "none"} />
          </IconButton>
          {track && !track.inLibrary && state.canSave ? (
            <IconButton label="Save to library" disabled={state.isSaving} onClick={() => send({ action: "save" })}>
              {state.isSaving ? <LoaderCircle size={16} className="spinner" /> : <CirclePlus size={16} />}
            </IconButton>
          ) : null}
        </div>
        <div className="transport">
          <IconButton label="Previous song" onClick={() => send({ action: "prev" })}>
            <SkipBack size={16} fill="currentColor" />
          </IconButton>
          <button
            type="button"
            className="play-button"
            aria-label={state.isPlaying ? "Pause" : "Play"}
            disabled={!track && !state.hasAccount}
            onClick={() => send({ action: "toggle" })}
          >
            {state.isBuffering && state.isPlaying ? (
              <LoaderCircle size={16} className="spinner" />
            ) : state.isPlaying ? (
              <Pause size={16} fill="currentColor" />
            ) : (
              <Play size={16} fill="currentColor" className="play-glyph" />
            )}
          </button>
          <IconButton label="Next song" onClick={() => send({ action: "next" })}>
            <SkipForward size={16} fill="currentColor" />
          </IconButton>
        </div>
        <div className="mini-side mini-volume">
          <IconButton
            label={volume === 0 ? "Unmute" : "Mute"}
            onClick={() => {
              volumeLock.current = Date.now() + 200;
              send({ action: "toggle_mute" });
            }}
          >
            {volume === 0 ? <VolumeX size={16} /> : <Volume2 size={16} />}
          </IconButton>
          <Slider
            label="Volume"
            value={Math.round(volume * 100)}
            max={100}
            onChange={(value) => {
              volumeLock.current = Date.now() + 200;
              setState((prev) => ({ ...prev, volume: value / 100 }));
              send({ action: "volume", value: value / 100 });
            }}
          />
        </div>
      </div>
      <TooltipHost />
    </main>
  );
}
