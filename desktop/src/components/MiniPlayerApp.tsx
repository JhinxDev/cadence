import { emit, listen } from "@tauri-apps/api/event";
import {
  Disc3,
  Heart,
  Loader2,
  Maximize2,
  Pause,
  Pin,
  PinOff,
  Play,
  PlusCircle,
  SkipBack,
  SkipForward,
  Volume2,
  VolumeX,
} from "lucide-react";
import { useEffect, useRef, useState } from "react";
import {
  closeMiniPlayerWindow,
  getMiniAlwaysOnTop,
  setMiniAlwaysOnTop,
  startMiniWindowDragging,
} from "../api/miniWindow";
import { isTauriRuntime } from "../api/offlineCache";
import type { MiniPlayerActionPayload, MiniPlayerStatePayload } from "../types/miniPlayer";
import { formatDuration } from "./TrackRow";

const DEMO_MINI_STATE: MiniPlayerStatePayload = {
  track: {
    id: "demo-mini-1",
    title: "Tourner la page",
    artist: "Zaho",
    album: "Dima",
    artworkUrl: null,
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
  contextTitle: "My Supermix",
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
  const isDemoPreview =
    typeof window !== "undefined" &&
    new URLSearchParams(window.location.search).get("demo") === "1";

  const [state, setState] = useState<MiniPlayerStatePayload>(
    isDemoPreview ? DEMO_MINI_STATE : EMPTY_MINI_STATE
  );
  const [alwaysOnTop, setAlwaysOnTop] = useState(true);
  const [imgFailed, setImgFailed] = useState(false);
  const [scrubDraft, setScrubDraft] = useState<number | null>(null);

  const lastNonZeroVolumeRef = useRef(0.9);
  if (state.volume > 0.02) {
    lastNonZeroVolumeRef.current = state.volume;
  }

  const seekLockUntilRef = useRef(0);
  const volumeLockUntilRef = useRef(0);
  const pointerScrubbingRef = useRef(false);

  useEffect(() => {
    setImgFailed(false);
  }, [state.track?.artworkUrl]);

  useEffect(() => {
    if (!isTauriRuntime()) return;
    let cancelled = false;
    let unlistenState: (() => void) | null = null;

    void getMiniAlwaysOnTop().then((pinned) => {
      if (!cancelled) setAlwaysOnTop(pinned);
    });

    void listen<MiniPlayerStatePayload>("cadence://mini-state", (event) => {
      if (!event.payload) return;
      const incoming = event.payload;
      const now = Date.now();
      setState((prev) => ({
        ...incoming,
        currentTime: now < seekLockUntilRef.current ? prev.currentTime : incoming.currentTime,
        volume: now < volumeLockUntilRef.current ? prev.volume : incoming.volume,
      }));
    }).then((fn) => {
      if (cancelled) {
        fn();
      } else {
        unlistenState = fn;
        void emit("cadence://mini-request-state");
      }
    });

    return () => {
      cancelled = true;
      if (unlistenState) unlistenState();
    };
  }, []);

  const dispatchAction = (payload: MiniPlayerActionPayload) => {
    if (isDemoPreview || !isTauriRuntime()) {
      setState((prev) => {
        switch (payload.action) {
          case "toggle":
            return { ...prev, isPlaying: !prev.isPlaying };
          case "seek":
            return { ...prev, currentTime: payload.value };
          case "volume":
            return { ...prev, volume: payload.value };
          case "toggle_mute":
            return {
              ...prev,
              volume: prev.volume === 0 ? lastNonZeroVolumeRef.current : 0,
            };
          case "like":
            return prev.track
              ? { ...prev, track: { ...prev.track, isStarred: !prev.track.isStarred } }
              : prev;
          case "save":
            return prev.track
              ? { ...prev, track: { ...prev.track, inLibrary: true } }
              : prev;
          default:
            return prev;
        }
      });
      return;
    }
    void emit("cadence://mini-action", payload);
  };

  const dispatchActionRef = useRef(dispatchAction);
  dispatchActionRef.current = dispatchAction;

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null;
      const isControl = target?.tagName === "INPUT" || target?.tagName === "BUTTON";
      if (e.code === "Space" && !isControl) {
        e.preventDefault();
        dispatchActionRef.current({ action: "toggle" });
      } else if (e.key === "Escape") {
        void closeMiniPlayerWindow();
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, []);

  const handleBackgroundMouseDown = (e: React.MouseEvent<HTMLElement>) => {
    if (e.button !== 0) return;
    const target = e.target as HTMLElement | null;
    if (target?.closest("button, input, a, [role='slider']")) return;
    void startMiniWindowDragging();
  };

  const handleTogglePin = async () => {
    const next = !alwaysOnTop;
    setAlwaysOnTop(next);
    if (isTauriRuntime()) {
      const confirmed = await setMiniAlwaysOnTop(next);
      setAlwaysOnTop(confirmed);
    }
  };

  const track = state.track;
  const maxScrub = Math.max(1, Math.floor(state.duration));
  const displayedTime = scrubDraft !== null ? scrubDraft : state.currentTime;
  const clampedScrub = Math.min(displayedTime, maxScrub);
  const seekPct = `${Math.max(0, Math.min(100, (clampedScrub / maxScrub) * 100)).toFixed(1)}%`;
  const volumePct = `${Math.max(0, Math.min(100, state.volume * 100)).toFixed(1)}%`;

  const commitScrub = () => {
    pointerScrubbingRef.current = false;
    if (scrubDraft !== null) {
      const nextTime = scrubDraft;
      setScrubDraft(null);
      seekLockUntilRef.current = Date.now() + 250;
      setState((prev) => ({ ...prev, currentTime: nextTime }));
      dispatchAction({ action: "seek", value: nextTime });
    }
  };

  return (
    <main
      className="mini-shell"
      aria-label="Cadence Mini-Player"
      data-tauri-drag-region
      onMouseDown={handleBackgroundMouseDown}
    >
      <div className="mini-ambient" aria-hidden="true">
        {track?.artworkUrl && !imgFailed && (
          <div
            className="mini-ambient-art"
            style={{ backgroundImage: `url(${track.artworkUrl})` }}
          />
        )}
      </div>

      <div className="mini-top" data-tauri-drag-region>
        {track?.artworkUrl && !imgFailed ? (
          <img
            src={track.artworkUrl}
            alt={track.title}
            className="mini-art"
            onError={() => setImgFailed(true)}
            data-tauri-drag-region
          />
        ) : (
          <div className="mini-art mini-art-fallback" aria-hidden="true" data-tauri-drag-region>
            <Disc3 size={20} color="rgba(247, 247, 250, 0.5)" />
          </div>
        )}

        <div className="mini-meta" data-tauri-drag-region>
          <div className="mini-title-row" data-tauri-drag-region>
            <span className="mini-title" data-tauri-drag-region>
              {track ? track.title : "Cadence Ready"}
            </span>
            {track && !track.inLibrary && <span className="badge badge-new">NEW</span>}
          </div>
          <div className="mini-artist" data-tauri-drag-region>
            {track ? `${track.artist}${state.contextTitle ? ` · ${state.contextTitle}` : ""}` : "Pick a track in Cadence"}
          </div>
        </div>

        <div className="mini-window-actions">
          <button
            type="button"
            className={`icon-btn mini-icon-btn${alwaysOnTop ? " active" : ""}`}
            aria-label={alwaysOnTop ? "Unpin mini-player from top" : "Pin mini-player on top"}
            title={alwaysOnTop ? "Pinned on top (click to unpin)" : "Pin on top"}
            aria-pressed={alwaysOnTop}
            onClick={() => void handleTogglePin()}
          >
            {alwaysOnTop ? <Pin size={14} /> : <PinOff size={14} />}
          </button>

          <button
            type="button"
            className="icon-btn mini-icon-btn"
            aria-label="Expand back to main window"
            title="Expand to main Cadence window"
            onClick={() => {
              if (isTauriRuntime()) void closeMiniPlayerWindow();
            }}
          >
            <Maximize2 size={14} />
          </button>
        </div>
      </div>

      <div className="mini-progress">
        <span className="timecode mini-timecode">{formatDuration(displayedTime)}</span>
        <input
          type="range"
          className="range-slider mini-seek-slider"
          aria-label="Seek position"
          min={0}
          max={maxScrub}
          value={clampedScrub}
          style={{ "--range-pct": seekPct } as React.CSSProperties}
          onPointerDown={() => {
            pointerScrubbingRef.current = true;
          }}
          onChange={(e) => {
            const nextTime = Number(e.target.value);
            if (pointerScrubbingRef.current) {
              setScrubDraft(nextTime);
            } else {
              setScrubDraft(null);
              seekLockUntilRef.current = Date.now() + 250;
              setState((prev) => ({ ...prev, currentTime: nextTime }));
              dispatchAction({ action: "seek", value: nextTime });
            }
          }}
          onPointerUp={commitScrub}
          onPointerCancel={commitScrub}
          onBlur={commitScrub}
        />
        <span className="timecode mini-timecode" style={{ textAlign: "right" }}>
          {formatDuration(state.duration)}
        </span>
      </div>

      <div className="mini-controls" data-tauri-drag-region>
        <div className="mini-left-actions">
          <button
            type="button"
            className={`icon-btn mini-icon-btn${track?.isStarred ? " active" : ""}`}
            aria-label={track?.isStarred ? "Remove like" : "Like song"}
            aria-pressed={Boolean(track?.isStarred)}
            title={track?.isStarred ? "Remove like" : "Like song"}
            disabled={!track}
            onClick={() => dispatchAction({ action: "like" })}
          >
            <Heart size={15} fill={track?.isStarred ? "currentColor" : "none"} />
          </button>

          {track && !track.inLibrary && state.canSave && (
            <button
              type="button"
              className="icon-btn mini-icon-btn"
              aria-label="Save permanently to Navidrome"
              title="Save permanently to Navidrome"
              disabled={state.isSaving}
              onClick={() => dispatchAction({ action: "save" })}
            >
              {state.isSaving ? <Loader2 size={15} className="spin" /> : <PlusCircle size={15} />}
            </button>
          )}
        </div>

        <div className="mini-transport">
          <button
            type="button"
            className="icon-btn mini-icon-btn"
            aria-label="Previous track"
            title="Previous track"
            onClick={() => dispatchAction({ action: "prev" })}
          >
            <SkipBack size={15} fill="currentColor" />
          </button>

          <button
            type="button"
            className="mini-play-btn"
            aria-label={state.isPlaying ? "Pause" : "Play"}
            disabled={!track && !state.hasAccount}
            onClick={() => dispatchAction({ action: "toggle" })}
          >
            {state.isPlaying ? (
              <Pause size={15} fill="currentColor" />
            ) : state.isBuffering ? (
              <Loader2 size={15} className="spin" />
            ) : (
              <Play size={15} fill="currentColor" style={{ marginLeft: 2 }} />
            )}
          </button>

          <button
            type="button"
            className="icon-btn mini-icon-btn"
            aria-label="Next track"
            title="Next track"
            onClick={() => dispatchAction({ action: "next" })}
          >
            <SkipForward size={15} fill="currentColor" />
          </button>
        </div>

        <div className="mini-volume">
          <button
            type="button"
            className="icon-btn mini-icon-btn"
            aria-label={state.volume === 0 ? "Unmute" : "Mute"}
            title={state.volume === 0 ? "Unmute" : "Mute"}
            onClick={() => {
              volumeLockUntilRef.current = Date.now() + 200;
              dispatchAction({ action: "toggle_mute" });
            }}
          >
            {state.volume === 0 ? <VolumeX size={15} /> : <Volume2 size={15} />}
          </button>
          <input
            type="range"
            className="range-slider volume-slider"
            aria-label="Volume"
            min={0}
            max={1}
            step={0.02}
            value={state.volume}
            style={{ "--range-pct": volumePct } as React.CSSProperties}
            onChange={(e) => {
              const vol = Number(e.target.value);
              volumeLockUntilRef.current = Date.now() + 200;
              setState((prev) => ({ ...prev, volume: vol }));
              dispatchAction({ action: "volume", value: vol });
            }}
          />
        </div>
      </div>
    </main>
  );
}
