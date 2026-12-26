/** Why an audio element failed, found by asking the server for the same URL. */
export type StreamProblem =
  | "unauthorized"
  | "track_unavailable"
  | "library_offline"
  | "offline"
  | "server_error"
  /** The server sends audio now, so a second attempt is worth it. */
  | "playable";

async function classifyDocument(res: Response): Promise<StreamProblem> {
  // Navidrome answers 200 with an error document instead of an HTTP error.
  try {
    const body = (await res.json()) as {
      "subsonic-response"?: { error?: { code?: number } };
      code?: string;
    };
    const code = body["subsonic-response"]?.error?.code;
    if (code === 40 || code === 41 || code === 44) return "unauthorized";
    if (body.code === "library_offline") return "library_offline";
  } catch {
    // Not JSON: an error page
  }
  return "track_unavailable";
}

export async function diagnoseStream(
  url: string,
  fetchImpl: typeof fetch = fetch,
  timeoutMs = 8000
): Promise<StreamProblem> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const res = await fetchImpl(url, { signal: controller.signal });
    if (res.ok) {
      const type = res.headers.get("content-type") ?? "";
      if (/json|xml|html/i.test(type)) return await classifyDocument(res);
      return "playable";
    }
    if (res.status === 401 || res.status === 403) return "unauthorized";
    let code: string | undefined;
    try {
      code = ((await res.json()) as { code?: string }).code;
    } catch {
      code = undefined;
    }
    if (code === "track_unavailable") return "track_unavailable";
    if (code === "library_offline") return "library_offline";
    if (res.status === 500) return "track_unavailable";
    if (res.status === 408 || res.status === 429 || res.status > 500) return "server_error";
    return "track_unavailable";
  } catch {
    return "offline";
  } finally {
    clearTimeout(timer);
    controller.abort();
  }
}
