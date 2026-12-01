import type { AlbumCard, ArtistCard, HomeFeed, LyricsResponse, MixCard, PlaylistSummary, Track } from "../types/cadence";

export const DEMO_LIBRARY_TRACKS: Track[] = [
  {
    id: "demo-1",
    title: "Versatile",
    artist: "Zaho",
    album: "Versatile",
    duration_sec: 214,
    source: "library",
    in_library: true,
    is_preview: false,
    is_starred: true,
    reason: "Heavy rotation in Chill & Late Night",
  },
  {
    id: "demo-2",
    title: "Ahoo",
    artist: "Chilla, Davinhor, Le Juiice",
    album: "Ahoo",
    duration_sec: 196,
    source: "library",
    in_library: true,
    is_preview: false,
    is_starred: true,
    reason: "From Energize",
  },
  {
    id: "demo-3",
    title: "Suburban Echoes",
    artist: "Forrest Rose",
    album: "Midnight Drive",
    duration_sec: 228,
    source: "library",
    in_library: true,
    is_preview: false,
    is_starred: false,
    reason: "Late Night favorite",
  },
  {
    id: "demo-4",
    title: "Telegram 2",
    artist: "Tawsen",
    album: "Almanach",
    duration_sec: 185,
    source: "library",
    in_library: true,
    is_preview: false,
    is_starred: false,
    reason: "On Repeat",
  },
];

export const DEMO_DISCOVERY_TRACKS: Track[] = [
  {
    id: "ext:deezer:9001",
    title: "Dilemme",
    artist: "Lous and The Yakuza",
    album: "Gore",
    duration_sec: 192,
    source: "discovery",
    in_library: false,
    is_preview: false,
    is_starred: false,
    reason: "Similar to Zaho & Shay",
  },
  {
    id: "ext:deezer:9002",
    title: "Bande Organisee",
    artist: "13 Organise",
    album: "13 Organise",
    duration_sec: 254,
    source: "discovery",
    in_library: false,
    is_preview: false,
    is_starred: false,
    reason: "Matches Rap & Street",
  },
  {
    id: "ext:deezer:9003",
    title: "Ma Soeur",
    artist: "Vitaa",
    album: "Charlotte",
    duration_sec: 204,
    source: "discovery",
    in_library: false,
    is_preview: false,
    is_starred: false,
    reason: "Discover Mix pick",
  },
  {
    id: "ext:deezer:9004",
    title: "Flash",
    artist: "Hatik",
    album: "Niyya",
    duration_sec: 198,
    source: "discovery",
    in_library: false,
    is_preview: false,
    is_starred: false,
    reason: "Outside your Navidrome library",
  },
];

export const DEMO_MIXES: MixCard[] = [
  {
    id: "supermix",
    title: "My Supermix",
    subtitle: "Your heavy rotation blended with fresh finds",
    accent_hex: "#FF3B5C",
    track_count: 30,
    artwork_urls: [],
    badge: "MADE FOR YOU",
  },
  {
    id: "discover-mix",
    title: "Discover Mix",
    subtitle: "100% new artists and tracks tailored to your taste",
    accent_hex: "#7C5CFF",
    track_count: 25,
    artwork_urls: [],
    badge: "DISCOVER",
  },
  {
    id: "replay-mix",
    title: "Replay Mix",
    subtitle: "The songs and albums you keep coming back to",
    accent_hex: "#F59E0B",
    track_count: 25,
    artwork_urls: [],
    badge: "YOUR LIBRARY",
  },
  {
    id: "new-releases",
    title: "New Release Mix",
    subtitle: "Fresh drops matching your favorite artists",
    accent_hex: "#EC4899",
    track_count: 20,
    artwork_urls: [],
    badge: "FRESH FINDS",
  },
];

export const DEMO_ALBUMS: AlbumCard[] = [
  { id: "alb-1", title: "Versatile", artist: "Zaho", year: 2023, song_count: 14 },
  { id: "alb-2", title: "Resilience", artist: "Zaho", year: 2024, song_count: 16 },
  { id: "alb-3", title: "Midnight Drive", artist: "Forrest Rose", year: 2025, song_count: 10 },
  { id: "alb-4", title: "Almanach", artist: "Tawsen", year: 2024, song_count: 12 },
];

export const DEMO_ARTISTS: ArtistCard[] = [
  { id: "art-1", name: "Vitaa", reason: "Similar to Zaho", in_library: false, seed_artist: "Zaho" },
  { id: "art-2", name: "Hatik", reason: "Similar to Tawsen", in_library: false, seed_artist: "Tawsen" },
  { id: "art-3", name: "Amel Bent", reason: "Similar to Zaho", in_library: false, seed_artist: "Zaho" },
  { id: "art-4", name: "Lous and The Yakuza", reason: "Matches Chill & Late Night", in_library: false, seed_artist: "Chilla" },
];

export const DEMO_PLAYLISTS: PlaylistSummary[] = [
  { id: "pl-1", name: "Chill & Late Night", songCount: 129, durationSec: 25200 },
  { id: "pl-2", name: "Energize", songCount: 239, durationSec: 46800 },
  { id: "pl-3", name: "Liked Music", songCount: 523, durationSec: 100800 },
  { id: "pl-4", name: "New in Navidrome", songCount: 17, durationSec: 3600 },
  { id: "pl-5", name: "On Repeat", songCount: 25, durationSec: 5200 },
];

export const DEMO_HOME_FEED: HomeFeed = {
  mood: "All",
  moods: ["All", "Chill", "Energize", "Discover"],
  speed_dial: [
    { id: "sd-1", kind: "mix", title: "My Supermix", subtitle: "Forrest Rose · Zaho", target_id: "supermix", tracks: DEMO_LIBRARY_TRACKS },
    { id: "sd-2", kind: "playlist", title: "Chill & Late Night", subtitle: "129 tracks", target_id: "pl-1", tracks: DEMO_LIBRARY_TRACKS },
    { id: "sd-3", kind: "playlist", title: "Energize", subtitle: "239 tracks", target_id: "pl-2", tracks: DEMO_LIBRARY_TRACKS },
    { id: "sd-4", kind: "album", title: "Versatile", subtitle: "Zaho", target_id: "alb-1", tracks: DEMO_LIBRARY_TRACKS },
    { id: "sd-5", kind: "track", title: "Ahoo", subtitle: "Chilla", target_id: "demo-2", tracks: [DEMO_LIBRARY_TRACKS[1], ...DEMO_DISCOVERY_TRACKS] },
    { id: "sd-6", kind: "mix", title: "Discover Mix", subtitle: "Fresh picks", target_id: "discover-mix", tracks: DEMO_DISCOVERY_TRACKS },
  ],
  quick_picks: [...DEMO_LIBRARY_TRACKS, ...DEMO_DISCOVERY_TRACKS],
  made_for_you: DEMO_MIXES,
  listen_again: DEMO_ALBUMS,
  recommended_artists: DEMO_ARTISTS,
  new_in_library: DEMO_ALBUMS.slice(0, 3),
};

export const DEMO_LYRICS: LyricsResponse = {
  title: "Demo Preview",
  artist: "Cadence",
  synced: true,
  source: "demo",
  lines: [
    { time_ms: 0, text: "Obsidian nights, clean library flow" },
    { time_ms: 4000, text: "Blend heavy rotation with artists to know" },
    { time_ms: 8000, text: "Equal-power fade as the next track arrives" },
    { time_ms: 12000, text: "Save straight to Navidrome whenever it vibes" },
  ],
};
