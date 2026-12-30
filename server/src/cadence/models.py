"""Pydantic data contracts shared across API endpoints and engines."""

import math
from typing import Annotated, Any, Literal

from pydantic import BaseModel, BeforeValidator, Field

from cadence import __version__


def _whole_seconds(value: Any) -> Any:
    """Accept the fractional lengths audio players report (213.44 becomes 213)."""
    if isinstance(value, float):
        return round(value) if math.isfinite(value) else 0
    return value


WholeSeconds = Annotated[int, BeforeValidator(_whole_seconds)]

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
    features: list[str] = Field(default_factory=list)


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
    duration_sec: WholeSeconds = 0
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
    gain_db: float | None = None
    album_id: str | None = None
    artist_id: str | None = None
    track_number: int | None = None
    disc_number: int | None = None
    liked_at: int | None = None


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
    in_library: bool = True
    liked_at: int | None = None


class ArtistCardDTO(BaseModel):
    id: str
    name: str
    reason: str
    artwork_url: str | None = None
    in_library: bool = False
    seed_artist: str | None = None


class ReleaseDTO(BaseModel):
    """An album, EP or single from the open catalog."""

    id: str
    title: str
    artist: str
    kind: str = "album"
    release_date: str
    artwork_url: str | None = None
    track_count: int = 0
    in_library: bool = False


class AlbumDetailResponse(BaseModel):
    id: str
    title: str
    artist: str
    kind: str = "album"
    release_date: str | None = None
    year: int | None = None
    artwork_url: str | None = None
    genre: str | None = None
    in_library: bool = False
    tracks: list[TrackDTO] = Field(default_factory=list)
    is_starred: bool = False


class ArtistProfileResponse(BaseModel):
    name: str
    picture_url: str | None = None
    genres: list[str] = Field(default_factory=list)
    fans: int = 0
    in_library: bool = False
    blocked: bool = False
    plays: int = 0
    library_tracks: list[TrackDTO] = Field(default_factory=list)
    top_tracks: list[TrackDTO] = Field(default_factory=list)
    releases: list[ReleaseDTO] = Field(default_factory=list)
    related_artists: list[ArtistCardDTO] = Field(default_factory=list)


class ArtistSongsResponse(BaseModel):
    name: str
    songs: list[TrackDTO] = Field(default_factory=list)
    total: int = 0
    complete: bool = True


class LikesResponse(BaseModel):
    """Everything the listener liked, the latest first."""

    songs: list[TrackDTO] = Field(default_factory=list)
    albums: list[AlbumCardDTO] = Field(default_factory=list)


class ReleasesResponse(BaseModel):
    releases: list[ReleaseDTO] = Field(default_factory=list)


FeedbackKind = Literal["track", "artist"]


class FeedbackRequest(BaseModel):
    """Stop playing one song, or everything by one artist."""

    kind: FeedbackKind
    track: TrackDTO | None = None
    artist: str | None = Field(default=None, max_length=200)


class FeedbackItemDTO(BaseModel):
    kind: FeedbackKind
    key: str
    label: str
    subtitle: str | None = None
    artwork_url: str | None = None
    created_at: int


class FeedbackResponse(BaseModel):
    items: list[FeedbackItemDTO] = Field(default_factory=list)


class PlaybackStateRequest(BaseModel):
    """What one device is playing, so another can carry on."""

    device_id: str = Field(min_length=1, max_length=80)
    device_name: str = Field(min_length=1, max_length=60)
    queue: list[TrackDTO] = Field(max_length=200)
    index: int = Field(ge=0)
    position_sec: float = Field(default=0.0, ge=0.0)
    is_playing: bool = False
    context_label: str | None = Field(default=None, max_length=120)
    radio_session_id: str | None = Field(default=None, max_length=64)
    updated_at: int = Field(ge=0)


class PlaybackStateResponse(BaseModel):
    state: PlaybackStateRequest | None = None


class PlaylistCreateRequest(BaseModel):
    name: str = Field(min_length=1, max_length=120)
    track_ids: list[str] = Field(default_factory=list, max_length=500)


class PlaylistAddRequest(BaseModel):
    track_ids: list[str] = Field(min_length=1, max_length=500)


class PlaylistChangeResponse(BaseModel):
    playlist_id: str
    added: int = 0
    already_there: int = 0
    failed: list[str] = Field(default_factory=list)


StatsRange = Literal["week", "month", "year", "all"]


class StatsEntryDTO(BaseModel):
    name: str
    subtitle: str | None = None
    artwork_url: str | None = None
    plays: int = 0
    minutes: int = 0
    track: TrackDTO | None = None


class StatsDayDTO(BaseModel):
    date: str
    minutes: int = 0
    plays: int = 0


class StatsResponse(BaseModel):
    range: StatsRange
    plays: int = 0
    minutes: int = 0
    previous_minutes: int | None = None
    distinct_tracks: int = 0
    distinct_artists: int = 0
    new_artists: int = 0
    finished_share: float | None = None
    streak_days: int = 0
    days: list[StatsDayDTO] = Field(default_factory=list)
    hours: list[int] = Field(default_factory=lambda: [0] * 24)
    top_artists: list[StatsEntryDTO] = Field(default_factory=list)
    top_tracks: list[StatsEntryDTO] = Field(default_factory=list)
    top_genres: list[StatsEntryDTO] = Field(default_factory=list)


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
    new_releases: list[ReleaseDTO] = Field(default_factory=list)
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


class StarAlbumRequest(BaseModel):
    album_id: str = Field(min_length=1)
    starred: bool = True


class StarAlbumResponse(BaseModel):
    album_id: str
    starred: bool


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
    duration_sec: WholeSeconds = Field(default=0, ge=0)
    local_hour: int | None = Field(default=None, ge=0, le=23)
    mood: str | None = None
    event_id: str | None = Field(default=None, max_length=64)
    occurred_at: int | None = Field(default=None, ge=0)
    device: str | None = Field(default=None, max_length=60)


class ListeningEventBatchRequest(BaseModel):
    """Events a client kept while it was offline, oldest first."""

    events: list[ListeningEventRequest] = Field(min_length=1, max_length=200)


class ListeningEventBatchResponse(BaseModel):
    recorded: int


class ListeningEventResponse(BaseModel):
    status: Literal["recorded"] = "recorded"
    event_id: int


class SearchHistoryRequest(BaseModel):
    query: str = Field(min_length=1, max_length=120)
    kind: SmartSearchKind = "recent"
    artwork_url: str | None = None
    subtitle: str | None = None
