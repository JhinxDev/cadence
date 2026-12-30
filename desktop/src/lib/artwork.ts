/*
 * Covers carry their size in the address: catalog pictures in the path, Navidrome and the Cadence
 * server in a parameter. A small row asks for a small one instead of decoding 1000 px.
 */
const SIZES = [64, 96, 128, 192, 256, 384, 512];

/** The size to ask for when a cover is shown `shown` pixels wide: about twice that. */
export function coverPixels(shown: number): number {
  return SIZES.find((size) => size >= shown * 2) ?? SIZES[SIZES.length - 1];
}

/** `url` asking for a picture of about `px` pixels. Unchanged when that would not make it smaller. */
export function sizedCover(url: string, px: number): string {
  let host: string;
  try {
    host = new URL(url).hostname;
  } catch {
    return url;
  }
  if (host.endsWith("dzcdn.net")) {
    return url.replace(/\/(\d+)x\d+-/, (match, width) => (Number(width) > px ? `/${px}x${px}-` : match));
  }
  if (host.endsWith("googleusercontent.com")) {
    return url.replace(/=w(\d+)-h(\d+)/, (match, width, height) =>
      Number(width) > px ? `=w${px}-h${Math.round((Number(height) * px) / Number(width))}` : match
    );
  }
  if (url.includes("/rest/getCoverArt.view") || url.includes("/api/v1/artwork/")) {
    return url.replace(/([?&]size=)(\d+)/, (match, name, size) => (Number(size) > px ? `${name}${px}` : match));
  }
  return url;
}
