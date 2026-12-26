import pkg from "../../package.json";
import * as cadenceApi from "../api/cadenceClient";
import { DEMO_DISCOVERY_TRACKS, DEMO_HOME_FEED, DEMO_LIBRARY_TRACKS, DEMO_SEARCH_HOME } from "../api/demoCatalog";
import { errorMessage } from "../api/errors";
import { offlineStreamUrl, setCloseToTrayPreference, tauriDownloadBackend, type DownloadBackend } from "../api/offlineCache";
import * as subsonicApi from "../api/subsonicClient";
import { checkForUpdate, type UpdateNotice } from "../api/updateCheck";
import { adoptLegacyKey, scopedKey, scrubStoredCoverUrls, STORAGE_KEYS } from "../lib/storage";
import { createStore } from "../lib/store";
import { ListeningOutbox, type OutboxTransport } from "../playback/listeningOutbox";
import { OutputDeviceController } from "../playback/outputDevices";
import {
  PlaybackController,
  type PlaybackControllerOptions,
  type PlaybackHost,
} from "../playback/playbackController";
import { companionRadio, demoRadio, navidromeRadio } from "../playback/radioSource";
import { getDeviceId, PlaybackStateSync, type PlaybackStateTransport } from "../playback/stateSync";
import type {
  AlbumCard,
  FeedbackItem,
  HomeFeed,
  MixCard,
  PlaylistSummary,
  StatsRange,
  Track,
} from "../types/cadence";
import { DownloadManager } from "./downloads";
import { HomeController } from "./home";
import { spaceTogglesPlayback } from "./keyboard";
import { LibraryController } from "./library";
import { LyricsController } from "./lyrics";
import { createMiniBridge } from "./miniBridge";
import { RelatedController } from "./related";
import { Router } from "./router";
import { SearchController } from "./search";
import { SessionController } from "./session";
import { createSettingsStore, type Settings } from "./settings";
import { TrackActions } from "./trackActions";
import { UiController } from "./ui";

export interface CadenceAppOptions {
  downloadBackend?: DownloadBackend;
  playback?: PlaybackControllerOptions;
}

const DAY_CHECK_MS = 10 * 60 * 1000;

