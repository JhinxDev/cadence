export type RadioMode = "familiar" | "balanced" | "discover";
export type MixStyle = "natural" | "deep_cuts" | "upbeat" | "chill";
export type TrackSource = "library" | "discovery";
export type RepeatMode = "off" | "all" | "one";
export type PlaybackEventKind =
  | "play_start"
  | "play_complete"
  | "skip"
  | "save"
  | "star"
  | "unstar"
  | "radio_seed";
export type SmartSearchKind = "recent" | "artist" | "track" | "vibe" | "genre";

export interface ServerCapabilities {
  service: string;
  version: string;
  discovery_enabled: boolean;
  full_discovery_streaming: boolean;
  save_to_library_enabled: boolean;
  lyrics_enabled: boolean;
  subsonic_proxy_enabled: boolean;
  mode?: string;
  provider?: string;
  library_delete_enabled?: boolean;
  /** Optional server routes; a route is only used when its flag is listed. */
  features?: string[];
}

export type ServerFeature =
  | "events_batch"
  | "stream_errors"
  | "feedback"
  | "releases"
  | "artist_pages"
  | "playback_state"
  | "playlists"
  | "loudness"
  | "stats"
  | "daily_mixes"
  | "likes"
  | "artist_songs"
  | "discovery_playlists";

export interface LoginResponse {
  token: string;
  username: string;
  expires_at: number;
  capabilities: ServerCapabilities;
}

export interface UserAccount {
  serverUrl: string;
  username: string;
  password: string;
  bearerToken?: string | null;
  isDemo?: boolean;
}

export interface Track {
  id: string;
  title: string;
  artist: string;
  album: string;
  duration_sec: number;
  artwork_url?: string | null;
  source: TrackSource;
  in_library: boolean;
  is_preview: boolean;
  is_starred: boolean;
  reason?: string | null;
  navidrome_id?: string | null;
  year?: number | null;
  genre?: string | null;
  bpm?: number | null;
  preview_url?: string | null;
  deezer_id?: string | null;
  isrc?: string | null;
  play_count?: number | null;
  match_score?: number | null;
  affinity_label?: string | null;
  album_id?: string | null;
  artist_id?: string | null;
  track_number?: number | null;
  disc_number?: number | null;
  /** Change in dB to the shared listening level; missing means play unchanged. */
  gain_db?: number | null;
  /** When the song was added to the library (direct Navidrome only). */
  added_at?: string | null;
  /** When the listener liked the song, when the server says so (direct Navidrome only). */
  starred_at?: string | null;
  /** The same moment in seconds, as the Cadence server says it. */
  liked_at?: number | null;
}

export interface SpeedDialItem {
  id: string;
  kind: "album" | "playlist" | "track" | "mix";
  title: string;
  subtitle: string;
  artwork_url?: string | null;
  target_id: string;
  tracks: Track[];
  badge?: string | null;
  reason?: string | null;
}

export interface MixCard {
  id: string;
  title: string;
  subtitle: string;
  accent_hex: string;
  track_count: number;
  mood?: string | null;
  artwork_urls: string[];
  badge: string;
  kind?: string;
  reason?: string | null;
  featured_artists?: string[];
  updated_label?: string | null;
}

export interface AlbumCard {
  id: string;
  title: string;
  artist: string;
  year?: number | null;
  song_count: number;
  artwork_url?: string | null;
  genre?: string | null;
  created?: string | null;
  played?: string | null;
  play_count?: number | null;
  /** False for a liked album that is not saved yet. */
  in_library?: boolean;
  liked_at?: number | null;
  starred_at?: string | null;
}

export interface ArtistCard {
  id: string;
  name: string;
  reason: string;
  artwork_url?: string | null;
  in_library: boolean;
  seed_artist?: string | null;
  album_count?: number | null;
}

export interface PlaylistSummary {
  id: string;
  name: string;
  songCount: number;
  durationSec: number;
  artworkUrl?: string | null;
  /** When the playlist last changed, so the list can lead with what was touched. */
  changed?: string | null;
}

export interface ListeningPulse {
  headline: string;
  subheadline: string;
  time_bucket: string;
  time_label: string;
  total_plays_7d: number;
  minutes_listened_7d: number;
  completion_rate: number;
  top_artists: ArtistCard[];
  top_genres: string[];
  top_tracks: Track[];
  vibe_breakdown: Record<string, number>;
}

export interface HomeFeed {
  mood: string;
  moods: string[];
  speed_dial: SpeedDialItem[];
  quick_picks: Track[];
  made_for_you: MixCard[];
  listen_again: AlbumCard[];
  recommended_artists: ArtistCard[];
  new_in_library: AlbumCard[];
  worth_saving?: Track[];
  new_releases?: Release[];
  listening_pulse?: ListeningPulse | null;
  generated_at?: number | null;
  time_bucket?: string | null;
}

export interface SmartSearchItem {
  id: string;
  kind: SmartSearchKind;
  title: string;
  subtitle: string;
  query: string;
  artwork_url?: string | null;
  icon_name?: string | null;
  accent_hex?: string | null;
  badge?: string | null;
  track?: Track | null;
  artist_name?: string | null;
}

