import { PlusCircle, Radio, X } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import {
  useLyrics,
  usePlayback,
  usePlaybackProgress,
  useRelated,
  useSession,
  useTrackActions,
  useUi,
} from "../state/CadenceContext";
import type { RadioMode, Track } from "../types/cadence";
import { Artwork } from "./Artwork";
import { TrackRow } from "./TrackRow";

type DrawerTab = "up_next" | "lyrics" | "related";

const RADIO_MODES: Array<{ id: RadioMode; label: string }> = [
  { id: "familiar", label: "Familiar" },
  { id: "balanced", label: "Balanced" },
  { id: "discover", label: "Discover" },
];

/** Follows the clock to highlight the current line, so only this part re-renders with it. */
function LyricsPanel({ track }: { track: Track | null }) {
  const { status, lyrics, error, retry } = useLyrics(track);
  const { currentTime } = usePlaybackProgress();
  const { seekTo } = usePlayback();
  const { account, capabilities } = useSession();
  const activeLyricRef = useRef<HTMLButtonElement>(null);

  const currentTimeMs = currentTime * 1000;
  let activeLineIdx = -1;
  if (lyrics?.synced && lyrics.lines.length) {
    for (let i = 0; i < lyrics.lines.length; i++) {
      const ms = lyrics.lines[i].time_ms;
      if (ms !== null && ms !== undefined && ms <= currentTimeMs) {
        activeLineIdx = i;
      }
    }
  }

  useEffect(() => {
    if (activeLineIdx >= 0) {
      const reduced =
        typeof window !== "undefined" &&
        window.matchMedia?.("(prefers-reduced-motion: reduce)")?.matches;
      activeLyricRef.current?.scrollIntoView({
        behavior: reduced ? "auto" : "smooth",
        block: "center",
      });
    }
  }, [activeLineIdx]);

  if (track && status === "loading") {
    return (
      <p style={{ color: "var(--ink-secondary)", fontSize: 13, padding: 8, margin: 0 }} role="status">
        Loading lyrics...
      </p>
    );
  }

  if (status === "error") {
    return (
      <div style={{ padding: 8, display: "flex", flexDirection: "column", gap: 8, alignItems: "flex-start" }}>
        <p style={{ color: "var(--ink-secondary)", fontSize: 13, margin: 0, lineHeight: 1.5 }}>{error}</p>
        <button type="button" className="btn-glass" onClick={retry}>
          Retry
        </button>
      </div>
    );
  }

  if (!lyrics) {
    return (
      <div style={{ padding: 8, display: "flex", flexDirection: "column", gap: 6 }}>
        <p style={{ color: "var(--ink-secondary)", fontSize: 13, margin: 0, lineHeight: 1.5 }}>
          No lyrics available for {track?.title ?? "this track"}.
        </p>
        {!capabilities.lyrics_enabled && !account?.isDemo && (
          <p style={{ color: "var(--ink-muted)", fontSize: 12, margin: 0, lineHeight: 1.45 }}>
            Direct Navidrome displays embedded or server-provided lyrics. Connect the optional Cadence Companion server for LRCLIB synced lyrics.
          </p>
        )}
      </div>
    );
  }

  if (!lyrics.lines.length) {
    return (
      <pre
        style={{
          whiteSpace: "pre-wrap",
          fontFamily: "inherit",
          fontSize: 14,
          lineHeight: 1.55,
          color: "var(--ink-secondary)",
          margin: 0,
          padding: 8,
        }}
      >
        {lyrics.plain_text}
      </pre>
    );
  }

  return (
    <>
      {lyrics.lines.map((line, i) => (
        <button
          key={`${i}-${line.text.slice(0, 12)}`}
          ref={i === activeLineIdx ? activeLyricRef : undefined}
          type="button"
          className={`lyric-line${i === activeLineIdx ? " active" : ""}`}
          style={{ textAlign: "left" }}
          onClick={() => {
            if (line.time_ms !== null && line.time_ms !== undefined) {
              seekTo(line.time_ms / 1000);
            }
          }}
        >
          {line.text || "·"}
        </button>
      ))}
    </>
  );
}

