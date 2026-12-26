import { LoaderCircle, Pause, Play, Repeat, Repeat1, Shuffle, SkipBack, SkipForward } from "lucide-react";
import { usePlayback } from "../../state/CadenceContext";
import { IconButton } from "../ui/Button";

const REPEAT_LABEL = { off: "Repeat is off", all: "Repeating the queue", one: "Repeating this song" };

/** Shuffle, previous, play, next and repeat, for the player bar and the full screen. */
export function Transport() {
  const player = usePlayback();
  const { queue, currentTrack, isPlaying, isBuffering, isStartingContext } = player;
  const busy = (isBuffering && isPlaying) || isStartingContext;
  const Repeats = queue.repeatMode === "one" ? Repeat1 : Repeat;
  return (
    <div className="transport">
      <IconButton
        label={queue.isShuffled ? "Shuffle is on" : "Shuffle is off"}
        aria-pressed={queue.isShuffled}
        onClick={player.toggleShuffle}
        disabled={!currentTrack}
      >
        <Shuffle size={16} />
      </IconButton>
      <IconButton label="Previous song" onClick={player.prevTrack} disabled={!currentTrack}>
        <SkipBack size={18} fill="currentColor" />
      </IconButton>
      <button
        type="button"
        className="play-button"
        aria-label={isPlaying ? "Pause" : "Play"}
        data-tip={isPlaying ? "Pause" : "Play"}
        onClick={player.togglePlayPause}
      >
        {busy ? (
          <LoaderCircle size={18} className="spinner" />
        ) : isPlaying ? (
          <Pause size={18} fill="currentColor" />
        ) : (
          <Play size={18} fill="currentColor" className="play-glyph" />
        )}
      </button>
      <IconButton label="Next song" onClick={player.nextTrack} disabled={!currentTrack}>
        <SkipForward size={18} fill="currentColor" />
      </IconButton>
      <IconButton
        label={REPEAT_LABEL[queue.repeatMode]}
        aria-pressed={queue.repeatMode !== "off"}
        onClick={player.cycleRepeat}
        disabled={!currentTrack}
      >
        <Repeats size={16} />
      </IconButton>
    </div>
  );
}
