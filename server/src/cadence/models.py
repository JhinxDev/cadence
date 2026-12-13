"""Pydantic data contracts shared across API endpoints and engines."""

from typing import Literal

from pydantic import BaseModel, Field

from cadence import __version__

RadioMode = Literal["familiar", "balanced", "discover"]
MixStyle = Literal["natural", "deep_cuts", "upbeat", "chill"]
TrackSource = Literal["library", "discovery"]
ListeningEventType = Literal[
    "play_start",
    "play_complete",
    "skip",
    "save",
    "star",
    "unstar",
    "radio_seed",
]
SmartSearchKind = Literal["recent", "artist", "track", "vibe", "genre"]


class CapabilitiesResponse(BaseModel):
    service: str = "cadence"
    version: str = __version__
    mode: str = "companion"
    provider: str = "preview"
    discovery_enabled: bool = True
    full_discovery_streaming: bool = False
    save_to_library_enabled: bool = False
    library_delete_enabled: bool = False
    lyrics_enabled: bool = True
    subsonic_proxy_enabled: bool = True


class LoginRequest(BaseModel):
    username: str = Field(min_length=1)
    password: str = Field(min_length=1)


class LoginResponse(BaseModel):
    token: str
    username: str
    expires_at: int
    capabilities: CapabilitiesResponse


class TrackDTO(BaseModel):
    id: str
    title: str
    artist: str
    album: str = ""
    duration_sec: int = 0
    artwork_url: str | None = None
    source: TrackSource = "library"
    in_library: bool = True
    is_preview: bool = False
    is_starred: bool = False
    reason: str | None = None
    navidrome_id: str | None = None
    year: int | None = None
    genre: str | None = None
    bpm: float | None = None
    preview_url: str | None = None
    deezer_id: str | None = None
    isrc: str | None = None
    play_count: int | None = None
    match_score: int | None = None
    affinity_label: str | None = None


class SpeedDialItemDTO(BaseModel):
    id: str
    kind: Literal["album", "playlist", "track", "mix"]
    title: str
    subtitle: str
    artwork_url: str | None = None
    target_id: str
    tracks: list[TrackDTO] = Field(default_factory=list)
    badge: str | None = None
    reason: str | None = None


class MixCardDTO(BaseModel):
    id: str
    title: str
    subtitle: str
    accent_hex: str
    track_count: int
    mood: str | None = None
    artwork_urls: list[str] = Field(default_factory=list)
    badge: str = "MADE FOR YOU"
    kind: str = "editorial"
    reason: str | None = None
    featured_artists: list[str] = Field(default_factory=list)
    updated_label: str | None = None


class AlbumCardDTO(BaseModel):
    id: str
    title: str
    artist: str
    year: int | None = None
    song_count: int = 0
    artwork_url: str | None = None


class ArtistCardDTO(BaseModel):
    id: str
    name: str
    reason: str
    artwork_url: str | None = None
    in_library: bool = False
    seed_artist: str | None = None


class ListeningPulseDTO(BaseModel):
    headline: str
    subheadline: str
    time_bucket: str = "evening"
    time_label: str = "Evening"
    total_plays_7d: int = 0
    minutes_listened_7d: int = 0
    completion_rate: float = 0.0
    top_artists: list[ArtistCardDTO] = Field(default_factory=list)
    top_genres: list[str] = Field(default_factory=list)
    top_tracks: list[TrackDTO] = Field(default_factory=list)
    vibe_breakdown: dict[str, int] = Field(default_factory=dict)


class HomeFeedResponse(BaseModel):
    mood: str = "All"
    moods: list[str]
    speed_dial: list[SpeedDialItemDTO]
    quick_picks: list[TrackDTO]
    made_for_you: list[MixCardDTO]
    listen_again: list[AlbumCardDTO]
    recommended_artists: list[ArtistCardDTO]
    new_in_library: list[AlbumCardDTO]
    worth_saving: list[TrackDTO] = Field(default_factory=list)
    listening_pulse: ListeningPulseDTO | None = None
    generated_at: int | None = None
    time_bucket: str | None = None


