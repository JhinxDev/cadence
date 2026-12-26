/*
 * The React side of the app. All state and behaviour live in plain TypeScript (state/app.ts);
 * each hook here reads one store, so a component only re-renders for what it uses.
 */
import React, {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useLayoutEffect,
  useMemo,
  useState,
  type RefObject,
} from "react";
import { openReleasePage } from "../api/updateCheck";
import { hasFeature } from "../api/cadenceClient";
import { useStore, useStoreSelector } from "../lib/store";
import type { ServerFeature, Track } from "../types/cadence";
import { createCadenceApp, type CadenceApp } from "./app";
import { visibleMoods as toVisibleMoods } from "./settings";
import { sortAlbums, sortArtists, sortSongs } from "./sort";
import type { UiController, UiState } from "./ui";

export type { AppRoute } from "./router";
export type { Settings } from "./settings";
export type { DialogRequest, PanelTab } from "./ui";
export { ALL_OPTIONAL_MOODS } from "./settings";

const AppContext = createContext<CadenceApp | null>(null);

export function CadenceProvider({ children, app: provided }: { children: React.ReactNode; app?: CadenceApp }) {
  const [app] = useState(() => provided ?? createCadenceApp());
  useEffect(() => app.start(), [app]);
  return <AppContext.Provider value={app}>{children}</AppContext.Provider>;
}

export function useApp(): CadenceApp {
  const app = useContext(AppContext);
  if (!app) throw new Error("useApp must be used inside CadenceProvider");
  return app;
}

/* ---------------------------------------------------------------- session, settings, window */

export function useSession() {
  const app = useApp();
  const state = useStore(app.session.store);
  return {
    ...state,
    signIn: app.signIn,
    loadDemoSession: app.loadDemoSession,
    signOut: app.signOut,
  };
}

export function useSettings() {
  const app = useApp();
  const settings = useStore(app.settings);
  const moods = useMemo(() => toVisibleMoods(settings.enabledMoods), [settings.enabledMoods]);
  return { settings, visibleMoods: moods, updateSettings: app.updateSettings };
}

/** One part of the window state, so a component only re-renders for what it shows. */
export function useUiState<T>(select: (state: UiState) => T): T {
  return useStoreSelector(useApp().ui.store, select);
}

/** The window controls themselves, without subscribing to anything. */
export function useUiActions(): UiController {
  return useApp().ui;
}

/** Stored artwork reference to a URL the current sign-in can load. */
export function useArtworkUrl() {
  const app = useApp();
  const account = useStoreSelector(app.session.store, (s) => s.account);
  return useCallback(
    (raw?: string | null) => (account ? app.artworkUrlFor(raw) : null),
    [app, account]
  );
}

export function useConnectivity() {
  return useStore(useApp().connectivity);
}

export function useUpdateNotice() {
  const app = useApp();
  const { notice } = useStore(app.updates);
  return { notice, open: openReleasePage };
}

export function useToggleMute() {
  return useApp().toggleMute;
}

export function useMiniPlayer() {
  return { openMiniPlayer: useApp().miniBridge.open };
}

/* ---------------------------------------------------------------- navigation */

export function useRouter() {
  const app = useApp();
  const { route, entry, canGoBack, canGoForward } = useStore(app.router.store);
  return {
    route,
    /** Changes with every history entry; use it as a React key for the page. */
    pageKey: entry.key,
    canGoBack,
    canGoForward,
    navigate: app.router.navigate,
    back: app.router.back,
    forward: app.router.forward,
  };
}

/** State that belongs to the current page and comes back with Back and Forward. */
export function usePageState<T>(name: string, initial: T): [T, (value: T) => void] {
  const app = useApp();
  const entry = useStoreSelector(app.router.store, (s) => s.entry);
  const value = entry.state[name] === undefined ? initial : (entry.state[name] as T);
  const set = useCallback((next: T) => app.router.setPageState(name, next), [app, name]);
  return [value, set];
}

/** Keeps the scroll position of each page in history. Give it the scrolling element. */
export function useScrollRestoration(ref: RefObject<HTMLElement | null>): void {
  const app = useApp();
  const key = useStoreSelector(app.router.store, (s) => s.entry.key);
  useLayoutEffect(() => {
    const element = ref.current;
    if (!element) return;
    const target = app.router.store.get().entry.scrollTop;
    let frame = 0;
    let attempts = 0;
    let restoring = true;
    // The page may still be loading, so keep trying for about a second.
    const restore = () => {
      if (!restoring) return;
      element.scrollTop = target;
      if (Math.abs(element.scrollTop - target) > 1 && attempts++ < 60) {
        frame = requestAnimationFrame(restore);
      } else {
        restoring = false;
      }
    };
    const takeOver = () => {
      restoring = false;
    };
    const save = () => {
      if (!restoring) app.router.saveScroll(key, element.scrollTop);
    };
    element.addEventListener("scroll", save, { passive: true });
    element.addEventListener("wheel", takeOver, { passive: true });
    element.addEventListener("pointerdown", takeOver);
    restore();
    return () => {
      restoring = false;
      cancelAnimationFrame(frame);
      element.removeEventListener("scroll", save);
      element.removeEventListener("wheel", takeOver);
      element.removeEventListener("pointerdown", takeOver);
    };
  }, [app, key, ref]);
}

