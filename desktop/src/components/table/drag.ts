/* Songs being dragged. The browser's own drag data only carries text, so they are held here. */
import type React from "react";
import type { Track } from "../../types/cadence";

export const DRAG_TYPE = "application/x-cadence-tracks";

interface Drag {
  tracks: Track[];
  /** The list the drag started in, which may reorder instead of adding. */
  source: string;
  index: number;
}

let current: Drag | null = null;

export function startDrag(event: React.DragEvent, drag: Drag): void {
  current = drag;
  event.dataTransfer.effectAllowed = "copyMove";
  event.dataTransfer.setData(DRAG_TYPE, "songs");
  event.dataTransfer.setData("text/plain", drag.tracks.map((t) => `${t.artist}: ${t.title}`).join("\n"));
}

export function endDrag(): void {
  current = null;
}

export function draggedSongs(event: React.DragEvent): Drag | null {
  return Array.from(event.dataTransfer.types).includes(DRAG_TYPE) ? current : null;
}
