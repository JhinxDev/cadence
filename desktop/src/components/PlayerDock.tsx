import {
  Heart,
  ListMusic,
  Loader2,
  Pause,
  PictureInPicture2,
  Play,
  PlusCircle,
  Radio,
  Repeat,
  Repeat1,
  Shuffle,
  SkipBack,
  SkipForward,
  Trash2,
  Volume2,
  VolumeX,
} from "lucide-react";
import { useRef, useState } from "react";
import {
  useDownloadStatus,
  useMiniPlayer,
  usePlayback,
  usePlaybackProgress,
  useSession,
  useSettings,
  useTrackActions,
  useUi,
} from "../state/CadenceContext";
import { Artwork } from "./Artwork";
import { formatDuration } from "./TrackRow";

/** The only part of the dock that follows the clock. */
function Scrubber() {
  const { currentTime, duration } = usePlaybackProgress();
  const { seekTo } = usePlayback();
  const [scrubDraft, setScrubDraft] = useState<number | null>(null);
  const pointerScrubbingRef = useRef(false);

  const displayedTime = scrubDraft !== null ? scrubDraft : currentTime;
  const maxScrub = Math.max(1, Math.floor(duration));
  const clampedScrub = Math.min(displayedTime, maxScrub);
  const seekPct = `${Math.max(0, Math.min(100, (clampedScrub / maxScrub) * 100)).toFixed(1)}%`;

  const commitScrub = () => {
    pointerScrubbingRef.current = false;
    if (scrubDraft !== null) {
      const target = scrubDraft;
      setScrubDraft(null);
      seekTo(target);
    }
  };

  return (
    <div className="scrubber-row">
      <span className="timecode timecode-start">{formatDuration(displayedTime)}</span>
      <input
        type="range"
        className="range-slider"
        aria-label="Seek position"
        min={0}
        max={maxScrub}
        value={clampedScrub}
        style={{ "--range-pct": seekPct } as React.CSSProperties}
        onPointerDown={() => {
          pointerScrubbingRef.current = true;
        }}
        onChange={(e) => {
          const nextVal = Number(e.target.value);
          if (pointerScrubbingRef.current) {
            setScrubDraft(nextVal);
          } else {
            setScrubDraft(null);
            seekTo(nextVal);
          }
        }}
        onPointerUp={commitScrub}
        onPointerCancel={commitScrub}
        onBlur={commitScrub}
      />
      <span className="timecode timecode-end">{formatDuration(duration)}</span>
    </div>
  );
}