/* ---------------------------------------------------------------- content */

export function useHome() {
  const app = useApp();
  const state = useStore(app.home.store);
  return {
    ...state,
    selectMood: app.home.selectMood,
    refreshAll: app.refreshAll,
    loadSearchHome: app.home.loadSearchHome,
    clearSearchHistory: app.home.clearSearchHistory,
    playSpeedDial: app.playSpeedDial,
  };
}

export function useMixes() {
  const app = useApp();
  return {
    loadMixDetail: app.home.loadMixDetail,
    getCachedMixDetail: app.home.getCachedMixDetail,
    loadMixTracks: app.home.loadMixTracks,
    playMix: app.playMix,
  };
}

export function useLibrary() {
  const app = useApp();
  const state = useStore(app.library.store);
  const library = app.library;
  const sortedAlbums = useMemo(() => sortAlbums(state.albums, state.albumSort), [state.albums, state.albumSort]);
  const sortedArtists = useMemo(
    () => sortArtists(state.artists, state.artistSort),
    [state.artists, state.artistSort]
  );
  const sortedSongs = useMemo(() => sortSongs(state.songs, state.songSort), [state.songs, state.songSort]);
  return {
    ...state,
    sortedAlbums,
    sortedArtists,
    sortedSongs,
    loadSongs: useCallback((force?: boolean) => library.loadSongs(force), [library]),
    setAlbumSort: library.setAlbumSort,
    setArtistSort: library.setArtistSort,
    setSongSort: library.setSongSort,
    loadAlbumTracks: library.loadAlbumTracks,
    getCachedAlbumTracks: library.getCachedAlbumTracks,
    loadPlaylistTracks: library.loadPlaylistTracks,
    getCachedPlaylistTracks: library.getCachedPlaylistTracks,
    createPlaylist: library.createPlaylist,
    addToPlaylist: library.addToPlaylist,
    renamePlaylist: library.renamePlaylist,
    reorderPlaylist: library.reorderPlaylist,
    removeFromPlaylist: library.removeFromPlaylist,
    deletePlaylist: library.deletePlaylist,
    playAlbum: app.playAlbum,
    playPlaylist: app.playPlaylist,
  };
}

/** Releases, artist pages, "don't play this again" and stats from Cadence Companion. */
export function useCompanion() {
  const app = useApp();
  const capabilities = useStoreSelector(app.session.store, (s) => s.capabilities);
  const has = useCallback((feature: ServerFeature) => hasFeature(capabilities, feature), [capabilities]);
  return { has, ...app.companion };
}

/* ---------------------------------------------------------------- playback */

/** Everything about playback except the clock; see `usePlaybackProgress` for that. */
export function usePlayback() {
  const app = useApp();
  const state = useStore(app.playback.state);
  const actions = useMemo(() => playbackActions(app), [app]);
  return { ...state, ...actions };
}

/** The same controls without subscribing to anything, for rows and buttons. */
export function usePlaybackActions() {
  const app = useApp();
  return useMemo(() => playbackActions(app), [app]);
}

export function useIsCurrentTrack(trackId: string): boolean {
  return useStoreSelector(useApp().playback.state, (s) => s.currentTrack?.id === trackId);
}

export function useIsPlaying(): boolean {
  return useStoreSelector(useApp().playback.state, (s) => s.isPlaying);
}

/** Like and save state of one song; a row only re-renders when its own changes. */
export function useTrackFlags(track: Track) {
  const store = useApp().actions.store;
  const starred = useStoreSelector(store, (s) => s.starredOverrides[track.id] ?? track.is_starred);
  const inLibrary = useStoreSelector(store, (s) => track.in_library || Boolean(s.savedMap[track.id]));
  const saving = useStoreSelector(store, (s) => s.savingTrackIds.has(track.id));
  return { starred, inLibrary, saving };
}

/** Changes about four times a second. Use it only in the small component that shows the time. */
export function usePlaybackProgress() {
  return useStore(useApp().playback.progress);
}

function playbackActions(app: CadenceApp) {
  const player = app.playback;
  return {
    playTracks: player.playTracks.bind(player),
    playMix: app.playMix,
    playAlbum: app.playAlbum,
    playPlaylist: app.playPlaylist,
    playMoodMix: app.playMoodMix,
    playSpeedDial: app.playSpeedDial,
    playRelease: app.playRelease,
    playArtistRadio: player.startArtistRadio.bind(player),
    playTrackAndStartRadio: player.startRadio.bind(player),
    switchRadioMode: player.setRadioMode.bind(player),
    getCachedRadioTracks: player.cachedRadioTracks.bind(player),
    togglePlayPause: player.togglePlayPause.bind(player),
    play: player.play.bind(player),
    pause: player.pause.bind(player),
    nextTrack: player.next.bind(player),
    prevTrack: player.previous.bind(player),
    jumpToQueueIndex: player.jumpTo.bind(player),
    seekTo: player.seek.bind(player),
    retry: player.retry.bind(player),
    toggleShuffle: player.toggleShuffle.bind(player),
    cycleRepeat: player.cycleRepeat.bind(player),
    playNext: player.playNext.bind(player),
    addToQueue: player.addToQueue.bind(player),
    moveInQueue: player.moveInQueue.bind(player),
    removeFromQueue: player.removeFromQueue.bind(player),
    clearUpcoming: player.clearUpcoming.bind(player),
    undoQueueEdit: player.undoQueueEdit.bind(player),
    setSleepTimer: player.setSleepTimer.bind(player),
  };
}

