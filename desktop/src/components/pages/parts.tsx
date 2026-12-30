/* The pieces pages are built from. */
import React, { useRef, useState } from "react";
import { Heart, Play, Search, X } from "lucide-react";
import { useAlbumLiked, useApp, useArtworkUrl, usePlaybackActions } from "../../state/CadenceContext";
import type { AlbumCard, ArtistCard, MixCard, PlaylistSummary, Release, Track } from "../../types/cadence";
import { canLikeAlbum, collectionMenu } from "../menus/actions";
import { SongTable, type SongTableProps } from "../table/SongTable";
import { IconButton } from "../ui/Button";
import { Cover } from "../ui/Cover";
import { useWidth } from "../ui/hooks";
import { openMenu, type MenuEntry } from "../ui/menuStore";
import { coverPixels, sizedCover } from "../../lib/artwork";
import { plural } from "../../lib/format";

export function PageHeader({ title, children }: { title: string; children?: React.ReactNode }) {
  return (
    <header className="page-header">
      <h1>{title}</h1>
      {children ? <div className="page-header-actions">{children}</div> : null}
    </header>
  );
}

export function Section({
  title,
  action,
  children,
  className = "",
}: {
  title: string;
  action?: React.ReactNode;
  children: React.ReactNode;
  className?: string;
}) {
  return (
    <section className={`section ${className}`} aria-label={title}>
      <div className="section-head">
        <h2>{title}</h2>
        {action}
      </div>
      {children}
    </section>
  );
}

/** The width of the cover in a page header. */
const HEADER_COVER = 200;
export const includes = (needle: string, ...values: Array<string | null | undefined>) =>
  values.some((v) => v?.toLowerCase().includes(needle));

export function SortSelect<T extends string>({
  value,
  options,
  onChange,
}: {
  value: T;
  options: Array<[T, string]>;
  onChange: (value: T) => void;
}) {
  return (
    <label className="sort">
      <span className="faint">Sort by</span>
      <select className="select" value={value} onChange={(e) => onChange(e.target.value as T)}>
        {options.map(([key, label]) => (
          <option key={key} value={key}>
            {label}
          </option>
        ))}
      </select>
    </label>
  );
}

const CARD_MIN = 160;
const CARD_GAP = 16;

/** How many cards stand side by side in the element. */
export function useCardsPerRow(ref: React.RefObject<HTMLElement | null>, min = CARD_MIN): number {
  const width = useWidth(ref, 900);
  return Math.max(2, Math.floor((width + CARD_GAP) / (min + CARD_GAP)));
}

/** Equal cards. With `oneRow` only as many as fit side by side are shown. */
export function CardGrid<T>({
  items,
  render,
  oneRow,
  min = CARD_MIN,
}: {
  items: T[];
  render: (item: T) => React.ReactNode;
  oneRow?: boolean;
  /** The narrowest a card gets. */
  min?: number;
}) {
  const ref = useRef<HTMLDivElement>(null);
  const fit = useCardsPerRow(ref, min);
  return (
    <div ref={ref} className="card-grid" style={{ "--card-min": `${min}px` } as React.CSSProperties}>
      {(oneRow ? items.slice(0, fit) : items).map(render)}
    </div>
  );
}

interface MediaCardProps {
  title: string;
  subtitle: string;
  cover: string | null | undefined | readonly string[];
  kind: "album" | "artist" | "playlist" | "song";
  onOpen: () => void;
  onPlay?: () => void;
  menu?: () => MenuEntry[];
}

/** The button on the cover plays; the rest of the card opens the page. */
export function MediaCard({ title, subtitle, cover, kind, onOpen, onPlay, menu }: MediaCardProps) {
  const round = kind === "artist";
  return (
    <div
      className={`card${round ? " is-round" : ""}`}
      onContextMenu={menu ? (event) => openMenu(event, `Actions for ${title}`, menu()) : undefined}
    >
      <div className="card-art">
        <button type="button" className="card-open-art" tabIndex={-1} aria-hidden="true" onClick={onOpen}>
          <Cover src={cover} kind={kind} shape={round ? "round" : "card"} />
        </button>
        {onPlay ? (
          <button type="button" className="card-play" aria-label={`Play ${title}`} onClick={onPlay}>
            <Play size={18} fill="currentColor" className="play-glyph" />
          </button>
        ) : null}
      </div>
      <button type="button" className="card-text" onClick={onOpen}>
        <span className="card-title ellipsis">{title}</span>
        <span className="card-subtitle ellipsis">{subtitle}</span>
      </button>
    </div>
  );
}

