import React, { createContext, useCallback, useContext, useEffect, useRef, useState } from "react";
import { emit, listen } from "@tauri-apps/api/event";
import pkg from "../../package.json";
import * as cadenceApi from "../api/cadenceClient";
import * as subsonicApi from "../api/subsonicClient";
import * as offlineApi from "../api/offlineCache";
import { closeMiniPlayerWindow, openMiniPlayerWindow } from "../api/miniWindow";
import {
  DEMO_ALBUMS,
  DEMO_ARTISTS,
  DEMO_DISCOVERY_TRACKS,
  DEMO_HOME_FEED,
  DEMO_LIBRARY_TRACKS,
  DEMO_LYRICS,
  DEMO_PLAYLISTS,
  DEMO_SEARCH_HOME,
} from "../api/demoCatalog";
import { CrossfadeAudioEngine, type PlayerStatusSnapshot } from "../audio/crossfadeEngine";
import { QueueEngine, type QueueStateSnapshot } from "../audio/queueEngine";
import {
  STANDALONE_CAPABILITIES,
  type AlbumCard,
  type ArtistCard,
  type CacheStats,
  type CachedTrackRecord,
  type HomeFeed,
  type LyricsResponse,
  type MixCard,
  type MixDetail,
  type MixStyle,
  type PlaybackEventKind,
  type PlaylistSummary,
  type RadioBatch,
  type RadioMode,
  type SearchHomeResponse,
  type ServerCapabilities,
  type Track,
  type UserAccount,
} from "../types/cadence";
import {
  buildMiniPlayerState,
  clampMiniVolume,
  type MiniPlayerActionPayload,
  type MiniPlayerStatePayload,
} from "../types/miniPlayer";

export type AppRoute =
  | { view: "home" }
  | { view: "mixes" }
  | { view: "library" }
  | { view: "search" }
  | { view: "mix"; mix: MixCard }
  | { view: "album"; album: AlbumCard }
  | { view: "playlist"; playlist: PlaylistSummary };

export const ALL_OPTIONAL_MOODS = [
  "Chill",
  "Energize",
  "Discover",
  "Focus",
  "Late Night",
  "Workout",
  "Rap & Street",
] as const;

const STORAGE_KEYS = {
  account: "cadence.desktop.account.v1",
  content: "cadence.desktop.content.v1",
  session: "cadence.desktop.playback.v1",
  settings: "cadence.desktop.settings.v1",
};

interface StoredSettings {
  crossfadeDuration: number;
  autoSaveOnLike: boolean;
  preferredRadioMode: RadioMode;
  enabledMoods: string[];
  closeToTray: boolean;
  volume: number;
}

interface StoredContentSnapshot {
  capabilities: ServerCapabilities;
  homeFeedsByMood: Record<string, HomeFeed>;
  playlists: PlaylistSummary[];
  albums: AlbumCard[];
  artists: ArtistCard[];
  starredTracks: Track[];
  savedAt: number;
}

const DEFAULT_SETTINGS: StoredSettings = {
  crossfadeDuration: 4,
  autoSaveOnLike: true,
  preferredRadioMode: "balanced",
  enabledMoods: ["Chill", "Energize", "Discover"],
  closeToTray: true,
  volume: 0.9,
};

interface CadenceContextValue {
  account: UserAccount | null;
  capabilities: ServerCapabilities;
  isCheckingAuth: boolean;
  authError: string | null;
  route: AppRoute;
  setRoute: (next: AppRoute) => void;
  selectedMood: string;
  visibleMoods: string[];
  selectMood: (mood: string) => void;
  homeFeed: HomeFeed | null;
  searchHome: SearchHomeResponse | null;
  isLoadingHome: boolean;
  playlists: PlaylistSummary[];
  albums: AlbumCard[];
  artists: ArtistCard[];
  starredTracks: Track[];
  isLoadingLibrary: boolean;
  cachedTracks: CachedTrackRecord[];
  cacheStats: CacheStats;
  queueSnapshot: QueueStateSnapshot;
  playerStatus: PlayerStatusSnapshot;
  isDrawerOpen: boolean;
  setIsDrawerOpen: (open: boolean) => void;
  isSettingsOpen: boolean;
  setIsSettingsOpen: (open: boolean) => void;
  trackPendingDeletion: Track | null;
  requestDeleteFromNavidrome: (track: Track) => void;
  cancelDeleteFromNavidrome: () => void;
  confirmDeleteFromNavidrome: (track: Track) => Promise<void>;
  deletedTrackIds: Set<string>;
  savingTrackIds: Set<string>;
  downloadingTrackIds: Set<string>;
  isSwitchingRadioMode: boolean;
  activeToast: string | null;
  showToast: (msg: string) => void;
  settings: StoredSettings;
  updateSettings: (patch: Partial<StoredSettings>) => void;
  signIn: (serverUrl: string, username: string, password: string) => Promise<void>;
  loadDemoSession: () => void;
  signOut: () => void;
  refreshAll: (force?: boolean) => Promise<void>;
  playTracks: (
    tracks: Track[],
    startAt?: number,
    options?: { radioSessionId?: string | null; radioMode?: RadioMode; contextTitle?: string | null }
  ) => void;
  playSpeedDial: (item: HomeFeed["speed_dial"][number]) => Promise<void>;
  playTrackAndStartRadio: (
    track: Track,
    mode?: RadioMode,
    contextTitle?: string
  ) => Promise<void>;
  playArtistRadio: (artistName: string, mode?: RadioMode) => Promise<void>;
  playMoodMix: (mood: string) => Promise<void>;
  switchRadioMode: (mode: RadioMode) => Promise<void>;
  togglePlayPause: () => void;
  nextTrack: () => void;
  prevTrack: () => void;
  jumpToQueueIndex: (idx: number) => void;
  seekTo: (seconds: number) => void;
  toggleShuffle: () => void;
  cycleRepeat: () => void;
  saveToLibrary: (track: Track, star?: boolean) => Promise<void>;
  toggleStar: (track: Track) => Promise<void>;
  isTrackStarred: (track: Track) => boolean;
  isTrackInLibrary: (track: Track) => boolean;
  downloadOffline: (tracks: Track[]) => Promise<void>;
  removeOfflineDownload: (track: Track) => Promise<void>;
  clearOfflineDownloads: () => Promise<void>;
  isDownloaded: (trackId: string) => boolean;
  removeTrackFromPlaylist: (playlistId: string, songIndex: number, track: Track) => Promise<boolean>;
  loadMixTracks: (mixId: string, mood?: string, forceRefresh?: boolean) => Promise<Track[]>;
  getCachedMixTracks: (mixId: string, mood?: string) => Track[] | null;
  loadMixDetail: (
    mixId: string,
    mood?: string,
    options?: { mode?: RadioMode; style?: MixStyle; forceRefresh?: boolean }
  ) => Promise<MixDetail>;
  getCachedMixDetail: (
    mixId: string,
    mood?: string,
    options?: { mode?: RadioMode; style?: MixStyle }
  ) => MixDetail | null;
  loadAlbumTracks: (albumId: string) => Promise<Track[]>;
  getCachedAlbumTracks: (albumId: string) => Track[] | null;
  loadPlaylistTracks: (playlistId: string) => Promise<Track[]>;
  getCachedPlaylistTracks: (playlistId: string) => Track[] | null;
  fetchLyricsForTrack: (track: Track) => Promise<LyricsResponse | null>;
  getCachedRadioTracks: (mode: RadioMode) => Track[] | null;
  loadSearchHome: (force?: boolean) => Promise<void>;
  recordSearch: (options: {
    query: string;
    kind?: string;
    artworkUrl?: string | null;
    subtitle?: string | null;
  }) => Promise<void>;
  clearSearchHistory: (query?: string) => Promise<void>;
  artworkUrlFor: (raw?: string | null) => string | null;
  openMiniPlayer: () => Promise<void>;
  searchTriggerTick: number;
  triggerSearchFocus: () => void;
}

const CadenceContext = createContext<CadenceContextValue | null>(null);

