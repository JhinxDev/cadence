import { useEffect, useMemo, useRef, useState } from "react";
import { useApp, useLyrics, usePlaybackActions } from "../../state/CadenceContext";
import { useStoreSelector } from "../../lib/store";
import type { LyricsLine, Track } from "../../types/cadence";
import { Button } from "../ui/Button";
import { EmptyState, Notice } from "../ui/feedback";

/** The line being sung at `ms`, or -1 before the first one. */
export function lineAt(lines: readonly LyricsLine[], ms: number): number {
  let found = -1;
  for (let i = 0; i < lines.length; i += 1) {
    const time = lines[i].time_ms;
    if (time === null || time === undefined) continue;
    if (time > ms) break;
    found = i;
  }
  return found;
}

function SyncedLines({ lines }: { lines: LyricsLine[] }) {
  const app = useApp();
  const { seekTo } = usePlaybackActions();
  // Redraws when the line changes, not four times a second.
  const current = useStoreSelector(app.playback.progress, (s) => lineAt(lines, s.currentTime * 1000 + 200));
  const [following, setFollowing] = useState(true);
  const list = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!following) return;
    const box = list.current;
    const line = box?.querySelector<HTMLElement>(`[data-line="${Math.max(0, current)}"]`);
    if (!box || !line) return;
    // Only the lyrics move. scrollIntoView would also push the window behind them around.
    const at = line.getBoundingClientRect();
    const view = box.getBoundingClientRect();
    box.scrollTo?.({ top: box.scrollTop + at.top - view.top - (view.height - at.height) / 2, behavior: "smooth" });
  }, [current, following, lines]);

  const stopFollowing = () => setFollowing(false);

  return (
    <div className="lyrics-wrap">
      <div
        ref={list}
        className="lyrics is-synced"
        data-scroll=""
        onWheel={stopFollowing}
        onTouchMove={stopFollowing}
        // The scrollbar belongs to the box itself; lines are its children.
        onPointerDown={(event) => event.target === event.currentTarget && stopFollowing()}
        onKeyDown={(event) => /^(Arrow(Up|Down)|Page|Home|End)/.test(event.key) && stopFollowing()}
      >
        {lines.map((line, index) => (
          <button
            key={index}
            type="button"
            data-line={index}
            className={`lyric${index === current ? " is-current" : ""}${index < current ? " is-past" : ""}`}
            aria-current={index === current ? "true" : undefined}
            onClick={() => {
              if (line.time_ms !== null && line.time_ms !== undefined) seekTo(line.time_ms / 1000);
              setFollowing(true);
            }}
          >
            {line.text || " "}
          </button>
        ))}
      </div>
      {following ? null : (
        <Button className="follow" variant="secondary" small onClick={() => setFollowing(true)}>
          Follow the song
        </Button>
      )}
    </div>
  );
}

export function LyricsView({ track }: { track: Track | null }) {
  const { status, lyrics, error, retry } = useLyrics(track);
  const lines = useMemo(() => lyrics?.lines ?? [], [lyrics]);
  if (!track) return <EmptyState title="Nothing playing">Play a song to see its words.</EmptyState>;
  if (status === "loading" || status === "idle") return <p className="faint lyrics-message">Looking for the words</p>;
  if (status === "error") return <Notice onRetry={retry}>{error ?? "Could not load the lyrics"}</Notice>;
  if (!lyrics || status === "empty") {
    return <EmptyState title="No lyrics for this song">None were found on your server.</EmptyState>;
  }
  if (lyrics.synced && lines.length) return <SyncedLines key={track.id} lines={lines} />;
  return (
    <div className="lyrics-wrap">
      <div className="lyrics is-plain selectable" data-scroll="" tabIndex={0}>
        {(lyrics.plain_text ?? lines.map((l) => l.text).join("\n")).split("\n").map((text, i) => (
          <p key={i}>{text || " "}</p>
        ))}
      </div>
    </div>
  );
}
