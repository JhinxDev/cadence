import { useState } from "react";
import { usePlaybackActions, usePlaybackProgress } from "../../state/CadenceContext";
import { formatDuration } from "../../lib/format";
import { Slider } from "../ui/controls";

/** The only part of the window that redraws as the song plays. */
export function Scrubber({ disabled }: { disabled?: boolean }) {
  const { currentTime, duration } = usePlaybackProgress();
  const { seekTo } = usePlaybackActions();
  const [dragged, setDragged] = useState<number | null>(null);
  const shown = dragged ?? currentTime;
  return (
    <div className="scrubber">
      <span className="scrubber-time">{formatDuration(shown)}</span>
      <Slider
        label="Position in the song"
        value={shown}
        max={duration}
        step={1}
        disabled={disabled || duration <= 0}
        valueText={`${formatDuration(shown)} of ${formatDuration(duration)}`}
        onChange={setDragged}
        onCommit={() => {
          if (dragged === null) return;
          seekTo(dragged);
          setDragged(null);
        }}
      />
      <span className="scrubber-time">{formatDuration(duration)}</span>
    </div>
  );
}