export function PlayerDock() {
  const {
    queue,
    currentTrack,
    isPlaying,
    isBuffering,
    isCrossfading,
    togglePlayPause,
    nextTrack,
    prevTrack,
    toggleShuffle,
    cycleRepeat,
    playTrackAndStartRadio,
  } = usePlayback();
  const { settings, updateSettings } = useSettings();
  const { capabilities, account } = useSession();
  const { isDrawerOpen, setIsDrawerOpen, setIsSettingsOpen, requestDeleteFromNavidrome } = useUi();
  const { saveToLibrary, toggleStar, isTrackStarred, isTrackInLibrary } = useTrackActions();
  const { isDownloaded: cachedOffline } = useDownloadStatus(currentTrack?.id);
  const { openMiniPlayer } = useMiniPlayer();

  const lastNonZeroVolumeRef = useRef(0.9);
  if (settings.volume > 0.02) {
    lastNonZeroVolumeRef.current = settings.volume;
  }

  const currentInLibrary = currentTrack ? isTrackInLibrary(currentTrack) : false;
  const currentStarred = currentTrack ? isTrackStarred(currentTrack) : false;
  const canSaveCurrent =
    Boolean(currentTrack) &&
    !currentInLibrary &&
    (capabilities.save_to_library_enabled || account?.isDemo === true);
  const canDelete =
    Boolean(currentInLibrary) &&
    (account?.isDemo === true ||
      (capabilities.library_delete_enabled ?? capabilities.save_to_library_enabled));
  const volumePct = `${Math.max(0, Math.min(100, settings.volume * 100)).toFixed(1)}%`;

  return (
    <footer className="player-dock" aria-label="Playback controls">
      <div className="dock-left">
        {currentTrack ? (
          <>
            <button
              type="button"
              className="dock-track-btn"
              aria-expanded={isDrawerOpen}
              onClick={() => setIsDrawerOpen(!isDrawerOpen)}
              title="Open queue, lyrics, and radio tuner"
            >
              <Artwork src={currentTrack.artwork_url} alt={currentTrack.title} size={48} radius={8} />
              <div className="track-row-text">
                <div className="track-row-title-line">
                  <span className="track-row-title">{currentTrack.title}</span>
                  {!currentInLibrary && <span className="badge badge-new">NEW</span>}
                  {cachedOffline && <span className="badge badge-offline">OFFLINE</span>}
                </div>
                <div className="track-row-sub">
                  {currentTrack.artist}
                  {queue.contextTitle ? ` · ${queue.contextTitle}` : ""}
                </div>
              </div>
            </button>

            {canSaveCurrent && currentTrack && (
              <button
                type="button"
                className="icon-btn"
                title="Save permanently to Navidrome"
                aria-label="Save permanently to Navidrome"
                onClick={() => void saveToLibrary(currentTrack, false)}
              >
                <PlusCircle size={17} />
              </button>
            )}

            <button
              type="button"
              className={`icon-btn${currentStarred ? " active" : ""}`}
              title={currentStarred ? "Remove like" : "Like song"}
              aria-label="Like current song"
              aria-pressed={currentStarred}
              onClick={() => void toggleStar(currentTrack)}
            >
              <Heart size={16} fill={currentStarred ? "currentColor" : "none"} />
            </button>

            <button
              type="button"
              className="icon-btn"
              title="Start Mix from this song"
              aria-label="Start Mix from current song"
              onClick={() => void playTrackAndStartRadio(currentTrack)}
            >
              <Radio size={16} />
            </button>

            {canDelete && (
              <button
                type="button"
                className="icon-btn"
                title="Delete from Navidrome"
                aria-label="Delete current song from Navidrome"
                onClick={() => requestDeleteFromNavidrome(currentTrack)}
              >
                <Trash2 size={15} />
              </button>
            )}
          </>
        ) : (
          <div style={{ color: "var(--ink-muted)", fontSize: 13 }}>
            Pick any mix, quick pick, or song to start listening
          </div>
        )}
      </div>

      <div className="dock-center">
        <div className="dock-transport">
          <button
            type="button"
            className={`icon-btn${queue.isShuffled ? " active" : ""}`}
            aria-label="Toggle shuffle"
            aria-pressed={queue.isShuffled}
            onClick={toggleShuffle}
          >
            <Shuffle size={15} />
          </button>

          <button
            type="button"
            className="icon-btn"
            aria-label="Previous track"
            onClick={prevTrack}
          >
            <SkipBack size={17} fill="currentColor" />
          </button>

          <button
            type="button"
            className="play-pill-btn"
            aria-label={isPlaying ? "Pause" : "Play"}
            disabled={!currentTrack && !account}
            onClick={togglePlayPause}
          >
            {isPlaying ? (
              <Pause size={18} fill="currentColor" />
            ) : isBuffering ? (
              <Loader2 size={18} className="spin" />
            ) : (
              <Play size={18} fill="currentColor" style={{ marginLeft: 2 }} />
            )}
          </button>

          <button
            type="button"
            className="icon-btn"
            aria-label="Next track"
            onClick={nextTrack}
          >
            <SkipForward size={17} fill="currentColor" />
          </button>

          <button
            type="button"
            className={`icon-btn${queue.repeatMode !== "off" ? " active" : ""}`}
            aria-label={`Repeat mode: ${queue.repeatMode}`}
            onClick={cycleRepeat}
          >
            {queue.repeatMode === "one" ? <Repeat1 size={15} /> : <Repeat size={15} />}
          </button>
        </div>

        <Scrubber />
      </div>

      <div className="dock-right">
        <button
          type="button"
          className={`crossfade-pill${isCrossfading ? " active" : ""}`}
          title="Equal-power crossfade settings"
          aria-label="Open crossfade settings"
          onClick={() => setIsSettingsOpen(true)}
        >
          {settings.crossfadeDuration === 0
            ? "Gapless"
            : isCrossfading
              ? "Crossfading"
              : `${settings.crossfadeDuration}s Fade`}
        </button>

        <button
          type="button"
          className={`icon-btn${isDrawerOpen ? " active" : ""}`}
          aria-label="Toggle queue, lyrics, and radio drawer"
          aria-expanded={isDrawerOpen}
          title="Queue, Lyrics & Radio"
          onClick={() => setIsDrawerOpen(!isDrawerOpen)}
        >
          <ListMusic size={17} />
        </button>

        <button
          type="button"
          className="icon-btn"
          aria-label="Pop out mini-player"
          title="Pop out floating mini-player"
          onClick={() => void openMiniPlayer()}
        >
          <PictureInPicture2 size={16} />
        </button>

        <div className="volume-control">
          <button
            type="button"
            className="icon-btn volume-mute-btn"
            aria-label={settings.volume === 0 ? "Unmute" : "Mute"}
            title={settings.volume === 0 ? "Unmute" : "Mute"}
            onClick={() =>
              updateSettings({
                volume: settings.volume === 0 ? lastNonZeroVolumeRef.current : 0,
              })
            }
          >
            {settings.volume === 0 ? <VolumeX size={16} /> : <Volume2 size={16} />}
          </button>
          <input
            type="range"
            className="range-slider volume-slider"
            aria-label="Volume"
            min={0}
            max={1}
            step={0.02}
            value={settings.volume}
            style={{ "--range-pct": volumePct } as React.CSSProperties}
            onChange={(e) => updateSettings({ volume: Number(e.target.value) })}
          />
        </div>
      </div>
    </footer>
  );
}
