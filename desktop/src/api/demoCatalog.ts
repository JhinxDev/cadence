/*
 * Demo Mode. Every name here is invented; it is what screenshots and tests show.
 * Covers are small generated pictures, so no artwork is loaded from anywhere.
 */
import type {
  AlbumCard,
  AlbumDetail,
  ArtistCard,
  ArtistProfile,
  ArtistSongList,
  HomeFeed,
  ListeningPulse,
  ListeningStats,
  LyricsResponse,
  MixCard,
  PlaylistSummary,
  Release,
  RemotePlaybackState,
  SearchHomeResponse,
  StatsEntry,
  StatsRange,
  Track,
} from "../types/cadence";

/** A repeatable number for a text, so covers and counts stay the same between runs. */
function hash(text: string): number {
  let value = 2166136261;
  for (let i = 0; i < text.length; i += 1) value = Math.imul(value ^ text.charCodeAt(i), 16777619);
  return value >>> 0;
}

const PALETTES: Array<[string, string, string]> = [
  ["#1d3b53", "#d98e5f", "#f2d7a7"],
  ["#2f2440", "#c96f8a", "#f1c9b6"],
  ["#20433a", "#8fc1a3", "#e9e2c9"],
  ["#4a2326", "#e07a5f", "#f4d9c6"],
  ["#1f2a44", "#7aa2d6", "#dfe8f5"],
  ["#3b3320", "#c9a44c", "#efe3b8"],
  ["#2b2d42", "#8d99ae", "#edf2f4"],
  ["#3d2b56", "#f2a65a", "#ffe8c2"],
  ["#123c44", "#54b6b1", "#cdeee4"],
  ["#40222f", "#b56576", "#eaac8b"],
];

