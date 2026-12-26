import { Play, Search } from "lucide-react";
import {
  useDownloads,
  useLibrary,
  usePageState,
  usePlaybackActions,
  useRouter,
  useTrackActions,
} from "../state/CadenceContext";
import type { Track } from "../types/cadence";
import { Artwork } from "./Artwork";
import { TrackRow } from "./TrackRow";

type Segment = "playlists" | "albums" | "artists" | "liked" | "offline";

export function LibraryView() {
  const {
    playlists,
    sortedAlbums: albums,
    sortedArtists: artists,
    starredTracks,
  } = useLibrary();
  const { cachedTracks } = useDownloads();
  const { deletedTrackIds } = useTrackActions();
  const { navigate } = useRouter();
  const { playTracks, playTrackAndStartRadio, playArtistRadio } = usePlaybackActions();

  const [segment, setSegment] = usePageState<Segment>("tab", "playlists");
  const [filterText, setFilterText] = usePageState("filter", "");
  const q = filterText.trim().toLowerCase();

  const filteredPlaylists = q
    ? playlists.filter((p) => p.name.toLowerCase().includes(q))
    : playlists;
  const filteredAlbums = q
    ? albums.filter(
        (a) => a.title.toLowerCase().includes(q) || a.artist.toLowerCase().includes(q)
      )
    : albums;
  const filteredArtists = q
    ? artists.filter((a) => a.name.toLowerCase().includes(q))
    : artists;
  const filteredStarred = starredTracks.filter(
    (t) =>
      !deletedTrackIds.has(t.id) &&
      (!q || t.title.toLowerCase().includes(q) || t.artist.toLowerCase().includes(q))
  );

  const offlineTrackList: Track[] = cachedTracks
    .filter((c) => !deletedTrackIds.has(c.id))
    .filter((c) => !q || c.title.toLowerCase().includes(q) || c.artist.toLowerCase().includes(q))
    .map((c) => ({
      id: c.id,
      title: c.title,
      artist: c.artist,
      album: c.album,
      duration_sec: c.durationSec,
      artwork_url: c.artworkUrl,
      source: "library",
      in_library: true,
      is_preview: false,
      is_starred: false,
      reason: "Cached on Windows",
    }));

  const segments: Array<{ id: Segment; label: string }> = [
    { id: "playlists", label: "Playlists" },
    { id: "albums", label: "Albums" },
    { id: "artists", label: "Artists" },
    { id: "liked", label: "Liked" },
    { id: "offline", label: `Offline (${cachedTracks.length})` },
  ];

  return (
    <div style={{ "--ambient-tint": "#FF3B5C" } as React.CSSProperties}>
      <div className="ambient-backdrop" />
      <div className="content-container">
        <div className="top-bar">
          <div>
            <div className="kicker">YOUR COLLECTION</div>
            <h1 style={{ margin: "4px 0 0", fontSize: 32, letterSpacing: -0.6 }}>Library</h1>
          </div>

          <div className="search-input-wrap" style={{ minWidth: 280 }}>
            <Search size={16} color="var(--ink-muted)" aria-hidden="true" />
            <input
              type="search"
              className="search-input"
              aria-label={`Filter ${segment}`}
              placeholder={`Filter ${segment}...`}
              value={filterText}
              onChange={(e) => setFilterText(e.target.value)}
            />
          </div>
        </div>

        <div className="mood-bar" role="tablist" aria-label="Library sections">
          {segments.map((s) => (
            <button
              key={s.id}
              type="button"
              role="tab"
              aria-selected={segment === s.id}
              className={`chip${segment === s.id ? " active" : ""}`}
              onClick={() => setSegment(s.id)}
            >
              {s.label}
            </button>
          ))}
        </div>

        {segment === "playlists" &&
          (filteredPlaylists.length === 0 ? (
            <div className="empty-state-card">
              <div className="kicker">PLAYLISTS</div>
              <p className="empty-state-copy">
                {q ? "No playlists match your filter." : "No playlists found in your Navidrome library yet."}
              </p>
            </div>
          ) : (
            <div className="catalog-grid">
              {filteredPlaylists.map((pl) => (
                <button
                  key={pl.id}
                  type="button"
                  className="media-card"
                  style={{ flex: "unset" }}
                  onClick={() => navigate({ view: "playlist", playlist: pl })}
                >
                  <div className="media-card-art">
                    <Artwork src={pl.artworkUrl} alt={pl.name} size={162} radius={12} />
                    <span className="card-play-overlay" aria-hidden="true">
                      <Play size={16} fill="currentColor" />
                    </span>
                  </div>
                  <div className="media-card-title">{pl.name}</div>
                  <div className="media-card-sub">{pl.songCount} tracks</div>
                </button>
              ))}
            </div>
          ))}

        {segment === "albums" &&
          (filteredAlbums.length === 0 ? (
            <div className="empty-state-card">
              <div className="kicker">ALBUMS</div>
              <p className="empty-state-copy">
                {q ? "No albums match your filter." : "No albums found in your Navidrome library yet."}
              </p>
            </div>
          ) : (
            <div className="catalog-grid">
              {filteredAlbums.map((alb) => (
                <button
                  key={alb.id}
                  type="button"
                  className="media-card"
                  style={{ flex: "unset" }}
                  onClick={() => navigate({ view: "album", album: alb })}
                >
                  <div className="media-card-art">
                    <Artwork src={alb.artwork_url} alt={alb.title} size={162} radius={12} />
                    <span className="card-play-overlay" aria-hidden="true">
                      <Play size={16} fill="currentColor" />
                    </span>
                  </div>
                  <div className="media-card-title">{alb.title}</div>
                  <div className="media-card-sub">
                    {alb.year ? `${alb.artist} · ${alb.year}` : alb.artist}
                  </div>
                </button>
              ))}
            </div>
          ))}

        {segment === "artists" &&
          (filteredArtists.length === 0 ? (
            <div className="empty-state-card">
              <div className="kicker">ARTISTS</div>
              <p className="empty-state-copy">
                {q ? "No artists match your filter." : "No artists found in your Navidrome library yet."}
              </p>
            </div>
          ) : (
            <div className="catalog-grid">
              {filteredArtists.map((art) => (
                <button
                  key={art.id}
                  type="button"
                  className="artist-card"
                  style={{ flex: "unset" }}
                  onClick={() => void playArtistRadio(art.name, "familiar")}
                >
                  <Artwork src={art.artwork_url} alt={art.name} size={114} circle />
                  <div className="media-card-title" style={{ width: "100%" }}>
                    {art.name}
                  </div>
                  <div className="media-card-sub">Start Artist Mix</div>
                </button>
              ))}
            </div>
          ))}

        {segment === "liked" && (
          <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
            {filteredStarred.length === 0 ? (
              <p style={{ color: "var(--ink-secondary)" }}>No liked tracks match your filter yet.</p>
            ) : (
              filteredStarred.map((track, idx) => (
                <TrackRow
                  key={track.id}
                  track={track}
                  onPlay={() =>
                    playTracks(filteredStarred, idx, { contextTitle: "Liked Songs" })
                  }
                  onStartRadio={() => void playTrackAndStartRadio(track)}
                />
              ))
            )}
          </div>
        )}

        {segment === "offline" && (
          <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
            {offlineTrackList.length === 0 ? (
              <p style={{ color: "var(--ink-secondary)" }}>
                No tracks cached on this Windows device yet. Open any song or album menu and choose Cache Offline.
              </p>
            ) : (
              offlineTrackList.map((track, idx) => (
                <TrackRow
                  key={track.id}
                  track={track}
                  onPlay={() =>
                    playTracks(offlineTrackList, idx, { contextTitle: "Windows Offline Cache" })
                  }
                />
              ))
            )}
          </div>
        )}
      </div>
    </div>
  );
}
