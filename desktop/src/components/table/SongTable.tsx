/* The one list of songs: every page, the queue and search use it. */
import React, { useCallback, useId, useLayoutEffect, useMemo, useRef, useState } from "react";
import { ArrowDown, ArrowUp } from "lucide-react";
import { useApp, useConnectivity, useSession, usePlaybackActions } from "../../state/CadenceContext";
import type { Track } from "../../types/cadence";
import { trackMenu } from "../menus/actions";
import { useWidth } from "../ui/hooks";
import { openMenu } from "../ui/menuStore";
import { draggedSongs, endDrag, startDrag } from "./drag";
import { SongRow, type RowHandlers } from "./SongRow";
import {
  buildRows,
  fitColumns,
  nextSort,
  NO_SELECTION,
  sameName,
  selectAt,
  type Column,
  type Selection,
  type SortKey,
  type TableSort,
} from "./tableModel";
import { scrollParent, useVirtualRows } from "./useVirtualRows";

export const ROW_HEIGHT = 44;

const HEADINGS: Record<Column, { label: string; sort: SortKey }> = {
  album: { label: "Album", sort: "album" },
  plays: { label: "Plays", sort: "plays" },
  added: { label: "Added", sort: "added" },
  duration: { label: "Length", sort: "duration" },
};

export interface SongTableProps {
  /** Read by screen readers. */
  label: string;
  tracks: Track[];
  rowKeys?: string[];
  lead?: "number" | "cover";
  /** The number shown in a "number" list; the place in the list without it. */
  numberOf?: (track: Track, index: number) => number;
  columns?: Column[];
  header?: boolean;
  sort?: TableSort | null;
  onSortChange?: (sort: TableSort | null) => void;
  /** False when the list has no order of its own to go back to. */
  ownOrder?: boolean;
  context?: { title: string; kind?: "album" | "playlist" | "mix" | "list" };
  /** Without it, playing a row plays this list from that row. */
  onPlay?: (position: number, tracks: Track[], index: number) => void;
  onReorder?: (from: number, to: number) => void;
  onRemove?: (indexes: number[]) => void;
  removeLabel?: string;
  onDropSongs?: (tracks: Track[], index: number) => void;
  currentIndex?: number;
  /** A Save button on songs that are not in the library. */
  saveButtons?: boolean;
  /** What stands under each title: the artist, or the album on that artist's own page. */
  secondLine?: "artist" | "album";
  /** The album's artist: their rows carry no artist line, and the heading drops "Artist". */
  ownArtist?: string;
  /** From this width on the list reads down one column, then down a second. */
  splitAt?: number;
}

const DEFAULT_COLUMNS: Column[] = ["album", "duration"];

