/* What the song table does without the DOM: sorting, selection and which columns fit. */
import { sortSongs, type SongSort } from "../../state/sort";
import type { Track } from "../../types/cadence";

export type SortKey = Extract<SongSort, "title" | "artist" | "album" | "added" | "plays" | "duration">;

export interface TableSort {
  key: SortKey;
  reversed: boolean;
}

export interface Row {
  track: Track;
  /** Place in the unsorted list, which is what a queue or playlist knows. */
  index: number;
  key: string;
}

export const sameName = (a: string, b: string): boolean =>
  a.trim().toLowerCase() === b.trim().toLowerCase();

export function buildRows(tracks: readonly Track[], sort: TableSort | null, keys?: readonly string[]): Row[] {
  const rows = tracks.map((track, index) => ({ track, index, key: keys?.[index] ?? `${track.id}:${index}` }));
  if (!sort) return rows;
  const order = sortSongs(
    tracks.map((track, index) => ({ ...track, row_index: index })),
    sort.key
  ) as Array<Track & { row_index: number }>;
  const sorted = order.map((t) => rows[t.row_index]);
  return sort.reversed ? sorted.reverse() : sorted;
}

/** A header click: sort, then reverse, then back to the list's own order. */
export function nextSort(current: TableSort | null, key: SortKey, ownOrder: boolean): TableSort | null {
  if (current?.key !== key) return { key, reversed: false };
  if (!current.reversed) return { key, reversed: true };
  return ownOrder ? null : { key, reversed: false };
}

export interface Selection {
  keys: ReadonlySet<string>;
  /** Where a Shift range starts. */
  anchor: number;
  /** The row the keyboard is on. */
  cursor: number;
}

export const NO_SELECTION: Selection = { keys: new Set(), anchor: 0, cursor: 0 };

/** Click and keyboard selection with Ctrl (toggle) and Shift (range), by position on screen. */
export function selectAt(
  selection: Selection,
  keys: readonly string[],
  position: number,
  mods: { toggle?: boolean; range?: boolean } = {}
): Selection {
  if (!keys.length) return NO_SELECTION;
  const at = Math.max(0, Math.min(position, keys.length - 1));
  if (mods.range) {
    const from = Math.max(0, Math.min(selection.anchor, keys.length - 1));
    const range = keys.slice(Math.min(from, at), Math.max(from, at) + 1);
    const base = mods.toggle ? [...selection.keys] : [];
    return { keys: new Set([...base, ...range]), anchor: from, cursor: at };
  }
  if (mods.toggle) {
    const next = new Set(selection.keys);
    if (next.has(keys[at])) next.delete(keys[at]);
    else next.add(keys[at]);
    return { keys: next, anchor: at, cursor: at };
  }
  return { keys: new Set([keys[at]]), anchor: at, cursor: at };
}

export type Column = "album" | "plays" | "added" | "duration";

/** The narrowest list each column is shown in; extra columns drop as space shrinks. */
const MIN_WIDTH: Record<Column, number> = { added: 880, plays: 720, album: 560, duration: 300 };
const TRACKS: Record<Column, string> = {
  album: "minmax(0, 3fr)",
  plays: "64px",
  added: "112px",
  duration: "56px",
};

export function fitColumns(
  width: number,
  wanted: readonly Column[],
  actions = 68
): { columns: Column[]; template: string } {
  // Without an album column there is room for the play count much sooner.
  const narrowest = (column: Column) =>
    column === "plays" && !wanted.includes("album") ? 440 : MIN_WIDTH[column];
  const columns = wanted.filter((column) => width >= narrowest(column));
  return {
    columns,
    template: ["40px", "minmax(0, 4fr)", ...columns.map((c) => TRACKS[c]), `${actions}px`].join(" "),
  };
}
