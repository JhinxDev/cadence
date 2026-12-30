import pkg from "../../package.json";
import * as cadenceApi from "../api/cadenceClient";
import * as subsonicApi from "../api/subsonicClient";
import { deletePassword, loadPassword, savePassword } from "../api/credentials";
import { accountKey, readJson, removeKey, STORAGE_KEYS, writeJson } from "../lib/storage";
import { createStore } from "../lib/store";
import { STANDALONE_CAPABILITIES, type ServerCapabilities, type UserAccount } from "../types/cadence";

export interface SessionState {
  /** The password is kept in memory only; it is never written to local storage. */
  account: UserAccount | null;
  capabilities: ServerCapabilities;
  isCheckingAuth: boolean;
  authError: string | null;
}

/** What is saved in local storage. `password` only exists in data written by v0.5. */
interface StoredAccount {
  serverUrl: string;
  username: string;
  bearerToken?: string | null;
  isDemo?: boolean;
  /** Direct mode chosen while the server gave no usable answer: look for a Companion again. */
  companionUnconfirmed?: boolean;
  capabilities?: ServerCapabilities;
  password?: string;
}

export const DEMO_CAPABILITIES: ServerCapabilities = {
  service: "cadence",
  version: pkg.version,
  discovery_enabled: true,
  full_discovery_streaming: true,
  save_to_library_enabled: true,
  lyrics_enabled: true,
  subsonic_proxy_enabled: true,
  mode: "demo",
  library_delete_enabled: true,
  features: [
    "feedback",
    "releases",
    "artist_pages",
    "playback_state",
    "stats",
    "loudness",
    "likes",
    "artist_songs",
    "discovery_playlists",
  ],
};

export class SessionController {
  readonly store = createStore<SessionState>({
    account: null,
    capabilities: STANDALONE_CAPABILITIES,
    isCheckingAuth: false,
    authError: null,
  });
  /** Undefined for accounts saved by v0.5: they are checked once. */
  private companionUnconfirmed: boolean | undefined;
  /** Bumped whenever the signed-in account changes, so late answers are dropped. */
  private generation = 0;
  private signingIn: Promise<boolean> | null = null;
  /** A plain-text password from v0.5 that the credential store has not taken yet. */
  private unmovedPassword: string | null = null;

  constructor() {
    const stored = readJson<StoredAccount | null>(STORAGE_KEYS.account, null);
    if (!stored?.serverUrl) return;
    this.companionUnconfirmed = stored.companionUnconfirmed;
    this.unmovedPassword = stored.password || null;
    const content = readJson<{ capabilities?: ServerCapabilities } | null>(STORAGE_KEYS.content, null);
    this.store.set({
      account: {
        serverUrl: stored.serverUrl,
        username: stored.username,
        password: stored.password ?? "",
        bearerToken: stored.bearerToken ?? null,
        isDemo: stored.isDemo,
      },
      capabilities: stored.capabilities ?? content?.capabilities ?? STANDALONE_CAPABILITIES,
    });
  }

  get account(): UserAccount | null {
    return this.store.get().account;
  }

  get capabilities(): ServerCapabilities {
    return this.store.get().capabilities;
  }

  get key(): string | null {
    return this.account ? accountKey(this.account) : null;
  }

  private persist(): void {
    const account = this.account;
    if (!account || account.isDemo) return;
    const stored: StoredAccount = {
      serverUrl: account.serverUrl,
      username: account.username,
      bearerToken: account.bearerToken ?? null,
      isDemo: false,
      companionUnconfirmed: this.companionUnconfirmed,
      capabilities: this.capabilities,
      // Rewriting the account must not lose the only copy.
      ...(this.unmovedPassword ? { password: this.unmovedPassword } : {}),
    };
    writeJson(STORAGE_KEYS.account, stored);
  }

  /**
   * Loads the password from the credential store. A plain-text password left by v0.5 is moved
   * there first and only then removed from local storage.
   */
  async restore(): Promise<void> {
    const account = this.account;
    if (!account || account.isDemo) return;
    const generation = this.generation;
    const key = accountKey(account);
    if (this.unmovedPassword) {
      const moved = await savePassword(key, this.unmovedPassword);
      if (generation !== this.generation) return;
      // If the store refused it, the old value stays and the move is tried again next start.
      if (moved) {
        this.unmovedPassword = null;
        this.persist();
      }
      return;
    }
    if (account.password) return;
    const password = await loadPassword(key);
    if (generation !== this.generation) return;
    if (password) {
      this.store.set({ account: { ...(this.account as UserAccount), password } });
    } else if (password === null || !account.bearerToken) {
      // The library and playlists need it. Cached data stays for the next sign-in.
      this.generation += 1;
      this.store.set({ account: null, authError: "Sign in again to reconnect to your server." });
    }
  }