class MixDetailResponse(BaseModel):
    mix: MixCardDTO
    tracks: list[TrackDTO]
    mode: RadioMode = "balanced"
    style: MixStyle = "natural"
    library_ratio: float = 0.5
    insights_note: str | None = None
    generated_at: int | None = None


class RadioStartRequest(BaseModel):
    seed_track: TrackDTO | None = None
    seed_artist: str | None = None
    mood: str | None = None
    mode: RadioMode = "balanced"
    count: int = Field(default=20, ge=5, le=50)


class RadioNextRequest(BaseModel):
    session_id: str
    mode: RadioMode | None = None
    count: int = Field(default=15, ge=5, le=50)
    replace: bool = False


class RadioResponse(BaseModel):
    session_id: str
    mode: RadioMode
    seed_label: str
    tracks: list[TrackDTO]
    mode_tracks: dict[RadioMode, list[TrackDTO]] = Field(default_factory=dict)


class SearchResponse(BaseModel):
    query: str
    library_tracks: list[TrackDTO]
    discovery_tracks: list[TrackDTO]
    library_albums: list[AlbumCardDTO]
    artists: list[ArtistCardDTO]


class SearchSuggestResponse(BaseModel):
    query: str
    suggestions: list[str]
    top_tracks: list[TrackDTO]
    top_artists: list[ArtistCardDTO]


class LyricsLineDTO(BaseModel):
    time_ms: int | None = None
    text: str


class LyricsResponse(BaseModel):
    title: str
    artist: str
    synced: bool = False
    source: str = "none"
    lines: list[LyricsLineDTO] = Field(default_factory=list)
    plain_text: str | None = None


class SaveTrackRequest(BaseModel):
    track_id: str
    star: bool = False


class SaveTrackResponse(BaseModel):
    status: Literal["saved", "already_in_library"]
    track_id: str
    navidrome_id: str | None = None
    file_path: str | None = None


class DeleteTrackResponse(BaseModel):
    status: Literal["deleted"] = "deleted"
    track_id: str
    deleted_path: str | None = None


class StarTrackRequest(BaseModel):
    track_id: str
    starred: bool = True
    auto_save: bool = False


class StarTrackResponse(BaseModel):
    track_id: str
    starred: bool
    saved_navidrome_id: str | None = None


class PrefetchRequest(BaseModel):
    track_ids: list[str] = Field(default_factory=list, max_length=10)


class SmartSearchItemDTO(BaseModel):
    id: str
    kind: SmartSearchKind
    title: str
    subtitle: str
    query: str
    artwork_url: str | None = None
    icon_name: str | None = None
    accent_hex: str | None = None
    badge: str | None = None
    track: TrackDTO | None = None
    artist_name: str | None = None


class SearchHomeResponse(BaseModel):
    recent_searches: list[SmartSearchItemDTO] = Field(default_factory=list)
    for_you_artists: list[ArtistCardDTO] = Field(default_factory=list)
    suggested_queries: list[SmartSearchItemDTO] = Field(default_factory=list)
    vibe_tiles: list[SmartSearchItemDTO] = Field(default_factory=list)


class ListeningEventRequest(BaseModel):
    track: TrackDTO
    event_type: ListeningEventType
    listened_sec: float = Field(default=0.0, ge=0.0)
    duration_sec: int = Field(default=0, ge=0)
    local_hour: int | None = Field(default=None, ge=0, le=23)
    mood: str | None = None


class ListeningEventResponse(BaseModel):
    status: Literal["recorded"] = "recorded"
    event_id: int


class SearchHistoryRequest(BaseModel):
    query: str = Field(min_length=1, max_length=120)
    kind: SmartSearchKind = "recent"
    artwork_url: str | None = None
    subtitle: str | None = None