export function AlbumTile({ album, subtitle }: { album: AlbumCard; subtitle?: string }) {
  const app = useApp();
  const play = (shuffle: boolean) => void app.playAlbum(album, shuffle);
  return (
    <MediaCard
      kind="album"
      title={album.title}
      subtitle={subtitle ?? [album.artist, album.year].filter(Boolean).join(", ")}
      cover={album.artwork_url}
      onOpen={() => app.router.navigate({ view: "album", album })}
      onPlay={() => play(false)}
      menu={() =>
        collectionMenu(app, {
          tracks: () => app.library.loadAlbumTracks(album.id),
          play,
          artist: album.artist,
          album,
        })
      }
    />
  );
}

/** A release as the liked list holds albums. */
export function releaseCard(release: Release, artwork = release.artwork_url): AlbumCard {
  return {
    id: release.id,
    title: release.title,
    artist: release.artist,
    year: Number(release.release_date.slice(0, 4)) || null,
    song_count: release.track_count,
    artwork_url: artwork,
    in_library: release.in_library,
  };
}

/** The heart of an album. `hint` is what the album's own answer says about it. */
export function AlbumHeart({ album, hint }: { album: AlbumCard; hint?: boolean }) {
  const app = useApp();
  const liked = useAlbumLiked(album.id, hint);
  if (!canLikeAlbum(app, album.id)) return null;
  return (
    <IconButton
      label={liked ? "Unlike this album" : "Like this album"}
      className={liked ? "is-liked" : ""}
      aria-pressed={liked}
      onClick={() => void app.actions.toggleAlbumStar(album, hint)}
    >
      <Heart size={20} fill={liked ? "currentColor" : "none"} />
    </IconButton>
  );
}

/** `byArtist` names who made it; on an artist's own page the year says more. */
export function ReleaseTile({ release, byArtist }: { release: Release; byArtist?: boolean }) {
  const app = useApp();
  const kind = release.kind === "ep" ? "EP" : release.kind === "single" ? "Single" : "Album";
  const play = (shuffle: boolean) => void app.playRelease(release, shuffle);
  return (
    <MediaCard
      kind="album"
      title={release.title}
      subtitle={`${kind}, ${byArtist ? release.artist : release.release_date.slice(0, 4)}`}
      cover={release.artwork_url}
      onOpen={() => app.router.navigate({ view: "release", release })}
      onPlay={() => play(false)}
      menu={() =>
        collectionMenu(app, {
          tracks: async () => (await app.companion.album(release.id)).tracks,
          play,
          artist: release.artist,
          album: releaseCard(release),
        })
      }
    />
  );
}

export function ArtistTile({ artist, subtitle }: { artist: ArtistCard; subtitle?: string }) {
  const app = useApp();
  const open = () => app.router.navigate({ view: "artist", name: artist.name });
  const radio = () => void app.playback.startArtistRadio(artist.name);
  return (
    <MediaCard
      kind="artist"
      title={artist.name}
      subtitle={subtitle ?? (artist.album_count ? plural(artist.album_count, "album") : artist.reason)}
      cover={artist.artwork_url}
      onOpen={open}
      onPlay={radio}
      menu={() =>
        collectionMenu(app, {
          tracks: () => app.artists.allSongs(artist.name),
          play: (shuffle) => void app.playArtist(artist.name, shuffle),
          radio,
          hideArtist: artist.name,
        })
      }
    />
  );
}

export function MixTile({ mix }: { mix: MixCard }) {
  const app = useApp();
  const play = (shuffle: boolean) => void app.playMix(mix, shuffle);
  return (
    <MediaCard
      kind="playlist"
      title={mix.title}
      subtitle={mix.subtitle}
      cover={mix.artwork_urls}
      onOpen={() => app.router.navigate({ view: "mix", mix })}
      onPlay={() => play(false)}
      menu={() => collectionMenu(app, { tracks: () => app.home.loadMixTracks(mix.id), play })}
    />
  );
}

export function PlaylistTile({ playlist }: { playlist: PlaylistSummary }) {
  const app = useApp();
  const play = (shuffle: boolean) => void app.playPlaylist(playlist, shuffle);
  return (
    <MediaCard
      kind="playlist"
      title={playlist.name}
      subtitle={plural(playlist.songCount, "song")}
      cover={playlist.artworkUrl}
      onOpen={() => app.router.navigate({ view: "playlist", playlist })}
      onPlay={() => play(false)}
      menu={() =>
        collectionMenu(app, { tracks: () => app.library.loadPlaylistTracks(playlist.id), play, playlist })
      }
    />
  );
}

