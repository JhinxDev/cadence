import React, { memo } from "react";
import { CircleArrowDown, CirclePlus, Ellipsis, Heart, LoaderCircle, Play } from "lucide-react";
import { useApp, useDownloadStatus, useIsCurrentTrack, useTrackFlags } from "../../state/CadenceContext";
import { formatDate, formatDuration } from "../../lib/format";
import { Cover } from "../ui/Cover";
import { PlayingBars } from "./PlayingBars";
import { sameName, type Column, type Row } from "./tableModel";

export interface RowHandlers {
  click(event: React.MouseEvent, position: number): void;
  play(position: number): void;
  menu(event: React.MouseEvent, position: number): void;
  dragStart(event: React.DragEvent, position: number): void;
  dragOver(event: React.DragEvent, position: number): void;
  drop(event: React.DragEvent, position: number): void;
  dragEnd(): void;
}

export interface SongRowProps {
  row: Row;
  position: number;
  /** The place from the top of its column. */
  line: number;
  /** Which of two side-by-side columns; undefined in a plain list. */
  column?: 0 | 1;
  /** What stands under the title. */
  secondLine: "artist" | "album";
  /** The album's artist: rows by them carry no artist line. */
  ownArtist?: string;
  columns: Column[];
  lead: "number" | "cover";
  number: number;
  selected: boolean;
  /** The row that Tab reaches. */
  active: boolean;
  /** Set by the queue, where the same song can be there twice. */
  current?: boolean;
  offline: boolean;
  previewsOnly: boolean;
  dropSide: "before" | "after" | null;
  handlers: RowHandlers;
  saveButton: boolean;
}

export const SongRow = memo(function SongRow({
  row,
  position,
  line,
  column,
  secondLine,
  ownArtist,
  columns,
  lead,
  number,
  selected,
  active,
  current,
  offline,
  previewsOnly,
  dropSide,
  handlers,
  saveButton,
}: SongRowProps) {
  const app = useApp();
  const { track } = row;
  const sameSong = useIsCurrentTrack(track.id);
  const isCurrent = current ?? sameSong;
  const { starred, inLibrary, saving } = useTrackFlags(track);
  const { isDownloaded, isDownloading } = useDownloadStatus(track.id);
  const unplayable = !isDownloaded && (offline || (previewsOnly && !inLibrary && !track.preview_url));
  const tab = active ? 0 : -1;
  const stop = (event: React.MouseEvent) => event.stopPropagation();

  const openArtist = (event: React.MouseEvent) => {
    event.stopPropagation();
    app.router.navigate({ view: "artist", name: track.artist });
  };
  const openAlbum = (event: React.MouseEvent) => {
    event.stopPropagation();
    const known = app.library.store.get().albums.find((a) =>
      track.album_id ? a.id === track.album_id : a.title === track.album && a.artist === track.artist
    );
    const album = known ?? (track.album_id
      ? { id: track.album_id, title: track.album, artist: track.artist, song_count: 0, artwork_url: track.artwork_url }
      : null);
    if (album) app.router.navigate({ view: "album", album });
  };

  const albumLink = (
    <button type="button" className="link" tabIndex={-1} onClick={openAlbum} onDoubleClick={stop}>
      {track.album}
    </button>
  );
  const under =
    secondLine === "album" ? (
      albumLink
    ) : ownArtist && sameName(track.artist, ownArtist) ? null : (
      <button type="button" className="link" tabIndex={-1} onClick={openArtist} onDoubleClick={stop}>
        {track.artist}
      </button>
    );
  // Two columns meet in the middle with 24px between them.
  const side =
    column === undefined
      ? null
      : column === 0
        ? { right: "calc(50% + 12px)" }
        : { left: "calc(50% + 12px)" };

  return (
    <div
      role="row"
      className={`song-row${selected ? " is-selected" : ""}${isCurrent ? " is-current" : ""}${
        unplayable ? " is-unplayable" : ""
      }${dropSide ? ` drop-${dropSide}` : ""}`}
      style={{ top: `calc(${line} * var(--row-height))`, ...side }}
      aria-rowindex={position + 2}
      aria-selected={selected}
      tabIndex={tab}
      data-position={position}
      draggable
      onClick={(event) => handlers.click(event, position)}
      onDoubleClick={() => handlers.play(position)}
      onContextMenu={(event) => handlers.menu(event, position)}
      onDragStart={(event) => handlers.dragStart(event, position)}
      onDragOver={(event) => handlers.dragOver(event, position)}
      onDrop={(event) => handlers.drop(event, position)}
      onDragEnd={handlers.dragEnd}
    >
      <div role="gridcell" className="cell-lead">
        {lead === "cover" ? <Cover src={track.artwork_url} size={32} /> : null}
        {isCurrent ? (
          <span className="lead-playing">
            <PlayingBars />
          </span>
        ) : (
          <>
            {lead === "number" ? <span className="lead-number">{number}</span> : null}
            <button
              type="button"
              className="lead-play"
              tabIndex={-1}
              aria-label={`Play ${track.title}`}
              onClick={(event) => {
                stop(event);
                handlers.play(position);
              }}
              onDoubleClick={stop}
            >
              <Play size={14} fill="currentColor" />
            </button>
          </>
        )}
      </div>

      <div role="gridcell" className="cell-title">
        <span className="title-line">
          <span className="song-title ellipsis">{track.title}</span>
          {track.source === "discovery" && !inLibrary ? <span className="tag">New</span> : null}
          {isDownloading ? (
            <LoaderCircle size={14} className="spinner faint" aria-label="Downloading" />
          ) : isDownloaded ? (
            <CircleArrowDown size={14} className="faint" aria-label="Downloaded" />
          ) : null}
        </span>
        {under ? <span className="song-sub ellipsis">{under}</span> : null}
      </div>

      {columns.map((column) =>
        column === "album" ? (
          <div key={column} role="gridcell" className="cell-text">
            <span className="ellipsis">{albumLink}</span>
          </div>
        ) : (
          <div key={column} role="gridcell" className={`cell-text cell-${column}`}>
            {column === "plays"
              ? (track.play_count ?? "")
              : column === "added"
                ? formatDate(track.added_at)
                : formatDuration(track.duration_sec)}
          </div>
        )
      )}

      <div role="gridcell" className="cell-actions">
        {saveButton && !inLibrary ? (
          <button
            type="button"
            className="icon-btn row-save"
            tabIndex={tab}
            aria-label={`Save ${track.title} to your library`}
            data-tip="Save to library"
            disabled={saving}
            onClick={(event) => {
              stop(event);
              void app.actions.saveToLibrary(track);
            }}
            onDoubleClick={stop}
          >
            {saving ? <LoaderCircle size={16} className="spinner" /> : <CirclePlus size={16} />}
          </button>
        ) : null}
        <button
          type="button"
          className={`icon-btn row-heart${starred ? " is-liked" : ""}`}
          tabIndex={tab}
          aria-label={starred ? `Unlike ${track.title}` : `Like ${track.title}`}
          aria-pressed={starred}
          disabled={saving}
          onClick={(event) => {
            stop(event);
            void app.actions.toggleStar(track);
          }}
          onDoubleClick={stop}
        >
          <Heart size={16} fill={starred ? "currentColor" : "none"} />
        </button>
        <button
          type="button"
          className="icon-btn row-menu"
          tabIndex={tab}
          aria-label={`More for ${track.title}`}
          aria-haspopup="menu"
          onClick={(event) => handlers.menu(event, position)}
          onDoubleClick={stop}
        >
          <Ellipsis size={16} />
        </button>
      </div>
    </div>
  );
});
