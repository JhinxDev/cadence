import pkg from "../../package.json";
import * as cadenceApi from "../api/cadenceClient";
import {
  DEMO_DISCOVERY_TRACKS,
  DEMO_HOME_FEED,
  DEMO_LIBRARY_TRACKS,
  DEMO_RELEASES,
  DEMO_REMOTE_STATE,
  DEMO_SEARCH_HOME,
  demoAlbumDetail,
  demoArtistProfile,
  demoStats,
} from "../api/demoCatalog";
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
  Release,
  StatsRange,
  Track,
} from "../types/cadence";
import { ArtistController } from "./artists";
import { DownloadManager } from "./downloads";
import { HomeController } from "./home";
import { handleShortcut, isOverlayOpen, type ShortcutTarget } from "./keyboard";
import { LibraryController } from "./library";
import { watchLikedOffline } from "./likedOffline";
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
  /** What Demo Mode has hidden; a live server keeps its own list. */
  let demoFeedback: FeedbackItem[] = [];

  const isExcluded = (trackId: string): boolean => actions.isDeleted(trackId);
  const library = new LibraryController(session, notify);
  const home = new HomeController(session, notify, isExcluded);
  const artists = new ArtistController(session, library);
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
    prefetch: async (trackIds) => {
      const account = session.account;
      if (!account || account.isDemo || !session.capabilities.discovery_enabled) return true;
      return cadenceApi.prefetchStreams(account, trackIds);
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
    artists,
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

  const playRelease = (release: Release, shuffle?: boolean): Promise<void> =>
    playback.startFrom(async () => ({
      tracks: (await companion.album(release.id)).tracks,
      options: { contextTitle: release.title, contextKind: "album", shuffle },
    }));

  /** Songs that arrive while the queue of an artist plays join it at the end. */
  const followArtist = (name: string, context: number, queued: Track[]): void => {
    const offered = new Set(queued.map((t) => t.id));
    let stop: (() => void) | null = null;
    const check = () => {
      // The list is gone after a sign-out.
      const list = artists.getSongs(name);
      const late = list?.songs.filter((t) => !offered.has(t.id)) ?? [];
      late.forEach((t) => offered.add(t.id));
      const current = late.length ? playback.extendContext(context, late) : context === playback.context;
      if (!current || !list?.loading) {
        stop?.();
        stop = null;
      }
    };
    stop = artists.store.subscribe(check);
    check();
  };

  /** Plays an artist's list as it stands on a page, from one of its rows. */
  const playArtistSongs = (name: string, songs: Track[], startAt: number): void => {
    const options = { contextTitle: name, contextKind: "list" as const };
    if (playback.playTracks(songs, startAt, options)) followArtist(name, playback.context, songs);
  };

  /** Every song of an artist, or their radio when there is none. Does not wait for the whole list. */
  const playArtist = async (name: string, shuffle = false): Promise<void> => {
    let none = false;
    await playback.startFrom(async (isCurrent) => {
      const songs = await artists.firstSongs(name);
      none = !songs.length && isCurrent();
      if (!songs.length) return null;
      return {
        tracks: songs,
        options: { contextTitle: name, contextKind: "list", shuffle },
        onStarted: (context) => followArtist(name, context, songs),
      };
    });
    if (none) await playback.startArtistRadio(name);
  };

  /** Play was pressed with nothing queued: start what the page shows. */
  function startDefault(): void {
    const route = router.store.get().route;
    if (route.view === "mix") void playMix(route.mix);
    else if (route.view === "album") void playAlbum(route.album);
    else if (route.view === "release") void playRelease(route.release);
    else if (route.view === "artist") void playback.startArtistRadio(route.name);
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
    artists.reset();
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
      contextTitle: "Supermix",
      contextKind: "radio",
    });
    demoFeedback = [];
    sync.offer.set({ remote: DEMO_REMOTE_STATE });
  };

  const signOut = (): void => {
    closeAccount();
    session.signOut();
  };

  /* ---------------------------------------------------------------- Companion routes */

  const isDemo = () => Boolean(session.account?.isDemo);

  /** Demo Mode has no server, so what was hidden is remembered here. */
  const demoHide = (item: Omit<FeedbackItem, "created_at">): FeedbackItem[] => {
    demoFeedback = [
      { ...item, created_at: Math.floor(Date.now() / 1000) },
      ...demoFeedback.filter((f) => f.kind !== item.kind || f.key !== item.key),
    ];
    return demoFeedback;
  };

  /** Releases, artist pages, feedback and stats. Check `session.capabilities.features` first. */
  const companion = {
    releases: async (days?: number) =>
      isDemo() ? DEMO_RELEASES : session.withAuthRetry((a) => cadenceApi.fetchReleases(a, days)),
    album: async (albumId: string) =>
      isDemo()
        ? demoAlbumDetail(albumId)
        : session.withAuthRetry((a) => cadenceApi.fetchAlbumDetail(a, albumId)),
    artist: async (name: string) =>
      isDemo()
        ? demoArtistProfile(name)
        : session.withAuthRetry((a) => cadenceApi.fetchArtistProfile(a, name)),
    stats: async (range: StatsRange = "month") =>
      isDemo() ? demoStats(range) : session.withAuthRetry((a) => cadenceApi.fetchStats(a, range)),
    feedback: async () => (isDemo() ? demoFeedback : session.withAuthRetry(cadenceApi.fetchFeedback)),
    /** "Don't play this again": the song also leaves the queue. */
    blockTrack: async (track: Track): Promise<FeedbackItem[]> => {
      const items = isDemo()
        ? demoHide({
            kind: "track",
            key: track.id,
            label: track.title,
            subtitle: track.artist,
            artwork_url: track.artwork_url,
          })
        : await session.withAuthRetry((a) => cadenceApi.addFeedback(a, { kind: "track", track }));
      playback.removeTrackEverywhere(track.id);
      return items;
    },
    blockArtist: async (artist: string): Promise<FeedbackItem[]> => {
      const items = isDemo()
        ? demoHide({ kind: "artist", key: artist.toLowerCase(), label: artist })
        : await session.withAuthRetry((a) => cadenceApi.addFeedback(a, { kind: "artist", artist }));
      const { queue, currentTrack } = playback.state.get();
      const theirs = queue.tracks.filter((t) => t.artist.toLowerCase() === artist.toLowerCase());
      // The current song goes last, so no other song of theirs starts in its place.
      const ids = [...new Set(theirs.map((t) => t.id))].sort(
        (a, b) => Number(a === currentTrack?.id) - Number(b === currentTrack?.id)
      );
      ids.forEach((id) => playback.removeTrackEverywhere(id));
      return items;
    },
    unblock: async (item: Pick<FeedbackItem, "kind" | "key">): Promise<FeedbackItem[]> => {
      if (!isDemo()) {
        return session.withAuthRetry((a) => cadenceApi.removeFeedback(a, item.kind, item.key));
      }
      demoFeedback = demoFeedback.filter((f) => f.kind !== item.kind || f.key !== item.key);
      return demoFeedback;
    },
  };

  /* ---------------------------------------------------------------- window wiring */

  const artworkUrlFor = (raw?: string | null) => cadenceApi.resolveArtworkUrl(session.account, raw);
  const miniBridge = createMiniBridge({ session, playback, actions, settings, ui, artworkUrlFor });

  let lastVolume = 0.9;
  const shortcuts: ShortcutTarget = {
    signedIn: () => Boolean(session.account),
    overlayOpen: () => isOverlayOpen(),
    isNowPlayingOpen: () => ui.store.get().isNowPlayingOpen,
    isPanelOpen: () => ui.store.get().isPanelOpen,
    closeNowPlaying: () => ui.setNowPlayingOpen(false),
    closePanel: () => ui.setPanelOpen(false),
    toggleQueue: () => {
      ui.setNowPlayingOpen(false);
      ui.togglePanel("queue");
    },
    search: () => {
      ui.setNowPlayingOpen(false);
      router.navigate({ view: "search" });
      ui.triggerSearchFocus();
    },
    back: () => void router.back(),
    forward: () => void router.forward(),
    togglePlayPause: () => playback.togglePlayPause(),
    next: () => playback.next(),
    previous: () => playback.previous(),
    changeVolume: (delta) =>
      settings.set((s) => ({ volume: Math.round(Math.min(1, Math.max(0, s.volume + delta)) * 100) / 100 })),
    likeCurrent: () => {
      const track = playback.state.get().currentTrack;
      if (track) void actions.toggleStar(track);
    },
  };

  const toggleMute = (): void => {
    const { volume } = settings.get();
    if (volume > 0) lastVolume = volume;
    settings.set({ volume: volume > 0 ? 0 : lastVolume });
  };

  const onKeyDown = (event: KeyboardEvent): void => handleShortcut(event, shortcuts);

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
    stops.push(
      watchLikedOffline({
        settings,
        connectivity,
        library,
        downloads,
        accountKey: () => (session.account && !session.account.isDemo ? session.key : null),
      })
    );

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
    artists,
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
    playRelease,
    playArtist,
    playArtistSongs,
    toggleMute,
    artworkUrlFor,
    updateSettings: (patch: Partial<Settings>): void => settings.set(patch),
  };
}

export type CadenceApp = ReturnType<typeof createCadenceApp>;