export function demoCover(seed: string): string {
  const h = hash(seed);
  const [ground, mark, light] = PALETTES[h % PALETTES.length];
  const x = 40 + ((h >>> 4) % 120);
  const y = 40 + ((h >>> 11) % 90);
  const r = 34 + ((h >>> 17) % 46);
  const shape = (h >>> 23) % 3;
  const art =
    shape === 0
      ? `<circle cx="${x}" cy="${y}" r="${r}" fill="${mark}"/><rect y="142" width="200" height="14" fill="${light}"/><rect y="166" width="200" height="34" fill="${mark}" opacity=".55"/>`
      : shape === 1
        ? `<path d="M0 ${120 + (h % 40)}L${x} ${y}L200 ${150 - (h % 30)}V200H0Z" fill="${mark}"/><circle cx="${200 - x}" cy="${36 + (h % 20)}" r="${r / 2.4}" fill="${light}"/>`
        : `<rect x="${x - 30}" y="${y - 20}" width="${r * 1.5}" height="${r * 2.4}" rx="${r}" fill="${mark}"/><circle cx="${x + r}" cy="${y + r}" r="${r / 2}" fill="${light}" opacity=".85"/>`;
  return `data:image/svg+xml,${encodeURIComponent(
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200"><rect width="200" height="200" fill="${ground}"/>${art}</svg>`
  )}`;
}

interface AlbumSeed {
  title: string;
  artist: string;
  year: number;
  genre: string;
  songs: string[];
}

const ALBUM_SEEDS: AlbumSeed[] = [
  {
    title: "Harbour Lights",
    artist: "The Quiet Harbours",
    year: 2025,
    genre: "Indie",
    songs: ["Low Tide", "Paper Boats", "Lighthouse Keeper", "Salt on the Window", "Ferry at Six", "Slow Signal", "Northern Pier"],
  },
  {
    title: "Night Kitchen",
    artist: "Marlowe Vale",
    year: 2026,
    genre: "R&B",
    songs: ["Copper Pan", "Second Coffee", "Radiator Song", "Hold the Light", "Window Seat", "Quarter Past Two", "Borrowed Sweater", "Last Tram Home"],
  },
  {
    title: "Small Hours",
    artist: "Ines Oduya",
    year: 2024,
    genre: "Soul",
    songs: ["Sunday Teeth", "Honey Line", "Marigold", "Telephone Weather", "Carry Me Slow", "Half a Moon"],
  },
  {
    title: "Kites Over Concrete",
    artist: "Paper Lanterns",
    year: 2023,
    genre: "Alternative",
    songs: ["Rooftop Count", "Bicycle Bell", "Chalk Arrows", "Static Garden", "Third Floor", "Summer Fire Escape", "Open Gate"],
  },
  {
    title: "Northbound",
    artist: "Kofi Brightwater",
    year: 2025,
    genre: "Hip-hop",
    songs: ["Mile Marker", "Cold Start", "Two Lane Prayer", "Gas Station Lilies", "Overpass", "Map Folded Wrong", "Northbound"],
  },
  {
    title: "Verre et Pluie",
    artist: "Solène Marchand",
    year: 2022,
    genre: "Chanson",
    songs: ["La fenêtre ouverte", "Un matin gris", "Les clés perdues", "Rue des Tilleuls", "Après la pluie", "Le dernier bus"],
  },
  {
    title: "Orchard Tapes",
    artist: "Night Orchard",
    year: 2021,
    genre: "Electronic",
    songs: ["Root System", "Pollen Drift", "Ladder", "Frost Warning", "Cider Press", "Windfall"],
  },
  {
    title: "Borrowed Summer",
    artist: "Tamsin Reyes",
    year: 2026,
    genre: "Pop",
    songs: ["Lemonade Stand", "Tan Lines", "Postcard", "Public Pool", "August, Briefly", "Sprinkler Song", "Screen Door"],
  },
  {
    title: "Weather Report",
    artist: "The Quiet Harbours",
    year: 2022,
    genre: "Indie",
    songs: ["Small Craft Warning", "Fog Bank", "Barometer", "Westerly", "Clear by Noon"],
  },
  {
    title: "Rooms",
    artist: "Marlowe Vale",
    year: 2023,
    genre: "R&B",
    songs: ["Hallway", "Spare Key", "Blue Lamp", "Upstairs", "The Good Chair", "Back Porch"],
  },
  {
    title: "Glasshouse",
    artist: "Ines Oduya",
    year: 2021,
    genre: "Soul",
    songs: ["Fern", "Condensation", "Terracotta", "Seedling", "Water the Roses"],
  },
  {
    title: "Signal Fires",
    artist: "Kofi Brightwater",
    year: 2022,
    genre: "Hip-hop",
    songs: ["Smoke Over the Ridge", "Call and Answer", "Watchtower", "Embers", "Dawn Shift", "Relay"],
  },
];

const base = (id: string, title: string, artist: string, album: string): Track => {
  const h = hash(`${title}${artist}`);
  return {
    id,
    title,
    artist,
    album,
    duration_sec: 148 + (h % 140),
    source: "library",
    in_library: true,
    is_preview: false,
    is_starred: false,
    play_count: h % 23,
    bpm: 72 + (h % 80),
    artwork_url: demoCover(album),
  };
};

const albumId = (index: number) => `alb-${index + 1}`;
const artistId = (name: string) => `art-${name.toLowerCase().replace(/[^a-z]+/g, "-")}`;

export const DEMO_LIBRARY_TRACKS: Track[] = ALBUM_SEEDS.flatMap((seed, a) =>
  seed.songs.map((title, i) => {
    const n = ALBUM_SEEDS.slice(0, a).reduce((sum, s) => sum + s.songs.length, 0) + i + 1;
    const h = hash(title);
    return {
      ...base(`demo-${n}`, title, seed.artist, seed.title),
      album_id: albumId(a),
      artist_id: artistId(seed.artist),
      year: seed.year,
      genre: seed.genre,
      track_number: i + 1,
      is_starred: h % 4 === 0 || n <= 2,
      reason: h % 5 === 0 ? "Played often lately" : null,
      added_at: new Date(Date.UTC(2026, (a * 7 + 3) % 11, 1 + (h % 27))).toISOString(),
    };
  })
);

const discoverySeeds: Array<[string, string, string]> = [
  ["Glass Orchard", "Juniper Static", "Antennae"],
  ["Tangerine Hours", "Atlas Moreau", "Longitude"],
  ["Underwater Radio", "Velvet Transit", "Platform Nine"],
  ["Stillwater", "Nadia Korr", "Harvest Moon Motel"],
  ["Paper Crown", "Juniper Static", "Antennae"],
  ["Second Sunrise", "Atlas Moreau", "Longitude"],
  ["Parking Lot Stars", "Velvet Transit", "Platform Nine"],
  ["Wool and Wire", "Nadia Korr", "Harvest Moon Motel"],
  ["Little Engine", "Cassius Lune", "Tin Roof"],
  ["Ribbon Road", "Marisol Penn", "Daylight Savings"],
  ["Almost Autumn", "Cassius Lune", "Tin Roof"],
  ["Night Bloom", "Marisol Penn", "Daylight Savings"],
];

export const DEMO_DISCOVERY_TRACKS: Track[] = discoverySeeds.map(([title, artist, album], i) => ({
  ...base(`ext:demo:${9001 + i}`, title, artist, album),
  source: "discovery",
  in_library: false,
  play_count: 0,
  year: 2026,
  reason: `Close to ${ALBUM_SEEDS[i % ALBUM_SEEDS.length].artist}`,
}));

export const DEMO_ALBUMS: AlbumCard[] = ALBUM_SEEDS.map((seed, i) => ({
  id: albumId(i),
  title: seed.title,
  artist: seed.artist,
  year: seed.year,
  song_count: seed.songs.length,
  genre: seed.genre,
  artwork_url: demoCover(seed.title),
  created: new Date(Date.UTC(2026, (i * 7 + 3) % 11, 12)).toISOString(),
  play_count: hash(seed.title) % 60,
}));

export const DEMO_ARTISTS: ArtistCard[] = [...new Set(ALBUM_SEEDS.map((s) => s.artist))].map((name) => ({
  id: artistId(name),
  name,
  reason: "In your library",
  artwork_url: demoCover(`${name} portrait`),
  in_library: true,
  album_count: ALBUM_SEEDS.filter((s) => s.artist === name).length,
}));

const RECOMMENDED_ARTISTS: ArtistCard[] = [
  ["Juniper Static", "Because you play The Quiet Harbours"],
  ["Atlas Moreau", "Close to Marlowe Vale"],
  ["Velvet Transit", "Often played after Paper Lanterns"],
  ["Nadia Korr", "Close to Ines Oduya"],
  ["Cassius Lune", "Close to Kofi Brightwater"],
  ["Marisol Penn", "Close to Tamsin Reyes"],
].map(([name, reason]) => ({
  id: artistId(name),
  name,
  reason,
  artwork_url: demoCover(`${name} portrait`),
  in_library: false,
}));

const byArtist = (name: string) =>
  DEMO_LIBRARY_TRACKS.filter((t) => t.artist === name);

export function demoAlbumTracks(id: string): Track[] {
  // A release is not in the library; its songs come from the release itself.
  if (DEMO_RELEASES.some((r) => r.id === id)) return demoAlbumDetail(id).tracks;
  return DEMO_LIBRARY_TRACKS.filter((t) => t.album_id === id);
}

const PLAYLIST_SEEDS: Array<[string, string, number[]]> = [
  ["pl-1", "Morning kitchen", [2, 9, 10, 15, 22, 30, 41, 44, 52, 60]],
  ["pl-2", "Long drive", [29, 30, 31, 33, 34, 1, 4, 24, 26, 62, 70, 72, 74, 75]],
  ["pl-3", "Rain on the window", [1, 3, 36, 37, 38, 39, 40, 49, 50, 51]],
  ["pl-4", "Out running", [24, 25, 27, 43, 44, 45, 46, 68]],
  ["pl-5", "Dinner with friends", [8, 11, 16, 17, 35, 56, 57]],
];

export function demoPlaylistTracks(id: string): Track[] {
  const seed = PLAYLIST_SEEDS.find(([playlist]) => playlist === id);
  return (seed?.[2] ?? []).map((n) => DEMO_LIBRARY_TRACKS[(n - 1) % DEMO_LIBRARY_TRACKS.length]);
}

export const DEMO_PLAYLISTS: PlaylistSummary[] = PLAYLIST_SEEDS.map(([id, name], index) => {
  const tracks = demoPlaylistTracks(id);
  return {
    id,
    name,
    songCount: tracks.length,
    durationSec: tracks.reduce((sum, t) => sum + t.duration_sec, 0),
    artworkUrl: tracks[0]?.artwork_url ?? null,
    changed: new Date(Date.UTC(2026, 11, 24 - index * 3)).toISOString(),
  };
});

const covers = (tracks: Track[]) =>
  [...new Set(tracks.map((t) => t.artwork_url).filter((u): u is string => Boolean(u)))].slice(0, 4);

const mix = (id: string, title: string, subtitle: string, tracks: Track[], reason: string): MixCard => ({
  id,
  title,
  subtitle,
  accent_hex: "#7C3AED",
  track_count: 25,
  artwork_urls: covers(tracks),
  badge: "",
  reason,
});

export const DEMO_MIXES: MixCard[] = [
  mix("supermix", "Supermix", "The Quiet Harbours, Marlowe Vale and more", DEMO_LIBRARY_TRACKS, "What you play most, with a few new songs"),
  mix("discover-mix", "Discover Mix", "Juniper Static, Atlas Moreau and more", DEMO_DISCOVERY_TRACKS, "Songs you have not heard, close to what you like"),
  mix("replay-mix", "Replay Mix", "Songs you keep coming back to", DEMO_LIBRARY_TRACKS.slice(20), "Your most played songs"),
  mix("new-releases", "New Release Mix", "Out this month", DEMO_DISCOVERY_TRACKS.slice(4), "Recent releases from artists you know"),
  mix("time-mix", "Evening Mix", "Slower songs for the end of the day", DEMO_LIBRARY_TRACKS.slice(36), "What you tend to play after six"),
  mix("artist-mix-0", "Marlowe Vale Mix", "Marlowe Vale and similar artists", byArtist("Marlowe Vale"), "Built around one artist"),
];

/** Named like the server names them, with the first artists below. */
const discovery = (id: string, title: string, tracks: Track[], reason: string): MixCard => ({
  ...mix(id, title, `${[...new Set(tracks.map((t) => t.artist))].slice(0, 3).join(", ")} and more`, tracks, reason),
  kind: "discovery",
});

/** Playlists of songs that are not in the library. */
export const DEMO_DISCOVERY_MIXES: MixCard[] = [
  discovery("weekly-finds", "Weekly Finds", DEMO_DISCOVERY_TRACKS, "New songs from every corner of your taste"),
  discovery("around-0", "If you like The Quiet Harbours", DEMO_DISCOVERY_TRACKS.slice(2), "New songs close to what you love right now"),
  discovery("small-artists", "Small Artists", DEMO_DISCOVERY_TRACKS.slice(8), "New songs by artists with few listeners"),
];

const release = (i: number, title: string, artist: string, kind: string, days: number): Release => ({
  id: `ext:demo:rel-${i}`,
  title,
  artist,
  kind,
  release_date: new Date(Date.UTC(2026, 11, 24 - days)).toISOString().slice(0, 10),
  artwork_url: demoCover(title),
  track_count: kind === "single" ? 1 : kind === "ep" ? 4 : 10,
  in_library: false,
});

export const DEMO_RELEASES: Release[] = [
  release(1, "Winter Ferry", "The Quiet Harbours", "single", 2),
  release(2, "Kettle and Key", "Marlowe Vale", "ep", 6),
  release(3, "Longitude", "Atlas Moreau", "album", 9),
  release(4, "Antennae", "Juniper Static", "album", 12),
  release(5, "Porch Light", "Tamsin Reyes", "single", 15),
  release(6, "Platform Nine", "Velvet Transit", "album", 21),
  release(7, "Ash and Amber", "Night Orchard", "ep", 26),
];

export const DEMO_LISTENING_PULSE: ListeningPulse = {
  headline: "",
  subheadline: "",
  time_bucket: "evening",
  time_label: "Evening",
  total_plays_7d: 0,
  minutes_listened_7d: 0,
  completion_rate: 0,
  top_artists: [],
  top_genres: [],
  top_tracks: [],
  vibe_breakdown: {},
};

const search = (
  id: string,
  kind: "recent" | "artist" | "track" | "vibe" | "genre",
  title: string,
  subtitle: string,
  query: string,
  artwork?: string
) => ({ id, kind, title, subtitle, query, artwork_url: artwork ?? null });

export const DEMO_SEARCH_HOME: SearchHomeResponse = {
  recent_searches: [
    search("r-1", "recent", "Marlowe Vale", "Artist", "Marlowe Vale"),
    search("r-2", "recent", "harbour lights", "Search", "Harbour Lights"),
    search("r-3", "recent", "lighthouse", "Search", "Lighthouse"),
    search("r-4", "recent", "Ines Oduya", "Artist", "Ines Oduya"),
  ],
  for_you_artists: RECOMMENDED_ARTISTS,
  suggested_queries: [
    search("s-1", "artist", "Juniper Static", "New to you", "Juniper Static", demoCover("Juniper Static portrait")),
    search("s-2", "track", "Ferry at Six", "The Quiet Harbours", "Ferry at Six", demoCover("Harbour Lights")),
    search("s-3", "artist", "Kofi Brightwater", "You play this often", "Kofi Brightwater", demoCover("Kofi Brightwater portrait")),
    search("s-4", "track", "Public Pool", "Tamsin Reyes", "Public Pool", demoCover("Borrowed Summer")),
  ],
  vibe_tiles: ["Chill", "Energize", "Focus", "Late Night", "Workout"].map((name, i) =>
    search(`m-${i}`, "vibe", name, "Mood", name)
  ),
};

const dial = (
  id: string,
  kind: "album" | "playlist" | "track" | "mix",
  title: string,
  subtitle: string,
  artwork: string | null | undefined,
  target: string,
  tracks: Track[] = []
) => ({ id, kind, title, subtitle, artwork_url: artwork ?? null, target_id: target, tracks });

export const DEMO_HOME_FEED: HomeFeed = {
  mood: "All",
  moods: ["All", "Chill", "Energize", "Discover"],
  speed_dial: [
    dial("sd-1", "album", "Night Kitchen", "Marlowe Vale", DEMO_ALBUMS[1].artwork_url, "alb-2"),
    dial("sd-2", "playlist", "Long drive", "14 songs", DEMO_PLAYLISTS[1].artworkUrl, "pl-2"),
    dial("sd-3", "track", "Low Tide", "The Quiet Harbours", DEMO_LIBRARY_TRACKS[0].artwork_url, "demo-1", [DEMO_LIBRARY_TRACKS[0]]),
    dial("sd-4", "album", "Borrowed Summer", "Tamsin Reyes", DEMO_ALBUMS[7].artwork_url, "alb-8"),
    dial("sd-5", "playlist", "Morning kitchen", "10 songs", DEMO_PLAYLISTS[0].artworkUrl, "pl-1"),
    dial("sd-6", "album", "Small Hours", "Ines Oduya", DEMO_ALBUMS[2].artwork_url, "alb-3"),
    dial("sd-7", "track", "Cold Start", "Kofi Brightwater", DEMO_LIBRARY_TRACKS[29].artwork_url, "demo-30", [DEMO_LIBRARY_TRACKS[29]]),
    dial("sd-8", "album", "Orchard Tapes", "Night Orchard", DEMO_ALBUMS[6].artwork_url, "alb-7"),
  ],
  quick_picks: [1, 9, 17, 24, 30, 37, 43, 50, 57, 62, 68, 74].map(
    (n) => DEMO_LIBRARY_TRACKS[(n - 1) % DEMO_LIBRARY_TRACKS.length]
  ),
  made_for_you: [...DEMO_MIXES, ...DEMO_DISCOVERY_MIXES],
  listen_again: DEMO_ALBUMS.slice(0, 8),
  recommended_artists: RECOMMENDED_ARTISTS,
  new_in_library: [...DEMO_ALBUMS].reverse().slice(0, 8),
  worth_saving: DEMO_DISCOVERY_TRACKS.slice(0, 5),
  new_releases: DEMO_RELEASES,
};

export const DEMO_LYRICS: LyricsResponse = {
  title: "",
  artist: "",
  synced: true,
  source: "demo",
  lines: [
    "The kettle hums before the street is up",
    "A grey light leaning on the window frame",
    "You left your sweater on the kitchen chair",
    "I leave it there and call it by your name",
    "Oh, keep the porch lamp burning",
    "Keep it low, keep it slow",
    "Somewhere a ferry is turning",
    "And I know, and I know",
    "The radiator knocks a little tune",
    "We never learned the words but sang along",
    "Half of the evening folded on the floor",
    "The other half still humming like a song",
    "Oh, keep the porch lamp burning",
    "Keep it low, keep it slow",
    "Somewhere a ferry is turning",
    "And I know it's time to go",
  ].map((text, i) => ({ time_ms: i * 9000, text })),
};

export function demoAlbumDetail(id: string): AlbumDetail {
  const owned = DEMO_ALBUMS.find((a) => a.id === id);
  if (owned) {
    return {
      id,
      title: owned.title,
      artist: owned.artist,
      kind: "album",
      year: owned.year,
      artwork_url: owned.artwork_url,
      genre: owned.genre,
      in_library: true,
      tracks: demoAlbumTracks(id),
    };
  }
  const found = DEMO_RELEASES.find((r) => r.id === id) ?? DEMO_RELEASES[0];
  const songs = ["Opening Credits", "Winter Ferry", "Kettle and Key", "Porch Light", "Slow Return", "Amber", "Lantern Hill", "Thaw", "Afterglow", "Closing Time"];
  return {
    id: found.id,
    title: found.title,
    artist: found.artist,
    kind: found.kind,
    release_date: found.release_date,
    year: 2026,
    artwork_url: found.artwork_url,
    in_library: false,
    tracks: songs.slice(0, found.track_count).map((title, i) => ({
      ...base(`ext:demo:${found.id}-${i}`, title, found.artist, found.title),
      source: "discovery" as const,
      in_library: false,
      play_count: 0,
      track_number: i + 1,
    })),
  };
}

const LIKED_FROM = Date.UTC(2026, 11, 24) / 1000;
const likedDaysAgo = (days: number) => LIKED_FROM - days * 86_400;

export const DEMO_LIKED_TRACKS: Track[] = DEMO_LIBRARY_TRACKS.filter((t) => t.is_starred)
  .reverse()
  .map((t, i) => ({ ...t, liked_at: likedDaysAgo(i) }));

export const DEMO_LIKED_ALBUMS: AlbumCard[] = [
  DEMO_ALBUMS[7],
  { ...DEMO_RELEASES[0], song_count: DEMO_RELEASES[0].track_count, year: 2026 },
  DEMO_ALBUMS[1],
  DEMO_ALBUMS[4],
].map((album, i) => ({ ...album, liked_at: likedDaysAgo(i * 2) }));

export function demoArtistSongs(name: string): ArtistSongList {
  const outside = DEMO_DISCOVERY_TRACKS.filter((t) => t.artist === name);
  const owned = [...byArtist(name)].sort((a, b) => (b.play_count ?? 0) - (a.play_count ?? 0));
  const songs = [...outside, ...owned];
  return { name, songs, total: songs.length, complete: true };
}

export function demoArtistProfile(name: string): ArtistProfile {
  const owned = byArtist(name);
  const outside = DEMO_DISCOVERY_TRACKS.filter((t) => t.artist === name);
  const releases = DEMO_RELEASES.filter((r) => r.artist === name);
  const albums: Release[] = DEMO_ALBUMS.filter((a) => a.artist === name).map((a) => ({
    id: a.id,
    title: a.title,
    artist: a.artist,
    kind: "album",
    release_date: `${a.year}-03-14`,
    artwork_url: a.artwork_url,
    track_count: a.song_count,
    in_library: true,
  }));
  return {
    name,
    picture_url: demoCover(`${name} portrait`),
    genres: [...new Set(owned.map((t) => t.genre).filter((g): g is string => Boolean(g)))],
    fans: 1200 + (hash(name) % 40000),
    in_library: owned.length > 0,
    blocked: false,
    plays: owned.reduce((sum, t) => sum + (t.play_count ?? 0), 0),
    library_tracks: owned,
    top_tracks: outside.length ? outside : owned.slice(0, 5),
    releases: [...releases, ...albums],
    related_artists: RECOMMENDED_ARTISTS.filter((a) => a.name !== name).slice(0, 5),
  };
}

export function demoStats(range: StatsRange): ListeningStats {
  const length = range === "week" ? 7 : range === "month" ? 30 : range === "year" ? 365 : 540;
  const days = Array.from({ length }, (_, i) => {
    const date = new Date(Date.UTC(2026, 11, 26 - (length - 1 - i))).toISOString().slice(0, 10);
    const h = hash(`${date}-listening`);
    const minutes = h % 9 === 0 ? 0 : 12 + (h % 96);
    return { date, minutes, plays: Math.round(minutes / 3.4) };
  });
  const minutes = days.reduce((sum, d) => sum + d.minutes, 0);
  const plays = days.reduce((sum, d) => sum + d.plays, 0);
  const share = (rank: number) => Math.max(1, Math.round(plays / (rank + 6)));
  const entries = (
    list: Array<{ name: string; subtitle?: string; artwork_url?: string | null; track?: Track }>
  ): StatsEntry[] =>
    list.map((item, i) => ({ ...item, plays: share(i), minutes: Math.round(share(i) * 3.4) }));
  return {
    range,
    plays,
    minutes,
    previous_minutes: range === "all" ? null : Math.round(minutes * 0.86),
    distinct_tracks: Math.min(plays, DEMO_LIBRARY_TRACKS.length),
    distinct_artists: DEMO_ARTISTS.length,
    new_artists: range === "week" ? 2 : 6,
    finished_share: 0.78,
    streak_days: 12,
    days,
    hours: [2, 1, 0, 0, 0, 1, 6, 22, 31, 18, 12, 14, 26, 19, 11, 13, 21, 38, 47, 52, 44, 33, 18, 7],
    top_tracks: entries(
      [2, 9, 30, 17, 44, 1, 57, 68].map((n) => {
        const track = DEMO_LIBRARY_TRACKS[n - 1];
        return { name: track.title, subtitle: track.artist, artwork_url: track.artwork_url, track };
      })
    ),
    top_artists: entries(
      DEMO_ARTISTS.map((a) => ({ name: a.name, artwork_url: a.artwork_url })).slice(0, 8)
    ),
    top_genres: entries(
      [...new Set(ALBUM_SEEDS.map((s) => s.genre))].slice(0, 8).map((name) => ({ name }))
    ),
  };
}

export const DEMO_REMOTE_STATE: RemotePlaybackState = {
  device_id: "demo-phone",
  device_name: "Kitchen phone",
  queue: DEMO_LIBRARY_TRACKS.slice(7, 15),
  index: 2,
  position_sec: 74,
  is_playing: false,
  context_label: "Night Kitchen",
  updated_at: Math.floor(Date.UTC(2026, 11, 26, 12) / 1000),
};
