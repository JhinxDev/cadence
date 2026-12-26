import { useState } from "react";
import { Disc3, ListMusic, Music, User } from "lucide-react";
import { useArtworkUrl } from "../../state/CadenceContext";

const ICONS = { song: Music, album: Disc3, artist: User, playlist: ListMusic };

interface CoverProps {
  /** The stored artwork reference; up to four make a mix or playlist grid. */
  src?: string | null | readonly string[];
  kind?: keyof typeof ICONS;
  /** Fixed size in pixels; without it the cover fills the width of its box. */
  size?: number;
  shape?: "row" | "card" | "large" | "round";
  className?: string;
}

function Picture({ url, inGrid = false }: { url: string; inGrid?: boolean }) {
  const [failed, setFailed] = useState(false);
  // In a grid an empty tile keeps the other pictures in their places.
  if (failed) return inGrid ? <span /> : null;
  return <img src={url} alt="" loading="lazy" decoding="async" draggable={false} onError={() => setFailed(true)} />;
}

export function Cover({ src, kind = "song", size, shape = "row", className = "" }: CoverProps) {
  const resolve = useArtworkUrl();
  const list = (Array.isArray(src) ? src : [src]) as Array<string | null | undefined>;
  const urls = list.map((raw) => resolve(raw)).filter((url): url is string => Boolean(url));
  const grid = urls.length >= 4;
  const Icon = ICONS[kind];
  return (
    <div
      className={`cover cover-${shape}${grid ? " cover-grid" : ""} ${className}`}
      style={size ? { width: size, height: size } : { width: "100%" }}
    >
      {grid ? (
        urls.slice(0, 4).map((url) => <Picture key={url} url={url} inGrid />)
      ) : (
        <>
          <Icon size={size ? Math.max(14, Math.round(size * 0.4)) : 32} aria-hidden="true" />
          {urls[0] ? <Picture key={urls[0]} url={urls[0]} /> : null}
        </>
      )}
    </div>
  );
}
