import { Disc3 } from "lucide-react";
import { useEffect, useState } from "react";
import { useArtworkUrl } from "../state/CadenceContext";
import type { MixCard } from "../types/cadence";

export function Artwork({
  src,
  alt,
  size = 48,
  radius = 8,
  circle = false,
}: {
  src?: string | null;
  alt: string;
  size?: number;
  radius?: number;
  circle?: boolean;
}) {
  const artworkUrlFor = useArtworkUrl();
  const [failed, setFailed] = useState(false);
  const resolved = artworkUrlFor(src);
  const br = circle ? "9999px" : `${radius}px`;

  useEffect(() => {
    setFailed(false);
  }, [resolved]);

  if (!resolved || failed) {
    return (
      <div
        aria-hidden="true"
        style={{
          width: size,
          height: size,
          borderRadius: br,
          background: "linear-gradient(135deg, #1b1b2b 0%, #2a1829 100%)",
          border: "1px solid rgba(255,255,255,0.08)",
          display: "flex",
          alignItems: "center",
          justifyContent: "center",
          flexShrink: 0,
        }}
      >
        <Disc3 size={Math.max(16, Math.round(size * 0.42))} color="rgba(247,247,250,0.42)" />
      </div>
    );
  }

  return (
    <img
      src={resolved}
      alt={alt}
      loading="lazy"
      onError={() => setFailed(true)}
      style={{
        width: size,
        height: size,
        borderRadius: br,
        objectFit: "cover",
        display: "block",
        flexShrink: 0,
      }}
    />
  );
}

export function MixCollage({
  mix,
  size = 162,
  editorial = false,
}: {
  mix: MixCard;
  size?: number;
  editorial?: boolean;
}) {
  const artworkUrlFor = useArtworkUrl();
  const [failedTiles, setFailedTiles] = useState<Record<number, boolean>>({});
  const urls = mix.artwork_urls
    .map((u) => artworkUrlFor(u))
    .filter((u): u is string => Boolean(u))
    .slice(0, 4);

  useEffect(() => {
    setFailedTiles({});
  }, [mix.id]);

  if (urls.length < 4) {
    return (
      <div
        style={{
          width: size,
          height: size,
          borderRadius: 12,
          background: `radial-gradient(circle at 25% 20%, ${mix.accent_hex}88, #141421 75%)`,
          border: `1px solid ${editorial ? `${mix.accent_hex}55` : "rgba(255,255,255,0.1)"}`,
          display: "flex",
          flexDirection: "column",
          justifyContent: "space-between",
          padding: 14,
          flexShrink: 0,
        }}
      >
        <span className="kicker" style={{ color: "rgba(255,255,255,0.78)" }}>
          {mix.badge}
        </span>
        <span style={{ fontSize: 18, fontWeight: 800, letterSpacing: -0.3 }}>{mix.title}</span>
      </div>
    );
  }

  return (
    <div
      style={{
        position: "relative",
        width: size,
        height: size,
        borderRadius: 12,
        overflow: "hidden",
        display: "grid",
        gridTemplateColumns: "1fr 1fr",
        gridTemplateRows: "1fr 1fr",
        flexShrink: 0,
        border: editorial ? `1px solid ${mix.accent_hex}44` : "1px solid rgba(255,255,255,0.08)",
      }}
    >
      {urls.map((u, idx) =>
        failedTiles[idx] ? (
          <div
            key={`${mix.id}-${idx}`}
            style={{
              width: "100%",
              height: "100%",
              background: "linear-gradient(135deg, #1b1b2b 0%, #2a1829 100%)",
            }}
          />
        ) : (
          <img
            key={`${mix.id}-${idx}`}
            src={u}
            alt=""
            loading="lazy"
            onError={() => setFailedTiles((prev) => ({ ...prev, [idx]: true }))}
            style={{ width: "100%", height: "100%", objectFit: "cover", display: "block" }}
          />
        )
      )}
      {editorial && (
        <div
          aria-hidden="true"
          style={{
            position: "absolute",
            inset: 0,
            background: `linear-gradient(135deg, ${mix.accent_hex}33 0%, transparent 50%, rgba(0,0,0,0.62) 100%)`,
            pointerEvents: "none",
          }}
        />
      )}
      {editorial && mix.badge && (
        <span
          className="mix-collage-badge"
          style={{ borderColor: `${mix.accent_hex}77` }}
        >
          {mix.badge}
        </span>
      )}
    </div>
  );
}
