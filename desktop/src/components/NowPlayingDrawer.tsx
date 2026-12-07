import { PlusCircle, Radio, X } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import * as cadenceApi from "../api/cadenceClient";
import * as subsonicApi from "../api/subsonicClient";
import { DEMO_DISCOVERY_TRACKS } from "../api/demoCatalog";
import { useCadence } from "../state/CadenceContext";
import type { LyricsResponse, RadioMode, Track } from "../types/cadence";
import { Artwork } from "./Artwork";
import { TrackRow } from "./TrackRow";

type DrawerTab = "up_next" | "lyrics" | "related";

const RADIO_MODES: Array<{ id: RadioMode; label: string }> = [
  { id: "familiar", label: "Familiar" },
  { id: "balanced", label: "Balanced" },
  { id: "discover", label: "Discover" },
];

export function NowPlayingDrawer() {
  const {
    account,
    capabilities,
    queueSnapshot,
    playerStatus,
    isDrawerOpen,
    setIsDrawerOpen,
    isSwitchingRadioMode,
    switchRadioMode,
    jumpToQueueIndex,
    saveToLibrary,
    isTrackInLibrary,
    playTrackAndStartRadio,
    fetchLyricsForTrack,
    getCachedRadioTracks,
    seekTo,
  } = useCadence();

  const [tab, setTab] = useState<DrawerTab>("up_next");
  const [lyrics, setLyrics] = useState<LyricsResponse | null>(null);
  const [related, setRelated] = useState<Track[]>([]);
  const activeLyricRef = useRef<HTMLButtonElement>(null);

  const currentTrack = queueSnapshot.tracks[queueSnapshot.currentIndex] ?? null;
  const upcoming = queueSnapshot.tracks.slice(queueSnapshot.currentIndex + 1);
  const currentInLibrary = currentTrack ? isTrackInLibrary(currentTrack) : true;
  const hasCompanionDiscovery = Boolean(capabilities.discovery_enabled || account?.isDemo);
  const canSaveCurrent = Boolean(
    currentTrack && !currentInLibrary && (capabilities.save_to_library_enabled || account?.isDemo)
  );

  useEffect(() => {
    if (!currentTrack || !isDrawerOpen) return;
    let active = true;
    setLyrics(null);
    void fetchLyricsForTrack(currentTrack).then((res) => {
      if (active) setLyrics(res);
    });
    return () => {
      active = false;
    };
  }, [currentTrack?.id, isDrawerOpen, fetchLyricsForTrack]);

  useEffect(() => {
    if (!currentTrack || !isDrawerOpen) return;
    let active = true;
    const cachedDiscover = getCachedRadioTracks("discover");
    setRelated(cachedDiscover ? cachedDiscover.slice(0, 10) : []);

    if (account?.isDemo) {
      setRelated(DEMO_DISCOVERY_TRACKS);
    } else if (
      tab === "related" &&
      !cachedDiscover?.length &&
      account &&
      capabilities.discovery_enabled &&
      account.bearerToken
    ) {
      void cadenceApi
        .startRadio(account, { seedTrack: currentTrack, mode: "discover", count: 10 })
        .then((batch) => {
          if (active) setRelated(batch.tracks.slice(0, 10));
        })
        .catch(() => {});
    } else if (tab === "related" && account && !capabilities.discovery_enabled) {
      void subsonicApi
        .fetchSimilarSongs(account, currentTrack.navidrome_id ?? currentTrack.id, 10)
        .then((list) => {
          if (active) setRelated(list);
        })
        .catch(() => {});
    }

    return () => {
      active = false;
    };
  }, [
    currentTrack?.id,
    isDrawerOpen,
    tab,
    account,
    capabilities.discovery_enabled,
    getCachedRadioTracks,
  ]);

  const currentTimeMs = playerStatus.currentTime * 1000;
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
    if (tab === "lyrics" && activeLineIdx >= 0) {
      const reduced =
        typeof window !== "undefined" &&
        window.matchMedia?.("(prefers-reduced-motion: reduce)")?.matches;
      activeLyricRef.current?.scrollIntoView({
        behavior: reduced ? "auto" : "smooth",
        block: "center",
      });
    }
  }, [tab, activeLineIdx]);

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
            {queueSnapshot.contextTitle ?? (queueSnapshot.isRadioActive ? "Cadence Mix" : "Queue")}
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
                      className={`chip discovery${queueSnapshot.radioMode === m.id ? " active" : ""}`}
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
                    key={`${t.id}-${offset}`}
                    track={t}
                    showReason={false}
                    onPlay={() => jumpToQueueIndex(queueSnapshot.currentIndex + 1 + offset)}
                    onStartRadio={() => void playTrackAndStartRadio(t)}
                  />
                ))
              )}
            </>
          )}

          {tab === "lyrics" && (
            <>
              {!lyrics || (!lyrics.lines.length && !lyrics.plain_text) ? (
                <div style={{ padding: 8, display: "flex", flexDirection: "column", gap: 6 }}>
                  <p style={{ color: "var(--ink-secondary)", fontSize: 13, margin: 0, lineHeight: 1.5 }}>
                    No lyrics available for {currentTrack?.title ?? "this track"}.
                  </p>
                  {!capabilities.lyrics_enabled && !account?.isDemo && (
                    <p style={{ color: "var(--ink-muted)", fontSize: 12, margin: 0, lineHeight: 1.45 }}>
                      Direct Navidrome displays embedded or server-provided lyrics. Connect the optional Cadence Companion server for LRCLIB synced lyrics.
                    </p>
                  )}
                </div>
              ) : lyrics.lines.length ? (
                lyrics.lines.map((line, i) => (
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
                ))
              ) : (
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
              )}
            </>
          )}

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
              {related.length === 0 ? (
                <p style={{ color: "var(--ink-secondary)", fontSize: 13, padding: 8, lineHeight: 1.5 }}>
                  {currentTrack
                    ? "No related tracks found for this song yet."
                    : "Start playing a track to see related songs."}
                </p>
              ) : (
                related.map((rel) => (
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
