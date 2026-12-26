import {
  Download,
  Heart,
  MinusCircle,
  MoreHorizontal,
  PlusCircle,
  Radio,
  Trash2,
} from "lucide-react";
import { useEffect, useRef, useState } from "react";
import {
  useDownloadActions,
  useDownloadStatus,
  useIsCurrentTrack,
  usePlaybackActions,
  useSession,
  useTrackActions,
  useUi,
} from "../state/CadenceContext";
import type { Track } from "../types/cadence";
import { Artwork } from "./Artwork";

export function formatDuration(seconds: number): string {
  const safe = Math.max(0, Math.floor(seconds));
  const m = Math.floor(safe / 60);
  const s = safe % 60;
  return `${m}:${String(s).padStart(2, "0")}`;
}

export function TrackRow({
  track,
  onPlay,
  onStartRadio,
  onRemoveFromPlaylist,
  showReason = true,
}: {
  track: Track;
  onPlay: () => void;
  onStartRadio?: () => void;
  onRemoveFromPlaylist?: () => void;
  showReason?: boolean;
}) {
  const { capabilities, account } = useSession();
  const { savingTrackIds, saveToLibrary, toggleStar, isTrackStarred, isTrackInLibrary } =
    useTrackActions();
  const { downloadOffline, removeOfflineDownload } = useDownloadActions();
  const { isDownloaded: cachedOffline, isDownloading } = useDownloadStatus(track.id);
  const { requestDeleteFromNavidrome } = useUi();
  const { playTrackAndStartRadio } = usePlaybackActions();

  const [menuOpen, setMenuOpen] = useState(false);
  const menuRef = useRef<HTMLDivElement>(null);
  const isCurrent = useIsCurrentTrack(track.id);
  const inLibrary = isTrackInLibrary(track);
  const starred = isTrackStarred(track);
  const isSaving = savingTrackIds.has(track.id);
  const canSave =
    !inLibrary && (capabilities.save_to_library_enabled || account?.isDemo === true);
  const canDelete =
    inLibrary &&
    (account?.isDemo === true ||
      (capabilities.library_delete_enabled ?? capabilities.save_to_library_enabled));

  useEffect(() => {
    if (!menuOpen) return;
    const onPointerDown = (e: PointerEvent) => {
      if (menuRef.current && !menuRef.current.contains(e.target as Node)) {
        setMenuOpen(false);
      }
    };
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") setMenuOpen(false);
    };
    window.addEventListener("pointerdown", onPointerDown);
    window.addEventListener("keydown", onKey);
    return () => {
      window.removeEventListener("pointerdown", onPointerDown);
      window.removeEventListener("keydown", onKey);
    };
  }, [menuOpen]);

  const subtitle = showReason && track.reason ? `${track.artist} · ${track.reason}` : track.artist;

  return (
    <div className={`track-row${isCurrent ? " playing" : ""}`}>
      <button type="button" className="track-row-main" onClick={onPlay}>
        <Artwork src={track.artwork_url} alt={track.title} size={46} radius={8} />
        <div className="track-row-text">
          <div className="track-row-title-line">
            <span className="track-row-title">{track.title}</span>
            {!inLibrary && <span className="badge badge-new">NEW</span>}
            {inLibrary && track.affinity_label && (
              <span className="badge badge-affinity">{track.affinity_label}</span>
            )}
            {cachedOffline && <span className="badge badge-offline">OFFLINE</span>}
          </div>
          <div className="track-row-sub">{subtitle}</div>
        </div>
      </button>

      <div className="track-row-actions">
        {canSave && (
          <button
            type="button"
            className="icon-btn"
            aria-label={`Save ${track.title} to Navidrome`}
            title="Save permanently to Navidrome"
            disabled={isSaving}
            onClick={() => void saveToLibrary(track, false)}
          >
            <PlusCircle size={17} />
          </button>
        )}

        <button
          type="button"
          className={`icon-btn${starred ? " active" : ""}`}
          aria-label={starred ? `Remove like on ${track.title}` : `Like ${track.title}`}
          title={starred ? "Liked" : "Like"}
          onClick={() => void toggleStar(track)}
        >
          <Heart size={16} fill={starred ? "currentColor" : "none"} />
        </button>

        {track.duration_sec > 0 && (
          <span className="track-duration">{formatDuration(track.duration_sec)}</span>
        )}

        <div className="menu-anchor" ref={menuRef}>
          <button
            type="button"
            className="icon-btn"
            aria-label={`More options for ${track.title}`}
            aria-expanded={menuOpen}
            onClick={() => setMenuOpen((v) => !v)}
          >
            <MoreHorizontal size={17} />
          </button>

          {menuOpen && (
            <div className="dropdown-menu" role="menu">
              <button
                type="button"
                className="dropdown-item"
                role="menuitem"
                onClick={() => {
                  setMenuOpen(false);
                  if (onStartRadio) onStartRadio();
                  else void playTrackAndStartRadio(track);
                }}
              >
                <Radio size={15} />
                Start Mix from Song
              </button>

              {canSave && (
                <button
                  type="button"
                  className="dropdown-item"
                  role="menuitem"
                  disabled={isSaving}
                  onClick={() => {
                    setMenuOpen(false);
                    void saveToLibrary(track, false);
                  }}
                >
                  <PlusCircle size={15} />
                  Save to Navidrome
                </button>
              )}

              <button
                type="button"
                className="dropdown-item"
                role="menuitem"
                onClick={() => {
                  setMenuOpen(false);
                  void toggleStar(track);
                }}
              >
                <Heart size={15} />
                {starred ? "Remove Like" : "Like Song"}
              </button>

              {cachedOffline ? (
                <button
                  type="button"
                  className="dropdown-item"
                  role="menuitem"
                  onClick={() => {
                    setMenuOpen(false);
                    void removeOfflineDownload(track);
                  }}
                >
                  <MinusCircle size={15} />
                  Remove Offline Cache
                </button>
              ) : (
                <button
                  type="button"
                  className="dropdown-item"
                  role="menuitem"
                  disabled={isDownloading}
                  onClick={() => {
                    setMenuOpen(false);
                    downloadOffline([track]);
                  }}
                >
                  <Download size={15} />
                  {isDownloading ? "Caching..." : "Cache Offline"}
                </button>
              )}

              {onRemoveFromPlaylist && (
                <button
                  type="button"
                  className="dropdown-item destructive"
                  role="menuitem"
                  onClick={() => {
                    setMenuOpen(false);
                    onRemoveFromPlaylist();
                  }}
                >
                  <MinusCircle size={15} />
                  Remove from Playlist
                </button>
              )}

              {canDelete && (
                <button
                  type="button"
                  className="dropdown-item destructive"
                  role="menuitem"
                  onClick={() => {
                    setMenuOpen(false);
                    requestDeleteFromNavidrome(track);
                  }}
                >
                  <Trash2 size={15} />
                  Delete from Navidrome
                </button>
              )}
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