  async signIn(serverUrl: string, username: string, password: string): Promise<boolean> {
    this.store.set({ isCheckingAuth: true, authError: null });
    const generation = ++this.generation;
    const normalized = cadenceApi.normalizeBaseUrl(serverUrl);
    try {
      const probe = await cadenceApi.probeCompanion(normalized);
      let account: UserAccount;
      let capabilities: ServerCapabilities;
      if (probe.kind === "companion") {
        const login = await cadenceApi.login(normalized, username, password);
        account = {
          serverUrl: normalized,
          username: login.username,
          password,
          bearerToken: login.token,
          isDemo: false,
        };
        capabilities = login.capabilities;
      } else {
        account = { serverUrl: normalized, username, password, bearerToken: null, isDemo: false };
        await subsonicApi.pingSubsonic(account);
        capabilities = STANDALONE_CAPABILITIES;
      }
      if (generation !== this.generation) return false;
      await savePassword(accountKey(account), password);
      if (generation !== this.generation) return false;
      this.companionUnconfirmed = probe.kind === "unknown";
      this.unmovedPassword = null;
      this.store.set({ account, capabilities });
      this.persist();
      return true;
    } catch (err) {
      if (generation === this.generation) {
        this.store.set({ authError: err instanceof Error ? err.message : "Unable to connect to server" });
      }
      return false;
    } finally {
      this.store.set({ isCheckingAuth: false });
    }
  }

  loadDemo(): void {
    this.generation += 1;
    this.store.set({
      account: {
        serverUrl: "demo",
        username: "Demo Listener",
        password: "",
        bearerToken: null,
        isDemo: true,
      },
      capabilities: DEMO_CAPABILITIES,
      authError: null,
      isCheckingAuth: false,
    });
  }

  /** Forgets the sign-in. Cached content, queue and downloads stay under the account's own key. */
  signOut(): void {
    const key = this.key;
    this.generation += 1;
    this.signingIn = null;
    this.unmovedPassword = null;
    if (key && !this.account?.isDemo) void deletePassword(key);
    removeKey(STORAGE_KEYS.account);
    this.store.set({
      account: null,
      capabilities: STANDALONE_CAPABILITIES,
      authError: null,
      isCheckingAuth: false,
    });
  }

  /** Signs in to Companion again after a 401. Callers that arrive together share one request. */
  reauthenticate = (): Promise<boolean> => {
    if (this.signingIn) return this.signingIn;
    const current = this.account;
    if (!current || current.isDemo || !current.password) return Promise.resolve(false);
    const generation = this.generation;
    const task = (async () => {
      try {
        const login = await cadenceApi.login(current.serverUrl, current.username, current.password);
        if (generation !== this.generation) return false;
        this.store.set({
          account: { ...current, username: login.username, bearerToken: login.token },
          capabilities: login.capabilities,
        });
        this.persist();
        return true;
      } catch {
        return false;
      }
    })().finally(() => {
      if (this.signingIn === task) this.signingIn = null;
    });
    this.signingIn = task;
    return task;
  };

  withAuthRetry = async <T>(run: (account: UserAccount) => Promise<T>): Promise<T> => {
    const account = this.account;
    if (!account) throw new Error("Not signed in");
    try {
      return await run(account);
    } catch (err) {
      if (err instanceof cadenceApi.CadenceHttpError && err.status === 401 && account.bearerToken) {
        if (await this.reauthenticate()) return run(this.account as UserAccount);
      }
      throw err;
    }
  };

  /**
   * Reads the server's current features. An account that fell back to Direct mode because the
   * Companion did not answer is upgraded once it does.
   */
  async refreshCapabilities(): Promise<void> {
    const account = this.account;
    if (!account || account.isDemo) return;
    const generation = this.generation;
    if (account.bearerToken) {
      const probed = await cadenceApi.probeCapabilities(account.serverUrl);
      if (generation !== this.generation || !probed) return;
      this.store.set({ capabilities: probed });
      this.persist();
      return;
    }
    if (this.companionUnconfirmed === false) return;
    const probe = await cadenceApi.probeCompanion(account.serverUrl);
    if (generation !== this.generation) return;
    if (probe.kind === "not_companion") {
      this.companionUnconfirmed = false;
      this.persist();
      return;
    }
    if (probe.kind !== "companion" || !account.password) return;
    try {
      const login = await cadenceApi.login(account.serverUrl, account.username, account.password);
      if (generation !== this.generation) return;
      this.companionUnconfirmed = false;
      this.store.set({
        account: { ...account, bearerToken: login.token },
        capabilities: login.capabilities,
      });
      this.persist();
    } catch {
      // Tried again on the next refresh
    }
  }
}