export interface SearchHomeResponse {
  recent_searches: SmartSearchItem[];
  for_you_artists: ArtistCard[];
  suggested_queries: SmartSearchItem[];
  vibe_tiles: SmartSearchItem[];
}

export interface MixDetail {
  mix: MixCard;
  tracks: Track[];
  mode?: RadioMode;
  style?: MixStyle;
  library_ratio?: number;
  insights_note?: string | null;
  generated_at?: number | null;
}

export interface RadioBatch {
  session_id: string;
  mode: RadioMode;
  seed_label: string;
  tracks: Track[];
  mode_tracks?: Partial<Record<RadioMode, Track[]>>;
}

export interface SearchSuggestResponse {
  query: string;
  suggestions: string[];
  top_tracks: Track[];
  top_artists: ArtistCard[];
}

export interface SearchResponse {
  query: string;
  library_tracks: Track[];
  discovery_tracks: Track[];
  library_albums: AlbumCard[];
  artists: ArtistCard[];
}

export interface LyricsLine {
  time_ms?: number | null;
  text: string;
}

export interface LyricsResponse {
  title: string;
  artist: string;
  synced: boolean;
  source: string;
  lines: LyricsLine[];
  plain_text?: string | null;
}

export interface SaveTrackResult {
  status: "saved" | "already_in_library";
  track_id: string;
  navidrome_id?: string | null;
  file_path?: string | null;
}

export interface StarTrackResult {
  track_id: string;
  starred: boolean;
  saved_navidrome_id?: string | null;
}

export interface DeleteTrackResult {
  status: string;
  track_id: string;
  deleted_path?: string | null;
}

export interface CachedTrackRecord {
  id: string;
  title: string;
  artist: string;
  album: string;
  durationSec: number;
  artworkUrl?: string | null;
  fileName: string;
  mimeType: string;
  byteSize: number;
  savedAt: number;
  /** True for downloads the app made on its own; only those can be evicted. */
  automatic?: boolean;
  lastPlayedAt?: number | null;
  gainDb?: number | null;
}

export interface CacheStats {
  count: number;
  totalBytes: number;
  cacheDir: string;
  automaticBytes?: number;
  /** 0 means no limit on automatic downloads. */
  limitBytes?: number;
}

export const STANDALONE_CAPABILITIES: ServerCapabilities = {
  service: "subsonic",
  version: "subsonic",
  discovery_enabled: false,
  full_discovery_streaming: false,
  save_to_library_enabled: false,
  lyrics_enabled: false,
  subsonic_proxy_enabled: true,
  mode: "direct",
  library_delete_enabled: false,
};

export interface Release {
  id: string;
  title: string;
  artist: string;
  kind: "album" | "ep" | "single" | string;
  release_date: string;
  artwork_url?: string | null;
  track_count: number;
  in_library: boolean;
}

export interface AlbumDetail {
  id: string;
  title: string;
  artist: string;
  kind: string;
  release_date?: string | null;
  year?: number | null;
  artwork_url?: string | null;
  genre?: string | null;
  in_library: boolean;
  is_starred?: boolean;
  tracks: Track[];
}

export interface ArtistProfile {
  name: string;
  picture_url?: string | null;
  genres: string[];
  fans: number;
  in_library: boolean;
  blocked: boolean;
  plays: number;
  library_tracks: Track[];
  top_tracks: Track[];
  releases: Release[];
  related_artists: ArtistCard[];
}

/** What was liked, the latest like first. */
export interface Likes {
  songs: Track[];
  albums: AlbumCard[];
}

/** Every song by one artist. While `complete` is false the server is still reading. */
export interface ArtistSongList {
  name: string;
  songs: Track[];
  total: number;
  complete: boolean;
}

export type FeedbackKind = "track" | "artist";

export interface FeedbackItem {
  kind: FeedbackKind;
  key: string;
  label: string;
  subtitle?: string | null;
  artwork_url?: string | null;
  created_at: number;
}

export interface PlaylistChange {
  playlist_id: string;
  added: number;
  already_there: number;
  failed: string[];
}

export type StatsRange = "week" | "month" | "year" | "all";

export interface StatsEntry {
  name: string;
  subtitle?: string | null;
  artwork_url?: string | null;
  plays: number;
  minutes: number;
  track?: Track | null;
}

export interface ListeningStats {
  range: StatsRange;
  plays: number;
  minutes: number;
  previous_minutes: number | null;
  distinct_tracks: number;
  distinct_artists: number;
  new_artists: number;
  finished_share: number | null;
  streak_days: number;
  days: Array<{ date: string; minutes: number; plays: number }>;
  hours: number[];
  top_artists: StatsEntry[];
  top_tracks: StatsEntry[];
  top_genres: StatsEntry[];
}

export interface RemotePlaybackState {
  device_id: string;
  device_name: string;
  queue: Track[];
  index: number;
  position_sec: number;
  is_playing: boolean;
  context_label?: string | null;
  radio_session_id?: string | null;
  updated_at: number;
}

export interface ListeningEvent {
  track: Track;
  event_type: PlaybackEventKind;
  listened_sec: number;
  duration_sec: number;
  local_hour: number;
  mood: string | null;
  event_id: string;
  occurred_at: number;
  device: string;
}