function readJsonStorage<T>(key: string, fallback: T): T {
  try {
    const raw = localStorage.getItem(key);
    if (!raw) return fallback;
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}

export function CadenceProvider({ children }: { children: React.ReactNode }) {
  const initialAccount = readJsonStorage<UserAccount | null>(STORAGE_KEYS.account, null);
  const initialSettings = {
    ...DEFAULT_SETTINGS,
    ...readJsonStorage<Partial<StoredSettings>>(STORAGE_KEYS.settings, {}),
  };
  const initialContent = readJsonStorage<StoredContentSnapshot | null>(STORAGE_KEYS.content, null);

  const [account, setAccount] = useState<UserAccount | null>(initialAccount);
  const [capabilities, setCapabilities] = useState<ServerCapabilities>(
    initialContent?.capabilities ?? STANDALONE_CAPABILITIES
  );
  const [isCheckingAuth, setIsCheckingAuth] = useState(false);
  const [authError, setAuthError] = useState<string | null>(null);
  const [route, setRoute] = useState<AppRoute>({ view: "home" });
  const [selectedMood, setSelectedMood] = useState("All");
  const [settings, setSettings] = useState<StoredSettings>(initialSettings);

  const [homeFeedsByMood, setHomeFeedsByMood] = useState<Record<string, HomeFeed>>(
    initialContent?.homeFeedsByMood ?? {}
  );
  const [homeFeed, setHomeFeed] = useState<HomeFeed | null>(
    initialContent?.homeFeedsByMood?.["All"] ?? null
  );
  const [searchHome, setSearchHome] = useState<SearchHomeResponse | null>(null);
  const [isLoadingHome, setIsLoadingHome] = useState(false);
  const [playlists, setPlaylists] = useState<PlaylistSummary[]>(initialContent?.playlists ?? []);
  const [albums, setAlbums] = useState<AlbumCard[]>(initialContent?.albums ?? []);
  const [artists, setArtists] = useState<ArtistCard[]>(initialContent?.artists ?? []);
  const [starredTracks, setStarredTracks] = useState<Track[]>(initialContent?.starredTracks ?? []);
  const [isLoadingLibrary, setIsLoadingLibrary] = useState(false);

  const [cachedTracks, setCachedTracks] = useState<CachedTrackRecord[]>([]);
  const [cacheStats, setCacheStats] = useState<CacheStats>({
    count: 0,
    totalBytes: 0,
    cacheDir: "",
  });

  const [deletedTrackIds, setDeletedTrackIds] = useState<Set<string>>(new Set());
  const [savingTrackIds, setSavingTrackIds] = useState<Set<string>>(new Set());
  const [downloadingTrackIds, setDownloadingTrackIds] = useState<Set<string>>(new Set());
  const [starredOverrides, setStarredOverrides] = useState<Record<string, boolean>>({});
  const [savedNavidromeMap, setSavedNavidromeMap] = useState<Record<string, string>>({});
  const [trackPendingDeletion, setTrackPendingDeletion] = useState<Track | null>(null);
  const [isSwitchingRadioMode, setIsSwitchingRadioMode] = useState(false);
  const [isDrawerOpen, setIsDrawerOpen] = useState(false);
  const [isSettingsOpen, setIsSettingsOpen] = useState(false);
  const [activeToast, setActiveToast] = useState<string | null>(null);
  const [searchTriggerTick, setSearchTriggerTick] = useState(0);

  const queueRef = useRef(new QueueEngine());
  const [queueSnapshot, setQueueSnapshot] = useState<QueueStateSnapshot>(queueRef.current.snapshot());
  const [playerStatus, setPlayerStatus] = useState<PlayerStatusSnapshot>({
    isPlaying: false,
    isBuffering: false,
    currentTime: 0,
    duration: 0,
    isCrossfading: false,
  });

  const accountRef = useRef(account);
  accountRef.current = account;
  const cachedIdsRef = useRef<Set<string>>(new Set());
  cachedIdsRef.current = new Set(cachedTracks.map((c) => c.id));
  const settingsRef = useRef(settings);
  settingsRef.current = settings;
  const lastNonZeroVolumeRef = useRef(0.9);
  if (settings.volume > 0.02) {
    lastNonZeroVolumeRef.current = settings.volume;
  }
  const capabilitiesRef = useRef(capabilities);
  capabilitiesRef.current = capabilities;
  const playerStatusRef = useRef(playerStatus);
  playerStatusRef.current = playerStatus;
  const routeRef = useRef(route);
  routeRef.current = route;
  const homeFeedRef = useRef(homeFeed);
  homeFeedRef.current = homeFeed;
  const deletedTrackIdsRef = useRef(deletedTrackIds);
  deletedTrackIdsRef.current = deletedTrackIds;
  const starredTracksRef = useRef(starredTracks);
  starredTracksRef.current = starredTracks;
  const starredOverridesRef = useRef(starredOverrides);
  starredOverridesRef.current = starredOverrides;
  const savedNavidromeMapRef = useRef(savedNavidromeMap);
  savedNavidromeMapRef.current = savedNavidromeMap;
  const togglePlayPauseRef = useRef<() => void>(() => {});
  const nextTrackRef = useRef<() => void>(() => {});
  const prevTrackRef = useRef<() => void>(() => {});
  const refreshSessionPromiseRef = useRef<Promise<UserAccount | null> | null>(null);

  const mixCacheRef = useRef<Record<string, Track[]>>({});
  const mixDetailCacheRef = useRef<Record<string, MixDetail>>({});
  const albumCacheRef = useRef<Record<string, Track[]>>({});
  const playlistCacheRef = useRef<Record<string, Track[]>>({});
  const radioModeCacheRef = useRef<Record<string, Partial<Record<RadioMode, Track[]>>>>({});
  const toastTimerRef = useRef<number | null>(null);
  const telemetryRefreshTimerRef = useRef<number | null>(null);
  const lastSearchHomeFetchRef = useRef<number>(0);

  useEffect(() => {
    return () => {
      if (toastTimerRef.current !== null) {
        window.clearTimeout(toastTimerRef.current);
      }
      if (telemetryRefreshTimerRef.current !== null) {
        window.clearTimeout(telemetryRefreshTimerRef.current);
      }
    };
  }, []);

  const showToast = useCallback((message: string) => {
    setActiveToast(message);
    if (toastTimerRef.current !== null) {
      window.clearTimeout(toastTimerRef.current);
    }
    toastTimerRef.current = window.setTimeout(() => {
      setActiveToast((cur) => (cur === message ? null : cur));
    }, 3000);
  }, []);

  const syncQueueState = useCallback(() => {
    const snap = queueRef.current.snapshot();
    setQueueSnapshot(snap);
    try {
      localStorage.setItem(
        STORAGE_KEYS.session,
        JSON.stringify({ ...snap, currentTime: playerStatusRef.current.currentTime })
      );
    } catch {
      // Ignore storage quota issues
    }
  }, []);

  const refreshBearerSession = useCallback(async (): Promise<UserAccount | null> => {
    const current = accountRef.current;
    if (!current || current.isDemo || !current.password) return null;
    if (refreshSessionPromiseRef.current) {
      return refreshSessionPromiseRef.current;
    }
    const task = (async () => {
      try {
        const loginRes = await cadenceApi.login(
          current.serverUrl,
          current.username,
          current.password
        );
        const updated: UserAccount = {
          ...current,
          username: loginRes.username,
          bearerToken: loginRes.token,
        };
        accountRef.current = updated;
        setAccount(updated);
        setCapabilities(loginRes.capabilities);
        localStorage.setItem(STORAGE_KEYS.account, JSON.stringify(updated));
        return updated;
      } catch {
        return null;
      } finally {
        refreshSessionPromiseRef.current = null;
      }
    })();
    refreshSessionPromiseRef.current = task;
    return task;
  }, []);

  const withAuthRetry = useCallback(
    async <T,>(acct: UserAccount, fn: (activeAcct: UserAccount) => Promise<T>): Promise<T> => {
      try {
        return await fn(acct);
      } catch (err) {
        if (err instanceof cadenceApi.CadenceHttpError && err.status === 401 && acct.bearerToken) {
          const refreshed = await refreshBearerSession();
          if (refreshed) {
            return await fn(refreshed);
          }
        }
        throw err;
      }
    },
    [refreshBearerSession]
  );

  const appendMoreRadioRef = useRef<() => Promise<void>>(async () => {});
  const handlePlaybackEventRef = useRef<
    (track: Track, eventType: PlaybackEventKind, listenedSec: number, durationSec: number) => void
  >(() => {});

  const audioEngineRef = useRef<CrossfadeAudioEngine | null>(null);
  if (!audioEngineRef.current) {
    audioEngineRef.current = new CrossfadeAudioEngine({
      resolveUrl: (track) => {
        if (cachedIdsRef.current.has(track.id)) {
          return offlineApi.offlineStreamUrl(track.id);
        }
        return cadenceApi.resolveStreamUrl(accountRef.current, track);
      },
      resolveArtworkUrl: (raw) => cadenceApi.resolveArtworkUrl(accountRef.current, raw),
      peekNextTrack: () => queueRef.current.peekNextTrack(),
      onAdvanceFromAuto: () => {
        const next = queueRef.current.advance();
        syncQueueState();
        return next;
      },
      onStatusChange: (status) => setPlayerStatus(status),
      onScrobble: (track, submission) => {
        const acct = accountRef.current;
        if (!acct || acct.isDemo) return;
        const navId = track.navidrome_id ?? savedNavidromeMapRef.current[track.id] ?? (track.in_library ? track.id : null);
        if (!navId) return;
        void subsonicApi.scrobbleTrack(acct, navId, submission);
      },
      onPlaybackEvent: (track, eventType, listenedSec, durationSec) => {
        handlePlaybackEventRef.current(track, eventType, listenedSec, durationSec);
      },
      onRequestMoreRadio: () => {
        if (queueRef.current.shouldFetchMoreRadio()) {
          void appendMoreRadioRef.current();
        }
      },
      onEndedNoNext: () => {
        setPlayerStatus((prev) => ({ ...prev, isPlaying: false }));
      },
      onPlaybackError: (msg) => showToast(msg),
      onControlNext: () => nextTrackRef.current(),
      onControlPrev: () => prevTrackRef.current(),
      onControlToggle: () => togglePlayPauseRef.current(),
      onControlPlay: () => {
        if (queueRef.current.currentTrack) {
          void audioEngineRef.current?.resume();
        } else {
          togglePlayPauseRef.current();
        }
      },
      onControlPause: () => audioEngineRef.current?.pause(),
    });
  }

  useEffect(() => {
    audioEngineRef.current?.setCrossfadeDuration(settings.crossfadeDuration);
    audioEngineRef.current?.setVolume(settings.volume);
    void offlineApi.setCloseToTrayPreference(settings.closeToTray);
    localStorage.setItem(STORAGE_KEYS.settings, JSON.stringify(settings));
  }, [settings]);

  const refreshOfflineCache = useCallback(async () => {
    const [list, stats] = await Promise.all([
      offlineApi.listOfflineTracks(),
      offlineApi.getOfflineCacheStats(),
    ]);
    setCachedTracks(list);
    setCacheStats(stats);
  }, []);

  const cacheRadioBatch = useCallback((batch: RadioBatch) => {
    if (!batch.mode_tracks) return;
    radioModeCacheRef.current[batch.session_id] = {
      ...(radioModeCacheRef.current[batch.session_id] ?? {}),
      ...batch.mode_tracks,
      [batch.mode]: batch.tracks,
    };
  }, []);

  appendMoreRadioRef.current = async () => {
    const acct = accountRef.current;
    if (!acct || acct.isDemo) return;
    if (!capabilitiesRef.current.discovery_enabled || !acct.bearerToken) {
      try {
        const more = await subsonicApi.fetchRandomSongs(acct, 12);
        const filtered = more.filter((t) => !deletedTrackIdsRef.current.has(t.id));
        if (filtered.length) {
          queueRef.current.appendRadioTracks(filtered);
          syncQueueState();
        }
      } catch {
        // Ignore transient background fetch issues
      }
      return;
    }
    const sessionId = queueRef.current.radioSessionId;
    const mode = queueRef.current.radioMode;
    try {
      if (sessionId) {
        const batch = await withAuthRetry(acct, (active) =>
          cadenceApi.nextRadio(active, sessionId, mode, false, 15)
        );
        cacheRadioBatch(batch);
        queueRef.current.appendRadioTracks(batch.tracks);
        syncQueueState();
        const latestAcct = accountRef.current ?? acct;
        void cadenceApi.prefetchStreams(
          latestAcct,
          batch.tracks.filter((t) => !t.in_library).map((t) => t.id)
        );
        return;
      }
      const seed = queueRef.current.currentTrack;
      if (seed) {
        const batch = await withAuthRetry(acct, (active) =>
          cadenceApi.startRadio(active, { seedTrack: seed, mode })
        );
        cacheRadioBatch(batch);
        queueRef.current.attachRadio(batch.session_id, batch.mode, batch.tracks);
        syncQueueState();
      }
    } catch {
      // Ignore transient background fetch issues
    }
  };

  const loadHome = useCallback(
    async (acct: UserAccount, caps: ServerCapabilities, mood: string, refresh = false) => {
      if (acct.isDemo) {
        setHomeFeed(DEMO_HOME_FEED);
        setHomeFeedsByMood({ All: DEMO_HOME_FEED });
        return;
      }
      setIsLoadingHome(true);
      try {
        if (caps.discovery_enabled && acct.bearerToken) {
          const feed = await withAuthRetry(acct, (active) =>
            cadenceApi.fetchHome(active, mood, refresh)
          );
          setHomeFeed(feed);
          setHomeFeedsByMood((prev) => ({ ...prev, [mood]: feed }));
        } else {
          const [recent, newest, randomSongs] = await Promise.all([
            subsonicApi.fetchAlbums(acct, "recent", 16),
            subsonicApi.fetchAlbums(acct, "newest", 16),
            subsonicApi.fetchRandomSongs(acct, 12).catch(() => []),
          ]);
          const artList = (albumsList: AlbumCard[]) =>
            albumsList
              .map((a) => a.artwork_url)
              .filter((u): u is string => Boolean(u))
              .slice(0, 4);
          const directMixes: MixCard[] = [
            {
              id: "library-shuffle",
              title: "Library Shuffle",
              subtitle: "Random gems across your Navidrome collection",
              accent_hex: "#7C5CFF",
              track_count: Math.max(20, randomSongs.length),
              artwork_urls: artList(recent),
              badge: "LIBRARY RADIO",
            },
            {
              id: "library-replay",
              title: "Liked & Replay Mix",
              subtitle: "Your starred favorites and heavy rotation",
              accent_hex: "#FF3B5C",
              track_count: 25,
              artwork_urls: artList([...recent].reverse()),
              badge: "YOUR LIBRARY",
            },
            {
              id: "library-recent",
              title: "Freshly Added",
              subtitle: "Tracks from your newest Navidrome albums",
              accent_hex: "#F59E0B",
              track_count: 20,
              artwork_urls: artList(newest),
              badge: "RECENTLY ADDED",
            },
          ];
          const fallbackFeed: HomeFeed = {
            mood: "All",
            moods: ["All"],
            speed_dial: recent.slice(0, 8).map((a) => ({
              id: a.id,
              kind: "album",
              title: a.title,
              subtitle: a.artist,
              artwork_url: a.artwork_url,
              target_id: a.id,
              tracks: [],
            })),
            quick_picks: randomSongs.slice(0, 10),
            made_for_you: directMixes,
            listen_again: recent,
            recommended_artists: [],
            new_in_library: newest,
          };
          setHomeFeed(fallbackFeed);
          setHomeFeedsByMood({ All: fallbackFeed });
        }
      } catch (err) {
        showToast(err instanceof Error ? err.message : "Unable to load home feed");
      } finally {
        setIsLoadingHome(false);
      }
    },
    [showToast, withAuthRetry]
  );

  const loadLibrary = useCallback(async (acct: UserAccount) => {
    if (acct.isDemo) {
      setPlaylists(DEMO_PLAYLISTS);
      setAlbums(DEMO_ALBUMS);
      setArtists(DEMO_ARTISTS);
      setStarredTracks(DEMO_LIBRARY_TRACKS.filter((t) => t.is_starred));
      return;
    }
    setIsLoadingLibrary(true);
    try {
      const [pls, albs, arts, stars] = await Promise.all([
        subsonicApi.fetchPlaylists(acct),
        subsonicApi.fetchAlbums(acct, "alphabeticalByName", 60),
        subsonicApi.fetchArtists(acct),
        subsonicApi.fetchStarredTracks(acct),
      ]);
      setPlaylists(pls);
      setAlbums(albs);
      setArtists(arts);
      setStarredTracks(stars);
    } catch {
      // Preserve existing cached library views on offline hiccup
    } finally {
      setIsLoadingLibrary(false);
    }
  }, []);

  const loadSearchHome = useCallback(
    async (force = false) => {
      const acct = accountRef.current;
      if (!acct) return;
      if (acct.isDemo) {
        setSearchHome(DEMO_SEARCH_HOME);
        return;
      }
      if (!capabilitiesRef.current.discovery_enabled || !acct.bearerToken) {
        return;
      }
      if (!force && lastSearchHomeFetchRef.current > 0 && Date.now() - lastSearchHomeFetchRef.current < 60_000) {
        return;
      }
      try {
        const res = await withAuthRetry(acct, (active) => cadenceApi.fetchSearchHome(active));
        setSearchHome(res);
        lastSearchHomeFetchRef.current = Date.now();
      } catch {
        // Preserve existing search hub on transient error
      }
    },
    [withAuthRetry]
  );

  const recordSearch = useCallback(
    async (options: {
      query: string;
      kind?: string;
      artworkUrl?: string | null;
      subtitle?: string | null;
    }) => {
      const acct = accountRef.current;
      if (!acct || acct.isDemo || !capabilitiesRef.current.discovery_enabled || !acct.bearerToken) {
        return;
      }
      await cadenceApi.recordSearchHistory(acct, options);
      await loadSearchHome(true);
    },
    [loadSearchHome]
  );

  const clearSearchHistory = useCallback(
    async (query?: string) => {
      const acct = accountRef.current;
      if (!acct) return;
      if (acct.isDemo || !capabilitiesRef.current.discovery_enabled || !acct.bearerToken) {
        setSearchHome((prev) =>
          prev
            ? {
                ...prev,
                recent_searches: query
                  ? prev.recent_searches.filter((r) => r.query !== query)
                  : [],
              }
            : prev
        );
        return;
      }
      await cadenceApi.clearSearchHistory(acct, query);
      await loadSearchHome(true);
    },
    [loadSearchHome]
  );

  handlePlaybackEventRef.current = (track, eventType, listenedSec, durationSec) => {
    setHomeFeed((prev) => {
      if (!prev) return prev;
      const itemId = `track:${track.id}`;
      const filtered = prev.speed_dial.filter(
        (item) => item.id !== itemId && item.target_id !== track.id
      );
      const nextDial =
        eventType === "skip"
          ? filtered
          : [
              {
                id: itemId,
                kind: "track" as const,
                title: track.title,
                subtitle: track.artist,
                artwork_url: track.artwork_url,
                target_id: track.id,
                tracks: [track],
                badge: "RECENT",
                reason: "Just played",
              },
              ...filtered,
            ].slice(0, 16);
      const updated = { ...prev, speed_dial: nextDial };
      setHomeFeedsByMood((feeds) => ({ ...feeds, [prev.mood]: updated }));
      return updated;
    });

    const acct = accountRef.current;
    if (!acct || acct.isDemo || !capabilitiesRef.current.discovery_enabled || !acct.bearerToken) {
      return;
    }
    void cadenceApi.recordPlaybackEvent(acct, {
      track,
      eventType,
      listenedSec,
      durationSec,
      mood: selectedMood,
    });
    if (telemetryRefreshTimerRef.current !== null) {
      window.clearTimeout(telemetryRefreshTimerRef.current);
    }
    telemetryRefreshTimerRef.current = window.setTimeout(() => {
      const latestAcct = accountRef.current;
      if (!latestAcct || latestAcct.isDemo) return;
      void loadHome(latestAcct, capabilitiesRef.current, selectedMood, true);
      void loadSearchHome(true);
    }, 1500);
  };

  const refreshAll = useCallback(
    async (force = false) => {
      const acct = accountRef.current;
      if (!acct) return;
      if (acct.isDemo) {
        setHomeFeed(DEMO_HOME_FEED);
        setSearchHome(DEMO_SEARCH_HOME);
        await loadLibrary(acct);
        return;
      }
      let nextCaps = capabilitiesRef.current;
      if (acct.bearerToken) {
        const probed = await cadenceApi.probeCapabilities(acct.serverUrl);
        if (probed) {
          nextCaps = probed;
          setCapabilities(probed);
        }
      }
      await Promise.all([
        loadHome(acct, nextCaps, selectedMood, force),
        loadLibrary(acct),
        loadSearchHome(force),
      ]);
    },
    [loadHome, loadLibrary, loadSearchHome, selectedMood]
  );

  useEffect(() => {
    try {
      const snap: StoredContentSnapshot = {
        capabilities,
        homeFeedsByMood,
        playlists,
        albums,
        artists,
        starredTracks,
        savedAt: Date.now(),
      };
      if (Object.keys(homeFeedsByMood).length || playlists.length) {
        localStorage.setItem(STORAGE_KEYS.content, JSON.stringify(snap));
      }
    } catch {
      // Ignore quota errors
    }
  }, [capabilities, homeFeedsByMood, playlists, albums, artists, starredTracks]);

  // Initial mount: restore offline cache, persisted playback metadata, and silent background sync
  useEffect(() => {
    void refreshOfflineCache();
    const savedPlayback = readJsonStorage<(QueueStateSnapshot & { currentTime?: number }) | null>(
      STORAGE_KEYS.session,
      null
    );
    if (savedPlayback && savedPlayback.tracks?.length) {
      queueRef.current.load(savedPlayback);
      setQueueSnapshot(queueRef.current.snapshot());
      const restoredTrack = queueRef.current.currentTrack;
      if (restoredTrack) {
        const rawTime = savedPlayback.currentTime;
        const dur = restoredTrack.duration_sec;
        const restoredTime =
          typeof rawTime === "number" &&
          Number.isFinite(rawTime) &&
          rawTime > 0 &&
          (dur <= 0 || rawTime < dur - 3)
            ? rawTime
            : 0;
        audioEngineRef.current?.restoreMetadataOnly(
          restoredTrack,
          restoredTime,
          restoredTrack.duration_sec
        );
      }
    }
    if (accountRef.current) {
      void refreshAll(false);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // Tauri tray events (registered once for the lifetime of the provider)
  useEffect(() => {
    if (!offlineApi.isTauriRuntime()) return;
    let cancelled = false;
    let unlisten: (() => void) | null = null;
    void listen<string>("cadence://media-control", (event) => {
      if (event.payload === "play_pause") togglePlayPauseRef.current();
      else if (event.payload === "next") nextTrackRef.current();
      else if (event.payload === "previous") prevTrackRef.current();
    }).then((fn) => {
      if (cancelled) fn();
      else unlisten = fn;
    });
    return () => {
      cancelled = true;
      if (unlisten) unlisten();
    };
  }, []);

  // Desktop keyboard shortcuts
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null;
      const isInput =
        target?.tagName === "INPUT" ||
        target?.tagName === "TEXTAREA" ||
        target?.tagName === "SELECT" ||
        target?.isContentEditable;

      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "k") {
        e.preventDefault();
        setRoute({ view: "search" });
        setSearchTriggerTick((n) => n + 1);
        return;
      }
      if (e.key === "Escape" && isDrawerOpen) {
        setIsDrawerOpen(false);
        return;
      }
      if (!isInput && e.code === "Space" && !isSettingsOpen && !trackPendingDeletion) {
        e.preventDefault();
        togglePlayPauseRef.current();
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => {
      window.removeEventListener("keydown", onKeyDown);
    };
  }, [isDrawerOpen, isSettingsOpen, trackPendingDeletion]);

  const playTracks = useCallback(
    (
      tracks: Track[],
      startAt = 0,
      options?: { radioSessionId?: string | null; radioMode?: RadioMode; contextTitle?: string | null }
    ) => {
      const filtered = tracks.filter((t) => !deletedTrackIds.has(t.id));
      if (!filtered.length) return;
      queueRef.current.load({
        tracks: filtered,
        startAt,
        radioSessionId: options?.radioSessionId ?? null,
        radioMode: options?.radioMode ?? settingsRef.current.preferredRadioMode,
        contextTitle: options?.contextTitle ?? null,
      });
      syncQueueState();
      const first = queueRef.current.currentTrack;
      if (first) {
        void audioEngineRef.current?.playTrack(first);
      }
    },
    [deletedTrackIds, syncQueueState]
  );

  const signIn = useCallback(
    async (serverUrl: string, username: string, password: string) => {
      setIsCheckingAuth(true);
      setAuthError(null);
      const normalized = cadenceApi.normalizeBaseUrl(serverUrl);
      try {
        const caps = await cadenceApi.probeCapabilities(normalized);
        if (caps) {
          const loginRes = await cadenceApi.login(normalized, username, password);
          const acct: UserAccount = {
            serverUrl: normalized,
            username: loginRes.username,
            password,
            bearerToken: loginRes.token,
            isDemo: false,
          };
          accountRef.current = acct;
          capabilitiesRef.current = loginRes.capabilities;
          setCapabilities(loginRes.capabilities);
          setAccount(acct);
          setRoute({ view: "home" });
          setSelectedMood("All");
          setDeletedTrackIds(new Set());
          setStarredOverrides({});
          setSavedNavidromeMap({});
          localStorage.setItem(STORAGE_KEYS.account, JSON.stringify(acct));
          await Promise.all([
            loadHome(acct, loginRes.capabilities, "All", true),
            loadLibrary(acct),
            loadSearchHome(true),
          ]);
          return;
        }

        const subAcct: UserAccount = {
          serverUrl: normalized,
          username,
          password,
          bearerToken: null,
          isDemo: false,
        };
        await subsonicApi.pingSubsonic(subAcct);
        setCapabilities(STANDALONE_CAPABILITIES);
        setAccount(subAcct);
        setRoute({ view: "home" });
        setSelectedMood("All");
        setDeletedTrackIds(new Set());
        setStarredOverrides({});
        setSavedNavidromeMap({});
        localStorage.setItem(STORAGE_KEYS.account, JSON.stringify(subAcct));
        await Promise.all([loadHome(subAcct, STANDALONE_CAPABILITIES, "All", true), loadLibrary(subAcct)]);
      } catch (err) {
        setAuthError(err instanceof Error ? err.message : "Unable to connect to server");
      } finally {
        setIsCheckingAuth(false);
      }
    },
    [loadHome, loadLibrary]
  );

  const loadDemoSession = useCallback(() => {
    const demoAcct: UserAccount = {
      serverUrl: "demo",
      username: "Demo Listener",
      password: "",
      bearerToken: null,
      isDemo: true,
    };
    const demoCaps: ServerCapabilities = {
      service: "cadence",
      version: pkg.version,
      discovery_enabled: true,
      full_discovery_streaming: true,
      save_to_library_enabled: true,
      lyrics_enabled: true,
      subsonic_proxy_enabled: true,
      mode: "demo",
      library_delete_enabled: true,
    };
    setAuthError(null);
    setRoute({ view: "home" });
    setSelectedMood("All");
    setStarredOverrides({});
    setSavedNavidromeMap({});
    setDeletedTrackIds(new Set());
    setAccount(demoAcct);
    setCapabilities(demoCaps);
    setHomeFeed(DEMO_HOME_FEED);
    setSearchHome(DEMO_SEARCH_HOME);
    setHomeFeedsByMood({ All: DEMO_HOME_FEED });
    setPlaylists(DEMO_PLAYLISTS);
    setAlbums(DEMO_ALBUMS);
    setArtists(DEMO_ARTISTS);
    setStarredTracks(DEMO_LIBRARY_TRACKS.filter((t) => t.is_starred));
    queueRef.current.load({
      tracks: [...DEMO_LIBRARY_TRACKS, ...DEMO_DISCOVERY_TRACKS],
      startAt: 0,
      radioSessionId: "demo-radio",
      radioMode: "balanced",
      contextTitle: "My Supermix",
    });
    setQueueSnapshot(queueRef.current.snapshot());
    audioEngineRef.current?.restoreMetadataOnly(
      DEMO_LIBRARY_TRACKS[0],
      0,
      DEMO_LIBRARY_TRACKS[0].duration_sec
    );
  }, []);

  const signOut = useCallback(() => {
    audioEngineRef.current?.reset();
    localStorage.removeItem(STORAGE_KEYS.account);
    localStorage.removeItem(STORAGE_KEYS.content);
    localStorage.removeItem(STORAGE_KEYS.session);
    mixCacheRef.current = {};
    albumCacheRef.current = {};
    playlistCacheRef.current = {};
    radioModeCacheRef.current = {};
    queueRef.current.load({ tracks: [] });
    setQueueSnapshot(queueRef.current.snapshot());
    setAccount(null);
    setCapabilities(STANDALONE_CAPABILITIES);
    setRoute({ view: "home" });
    setSelectedMood("All");
    setIsDrawerOpen(false);
    setIsSettingsOpen(false);
    setAuthError(null);
    setHomeFeed(null);
    setSearchHome(null);
    setHomeFeedsByMood({});
    setPlaylists([]);
    setAlbums([]);
    setArtists([]);
    setStarredTracks([]);
    setStarredOverrides({});
    setSavedNavidromeMap({});
    setDeletedTrackIds(new Set());
    setTrackPendingDeletion(null);
  }, []);

  const selectMood = useCallback(
    (mood: string) => {
      setSelectedMood(mood);
      if (homeFeedsByMood[mood]) {
        setHomeFeed(homeFeedsByMood[mood]);
      } else if (accountRef.current) {
        void loadHome(accountRef.current, capabilitiesRef.current, mood, false);
      }
    },
    [homeFeedsByMood, loadHome]
  );

  const playTrackAndStartRadio = useCallback(
    async (track: Track, mode?: RadioMode, contextTitle?: string) => {
      const targetMode = mode ?? settingsRef.current.preferredRadioMode;
      const acct = accountRef.current;
      if (!acct) return;
      if (acct.isDemo) {
        playTracks([track, ...DEMO_DISCOVERY_TRACKS], 0, {
          radioSessionId: "demo-radio",
          radioMode: targetMode,
          contextTitle: contextTitle ?? `${track.title} Mix`,
        });
        return;
      }

      if (!capabilitiesRef.current.discovery_enabled || !acct.bearerToken) {
        playTracks([track], 0, {
          radioSessionId: "subsonic-radio",
          radioMode: targetMode,
          contextTitle: contextTitle ?? `${track.title} Mix`,
        });
        try {
          const seedId = track.navidrome_id ?? track.id;
          let similar = await subsonicApi.fetchSimilarSongs(acct, seedId, 18);
          if (similar.length < 8) {
            const extra = await subsonicApi.fetchRandomSongs(acct, 18, track.genre ?? undefined);
            const seen = new Set([track.id, ...similar.map((t) => t.id)]);
            similar = [...similar, ...extra.filter((t) => !seen.has(t.id))];
          }
          const upcoming = similar.filter(
            (t) => t.id !== track.id && !deletedTrackIdsRef.current.has(t.id)
          );
          if (upcoming.length) {
            queueRef.current.attachRadio("subsonic-radio", targetMode, upcoming);
            syncQueueState();
          }
        } catch {
          // Keep playing the seed track cleanly
        }
        return;
      }

      playTracks([track], 0, {
        radioMode: targetMode,
        contextTitle: contextTitle ?? `${track.title} Mix`,
      });
      try {
        const batch = await withAuthRetry(acct, (active) =>
          cadenceApi.startRadio(active, {
            seedTrack: track,
            mood: selectedMood,
            mode: targetMode,
            count: 22,
          })
        );
        cacheRadioBatch(batch);
        const upcoming = batch.tracks.filter((t) => t.id !== track.id);
        queueRef.current.attachRadio(batch.session_id, batch.mode, upcoming);
        syncQueueState();
        const latestAcct = accountRef.current ?? acct;
        void cadenceApi.prefetchStreams(
          latestAcct,
          upcoming.filter((t) => !t.in_library).map((t) => t.id)
        );
      } catch {
        // Keep playing the seed track cleanly
      }
    },
    [cacheRadioBatch, playTracks, selectedMood, syncQueueState, withAuthRetry]
  );

  const playArtistRadio = useCallback(
    async (artistName: string, mode?: RadioMode) => {
      const targetMode = mode ?? settingsRef.current.preferredRadioMode;
      const acct = accountRef.current;
      if (!acct) return;
      if (acct.isDemo) {
        playTracks([...DEMO_DISCOVERY_TRACKS, ...DEMO_LIBRARY_TRACKS], 0, {
          radioSessionId: "demo-artist-radio",
          radioMode: targetMode,
          contextTitle: `${artistName} Mix`,
        });
        return;
      }
      if (!capabilitiesRef.current.discovery_enabled || !acct.bearerToken) {
        try {
          const searchRes = await subsonicApi.searchSubsonic(acct, artistName);
          const artistTracks = searchRes.library_tracks.filter(
            (t) => !deletedTrackIdsRef.current.has(t.id)
          );
          const tracks = artistTracks.length
            ? artistTracks
            : await subsonicApi.fetchRandomSongs(acct, 20);
          if (!tracks.length) {
            showToast(`No library tracks found for ${artistName}`);
            return;
          }
          playTracks(tracks, 0, {
            radioSessionId: "subsonic-artist-radio",
            radioMode: targetMode,
            contextTitle: `${artistName} Mix`,
          });
        } catch (err) {
          showToast(err instanceof Error ? err.message : "Failed starting artist mix");
        }
        return;
      }
      try {
        const batch = await withAuthRetry(acct, (active) =>
          cadenceApi.startRadio(active, {
            seedArtist: artistName,
            mood: selectedMood,
            mode: targetMode,
            count: 22,
          })
        );
        cacheRadioBatch(batch);
        playTracks(batch.tracks, 0, {
          radioSessionId: batch.session_id,
          radioMode: batch.mode,
          contextTitle: batch.seed_label || `${artistName} Mix`,
        });
        const latestAcct = accountRef.current ?? acct;
        void cadenceApi.prefetchStreams(
          latestAcct,
          batch.tracks.filter((t) => !t.in_library).map((t) => t.id)
        );
      } catch (err) {
        showToast(err instanceof Error ? err.message : "Failed starting artist mix");
      }
    },
    [cacheRadioBatch, playTracks, selectedMood, showToast, withAuthRetry]
  );

  const playMoodMix = useCallback(
    async (mood: string) => {
      const acct = accountRef.current;
      if (!acct) return;
      const targetMode = settingsRef.current.preferredRadioMode;
      if (acct.isDemo) {
        playTracks([...DEMO_LIBRARY_TRACKS, ...DEMO_DISCOVERY_TRACKS], 0, {
          radioSessionId: "demo-radio",
          radioMode: targetMode,
          contextTitle: mood === "All" ? "Personal Radio" : `${mood} Radio`,
        });
        return;
      }
      if (!capabilitiesRef.current.discovery_enabled || !acct.bearerToken) {
        try {
          const randomSongs = await subsonicApi.fetchRandomSongs(acct, 24);
          const pool = randomSongs.length ? randomSongs : starredTracksRef.current;
          const filtered = pool.filter((t) => !deletedTrackIdsRef.current.has(t.id));
          if (!filtered.length) {
            showToast("No playable tracks found in your Navidrome library yet");
            return;
          }
          playTracks(filtered, 0, {
            radioSessionId: "subsonic-radio",
            radioMode: targetMode,
            contextTitle: "Library Radio",
          });
        } catch (err) {
          showToast(err instanceof Error ? err.message : "Unable to start library radio");
        }
        return;
      }
      try {
        const batch = await withAuthRetry(acct, (active) =>
          cadenceApi.startRadio(active, {
            mood,
            mode: targetMode,
            count: 24,
          })
        );
        cacheRadioBatch(batch);
        playTracks(batch.tracks, 0, {
          radioSessionId: batch.session_id,
          radioMode: batch.mode,
          contextTitle: batch.seed_label,
        });
      } catch (err) {
        showToast(err instanceof Error ? err.message : "Unable to start radio");
      }
    },
    [cacheRadioBatch, playTracks, showToast, withAuthRetry]
  );

  const playSpeedDial = useCallback(
    async (item: HomeFeed["speed_dial"][number]) => {
      const acct = accountRef.current;
      if (item.tracks.length > 0 && item.kind !== "track") {
        playTracks(item.tracks, 0, { contextTitle: item.title });
        return;
      }
      if (item.tracks.length > 0 && item.kind === "track") {
        await playTrackAndStartRadio(item.tracks[0], settingsRef.current.preferredRadioMode, `${item.title} Mix`);
        return;
      }
      if (acct && !acct.isDemo) {
        if (item.kind === "album") {
          const tracks = await subsonicApi.fetchAlbumTracks(acct, item.target_id);
          if (tracks.length) {
            playTracks(tracks, 0, { contextTitle: item.title });
            return;
          }
        }
        if (item.kind === "playlist") {
          const tracks = await subsonicApi.fetchPlaylistTracks(acct, item.target_id);
          if (tracks.length) {
            playTracks(tracks, 0, { contextTitle: item.title });
            return;
          }
        }
      }
      await playMoodMix(selectedMood);
    },
    [playMoodMix, playTrackAndStartRadio, playTracks, selectedMood]
  );

  const switchRadioMode = useCallback(
    async (mode: RadioMode) => {
      const sessionId = queueRef.current.radioSessionId;
      const acct = accountRef.current;
      queueRef.current.radioMode = mode;

      // Instant 0 ms optimistic swap when cached mode_tracks exist
      const cached = sessionId ? radioModeCacheRef.current[sessionId]?.[mode] : undefined;
      if (cached && cached.length) {
        queueRef.current.replaceUpcoming(cached, mode);
        syncQueueState();
        return;
      }

      if (!acct || acct.isDemo) {
        const pool =
          mode === "discover"
            ? DEMO_DISCOVERY_TRACKS
            : mode === "familiar"
              ? DEMO_LIBRARY_TRACKS
              : [...DEMO_DISCOVERY_TRACKS, ...DEMO_LIBRARY_TRACKS];
        queueRef.current.replaceUpcoming(pool, mode);
        syncQueueState();
        return;
      }

      if (!capabilitiesRef.current.discovery_enabled || !acct.bearerToken) {
        setIsSwitchingRadioMode(true);
        try {
          const randoms = await subsonicApi.fetchRandomSongs(acct, 18);
          const pool =
            mode === "familiar" && starredTracksRef.current.length > 0
              ? [...starredTracksRef.current, ...randoms]
              : randoms;
          queueRef.current.replaceUpcoming(
            pool.filter((t) => !deletedTrackIdsRef.current.has(t.id)),
            mode
          );
          syncQueueState();
        } catch (err) {
          showToast(err instanceof Error ? err.message : "Failed refreshing library queue");
        } finally {
          setIsSwitchingRadioMode(false);
        }
        return;
      }

      setIsSwitchingRadioMode(true);
      try {
        if (sessionId) {
          const batch = await withAuthRetry(acct, (active) =>
            cadenceApi.nextRadio(active, sessionId, mode, true, 18)
          );
          cacheRadioBatch(batch);
          if (queueRef.current.radioMode === mode) {
            queueRef.current.replaceUpcoming(batch.tracks, mode);
            syncQueueState();
          }
          return;
        }
        const cur = queueRef.current.currentTrack;
        if (cur) {
          await playTrackAndStartRadio(cur, mode, queueRef.current.contextTitle ?? undefined);
        }
      } catch (err) {
        showToast(err instanceof Error ? err.message : "Failed switching radio mode");
      } finally {
        setIsSwitchingRadioMode(false);
      }
    },
    [cacheRadioBatch, playTrackAndStartRadio, showToast, syncQueueState, withAuthRetry]
  );

  const isTrackStarred = useCallback(
    (track: Track) => {
      const override = starredOverrides[track.id];
      return override !== undefined ? override : track.is_starred;
    },
    [starredOverrides]
  );

  const isTrackInLibrary = useCallback(
    (track: Track) => track.in_library || Boolean(savedNavidromeMap[track.id]),
    [savedNavidromeMap]
  );

  const saveToLibrary = useCallback(
    async (track: Track, star = false) => {
      const acct = accountRef.current;
      if (!acct || savingTrackIds.has(track.id)) return;
      if (!acct.isDemo && (!capabilitiesRef.current.save_to_library_enabled || !acct.bearerToken)) {
        showToast("Saving discovery tracks requires Cadence Companion in command mode");
        return;
      }
      setSavingTrackIds((prev) => new Set(prev).add(track.id));
      try {
        if (acct.isDemo) {
          const demoId = `demo-saved-${track.id}`;
          queueRef.current.markTrackSaved(track.id, demoId);
          setSavedNavidromeMap((prev) => ({ ...prev, [track.id]: demoId }));
          if (star) {
            queueRef.current.setStarred(track.id, true);
            setStarredOverrides((prev) => ({ ...prev, [track.id]: true }));
          }
          syncQueueState();
          showToast(`Saved ${track.title} to Navidrome`);
          return;
        }
        const res = await withAuthRetry(acct, (active) =>
          cadenceApi.saveTrack(active, track.id, star)
        );
        if (res.navidrome_id) {
          const navId = res.navidrome_id;
          queueRef.current.markTrackSaved(track.id, navId);
          setSavedNavidromeMap((prev) => ({ ...prev, [track.id]: navId }));
          if (star) {
            queueRef.current.setStarred(track.id, true);
            setStarredOverrides((prev) => ({ ...prev, [track.id]: true }));
          }
          syncQueueState();
        }
        showToast(`Saved ${track.title} to Navidrome`);
        setHomeFeed((prev) =>
          prev
            ? {
                ...prev,
                worth_saving: (prev.worth_saving ?? []).filter((t) => t.id !== track.id),
              }
            : prev
        );
        void loadLibrary(accountRef.current ?? acct);
        if (telemetryRefreshTimerRef.current !== null) {
          window.clearTimeout(telemetryRefreshTimerRef.current);
        }
        telemetryRefreshTimerRef.current = window.setTimeout(() => {
          const latestAcct = accountRef.current;
          if (latestAcct && !latestAcct.isDemo) {
            void loadHome(latestAcct, capabilitiesRef.current, selectedMood, true);
          }
        }, 1200);
      } catch (err) {
        showToast(err instanceof Error ? err.message : "Failed to save track");
      } finally {
        setSavingTrackIds((prev) => {
          const next = new Set(prev);
          next.delete(track.id);
          return next;
        });
      }
    },
    [loadLibrary, savingTrackIds, showToast, syncQueueState, withAuthRetry]
  );

  const toggleStar = useCallback(
    async (track: Track) => {
      const acct = accountRef.current;
      if (!acct) return;
      const previousStar =
        starredOverridesRef.current[track.id] !== undefined
          ? starredOverridesRef.current[track.id]
          : track.is_starred;
      const newStar = !previousStar;
      setStarredOverrides((prev) => ({ ...prev, [track.id]: newStar }));
      queueRef.current.setStarred(track.id, newStar);
      if (newStar) {
        setStarredTracks((prev) =>
          prev.some((t) => t.id === track.id)
            ? prev.map((t) => (t.id === track.id ? { ...t, is_starred: true } : t))
            : [{ ...track, is_starred: true }, ...prev]
        );
      } else {
        setStarredTracks((prev) => prev.filter((t) => t.id !== track.id));
      }
      syncQueueState();
      if (acct.isDemo) {
        if (newStar && !track.in_library && settingsRef.current.autoSaveOnLike) {
          const demoId = `demo-saved-${track.id}`;
          queueRef.current.markTrackSaved(track.id, demoId);
          setSavedNavidromeMap((prev) => ({ ...prev, [track.id]: demoId }));
          syncQueueState();
          showToast("Liked & saved to Navidrome");
        }
        return;
      }
      if (capabilitiesRef.current.discovery_enabled && acct.bearerToken) {
        try {
          const res = await withAuthRetry(acct, (active) =>
            cadenceApi.starTrack(active, track.id, newStar, settingsRef.current.autoSaveOnLike)
          );
          if (res.saved_navidrome_id) {
            const navId = res.saved_navidrome_id;
            queueRef.current.markTrackSaved(track.id, navId);
            setSavedNavidromeMap((prev) => ({ ...prev, [track.id]: navId }));
            syncQueueState();
            if (newStar && !track.in_library) {
              showToast("Saved & liked in Navidrome");
            }
          }
        } catch (err) {
          setStarredOverrides((prev) => ({ ...prev, [track.id]: previousStar }));
          queueRef.current.setStarred(track.id, previousStar);
          syncQueueState();
          showToast(err instanceof Error ? err.message : "Failed updating like status");
        }
      } else {
        const navId =
          track.navidrome_id ??
          savedNavidromeMapRef.current[track.id] ??
          (track.in_library ? track.id : null);
        if (!navId) return;
        try {
          await subsonicApi.starTrackSubsonic(acct, navId, newStar);
        } catch (err) {
          setStarredOverrides((prev) => ({ ...prev, [track.id]: previousStar }));
          queueRef.current.setStarred(track.id, previousStar);
          syncQueueState();
          showToast(err instanceof Error ? err.message : "Failed updating like status");
        }
      }
    },
    [showToast, syncQueueState, withAuthRetry]
  );

  const downloadOffline = useCallback(
    async (tracks: Track[]) => {
      const acct = accountRef.current;
      if (!acct || acct.isDemo) {
        showToast("Sign in to a live server to cache songs offline on Windows");
        return;
      }
      let succeeded = 0;
      let failed = 0;
      for (const track of tracks) {
        const streamUrl = cadenceApi.resolveStreamUrl(acct, track);
        if (!streamUrl) {
          failed += 1;
          continue;
        }
        setDownloadingTrackIds((prev) => new Set(prev).add(track.id));
        try {
          await offlineApi.downloadTrackOffline(track, streamUrl, acct.bearerToken);
          succeeded += 1;
        } catch (err) {
          failed += 1;
          if (tracks.length === 1) {
            showToast(err instanceof Error ? err.message : `Failed caching ${track.title}`);
          }
        } finally {
          setDownloadingTrackIds((prev) => {
            const next = new Set(prev);
            next.delete(track.id);
            return next;
          });
        }
      }
      await refreshOfflineCache();
      if (succeeded > 0 && failed === 0) {
        showToast(`Cached ${succeeded} track${succeeded === 1 ? "" : "s"} offline on Windows`);
      } else if (succeeded > 0 && failed > 0) {
        showToast(`Cached ${succeeded} track${succeeded === 1 ? "" : "s"} (${failed} failed)`);
      } else if (failed > 0 && tracks.length > 1) {
        showToast(`Failed caching ${failed} track${failed === 1 ? "" : "s"} offline`);
      }
    },
    [refreshOfflineCache, showToast]
  );

  const removeOfflineDownload = useCallback(
    async (track: Track) => {
      await offlineApi.removeOfflineTrack(track.id);
      await refreshOfflineCache();
      showToast("Removed offline cache");
    },
    [refreshOfflineCache, showToast]
  );

  const clearOfflineDownloads = useCallback(async () => {
    await offlineApi.clearOfflineCache();
    await refreshOfflineCache();
    showToast("Cleared Windows offline cache");
  }, [refreshOfflineCache, showToast]);

  const confirmDeleteFromNavidrome = useCallback(
    async (track: Track) => {
      setTrackPendingDeletion(null);
      const acct = accountRef.current;
      if (!acct) return;
      const canDelete =
        acct.isDemo ||
        Boolean(
          acct.bearerToken &&
            (capabilitiesRef.current.library_delete_enabled ??
              capabilitiesRef.current.save_to_library_enabled)
        );
      if (!canDelete) {
        showToast("Deleting files from Navidrome requires Cadence Companion");
        return;
      }
      const idsToHide = new Set([track.id]);

      if (!acct.isDemo) {
        try {
          const res = await withAuthRetry(acct, (active) =>
            cadenceApi.deleteTrack(active, track.id)
          );
          idsToHide.add(res.track_id);
        } catch (err) {
          showToast(err instanceof Error ? err.message : "Delete failed");
          return;
        }
      }

      setDeletedTrackIds((prev) => new Set([...prev, ...idsToHide]));
      const wasCurrent = queueRef.current.currentTrack?.id === track.id;
      queueRef.current.removeTrack(track.id);
      syncQueueState();
      if (wasCurrent) {
        const replacement = queueRef.current.currentTrack;
        if (!replacement) {
          audioEngineRef.current?.pause();
        } else if (playerStatusRef.current.isPlaying) {
          void audioEngineRef.current?.playTrack(replacement);
        }
      }

      setStarredTracks((prev) => prev.filter((t) => t.id !== track.id));
      for (const k of Object.keys(mixCacheRef.current)) {
        mixCacheRef.current[k] = mixCacheRef.current[k].filter((t) => t.id !== track.id);
      }
      for (const k of Object.keys(albumCacheRef.current)) {
        albumCacheRef.current[k] = albumCacheRef.current[k].filter((t) => t.id !== track.id);
      }
      for (const k of Object.keys(playlistCacheRef.current)) {
        playlistCacheRef.current[k] = playlistCacheRef.current[k].filter((t) => t.id !== track.id);
      }
      await offlineApi.removeOfflineTrack(track.id);
      await refreshOfflineCache();
      showToast(`Deleted ${track.title} from Navidrome`);
      if (!acct.isDemo) {
        void refreshAll(true);
      }
    },
    [refreshAll, refreshOfflineCache, showToast, syncQueueState, withAuthRetry]
  );

  const removeTrackFromPlaylist = useCallback(
    async (playlistId: string, songIndex: number, track: Track) => {
      const acct = accountRef.current;
      if (!acct) return false;
      if (acct.isDemo) {
        playlistCacheRef.current[playlistId] = (playlistCacheRef.current[playlistId] ?? []).filter(
          (t) => t.id !== track.id
        );
        showToast(`Removed ${track.title} from playlist`);
        return true;
      }
      try {
        await subsonicApi.removeFromPlaylist(acct, playlistId, songIndex);
        if (playlistCacheRef.current[playlistId]) {
          playlistCacheRef.current[playlistId] = playlistCacheRef.current[playlistId].filter(
            (t) => t.id !== track.id
          );
        }
        setPlaylists((prev) =>
          prev.map((p) =>
            p.id === playlistId ? { ...p, songCount: Math.max(0, p.songCount - 1) } : p
          )
        );
        showToast(`Removed ${track.title} from playlist`);
        return true;
      } catch {
        showToast("Smart playlists update automatically. Use Delete from Navidrome.");
        return false;
      }
    },
    [showToast]
  );

  const sequenceTracksLocally = useCallback((rawTracks: Track[], style: MixStyle): Track[] => {
    const remaining = [...rawTracks];
    if (style === "deep_cuts") {
      remaining.sort((a, b) => (a.play_count ?? 0) - (b.play_count ?? 0));
    } else if (style === "upbeat") {
      remaining.sort((a, b) => (b.bpm ?? 110) - (a.bpm ?? 110));
    } else if (style === "chill") {
      remaining.sort((a, b) => (a.bpm ?? 95) - (b.bpm ?? 95));
    } else {
      for (let i = remaining.length - 1; i > 0; i -= 1) {
        const j = Math.floor(Math.random() * (i + 1));
        [remaining[i], remaining[j]] = [remaining[j], remaining[i]];
      }
    }
    const spaced: Track[] = [];
    while (remaining.length > 0) {
      const lastArtist = spaced[spaced.length - 1]?.artist.trim().toLowerCase() ?? "";
      const nextIdx = remaining.findIndex((t) => t.artist.trim().toLowerCase() !== lastArtist);
      const pickIdx = nextIdx >= 0 ? nextIdx : 0;
      spaced.push(remaining.splice(pickIdx, 1)[0]);
    }
    return spaced;
  }, []);

  const loadMixDetail = useCallback(
    async (
      mixId: string,
      mood = selectedMood,
      options?: { mode?: RadioMode; style?: MixStyle; forceRefresh?: boolean }
    ): Promise<MixDetail> => {
      const mode = options?.mode;
      const style: MixStyle = options?.style ?? "natural";
      const forceRefresh = Boolean(options?.forceRefresh);
      const cacheKey = `${mixId}|${mood}|${mode ?? "default"}|${style}`;
      const acct = accountRef.current;
      const fallbackCard: MixCard = homeFeedRef.current?.made_for_you.find(
        (m) => m.id === mixId
      ) ?? {
        id: mixId,
        title: mixId,
        subtitle: "Curated mix",
        accent_hex: "#FF3B5C",
        track_count: 0,
        artwork_urls: [],
        badge: "MADE FOR YOU",
      };
      if (!acct) {
        const existing = mixDetailCacheRef.current[cacheKey];
        if (existing) {
          return {
            ...existing,
            tracks: existing.tracks.filter((t) => !deletedTrackIds.has(t.id)),
          };
        }
        return { mix: fallbackCard, tracks: [] };
      }

      if (acct.isDemo) {
        const effectiveMode: RadioMode =
          mode ??
          (mixId === "discover-mix" || mixId === "new-releases"
            ? "discover"
            : mixId === "replay-mix" || mixId === "forgotten-favorites"
              ? "familiar"
              : "balanced");
        const pool =
          effectiveMode === "discover"
            ? DEMO_DISCOVERY_TRACKS
            : effectiveMode === "familiar"
              ? DEMO_LIBRARY_TRACKS
              : [...DEMO_LIBRARY_TRACKS, ...DEMO_DISCOVERY_TRACKS];
        const sequenced = sequenceTracksLocally(pool, style).filter(
          (t) => !deletedTrackIds.has(t.id)
        );
        const libCount = sequenced.filter((t) => t.in_library).length;
        const ratio = sequenced.length > 0 ? Math.round((libCount / sequenced.length) * 100) / 100 : 0;
        const styleLabels: Record<MixStyle, string> = {
          natural: "Natural flow",
          deep_cuts: "Deep cuts",
          upbeat: "High energy",
          chill: "Chill down",
        };
        const libPct = Math.round(ratio * 100);
        const detail: MixDetail = {
          mix: fallbackCard,
          tracks: sequenced,
          mode: effectiveMode,
          style,
          library_ratio: ratio,
          insights_note: `${styleLabels[style]} · ${libPct}% Library / ${100 - libPct}% Discovery`,
          generated_at: Math.floor(Date.now() / 1000),
        };
        mixCacheRef.current[`${mixId}|${mood}`] = sequenced;
        mixDetailCacheRef.current[cacheKey] = detail;
        return detail;
      }

      if (!capabilitiesRef.current.discovery_enabled || !acct.bearerToken) {
        let list: Track[] = [];
        if (mixId === "library-replay") {
          const starred = await subsonicApi.fetchStarredTracks(acct).catch(() => []);
          list = starred.length ? starred : await subsonicApi.fetchRandomSongs(acct, 25);
        } else if (mixId === "library-recent") {
          const newestAlbums = await subsonicApi.fetchAlbums(acct, "newest", 4);
          const albumLists = await Promise.all(
            newestAlbums.map((alb) => subsonicApi.fetchAlbumTracks(acct, alb.id).catch(() => []))
          );
          list = albumLists.flat().slice(0, 30);
        } else {
          list = await subsonicApi.fetchRandomSongs(acct, 25);
        }
        const sequenced = sequenceTracksLocally(list, style).filter(
          (t) => !deletedTrackIds.has(t.id)
        );
        const detail: MixDetail = {
          mix: fallbackCard,
          tracks: sequenced,
          mode: "familiar",
          style,
          library_ratio: 1,
          insights_note: "Direct Navidrome · 100% Library",
          generated_at: Math.floor(Date.now() / 1000),
        };
        mixCacheRef.current[`${mixId}|${mood}`] = sequenced;
        mixDetailCacheRef.current[cacheKey] = detail;
        return detail;
      }

      const detail = await withAuthRetry(acct, (active) =>
        cadenceApi.fetchMix(active, mixId, mood, forceRefresh, new Date().getHours(), {
          mode,
          style,
        })
      );
      const filteredTracks = detail.tracks.filter((t) => !deletedTrackIds.has(t.id));
      const cleanDetail: MixDetail = { ...detail, tracks: filteredTracks };
      mixCacheRef.current[`${mixId}|${mood}`] = filteredTracks;
      mixDetailCacheRef.current[cacheKey] = cleanDetail;
      return cleanDetail;
    },
    [deletedTrackIds, selectedMood, sequenceTracksLocally, withAuthRetry]
  );

  const loadMixTracks = useCallback(
    async (mixId: string, mood = selectedMood, forceRefresh = false): Promise<Track[]> => {
      const detail = await loadMixDetail(mixId, mood, { forceRefresh });
      return detail.tracks;
    },
    [loadMixDetail, selectedMood]
  );

  const loadAlbumTracks = useCallback(
    async (albumId: string): Promise<Track[]> => {
      const acct = accountRef.current;
      if (!acct) return albumCacheRef.current[albumId] ?? [];
      if (acct.isDemo) {
        albumCacheRef.current[albumId] = DEMO_LIBRARY_TRACKS;
        return DEMO_LIBRARY_TRACKS;
      }
      const fetched = await subsonicApi.fetchAlbumTracks(acct, albumId);
      albumCacheRef.current[albumId] = fetched;
      return fetched.filter((t) => !deletedTrackIds.has(t.id));
    },
    [deletedTrackIds]
  );

  const loadPlaylistTracks = useCallback(
    async (playlistId: string): Promise<Track[]> => {
      const acct = accountRef.current;
      if (!acct) return playlistCacheRef.current[playlistId] ?? [];
      if (acct.isDemo) {
        playlistCacheRef.current[playlistId] = DEMO_LIBRARY_TRACKS;
        return DEMO_LIBRARY_TRACKS;
      }
      const fetched = await subsonicApi.fetchPlaylistTracks(acct, playlistId);
      playlistCacheRef.current[playlistId] = fetched;
      return fetched.filter((t) => !deletedTrackIds.has(t.id));
    },
    [deletedTrackIds]
  );

  const fetchLyricsForTrack = useCallback(async (track: Track): Promise<LyricsResponse | null> => {
    const acct = accountRef.current;
    if (!acct) return null;
    if (acct.isDemo) return DEMO_LYRICS;
    if (capabilitiesRef.current.lyrics_enabled && acct.bearerToken) {
      try {
        return await cadenceApi.fetchLyrics(acct, track);
      } catch {
        return null;
      }
    }
    return await subsonicApi.fetchSubsonicLyrics(acct, track);
  }, []);

  const getCachedMixTracks = useCallback(
    (mixId: string, mood = selectedMood): Track[] | null => {
      const list = mixCacheRef.current[`${mixId}|${mood}`];
      return list ? list.filter((t) => !deletedTrackIds.has(t.id)) : null;
    },
    [deletedTrackIds, selectedMood]
  );

  const getCachedMixDetail = useCallback(
    (
      mixId: string,
      mood = selectedMood,
      options?: { mode?: RadioMode; style?: MixStyle }
    ): MixDetail | null => {
      const key = `${mixId}|${mood}|${options?.mode ?? "default"}|${options?.style ?? "natural"}`;
      const cached = mixDetailCacheRef.current[key];
      if (!cached) return null;
      return {
        ...cached,
        tracks: cached.tracks.filter((t) => !deletedTrackIds.has(t.id)),
      };
    },
    [deletedTrackIds, selectedMood]
  );

  const getCachedAlbumTracks = useCallback(
    (albumId: string): Track[] | null => {
      const list = albumCacheRef.current[albumId];
      return list ? list.filter((t) => !deletedTrackIds.has(t.id)) : null;
    },
    [deletedTrackIds]
  );

  const getCachedPlaylistTracks = useCallback(
    (playlistId: string): Track[] | null => {
      const list = playlistCacheRef.current[playlistId];
      return list ? list.filter((t) => !deletedTrackIds.has(t.id)) : null;
    },
    [deletedTrackIds]
  );

  const togglePlayPause = useCallback(() => {
    if (queueRef.current.currentTrack) {
      audioEngineRef.current?.toggle();
      return;
    }
    const r = routeRef.current;
    if (r.view === "mix") {
      const cached = mixCacheRef.current[`${r.mix.id}|${selectedMood}`];
      if (cached?.length) {
        playTracks(cached, 0, { contextTitle: r.mix.title });
      } else {
        void loadMixTracks(r.mix.id, selectedMood).then((list) => {
          if (list.length) playTracks(list, 0, { contextTitle: r.mix.title });
        });
      }
      return;
    }
    if (r.view === "album") {
      const cached = albumCacheRef.current[r.album.id];
      if (cached?.length) {
        playTracks(cached, 0, { contextTitle: r.album.title });
      } else {
        void loadAlbumTracks(r.album.id).then((list) => {
          if (list.length) playTracks(list, 0, { contextTitle: r.album.title });
        });
      }
      return;
    }
    if (r.view === "playlist") {
      const cached = playlistCacheRef.current[r.playlist.id];
      if (cached?.length) {
        playTracks(cached, 0, { contextTitle: r.playlist.name });
      } else {
        void loadPlaylistTracks(r.playlist.id).then((list) => {
          if (list.length) playTracks(list, 0, { contextTitle: r.playlist.name });
        });
      }
      return;
    }
    if (homeFeedRef.current?.quick_picks?.length) {
      playTracks(homeFeedRef.current.quick_picks, 0, { contextTitle: "Quick Picks" });
      return;
    }
    void playMoodMix(selectedMood);
  }, [loadAlbumTracks, loadMixTracks, loadPlaylistTracks, playMoodMix, playTracks, selectedMood]);
  togglePlayPauseRef.current = togglePlayPause;

  const nextTrack = useCallback(() => {
    const outgoing = queueRef.current.currentTrack;
    const elapsed = playerStatusRef.current.currentTime;
    const dur = playerStatusRef.current.duration;
    if (outgoing && elapsed >= 2 && dur > 0) {
      const ratio = elapsed / dur;
      if (ratio < 0.3) {
        handlePlaybackEventRef.current(outgoing, "skip", elapsed, dur);
      } else if (ratio >= 0.75) {
        handlePlaybackEventRef.current(outgoing, "play_complete", elapsed, dur);
      }
    }
    const next = queueRef.current.advance();
    if (next) {
      syncQueueState();
      void audioEngineRef.current?.playTrack(next);
      if (queueRef.current.shouldFetchMoreRadio()) void appendMoreRadioRef.current();
    } else {
      audioEngineRef.current?.pause();
    }
  }, [syncQueueState]);
  nextTrackRef.current = nextTrack;

  const prevTrack = useCallback(() => {
    if (playerStatusRef.current.currentTime > 4) {
      audioEngineRef.current?.seek(0);
      return;
    }
    const prev = queueRef.current.previous();
    if (prev) {
      syncQueueState();
      void audioEngineRef.current?.playTrack(prev);
    }
  }, [syncQueueState]);
  prevTrackRef.current = prevTrack;

  const getMiniStatePayload = useCallback((): MiniPlayerStatePayload => {
    const currentTrack = queueSnapshot.tracks[queueSnapshot.currentIndex] ?? null;
    const effectiveTrack = currentTrack
      ? {
          ...currentTrack,
          is_starred: isTrackStarred(currentTrack),
          in_library: isTrackInLibrary(currentTrack),
        }
      : null;
    return buildMiniPlayerState({
      track: effectiveTrack,
      artworkUrl: effectiveTrack
        ? cadenceApi.resolveArtworkUrl(accountRef.current, effectiveTrack.artwork_url)
        : null,
      isPlaying: playerStatus.isPlaying,
      isBuffering: playerStatus.isBuffering,
      currentTime: playerStatus.currentTime,
      duration: playerStatus.duration,
      volume: settings.volume,
      canSave:
        capabilities.save_to_library_enabled || accountRef.current?.isDemo === true,
      isSaving: effectiveTrack ? savingTrackIds.has(effectiveTrack.id) : false,
      contextTitle: queueSnapshot.contextTitle,
      hasAccount: Boolean(accountRef.current),
    });
  }, [
    capabilities.save_to_library_enabled,
    isTrackInLibrary,
    isTrackStarred,
    playerStatus.currentTime,
    playerStatus.duration,
    playerStatus.isBuffering,
    playerStatus.isPlaying,
    queueSnapshot,
    savingTrackIds,
    settings.volume,
  ]);

  const miniStateGetterRef = useRef(getMiniStatePayload);
  miniStateGetterRef.current = getMiniStatePayload;

  const handleMiniAction = useCallback(
    (payload: MiniPlayerActionPayload) => {
      switch (payload.action) {
        case "toggle":
          togglePlayPauseRef.current();
          return;
        case "prev":
          prevTrackRef.current();
          return;
        case "next":
          nextTrackRef.current();
          return;
        case "seek":
          audioEngineRef.current?.seek(payload.value);
          return;
        case "volume":
          setSettings((prev) => ({ ...prev, volume: clampMiniVolume(payload.value) }));
          return;
        case "toggle_mute":
          setSettings((prev) => ({
            ...prev,
            volume: prev.volume === 0 ? lastNonZeroVolumeRef.current : 0,
          }));
          return;
        case "like": {
          const cur = queueRef.current.currentTrack;
          if (cur) void toggleStar(cur);
          return;
        }
        case "save": {
          const cur = queueRef.current.currentTrack;
          if (cur && !isTrackInLibrary(cur)) void saveToLibrary(cur, false);
          return;
        }
        case "expand":
          void closeMiniPlayerWindow();
          return;
      }
    },
    [isTrackInLibrary, saveToLibrary, toggleStar]
  );

  const miniActionRef = useRef(handleMiniAction);
  miniActionRef.current = handleMiniAction;

  const persistSessionBucket = Math.floor(playerStatus.currentTime / 5);
  useEffect(() => {
    if (!queueSnapshot.tracks.length) return;
    try {
      localStorage.setItem(
        STORAGE_KEYS.session,
        JSON.stringify({ ...queueSnapshot, currentTime: playerStatusRef.current.currentTime })
      );
    } catch {
      // Ignore storage quota issues
    }
  }, [persistSessionBucket, playerStatus.isPlaying, queueSnapshot]);

  const miniTimeBucket = Math.floor(playerStatus.currentTime * 4);
  useEffect(() => {
    if (!offlineApi.isTauriRuntime()) return;
    void emit("cadence://mini-state", miniStateGetterRef.current());
  }, [
    account,
    capabilities.save_to_library_enabled,
    miniTimeBucket,
    playerStatus.duration,
    playerStatus.isBuffering,
    playerStatus.isPlaying,
    queueSnapshot,
    savingTrackIds,
    settings.volume,
  ]);

  useEffect(() => {
    if (!offlineApi.isTauriRuntime()) return;
    let cancelled = false;
    let unlistenReq: (() => void) | null = null;
    let unlistenAction: (() => void) | null = null;

    void listen("cadence://mini-request-state", () => {
      void emit("cadence://mini-state", miniStateGetterRef.current());
    }).then((fn) => {
      if (cancelled) fn();
      else unlistenReq = fn;
    });

    void listen<MiniPlayerActionPayload>("cadence://mini-action", (event) => {
      if (event.payload) miniActionRef.current(event.payload);
    }).then((fn) => {
      if (cancelled) fn();
      else unlistenAction = fn;
    });

    return () => {
      cancelled = true;
      if (unlistenReq) unlistenReq();
      if (unlistenAction) unlistenAction();
    };
  }, []);

  const openMiniPlayer = useCallback(async () => {
    if (!offlineApi.isTauriRuntime()) {
      showToast("Mini-player pop-out works in the Cadence Windows app");
      return;
    }
    try {
      await emit("cadence://mini-state", miniStateGetterRef.current());
      await openMiniPlayerWindow();
      await emit("cadence://mini-state", miniStateGetterRef.current());
      window.setTimeout(() => {
        void emit("cadence://mini-state", miniStateGetterRef.current());
      }, 180);
    } catch (err) {
      showToast(err instanceof Error ? err.message : "Failed opening mini-player");
    }
  }, [showToast]);

  const visibleMoods = ["All", ...(settings.enabledMoods.length ? settings.enabledMoods : DEFAULT_SETTINGS.enabledMoods)];

  return (
    <CadenceContext.Provider
      value={{
        account,
        capabilities,
        isCheckingAuth,
        authError,
        route,
        setRoute,
        selectedMood,
        visibleMoods,
        selectMood,
        homeFeed,
        searchHome,
        isLoadingHome,
        playlists,
        albums,
        artists,
        starredTracks,
        isLoadingLibrary,
        cachedTracks,
        cacheStats,
        queueSnapshot,
        playerStatus,
        isDrawerOpen,
        setIsDrawerOpen,
        isSettingsOpen,
        setIsSettingsOpen,
        trackPendingDeletion,
        requestDeleteFromNavidrome: (track) => setTrackPendingDeletion(track),
        cancelDeleteFromNavidrome: () => setTrackPendingDeletion(null),
        confirmDeleteFromNavidrome,
        deletedTrackIds,
        savingTrackIds,
        downloadingTrackIds,
        isSwitchingRadioMode,
        activeToast,
        showToast,
        settings,
        updateSettings: (patch) => setSettings((prev) => ({ ...prev, ...patch })),
        signIn,
        loadDemoSession,
        signOut,
        refreshAll,
        playTracks,
        playSpeedDial,
        playTrackAndStartRadio,
        playArtistRadio,
        playMoodMix,
        switchRadioMode,
        togglePlayPause,
        nextTrack,
        prevTrack,
        jumpToQueueIndex: (idx) => {
          const target = queueRef.current.jump(idx);
          if (target) {
            syncQueueState();
            void audioEngineRef.current?.playTrack(target);
            if (queueRef.current.shouldFetchMoreRadio()) void appendMoreRadioRef.current();
          }
        },
        seekTo: (sec) => audioEngineRef.current?.seek(sec),
        toggleShuffle: () => {
          queueRef.current.toggleShuffle();
          syncQueueState();
        },
        cycleRepeat: () => {
          queueRef.current.cycleRepeat();
          syncQueueState();
        },
        saveToLibrary,
        toggleStar,
        isTrackStarred,
        isTrackInLibrary,
        downloadOffline,
        removeOfflineDownload,
        clearOfflineDownloads,
        isDownloaded: (trackId) => cachedIdsRef.current.has(trackId),
        removeTrackFromPlaylist,
        loadMixTracks,
        getCachedMixTracks,
        loadMixDetail,
        getCachedMixDetail,
        loadAlbumTracks,
        getCachedAlbumTracks,
        loadPlaylistTracks,
        getCachedPlaylistTracks,
        fetchLyricsForTrack,
        getCachedRadioTracks: (mode) => {
          const sid = queueRef.current.radioSessionId;
          if (!sid) return null;
          return radioModeCacheRef.current[sid]?.[mode] ?? null;
        },
        loadSearchHome,
        recordSearch,
        clearSearchHistory,
        artworkUrlFor: (raw) => cadenceApi.resolveArtworkUrl(account, raw),
        openMiniPlayer,
        searchTriggerTick,
        triggerSearchFocus: () => setSearchTriggerTick((n) => n + 1),
      }}
    >
      {children}
    </CadenceContext.Provider>
  );
}

export function useCadence(): CadenceContextValue {
  const ctx = useContext(CadenceContext);
  if (!ctx) throw new Error("useCadence must be used inside CadenceProvider");
  return ctx;
}
