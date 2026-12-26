const LOCAL_HOST_RE =
  /^(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|10\.\d+\.\d+\.\d+|192\.168\.\d+\.\d+|172\.(1[6-9]|2\d|3[01])\.\d+\.\d+|[^/:]+\.local)(:\d+)?(\/|$)/i;

/** Adds http for local and LAN hosts, https for everything else, and drops trailing slashes. */
export function normalizeBaseUrl(raw: string): string {
  let trimmed = raw.trim();
  if (!trimmed) return "";
  if (!/^https?:\/\//i.test(trimmed)) {
    const scheme = LOCAL_HOST_RE.test(trimmed) ? "http://" : "https://";
    trimmed = `${scheme}${trimmed}`;
  }
  return trimmed.replace(/\/+$/, "");
}