export function NowPlayingDrawer() {
  const { account, capabilities } = useSession();
  const {
    queue,
    currentTrack,
    isSwitchingRadioMode,
    switchRadioMode,
    jumpToQueueIndex,
    playTrackAndStartRadio,
  } = usePlayback();
  const { isDrawerOpen, setIsDrawerOpen } = useUi();
  const { saveToLibrary, isTrackInLibrary } = useTrackActions();

  const [tab, setTab] = useState<DrawerTab>("up_next");
  const related = useRelated(currentTrack, isDrawerOpen && tab === "related");

  const upcoming = queue.tracks.slice(queue.currentIndex + 1);
  const currentInLibrary = currentTrack ? isTrackInLibrary(currentTrack) : true;
  const hasCompanionDiscovery = Boolean(capabilities.discovery_enabled || account?.isDemo);
  const canSaveCurrent = Boolean(
    currentTrack && !currentInLibrary && (capabilities.save_to_library_enabled || account?.isDemo)
  );

  return (
    <>
      {isDrawerOpen && (
        <div
          className="drawer-scrim"
          aria-hidden="true"
          onClick={() => setIsDrawerOpen(false)}
        />
      )}

      <aside
        className={`now-playing-drawer${isDrawerOpen ? "" : " closed"}`}
        aria-label="Queue, lyrics, and radio panel"
        aria-hidden={!isDrawerOpen}
        inert={!isDrawerOpen ? true : undefined}
      >
        <div className="drawer-header">
          <span className="kicker">
            {queue.contextTitle ?? (queue.isRadioActive ? "Cadence Mix" : "Queue")}
          </span>
          <button
            type="button"
            className="icon-btn"
            aria-label="Close queue drawer"
            onClick={() => setIsDrawerOpen(false)}
          >
            <X size={17} />
          </button>
        </div>

        {currentTrack ? (
          <div className="drawer-hero">
            <Artwork src={currentTrack.artwork_url} alt={currentTrack.title} size={68} radius={12} />
            <div style={{ minWidth: 0, flex: 1 }}>
              <div style={{ fontSize: 16, fontWeight: 700, whiteSpace: "nowrap", overflow: "hidden", textOverflow: "ellipsis" }}>
                {currentTrack.title}
              </div>
              <div style={{ fontSize: 13, color: "var(--ink-secondary)", marginTop: 2 }}>
                {currentTrack.artist}
              </div>
              {canSaveCurrent && currentTrack && (
                <button
                  type="button"
                  className="btn-glass"
                  style={{ marginTop: 8, padding: "5px 11px", fontSize: 12 }}
                  onClick={() => void saveToLibrary(currentTrack, true)}
                >
                  <PlusCircle size={13} />
                  Save to Navidrome
                </button>
              )}
            </div>
          </div>
        ) : (
          <div className="empty-state-card" style={{ padding: "14px 16px" }}>
            <div style={{ fontSize: 14, fontWeight: 650 }}>Nothing playing yet</div>
            <p className="empty-state-copy" style={{ fontSize: 12.5 }}>
              Start any mix, album, or song to inspect Up Next, lyrics, and related tracks here.
            </p>
          </div>
        )}

        <div className="segmented-bar" role="tablist">
          <button
            type="button"
            role="tab"
            aria-selected={tab === "up_next"}
            className={`segmented-btn${tab === "up_next" ? " active" : ""}`}
            onClick={() => setTab("up_next")}
          >
            Up Next
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={tab === "lyrics"}
            className={`segmented-btn${tab === "lyrics" ? " active" : ""}`}
            onClick={() => setTab("lyrics")}
          >
            Lyrics
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={tab === "related"}
            className={`segmented-btn${tab === "related" ? " active" : ""}`}
            onClick={() => setTab("related")}
          >
            Related
          </button>
        </div>

        <div className="drawer-body cadence-scroll">
          {tab === "up_next" && (
            <>
              {hasCompanionDiscovery ? (
                <div style={{ display: "flex", gap: 6, flexWrap: "wrap", paddingBottom: 4 }}>
                  {RADIO_MODES.map((m) => (
                    <button
                      key={m.id}
                      type="button"
                      disabled={isSwitchingRadioMode}
                      className={`chip discovery${queue.radioMode === m.id ? " active" : ""}`}
                      onClick={() => void switchRadioMode(m.id)}
                    >
                      {m.label}
                    </button>
                  ))}
                </div>
              ) : (
                <div className="mode-inline-note">
                  <span className="mode-dot direct" aria-hidden="true" />
                  Direct Navidrome Queue
                </div>
              )}

              {upcoming.length === 0 ? (
                <div style={{ padding: 12, color: "var(--ink-secondary)", fontSize: 13 }}>
                  Queue ends after this track.
                  {currentTrack && (
                    <button
                      type="button"
                      className="btn-glass"
                      style={{ marginTop: 10 }}
                      onClick={() => void playTrackAndStartRadio(currentTrack)}
                    >
                      <Radio size={14} />
                      {hasCompanionDiscovery ? "Start Infinite Mix" : "Start Library Mix"}
                    </button>
                  )}
                </div>
              ) : (
                upcoming.map((t, offset) => (
                  <TrackRow
                    key={queue.keys[queue.currentIndex + 1 + offset]}
                    track={t}
                    showReason={false}
                    onPlay={() => jumpToQueueIndex(queue.currentIndex + 1 + offset)}
                    onStartRadio={() => void playTrackAndStartRadio(t)}
                  />
                ))
              )}
            </>
          )}

          {tab === "lyrics" && isDrawerOpen && <LyricsPanel track={currentTrack} />}

          {tab === "related" && (
            <>
              {currentTrack && (
                <button
                  type="button"
                  className="btn-glass"
                  style={{ justifyContent: "center" }}
                  onClick={() =>
                    void playTrackAndStartRadio(
                      currentTrack,
                      hasCompanionDiscovery ? "discover" : "familiar"
                    )
                  }
                >
                  <Radio size={15} />
                  {hasCompanionDiscovery
                    ? `Start Discover Mix from ${currentTrack.title}`
                    : `Start Library Mix from ${currentTrack.title}`}
                </button>
              )}
              {related.status === "error" ? (
                <div style={{ padding: 8, display: "flex", flexDirection: "column", gap: 8, alignItems: "flex-start" }}>
                  <p style={{ color: "var(--ink-secondary)", fontSize: 13, margin: 0 }}>{related.error}</p>
                  <button type="button" className="btn-glass" onClick={related.retry}>
                    Retry
                  </button>
                </div>
              ) : related.tracks.length === 0 ? (
                <p style={{ color: "var(--ink-secondary)", fontSize: 13, padding: 8, lineHeight: 1.5 }}>
                  {!currentTrack
                    ? "Start playing a track to see related songs."
                    : related.status === "loading"
                      ? "Loading related songs..."
                      : "No related tracks found for this song yet."}
                </p>
              ) : (
                related.tracks.map((rel) => (
                  <TrackRow
                    key={rel.id}
                    track={rel}
                    onPlay={() => void playTrackAndStartRadio(rel)}
                    onStartRadio={() => void playTrackAndStartRadio(rel)}
                  />
                ))
              )}
            </>
          )}
        </div>
      </aside>
    </>
  );
}