/**
 * The top of an album, artist, playlist or mix: a soft wash of the cover's colour behind the
 * picture, the name and what can be done with it.
 */
export function CollectionHeader({
  cover,
  kind,
  title,
  meta,
  description,
  actions,
  round,
}: {
  cover: string | null | undefined | readonly string[];
  kind: "album" | "artist" | "playlist" | "song";
  title: string;
  meta: React.ReactNode;
  description?: string | null;
  actions: React.ReactNode;
  round?: boolean;
}) {
  const resolve = useArtworkUrl();
  const first = resolve(Array.isArray(cover) ? cover[0] : (cover as string | null | undefined));
  const wash = first ? sizedCover(first, coverPixels(HEADER_COVER)) : null;
  return (
    <header className="collection-header">
      {wash ? <div className="wash" aria-hidden="true" style={{ backgroundImage: `url("${wash}")` }} /> : null}
      <div className="collection-cover">
        <Cover src={cover} kind={kind} shape={round ? "round" : "large"} shown={HEADER_COVER} />
      </div>
      <div className="collection-text">
        <h1>{title}</h1>
        {description ? <p className="muted">{description}</p> : null}
        <p className="collection-meta">{meta}</p>
        <div className="collection-actions">{actions}</div>
      </div>
    </header>
  );
}

/** One list in side-by-side parts where there is room, so rows never stretch across the screen. */
export function SplitSongs({
  label,
  tracks,
  context,
  saveButtons,
}: {
  label: string;
  tracks: Track[];
  context: NonNullable<SongTableProps["context"]>;
  saveButtons?: boolean;
}) {
  const ref = useRef<HTMLDivElement>(null);
  const { playTracks } = usePlaybackActions();
  const width = useWidth(ref, 900);
  const columns = tracks.length > 3 && width >= 720 ? 2 : 1;
  const each = Math.ceil(tracks.length / columns) || 1;
  const parts = Array.from({ length: columns }, (_, i) => i * each).filter((from) => from < tracks.length || from === 0);
  return (
    <div
      ref={ref}
      className={`split-songs${columns > 1 ? " is-split" : ""}`}
      style={{ "--columns": columns } as React.CSSProperties}
    >
      {parts.map((from) => (
        <SongTable
          key={from}
          label={from ? `${label}, continued` : label}
          tracks={tracks.slice(from, from + each)}
          columns={["duration"]}
          header={false}
          saveButtons={saveButtons}
          onPlay={(position) =>
            playTracks(tracks, from + position, { contextTitle: context.title, contextKind: context.kind })
          }
        />
      ))}
    </div>
  );
}

export function FilterField({
  value,
  onChange,
  label,
}: {
  value: string;
  onChange: (value: string) => void;
  label: string;
}) {
  return (
    <div className="field filter-field">
      <Search size={16} aria-hidden="true" />
      <input
        type="search"
        aria-label={label}
        placeholder={label}
        value={value}
        onChange={(event) => onChange(event.target.value)}
        onKeyDown={(event) => {
          if (event.key === "Escape" && value) {
            event.preventDefault();
            onChange("");
          }
        }}
      />
      {value ? (
        <IconButton label="Clear" onClick={() => onChange("")}>
          <X size={14} />
        </IconButton>
      ) : null}
    </div>
  );
}

/** Long grids are drawn a screenful or two at a time. */
export function MoreOnScroll<T>({ items, step = 120, render }: { items: T[]; step?: number; render: (items: T[]) => React.ReactNode }) {
  const [shown, setShown] = useState(step);
  const observer = useRef<IntersectionObserver | null>(null);
  const sentinel = (element: HTMLDivElement | null) => {
    observer.current?.disconnect();
    if (!element || typeof IntersectionObserver !== "function") return;
    observer.current = new IntersectionObserver(
      ([entry]) => entry.isIntersecting && setShown((n) => n + step),
      { rootMargin: "800px" }
    );
    observer.current.observe(element);
  };
  return (
    <>
      {render(items.slice(0, shown))}
      {shown < items.length ? <div ref={sentinel} style={{ height: 1 }} /> : null}
    </>
  );
}