export function SongTable({
  label,
  tracks,
  rowKeys,
  lead = "cover",
  numberOf,
  columns: wanted = DEFAULT_COLUMNS,
  header = true,
  sort: controlledSort,
  onSortChange,
  ownOrder = true,
  context,
  onPlay,
  onReorder,
  onRemove,
  removeLabel = "Remove",
  onDropSongs,
  currentIndex,
  saveButtons = false,
  secondLine = "artist",
  ownArtist,
  splitAt,
}: SongTableProps) {
  const app = useApp();
  const { playTracks } = usePlaybackActions();
  const { online } = useConnectivity();
  const { capabilities } = useSession();
  const source = useId();
  const root = useRef<HTMLDivElement>(null);
  const body = useRef<HTMLDivElement>(null);
  const [ownSort, setOwnSort] = useState<TableSort | null>(null);
  const sort = controlledSort !== undefined ? controlledSort : ownSort;
  const rows = useMemo(() => buildRows(tracks, sort, rowKeys), [tracks, sort, rowKeys]);
  const keys = useMemo(() => rows.map((r) => r.key), [rows]);
  const [selection, setSelection] = useState<Selection>(NO_SELECTION);
  const [drop, setDrop] = useState<{ position: number; side: "before" | "after" } | null>(null);
  const [focusRequest, setFocusRequest] = useState(0);
  const wantsFocus = useRef(false);
  const width = useWidth(root, 900);
  const split = splitAt !== undefined && width >= splitAt && rows.length > 1;
  /** Rows from the top to the bottom of the list, in each of its columns. */
  const lines = split ? Math.ceil(rows.length / 2) : rows.length;
  const { columns, template } = useMemo(
    () => fitColumns(split ? (width - 24) / 2 : width, wanted, saveButtons ? 104 : 68),
    [split, width, wanted, saveButtons]
  );
  const { start, end } = useVirtualRows(body, lines, ROW_HEIGHT);
  const cursor = Math.min(selection.cursor, Math.max(0, rows.length - 1));

  // Event handlers read the latest list through this, so rows do not re-render when it changes.
  const latest = useRef({ rows, keys, selection, sort, tracks });
  latest.current = { rows, keys, selection, sort, tracks };
  const props = useRef({ onPlay, onReorder, onRemove, onDropSongs, context, removeLabel });
  props.current = { onPlay, onReorder, onRemove, onDropSongs, context, removeLabel };

  const chosen = () => {
    const { rows: list, selection: chosenNow } = latest.current;
    return list.filter((r) => chosenNow.keys.has(r.key));
  };
  const update = (next: Selection) => {
    latest.current.selection = next;
    setSelection(next);
  };

  const play = useCallback(
    (position: number) => {
      const { rows: list } = latest.current;
      const row = list[position];
      if (!row) return;
      const ordered = list.map((r) => r.track);
      const { onPlay: custom, context: at } = props.current;
      if (custom) custom(position, ordered, row.index);
      else playTracks(ordered, position, { contextTitle: at?.title, contextKind: at?.kind });
    },
    [playTracks]
  );

  const remove = () => {
    const indexes = chosen().map((r) => r.index);
    if (indexes.length) props.current.onRemove?.(indexes);
    update(NO_SELECTION);
  };

  const menu = (event: React.MouseEvent, position: number) => {
    const row = latest.current.rows[position];
    if (!row) return;
    if (!latest.current.selection.keys.has(row.key)) {
      update(selectAt(latest.current.selection, latest.current.keys, position));
    }
    const picked = chosen();
    const { onRemove: canRemove, removeLabel: removeText } = props.current;
    openMenu(
      event,
      picked.length === 1 ? `Actions for ${picked[0].track.title}` : `Actions for ${picked.length} songs`,
      trackMenu(app, picked.map((r) => r.track), {
        remove: canRemove
          ? { label: removeText, run: () => canRemove(picked.map((r) => r.index)) }
          : undefined,
      })
    );
  };

  const handlers = useRef<RowHandlers | null>(null);
  handlers.current ??= {
    click: (event, position) =>
      update(
        selectAt(latest.current.selection, latest.current.keys, position, {
          toggle: event.ctrlKey || event.metaKey,
          range: event.shiftKey,
        })
      ),
    play: (position) => play(position),
    menu: (event, position) => menuRef.current(event, position),
    dragStart: (event, position) => {
      const row = latest.current.rows[position];
      if (!latest.current.selection.keys.has(row.key)) {
        update(selectAt(latest.current.selection, latest.current.keys, position));
      }
      startDrag(event, { tracks: chosen().map((r) => r.track), source, index: row.index });
    },
    dragOver: (event, position) => {
      const drag = draggedSongs(event);
      if (!drag) return;
      const inside = drag.source === source;
      const { onReorder: reorder, onDropSongs: add } = props.current;
      if (inside ? !reorder || latest.current.sort : !add) return;
      event.preventDefault();
      event.dataTransfer.dropEffect = inside ? "move" : "copy";
      const box = event.currentTarget.getBoundingClientRect();
      const side = event.clientY < box.top + box.height / 2 ? "before" : "after";
      setDrop((old) => (old?.position === position && old.side === side ? old : { position, side }));
    },
    drop: (event, position) => {
      const drag = draggedSongs(event);
      setDrop(null);
      const row = latest.current.rows[position];
      if (!drag || !row) return;
      event.preventDefault();
      event.stopPropagation();
      const box = event.currentTarget.getBoundingClientRect();
      const at = row.index + (event.clientY < box.top + box.height / 2 ? 0 : 1);
      if (drag.source !== source) {
        props.current.onDropSongs?.(drag.tracks, at);
        return;
      }
      const to = drag.index < at ? at - 1 : at;
      if (to !== drag.index) props.current.onReorder?.(drag.index, to);
      update(NO_SELECTION);
    },
    dragEnd: () => {
      endDrag();
      setDrop(null);
    },
  };
  const menuRef = useRef(menu);
  menuRef.current = menu;

  const moveTo = (position: number, mods: { range?: boolean; keep?: boolean } = {}) => {
    const at = Math.max(0, Math.min(position, latest.current.rows.length - 1));
    update(
      mods.keep
        ? { ...latest.current.selection, cursor: at }
        : selectAt(latest.current.selection, latest.current.keys, at, { range: mods.range })
    );
    // The row may not be drawn yet: scroll to it, then focus it.
    const scroller = scrollParent(body.current);
    if (scroller && body.current) {
      const line = at % Math.max(1, lines);
      const top = body.current.getBoundingClientRect().top - scroller.getBoundingClientRect().top + line * ROW_HEIGHT;
      const head = header ? 34 : 0;
      if (top < head) scroller.scrollTop += top - head;
      else if (top + ROW_HEIGHT > scroller.clientHeight) scroller.scrollTop += top + ROW_HEIGHT - scroller.clientHeight;
    }
    wantsFocus.current = true;
    setFocusRequest((n) => n + 1);
  };

  // Once only: scrolling later must not pull the focus back from wherever it has gone.
  useLayoutEffect(() => {
    if (!wantsFocus.current) return;
    const row = body.current?.querySelector<HTMLElement>(`[data-position="${cursor}"]`);
    if (!row) return;
    row.focus({ preventScroll: true });
    wantsFocus.current = false;
  }, [focusRequest, start, end, split]);

  const onKeyDown = (event: React.KeyboardEvent) => {
    const onRow = (event.target as HTMLElement).getAttribute("role") === "row";
    const command = event.ctrlKey || event.metaKey;
    const page = Math.max(1, Math.floor((scrollParent(body.current)?.clientHeight ?? 440) / ROW_HEIGHT) - 1);
    const steps: Record<string, number> = { ArrowDown: 1, ArrowUp: -1, PageDown: page, PageUp: -page };
    // Left and Right cross between the two columns; with Ctrl they stay the next and previous song.
    if (split && !command && !event.altKey) {
      if (event.key === "ArrowRight" && cursor < lines) steps.ArrowRight = lines;
      if (event.key === "ArrowLeft" && cursor >= lines) steps.ArrowLeft = -lines;
    }
    if (event.altKey && (event.key === "ArrowUp" || event.key === "ArrowDown")) {
      const row = latest.current.rows[cursor];
      const to = row ? row.index + steps[event.key] : -1;
      if (!onReorder || sort || to < 0 || to >= tracks.length) return;
      onReorder(row.index, to);
      moveTo(cursor + steps[event.key]);
    } else if (event.altKey) {
      return;
    } else if (event.key in steps) {
      moveTo(cursor + steps[event.key], { range: event.shiftKey, keep: command });
    } else if (event.key === "Home" || event.key === "End") {
      moveTo(event.key === "Home" ? 0 : rows.length - 1, { range: event.shiftKey });
    } else if (command && event.key.toLowerCase() === "a") {
      update({ keys: new Set(latest.current.keys), anchor: 0, cursor });
    } else if (event.key === "Enter" && onRow) {
      play(cursor);
    } else if (event.key === "Delete" && onRemove) {
      remove();
    } else if (event.key === "Escape" && selection.keys.size) {
      update({ ...NO_SELECTION, cursor, anchor: cursor });
    } else return;
    event.preventDefault();
    // Ctrl with the arrows means the next song only outside a list.
    event.stopPropagation();
  };

  const changeSort = (key: SortKey) => {
    const next = nextSort(sort, key, ownOrder);
    setSelection(NO_SELECTION);
    if (onSortChange) onSortChange(next);
    else setOwnSort(next);
  };

  const showsArtist = !ownArtist || tracks.some((t) => !sameName(t.artist, ownArtist));

  const heading = (text: string, key: SortKey, className = "", side = 0) => {
    const active = sort?.key === key;
    const Arrow = sort?.reversed ? ArrowUp : ArrowDown;
    return (
      <div
        role="columnheader"
        className={className}
        aria-sort={active ? (sort.reversed ? "descending" : "ascending") : "none"}
      >
        <button
          type="button"
          tabIndex={side ? -1 : undefined}
          className={active ? "is-sorted" : ""}
          onClick={() => changeSort(key)}
        >
          {text}
          {active ? <Arrow size={12} aria-hidden="true" /> : null}
        </button>
      </div>
    );
  };

  return (
    <div
      ref={root}
      className={`song-table${split ? " is-split" : ""}`}
      role="grid"
      aria-label={label}
      aria-multiselectable="true"
      aria-rowcount={rows.length + (header ? 1 : 0)}
      style={{ "--columns": template } as React.CSSProperties}
      onKeyDown={onKeyDown}
      onDragLeave={(event) => {
        if (!root.current?.contains(event.relatedTarget as Node)) setDrop(null);
      }}
    >
      {header ? (
        <div className="song-heads">
          {(split ? [0, 1] : [0]).map((side) => (
            // The second heading repeats the first for the eye and the pointer only.
            <div key={side} className="song-head" role={side ? "presentation" : "row"} aria-hidden={side ? true : undefined}>
              <div role="columnheader" className="cell-lead">
                <span className={lead === "number" ? "" : "sr-only"}>#</span>
              </div>
              <div className="head-title" role="presentation">
                {heading("Title", "title", "", side)}
                {secondLine === "album"
                  ? heading("Album", "album", "", side)
                  : showsArtist
                    ? heading("Artist", "artist", "", side)
                    : null}
              </div>
              {columns.map((column) => (
                <React.Fragment key={column}>
                  {heading(HEADINGS[column].label, HEADINGS[column].sort, `cell-${column}`, side)}
                </React.Fragment>
              ))}
              <div role="columnheader">
                <span className="sr-only">Actions</span>
              </div>
            </div>
          ))}
        </div>
      ) : null}
      <div ref={body} className="song-body" role="rowgroup" style={{ height: lines * ROW_HEIGHT }}>
        {/* Reading order: down the first column, then down the second. */}
        {(split ? [0, 1] : [0]).flatMap((side) =>
          rows.slice(side * lines + start, Math.min(side * lines + end, (side + 1) * lines)).map((row, offset) => {
            const position = side * lines + start + offset;
            return (
              <SongRow
                key={row.key}
                row={row}
                position={position}
                line={start + offset}
                column={split ? (side as 0 | 1) : undefined}
                secondLine={secondLine}
                ownArtist={ownArtist}
                columns={columns}
                lead={lead}
                number={numberOf ? numberOf(row.track, row.index) : row.index + 1}
                selected={selection.keys.has(row.key)}
                active={position === cursor}
                current={currentIndex === undefined ? undefined : row.index === currentIndex}
                offline={!online}
                previewsOnly={!capabilities.full_discovery_streaming}
                dropSide={drop?.position === position ? drop.side : null}
                handlers={handlers.current as RowHandlers}
                saveButton={saveButtons}
              />
            );
          })
        )}
      </div>
    </div>
  );
}