/** Wires the controllers together. Plain TypeScript; React only reads the stores. */
export function createCadenceApp(options: CadenceAppOptions = {}) {
  const settings = createSettingsStore();
  const ui = new UiController();
  const session = new SessionController();
  const router = new Router();
  const connectivity = createStore({
    online: typeof navigator === "undefined" ? true : navigator.onLine !== false,
  });
  const updates = createStore<{ notice: UpdateNotice | null }>({ notice: null });
  const notify = ui.showToast;

  const isExcluded = (trackId: string): boolean => actions.isDeleted(trackId);
  const library = new LibraryController(session, notify);
  const home = new HomeController(session, notify, isExcluded);
  const search = new SearchController(session, home);
  const lyrics = new LyricsController(session);

  const downloads = new DownloadManager({
    backend: options.downloadBackend ?? tauriDownloadBackend,
    account: () => session.account,
    accountKey: () => (session.account && !session.account.isDemo ? session.key : null),
    streamUrl: cadenceApi.resolveStreamUrl,
    notify,
  });

  const outbox = new ListeningOutbox((): OutboxTransport | null => {
    const account = session.account;
    if (!account || account.isDemo || !connectivity.get().online) return null;
    return {
      batch: cadenceApi.hasFeature(session.capabilities, "events_batch"),
      sendBatch: async (events) => {
        await session.withAuthRetry((acct) => cadenceApi.sendEventBatch(acct, events));
      },
      sendEvent: (event) => session.withAuthRetry((acct) => cadenceApi.sendPlayEvent(acct, event)),
      sendScrobble: (songId, time) =>
        subsonicApi.scrobbleTrack(session.account ?? account, songId, true, time),
    };
  });

  const sync = new PlaybackStateSync({
    transport: (): PlaybackStateTransport | null => {
      const account = session.account;
      if (!account?.bearerToken || account.isDemo) return null;
      if (!cadenceApi.hasFeature(session.capabilities, "playback_state")) return null;
      return {
        get: () => session.withAuthRetry(cadenceApi.fetchPlaybackState),
        put: (state) => session.withAuthRetry((acct) => cadenceApi.savePlaybackState(acct, state)),
      };
    },
    deviceId: getDeviceId(),
    deviceName: () => settings.get().deviceName,
  });

  const host: PlaybackHost = {
    account: () => session.account,
    settings: () => settings.get(),
    mood: () => home.store.get().selectedMood,
    radio: () => {
      const account = session.account;
      if (!account) return null;
      if (account.isDemo) return demoRadio();
      if (session.capabilities.discovery_enabled && account.bearerToken) {
        return companionRadio(session.withAuthRetry);
      }
      return navidromeRadio(
        () => session.account ?? account,
        () => library.store.get().starredTracks
      );
    },
    // Demo Mode has no server to stream from.
    streamUrl: (track) =>
      session.account?.isDemo
        ? (track.preview_url ?? null)
        : cadenceApi.resolveStreamUrl(session.account, track),
    cachedUrl: (trackId) => (downloads.isDownloaded(trackId) ? offlineStreamUrl(trackId) : null),
    artworkUrl: (raw) => cadenceApi.resolveArtworkUrl(session.account, raw),
    isExcluded,
    reauthenticate: session.reauthenticate,
    isOnline: () => connectivity.get().online,
    notify,
    sessionKey: () =>
      session.account && !session.account.isDemo
        ? scopedKey(STORAGE_KEYS.session, session.key as string)
        : null,
    startDefault: () => startDefault(),
    queueEvent: (item) => outbox.add(item),
    nowPlaying: (track) => {
      downloads.touch(track.id);
      const account = session.account;
      const songId = track.navidrome_id ?? (track.in_library ? track.id : null);
      if (!account || account.isDemo || !songId) return;
      void subsonicApi.scrobbleTrack(account, songId, false).catch(() => {});
    },
    listened: (notice) => home.noteListened(notice),
    prefetch: (trackIds) => {
      const account = session.account;
      if (account && !account.isDemo) void cadenceApi.prefetchStreams(account, trackIds);
    },
    report: (report) => sync.report(report),
    deviceName: () => settings.get().deviceName,
  };

  const playback = new PlaybackController(host, options.playback);

  const actions = new TrackActions({
    session,
    settings,
    ui,
    playback: () => playback,
    library,
    home,
    downloads: () => downloads,
  });

  const related = new RelatedController(session, () => playback.cachedRadioTracks("discover"));

  const outputs = new OutputDeviceController({
    setSinkId: (id) => playback.engine.setSinkId(id),
    preference: () => settings.get().outputDeviceId,
    savePreference: (outputDeviceId) => settings.set({ outputDeviceId }),
    notify,
  });

  /* ---------------------------------------------------------------- playing things */

  const playAlbum = (album: AlbumCard, shuffle?: boolean): Promise<void> =>
    playback.startFrom(async () => ({
      tracks: await library.loadAlbumTracks(album.id),
      options: { contextTitle: album.title, contextKind: "album", shuffle },
    }));

  const playPlaylist = (playlist: PlaylistSummary, shuffle?: boolean): Promise<void> =>
    playback.startFrom(async () => ({
      tracks: await library.loadPlaylistTracks(playlist.id),
      options: { contextTitle: playlist.name, contextKind: "playlist", shuffle },
    }));

  const playMix = (mix: MixCard, shuffle?: boolean): Promise<void> =>
    playback.startFrom(async () => ({
      tracks: home.getCachedMixDetail(mix.id)?.tracks ?? (await home.loadMixTracks(mix.id)),
      options: { contextTitle: mix.title, contextKind: "mix", shuffle },
    }));

  const playMoodMix = (mood: string): Promise<void> => playback.startMoodRadio(mood);

  const playSpeedDial = async (item: HomeFeed["speed_dial"][number]): Promise<void> => {
    const account = session.account;
    if (item.tracks.length > 0) {
      if (item.kind === "track") {
        playback.startRadio(item.tracks[0], settings.get().preferredRadioMode, `${item.title} Mix`);
      } else {
        playback.playTracks(item.tracks, 0, { contextTitle: item.title });
      }
      return;
    }
    if (account && !account.isDemo && (item.kind === "album" || item.kind === "playlist")) {
      await playback.startFrom(async () => {
        const tracks =
          item.kind === "album"
            ? await library.loadAlbumTracks(item.target_id)
            : await library.loadPlaylistTracks(item.target_id);
        if (!tracks.length) return null;
        return { tracks, options: { contextTitle: item.title, contextKind: item.kind as "album" | "playlist" } };
      });
      return;
    }
    await playMoodMix(home.store.get().selectedMood);
  };

  /** Play was pressed with nothing queued: start what the page shows. */
  function startDefault(): void {
    const route = router.store.get().route;
    if (route.view === "mix") void playMix(route.mix);
    else if (route.view === "album") void playAlbum(route.album);
    else if (route.view === "playlist") void playPlaylist(route.playlist);
    else {
      const picks = home.store.get().homeFeed?.quick_picks;
      if (picks?.length) playback.playTracks(picks, 0, { contextTitle: "Quick Picks" });
      else if (session.account) void playMoodMix(home.store.get().selectedMood);
    }
  }

  /* ---------------------------------------------------------------- account lifecycle */

  function openAccount(): void {
    const account = session.account;
    const key = session.key;
    if (!account || !key) return;
    if (account.isDemo) return;
    for (const base of [STORAGE_KEYS.content, STORAGE_KEYS.session]) {
      adoptLegacyKey(base, key);
      scrubStoredCoverUrls(scopedKey(base, key));
    }
    home.open(key);
    library.open(key);
    outbox.open(scopedKey(STORAGE_KEYS.outbox, key));
  }

  /** Stops playback and transfers and clears memory. Saved data stays under the account. */
  function closeAccount(): void {
    playback.reset();
    downloads.reset();
    outbox.close();
    home.close();
    library.close();
    search.clear();
    lyrics.reset();
    related.reset();
    sync.reset();
    actions.reset();
    ui.reset();
    router.reset();
  }

  const refreshAll = async (force = false): Promise<void> => {
    const account = session.account;
    if (!account) return;
    if (account.isDemo) {
      await Promise.all([home.load(), home.loadSearchHome(), library.load()]);
      return;
    }
    await session.refreshCapabilities();
    await Promise.all([
      home.load(home.store.get().selectedMood, force),
      library.load(),
      home.loadSearchHome(force),
    ]);
  };

  const signIn = async (serverUrl: string, username: string, password: string): Promise<void> => {
    if (session.account) closeAccount();
    if (!(await session.signIn(serverUrl, username, password))) {
      // An earlier sign-in still stands: bring its queue and content back.
      if (session.account && !session.account.isDemo) {
        openAccount();
        playback.restore();
        void downloads.refresh();
        void refreshAll(false);
      }
      return;
    }
    router.reset();
    openAccount();
    playback.restore();
    await Promise.all([
      downloads.refresh(),
      home.load("All", true),
      library.load(),
      home.loadSearchHome(true),
    ]);
    void outbox.flush();
    void sync.refresh();
  };

  const loadDemoSession = (): void => {
    closeAccount();
    session.loadDemo();
    home.store.set({
      feeds: { All: DEMO_HOME_FEED },
      homeFeed: DEMO_HOME_FEED,
      searchHome: DEMO_SEARCH_HOME,
    });
    library.loadDemo();
    playback.preload([...DEMO_LIBRARY_TRACKS, ...DEMO_DISCOVERY_TRACKS], {
      radioSessionId: "demo-radio",
      radioMode: "balanced",
      contextTitle: "My Supermix",
      contextKind: "radio",
    });
  };

  const signOut = (): void => {
    closeAccount();
    session.signOut();
  };

  /* ---------------------------------------------------------------- Companion routes */

  /** Releases, artist pages, feedback and stats. Check `session.capabilities.features` first. */
  const companion = {
    releases: (days?: number) => session.withAuthRetry((a) => cadenceApi.fetchReleases(a, days)),
    album: (albumId: string) => session.withAuthRetry((a) => cadenceApi.fetchAlbumDetail(a, albumId)),
    artist: (name: string) => session.withAuthRetry((a) => cadenceApi.fetchArtistProfile(a, name)),
    stats: (range?: StatsRange) => session.withAuthRetry((a) => cadenceApi.fetchStats(a, range)),
    feedback: () => session.withAuthRetry(cadenceApi.fetchFeedback),
    /** "Don't play this again": the song also leaves the queue. */
    blockTrack: async (track: Track): Promise<FeedbackItem[]> => {
      const items = await session.withAuthRetry((a) => cadenceApi.addFeedback(a, { kind: "track", track }));
      playback.removeTrackEverywhere(track.id);
      return items;
    },
    blockArtist: async (artist: string): Promise<FeedbackItem[]> => {
      const items = await session.withAuthRetry((a) =>
        cadenceApi.addFeedback(a, { kind: "artist", artist })
      );
      const { queue, currentTrack } = playback.state.get();
      const theirs = queue.tracks.filter((t) => t.artist.toLowerCase() === artist.toLowerCase());
      // The current song goes last, so no other song of theirs starts in its place.
      const ids = [...new Set(theirs.map((t) => t.id))].sort(
        (a, b) => Number(a === currentTrack?.id) - Number(b === currentTrack?.id)
      );
      ids.forEach((id) => playback.removeTrackEverywhere(id));
      return items;
    },
    unblock: (item: Pick<FeedbackItem, "kind" | "key">) =>
      session.withAuthRetry((a) => cadenceApi.removeFeedback(a, item.kind, item.key)),
  };

  /* ---------------------------------------------------------------- window wiring */

  const artworkUrlFor = (raw?: string | null) => cadenceApi.resolveArtworkUrl(session.account, raw);
  const miniBridge = createMiniBridge({ session, playback, actions, settings, ui, artworkUrlFor });

  function onKeyDown(event: KeyboardEvent): void {
    const state = ui.store.get();
    if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "k") {
      event.preventDefault();
      router.navigate({ view: "search" });
      ui.triggerSearchFocus();
      return;
    }
    if (event.altKey && (event.key === "ArrowLeft" || event.key === "ArrowRight")) {
      event.preventDefault();
      if (event.key === "ArrowLeft") router.back();
      else router.forward();
      return;
    }
    if (event.key === "Escape" && state.isDrawerOpen) {
      ui.setDrawerOpen(false);
      return;
    }
    if (
      event.code === "Space" &&
      !state.isSettingsOpen &&
      !state.trackPendingDeletion &&
      session.account &&
      spaceTogglesPlayback(event.target)
    ) {
      event.preventDefault();
      if (!event.repeat) playback.togglePlayPause();
    }
  }

  /** Mouse buttons 4 and 5 are `button` 3 and 4. The webview must not act on them itself. */
  function onMouseButton(event: MouseEvent): void {
    if (event.button !== 3 && event.button !== 4) return;
    event.preventDefault();
    if (event.type !== "mouseup") return;
    if (event.button === 3) router.back();
    else router.forward();
  }

  let run = 0;

  /** Attaches listeners and loads data. Returns the function that detaches them again. */
  function start(): () => void {
    const current = ++run;
    const stops: Array<() => void> = [];
    const listenWindow = <K extends keyof WindowEventMap>(
      type: K,
      handler: (event: WindowEventMap[K]) => void
    ) => {
      window.addEventListener(type, handler);
      stops.push(() => window.removeEventListener(type, handler));
    };

    let applied = settings.get();
    const applySettings = () => {
      playback.applySettings();
      const next = settings.get();
      if (next.closeToTray !== applied.closeToTray) void setCloseToTrayPreference(next.closeToTray);
      if (next.cacheLimitMb !== applied.cacheLimitMb) downloads.setLimitMb(next.cacheLimitMb);
      applied = next;
    };
    playback.applySettings();
    void setCloseToTrayPreference(applied.closeToTray);
    downloads.setLimitMb(applied.cacheLimitMb);
    stops.push(settings.subscribe(applySettings));

    const setOnline = (online: boolean) => {
      connectivity.set({ online });
      playback.onConnectivityChange(online);
      if (online) {
        void outbox.flush();
        void session.refreshCapabilities();
      }
    };
    listenWindow("online", () => setOnline(true));
    listenWindow("offline", () => setOnline(false));
    listenWindow("keydown", onKeyDown);
    listenWindow("mousedown", onMouseButton);
    listenWindow("mouseup", onMouseButton);
    listenWindow("beforeunload", () => playback.persist());
    listenWindow("focus", () => {
      home.ensureFreshDay();
      void sync.refresh();
    });
    const dayTimer = setInterval(() => home.ensureFreshDay(), DAY_CHECK_MS);
    stops.push(() => clearInterval(dayTimer));

    outputs.start();
    stops.push(() => outputs.stop());
    stops.push(miniBridge.start());

    void (async () => {
      const before = session.account;
      await session.restore();
      if (current !== run) return;
      if (before && !session.account) closeAccount();
      if (session.account && !session.account.isDemo) {
        await downloads.refresh();
        if (current !== run) return;
        await refreshAll(false);
        void outbox.flush();
        void sync.refresh();
      }
      // Only the installed app asks GitHub; the browser preview has nothing to update.
      if (settings.get().checkForUpdates && window.__TAURI_INTERNALS__) {
        updates.set({ notice: await checkForUpdate(pkg.version) });
      }
    })().catch((err) => notify(errorMessage(err, "Could not refresh")));

    return () => {
      run += 1;
      stops.forEach((stop) => stop());
      playback.persist();
    };
  }

  // Saved content, queue and position are on screen before the first request.
  playback.applySettings();
  openAccount();
  playback.restore();

  return {
    settings,
    ui,
    session,
    router,
    connectivity,
    updates,
    library,
    home,
    search,
    lyrics,
    related,
    downloads,
    outbox,
    sync,
    playback,
    actions,
    outputs,
    companion,
    miniBridge,
    start,
    signIn,
    signOut,
    loadDemoSession,
    refreshAll,
    playAlbum,
    playPlaylist,
    playMix,
    playMoodMix,
    playSpeedDial,
    artworkUrlFor,
    updateSettings: (patch: Partial<Settings>): void => settings.set(patch),
  };
}

export type CadenceApp = ReturnType<typeof createCadenceApp>;
