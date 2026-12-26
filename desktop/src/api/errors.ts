export class CadenceHttpError extends Error {
  readonly status: number;
  /** Machine-readable reason such as `track_unavailable`, when the server sends one. */
  readonly code: string | null;

  constructor(status: number, message: string, code: string | null = null) {
    super(message);
    this.name = "CadenceHttpError";
    this.status = status;
    this.code = code;
  }
}

export class SubsonicError extends Error {
  /** Subsonic error code (40 wrong password, 70 not found), or null for an HTTP failure. */
  readonly code: number | null;
  readonly status: number;

  constructor(message: string, code: number | null, status = 200) {
    super(message);
    this.name = "SubsonicError";
    this.code = code;
    this.status = status;
  }
}

/** True when the server answered and will give the same answer again. */
export function isPermanentFailure(error: unknown): boolean {
  if (error instanceof CadenceHttpError) {
    return error.status >= 400 && error.status < 500 && ![401, 408, 429].includes(error.status);
  }
  if (error instanceof SubsonicError) {
    if (error.code === 70 || error.code === 10) return true;
    return error.status >= 400 && error.status < 500 && ![401, 408, 429].includes(error.status);
  }
  return false;
}

export function errorMessage(error: unknown, fallback: string): string {
  if (error instanceof TypeError) return `${fallback}: the server could not be reached`;
  if (error instanceof Error && error.message) return error.message;
  return fallback;
}
