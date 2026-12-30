import { useState } from "react";
import { Disc3, ListMusic, Music, User } from "lucide-react";
import { coverPixels, sizedCover } from "../../lib/artwork";
import { useArtworkUrl } from "../../state/CadenceContext";

const ICONS = { song: Music, album: Disc3, artist: User, playlist: ListMusic };

interface CoverProps {
  /** The stored artwork reference; up to four make a mix or playlist grid. */
  src?: string | null | readonly string[];
  kind?: keyof typeof ICONS;
  /** Fixed size in pixels; without it the cover fills the width of its box. */
  size?: number;
  /** About how wide the style sheet shows it, when `size` is not set. */
  shown?: number;
  shape?: "row" | "card" | "large" | "round";
  className?: string;
}

/** The widest a card usually gets. */
const CARD_SHOWN = 200;

/** Asks for the picture in the size it is shown in, then for the original if that fails. */
function Picture({ url, px, inGrid = false }: { url: string; px?: number; inGrid?: boolean }) {
  const small = px ? sizedCover(url, px) : url;
  const [failures, setFailures] = useState(0);
  const tries = small === url ? [url] : [small, url];
  // In a grid an empty tile keeps the other pictures in their places.
  if (failures >= tries.length) return inGrid ? <span /> : null;
  return (
    <img
      src={tries[failures]}
      alt=""
      loading="lazy"
      decoding="async"
      draggable={false}
      onError={() => setFailures(failures + 1)}
    />
  );
}

export function Cover({ src, kind = "song", size, shown, shape = "row", className = "" }: CoverProps) {
  const resolve = useArtworkUrl();
  const list = (Array.isArray(src) ? src : [src]) as Array<string | null | undefined>;
  const urls = list.map((raw) => resolve(raw)).filter((url): url is string => Boolean(url));
  const grid = urls.length >= 4;
  const Icon = ICONS[kind];
  // A large cover without a size keeps the original.
  const width = size ?? shown ?? (shape === "card" || shape === "round" ? CARD_SHOWN : undefined);
  const px = width ? coverPixels(grid ? width / 2 : width) : undefined;
  return (
    <div
      className={`cover cover-${shape}${grid ? " cover-grid" : ""} ${className}`}
      style={size ? { width: size, height: size } : { width: "100%" }}
    >
      {grid ? (
        urls.slice(0, 4).map((url) => <Picture key={url} url={url} px={px} inGrid />)
      ) : (
        <>
          <Icon size={size ? Math.max(14, Math.round(size * 0.4)) : 32} aria-hidden="true" />
          {urls[0] ? <Picture key={urls[0]} url={urls[0]} px={px} /> : null}
        </>
      )}
    </div>
  );
}
