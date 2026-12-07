export type RadioMode = "familiar" | "balanced" | "discover";
export type TrackSource = "library" | "discovery";
export type RepeatMode = "off" | "all" | "one";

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
}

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
}

export interface SpeedDialItem {
  id: string;
  kind: "album" | "playlist" | "track" | "mix";
  title: string;
  subtitle: string;
  artwork_url?: string | null;
  target_id: string;
  tracks: Track[];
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
}

export interface AlbumCard {
  id: string;
  title: string;
  artist: string;
  year?: number | null;
  song_count: number;
  artwork_url?: string | null;
}

export interface ArtistCard {
  id: string;
  name: string;
  reason: string;
  artwork_url?: string | null;
  in_library: boolean;
  seed_artist?: string | null;
}

export interface PlaylistSummary {
  id: string;
  name: string;
  songCount: number;
  durationSec: number;
  artworkUrl?: string | null;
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
}

export interface MixDetail {
  mix: MixCard;
  tracks: Track[];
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
}

export interface CacheStats {
  count: number;
  totalBytes: number;
  cacheDir: string;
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
