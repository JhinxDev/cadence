import React, { useMemo } from "react";
import { ListMusic, LoaderCircle, Undo2 } from "lucide-react";
import { useApp, usePlayback } from "../../state/CadenceContext";
import type { RadioMode, Track } from "../../types/cadence";
import { queued, trackMenu } from "../menus/actions";
import { draggedSongs } from "../table/drag";
import { PlayingBars } from "../table/PlayingBars";
import { SongTable } from "../table/SongTable";
import { Button, IconButton } from "../ui/Button";
import { Segmented } from "../ui/controls";
import { Cover } from "../ui/Cover";
import { EmptyState, Notice } from "../ui/feedback";
import { openMenu } from "../ui/menuStore";

export const RADIO_MODES: Array<{ value: RadioMode; label: string }> = [
  { value: "familiar", label: "Familiar" },
  { value: "balanced", label: "Balanced" },
  { value: "discover", label: "New" },
];

export function QueueTab() {
  const app = useApp();
  const player = usePlayback();
  const { queue, currentTrack, canUndoQueue, isWaitingForRadio, radioError, isSwitchingRadioMode } = player;
  const from = queue.currentIndex + 1;
  const upcoming = useMemo(() => queue.tracks.slice(from), [queue.tracks, from]);
  const keys = useMemo(() => queue.keys.slice(from).map(String), [queue.keys, from]);

  const remove = (indexes: number[]) => {
    // From the end, so the earlier places stay true.
    [...indexes].sort((a, b) => b - a).forEach((index) => player.removeFromQueue(from + index));
    queued(app, indexes.length === 1 ? "Removed from the queue" : `Removed ${indexes.length} songs`, indexes.length);
  };
  const clear = () => {
    player.clearUpcoming();
    queued(app, "Cleared the queue");
  };
  const acceptDrop = (event: React.DragEvent) => {
    if (!draggedSongs(event)) return;
    event.preventDefault();
  };
  const dropAtEnd = (event: React.DragEvent) => {
    const drag = draggedSongs(event);
    if (!drag) return;
    event.preventDefault();
    player.addToQueue(drag.tracks);
    queued(app, drag.tracks.length === 1 ? "Added to the queue" : `Added ${drag.tracks.length} songs`);
  };

  if (!currentTrack) {
    return (
      <div onDragOver={acceptDrop} onDrop={dropAtEnd}>
        <EmptyState icon={<ListMusic size={32} />} title="Nothing queued">
          Play a song, or drag songs here.
        </EmptyState>
      </div>
    );
  }

  return (
    <div className="queue" onDragOver={acceptDrop} onDrop={dropAtEnd}>
      <div
        className="queue-now"
        onContextMenu={(event) => openMenu(event, `Actions for ${currentTrack.title}`, trackMenu(app, [currentTrack]))}
      >
        <Cover src={currentTrack.artwork_url} size={48} />
        <div className="queue-now-text">
          <span className="ellipsis is-current-title">{currentTrack.title}</span>
          <span className="ellipsis muted">{currentTrack.artist}</span>
        </div>
        <PlayingBars />
      </div>

      {queue.isRadioActive ? (
        <div className="queue-mode">
          <Segmented
            label="How the radio picks songs"
            options={RADIO_MODES}
            value={queue.radioMode}
            onChange={(mode) => void player.switchRadioMode(mode)}
          />
          {isSwitchingRadioMode ? <LoaderCircle size={16} className="spinner faint" aria-label="Loading" /> : null}
        </div>
      ) : null}

      <div className="queue-head">
        <h3>Next up</h3>
        {canUndoQueue ? (
          <IconButton label="Undo the last change" onClick={player.undoQueueEdit}>
            <Undo2 size={16} />
          </IconButton>
        ) : null}
        <Button variant="ghost" small onClick={clear} disabled={!upcoming.length}>
          Clear
        </Button>
      </div>

      {upcoming.length ? (
        <SongTable
          label="Next up"
          tracks={upcoming}
          rowKeys={keys}
          columns={["duration"]}
          header={false}
          sort={null}
          onPlay={(_position, _tracks: Track[], index) => player.jumpToQueueIndex(from + index)}
          onReorder={(a, b) => player.moveInQueue(from + a, from + b)}
          onRemove={remove}
          removeLabel="Remove from queue"
          onDropSongs={(tracks) => {
            player.addToQueue(tracks);
            queued(app, tracks.length === 1 ? "Added to the queue" : `Added ${tracks.length} songs`);
          }}
        />
      ) : (
        <p className="faint queue-note">Nothing after this song.</p>
      )}

      {isWaitingForRadio ? (
        <p className="faint queue-note" role="status">
          <LoaderCircle size={14} className="spinner" /> Finding more songs
        </p>
      ) : null}
      {radioError ? (
        <Notice onRetry={() => void player.retry()}>{radioError}</Notice>
      ) : null}
    </div>
  );
}