export function useTrackActions() {
  const app = useApp();
  const flags = useStore(app.actions.store);
  return {
    deletedTrackIds: flags.deletedTrackIds,
    savingTrackIds: flags.savingTrackIds,
    isTrackStarred: app.actions.isStarred,
    isTrackInLibrary: app.actions.isInLibrary,
    toggleStar: app.actions.toggleStar,
    saveToLibrary: app.actions.saveToLibrary,
    confirmDeleteFromNavidrome: app.actions.confirmDelete,
  };
}

/** Download controls without subscribing to progress. */
export function useDownloadActions() {
  const downloads = useApp().downloads;
  return useMemo(
    () => ({
      downloadOffline: downloads.enqueue,
      cancelDownload: downloads.cancel,
      cancelDownloadGroup: downloads.cancelGroup,
      retryDownload: downloads.retry,
      retryFailedDownloads: downloads.retryFailed,
      clearFinishedDownloads: downloads.clearFinished,
      removeOfflineDownload: (track: Track) => downloads.remove(track.id),
      clearOfflineDownloads: downloads.clearAll,
    }),
    [downloads]
  );
}

export function useDownloads() {
  const state = useStore(useApp().downloads.store);
  const actions = useDownloadActions();
  const isDownloaded = useCallback((trackId: string) => state.cachedIds.has(trackId), [state.cachedIds]);
  return { ...state, ...actions, isDownloaded };
}

/** For one row: it re-renders only when this song's own status changes. */
export function useDownloadStatus(trackId: string | undefined) {
  const app = useApp();
  const isDownloaded = useStoreSelector(app.downloads.store, (s) => Boolean(trackId && s.cachedIds.has(trackId)));
  const isDownloading = useStoreSelector(app.downloads.store, (s) =>
    Boolean(trackId && s.downloadingTrackIds.has(trackId))
  );
  return { isDownloaded, isDownloading };
}

export function useOutputDevices() {
  const app = useApp();
  const state = useStore(app.outputs.state);
  const outputs = app.outputs;
  const actions = useMemo(
    () => ({
      selectOutputDevice: outputs.select.bind(outputs),
      refreshOutputDevices: outputs.refresh.bind(outputs),
      requestDeviceAccess: outputs.requestDeviceAccess.bind(outputs),
    }),
    [outputs]
  );
  return { ...state, ...actions };
}

/** "Continue from another device". It never starts by itself. */
export function useOtherDevice() {
  const app = useApp();
  const { remote } = useStore(app.sync.offer);
  const continueHere = useCallback(() => {
    const offer = app.sync.offer.get().remote;
    if (!offer) return;
    app.sync.dismiss();
    app.playback.continueFrom(offer);
  }, [app]);
  const dismiss = useCallback(() => app.sync.dismiss(), [app]);
  return { remote, continueHere, dismiss };
}

/* ---------------------------------------------------------------- search, lyrics, related */

export function useSearch() {
  const app = useApp();
  const state = useStore(app.search.store);
  return {
    ...state,
    setQuery: app.search.setQuery,
    submit: app.search.submit,
    openResult: app.search.openResult,
    clear: app.search.clear,
  };
}

export function useLyrics(track: Track | null) {
  const app = useApp();
  const state = useStore(app.lyrics.store);
  useEffect(() => {
    void app.lyrics.load(track);
    // A starred or saved copy of the same song needs no new request.
  }, [app, track?.id]);
  const retry = useCallback(() => void app.lyrics.load(track), [app, track]);
  // Until the effect ran for a new song, the store still holds the previous one.
  const stale = Boolean(track) && state.trackId !== track?.id;
  return {
    status: stale ? ("loading" as const) : state.status,
    lyrics: stale ? null : state.lyrics,
    error: stale ? null : state.error,
    retry,
  };
}

/** Pass `enabled: false` while the list is hidden, so nothing is requested. */
export function useRelated(track: Track | null, enabled = true) {
  const app = useApp();
  const state = useStore(app.related.store);
  useEffect(() => {
    if (enabled) void app.related.load(track);
  }, [app, enabled, track?.id]);
  const retry = useCallback(() => void app.related.load(track), [app, track]);
  const stale = Boolean(track) && state.trackId !== track?.id;
  return {
    status: stale ? ("loading" as const) : state.status,
    tracks: stale ? [] : state.tracks,
    error: stale ? null : state.error,
    retry,
  };
}
