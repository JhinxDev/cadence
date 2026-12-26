import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { loadPassword } from "../api/credentials";
import { accountKey, STORAGE_KEYS } from "../lib/storage";
import { SessionController } from "../state/session";
import { jsonResponse } from "./helpers";

const credentialStore = vi.hoisted(() => ({ refuses: false, unreadable: false }));
vi.mock("../api/credentials", async (importOriginal) => {
  const real = await importOriginal<typeof import("../api/credentials")>();
  return {
    ...real,
    savePassword: async (account: string, password: string) =>
      credentialStore.refuses ? false : real.savePassword(account, password),
    loadPassword: async (account: string) =>
      credentialStore.unreadable ? undefined : real.loadPassword(account),
  };
});

const SERVER = "https://music.test";
const CAPABILITIES = {
  service: "cadence",
  version: "0.6.0",
  discovery_enabled: true,
  full_discovery_streaming: true,
  save_to_library_enabled: true,
  lyrics_enabled: true,
  subsonic_proxy_enabled: true,
  mode: "companion",
};

function everythingStored(): string {
  return Array.from({ length: localStorage.length }, (_, i) => localStorage.getItem(localStorage.key(i)!)).join("\n");
}

/** A server whose Companion can be switched off; the Navidrome routes always answer. */
function fakeServer() {
  const state = { companion: true, logins: 0 };
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.includes("/rest/ping.view")) return jsonResponse({ "subsonic-response": { status: "ok" } });
      if (!state.companion) return new Response("Bad gateway", { status: 502 });
      if (url.endsWith("/api/v1/capabilities")) return jsonResponse(CAPABILITIES);
      if (url.endsWith("/api/v1/auth/login")) {
        state.logins += 1;
        return jsonResponse({ token: `token-${state.logins}`, username: "me", capabilities: CAPABILITIES });
      }
      return new Response("", { status: 404 });
    })
  );
  return state;
}

beforeEach(() => localStorage.clear());
afterEach(() => vi.unstubAllGlobals());

describe("the stored password", () => {
  it("is moved out of local storage once", async () => {
    localStorage.setItem(
      STORAGE_KEYS.account,
      JSON.stringify({ serverUrl: SERVER, username: "me", password: "s3cret", bearerToken: "t" })
    );
    const session = new SessionController();
    await session.restore();

    expect(everythingStored()).not.toContain("s3cret");
    const key = accountKey({ serverUrl: SERVER, username: "me" });
    expect(await loadPassword(key)).toBe("s3cret");
    expect(session.account?.password).toBe("s3cret");
  });

  it("is kept until the credential store has really taken it", async () => {
    credentialStore.refuses = true;
    localStorage.setItem(
      STORAGE_KEYS.account,
      JSON.stringify({ serverUrl: SERVER, username: "me", password: "s3cret", bearerToken: "t" })
    );
    vi.stubGlobal("fetch", vi.fn(async () => jsonResponse(CAPABILITIES)));
    const session = new SessionController();
    await session.restore();
    // This rewrites the stored account.
    await session.refreshCapabilities();
    expect(everythingStored()).toContain("s3cret");

    credentialStore.refuses = false;
    await new SessionController().restore();
    expect(everythingStored()).not.toContain("s3cret");
  });

  it("asks for a new sign-in when it is gone, but not when it can't be read right now", async () => {
    fakeServer();
    localStorage.setItem(
      STORAGE_KEYS.account,
      JSON.stringify({ serverUrl: SERVER, username: "nobody", bearerToken: "t" })
    );
    credentialStore.unreadable = true;
    const locked = new SessionController();
    await locked.restore();
    expect(locked.account?.username).toBe("nobody");

    credentialStore.unreadable = false;
    const gone = new SessionController();
    await gone.restore();
    expect(gone.account).toBeNull();
    expect(gone.store.get().authError).toMatch(/sign in again/i);
  });

  it("is never written when signing in", async () => {
    fakeServer();
    const session = new SessionController();
    expect(await session.signIn(SERVER, "me", "s3cret")).toBe(true);

    expect(everythingStored()).not.toContain("s3cret");
    expect(session.account?.bearerToken).toBe("token-1");
  });
});

describe("signing in while the Companion is down", () => {
  it("upgrades to the Companion once it answers again", async () => {
    const server = fakeServer();
    server.companion = false;
    const session = new SessionController();
    await session.signIn(SERVER, "me", "pw");
    expect(session.account?.bearerToken).toBeNull();

    await session.refreshCapabilities();
    expect(session.account?.bearerToken).toBeNull();

    server.companion = true;
    await session.refreshCapabilities();
    expect(session.account?.bearerToken).toBe("token-1");
    expect(session.capabilities.discovery_enabled).toBe(true);
  });

  it("stays direct when the server really is plain Navidrome", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) =>
        String(input).includes("/rest/")
          ? jsonResponse({ "subsonic-response": { status: "ok" } })
          : new Response("", { status: 404 })
      )
    );
    const session = new SessionController();
    await session.signIn(SERVER, "me", "pw");
    vi.mocked(fetch).mockClear();
    await session.refreshCapabilities();

    expect(fetch).not.toHaveBeenCalled();
  });
});

describe("signing in again and out", () => {
  it("shares one sign-in between requests that failed together", async () => {
    const server = fakeServer();
    const session = new SessionController();
    await session.signIn(SERVER, "me", "pw");
    await Promise.all([session.reauthenticate(), session.reauthenticate()]);

    expect(server.logins).toBe(2);
    expect(session.account?.bearerToken).toBe("token-2");
  });

  it("forgets the sign-in but keeps that account's cached data", async () => {
    fakeServer();
    const session = new SessionController();
    await session.signIn(SERVER, "me", "pw");
    const key = session.key!;
    localStorage.setItem(`${STORAGE_KEYS.content}.${key}`, "{}");
    session.signOut();

    expect(session.account).toBeNull();
    expect(localStorage.getItem(STORAGE_KEYS.account)).toBeNull();
    expect(localStorage.getItem(`${STORAGE_KEYS.content}.${key}`)).toBe("{}");
    expect(await loadPassword(key)).toBeNull();
    expect(accountKey({ serverUrl: SERVER, username: "someone else" })).not.toBe(key);
  });
});
