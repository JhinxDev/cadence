"""The /api/v1 routes the iPhone and desktop apps use. ``docs/API.md`` describes them."""

from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from fastapi.responses import FileResponse, Response

from cadence.api.streaming import stream
from cadence.auth import UserSession, create_user_session, require_session
from cadence.models import (
    AlbumDetailResponse,
    ArtistProfileResponse,
    ArtistSongsResponse,
    CapabilitiesResponse,
    DeleteTrackResponse,
    FeedbackKind,
    FeedbackRequest,
    FeedbackResponse,
    HomeFeedResponse,
    LikesResponse,
    ListeningEventBatchRequest,
    ListeningEventBatchResponse,
    ListeningEventRequest,
    ListeningEventResponse,
    ListeningPulseDTO,
    LoginRequest,
    LoginResponse,
    LyricsResponse,
    MixDetailResponse,
    MixStyle,
    PlaybackStateRequest,
    PlaybackStateResponse,
    PlaylistAddRequest,
    PlaylistChangeResponse,
    PlaylistCreateRequest,
    PrefetchRequest,
    RadioMode,
    RadioNextRequest,
    RadioResponse,
    RadioStartRequest,
    ReleasesResponse,
    SaveTrackRequest,
    SaveTrackResponse,
    SearchHistoryRequest,
    SearchHomeResponse,
    SearchResponse,
    SearchSuggestResponse,
    StarAlbumRequest,
    StarAlbumResponse,
    StarTrackRequest,
    StarTrackResponse,
    StatsRange,
    StatsResponse,
)
from cadence.services import CadenceService

router = APIRouter(prefix="/api/v1", tags=["cadence"])


def get_service(request: Request) -> CadenceService:
    return request.app.state.service


Service = Annotated[CadenceService, Depends(get_service)]
Session = Annotated[UserSession, Depends(require_session)]
LocalHour = Annotated[int | None, Query(ge=0, le=23)]
SearchText = Annotated[str, Query(min_length=1, max_length=120)]


@router.get("/capabilities")
async def get_capabilities(service: Service) -> CapabilitiesResponse:
    return service.capabilities()


@router.post("/auth/login")
async def login(payload: LoginRequest, service: Service) -> LoginResponse:
    if not await service.navidrome.ping(payload.username, payload.password):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid Navidrome username or password",
        )
    token, expires_at = await create_user_session(
        service.db, service.settings, payload.username, payload.password
    )
    service.engine.warm_home(payload.username, payload.password)
    return LoginResponse(
        token=token,
        username=payload.username,
        expires_at=expires_at,
        capabilities=service.capabilities(),
    )


@router.get("/home")
async def get_home(
    service: Service,
    who: Session,
    mood: str = "All",
    refresh: bool = False,
    local_hour: LocalHour = None,
) -> HomeFeedResponse:
    return await service.home(who, mood=mood, refresh=refresh, local_hour=local_hour)


@router.get("/mixes/{mix_id}")
async def get_mix(
    mix_id: str,
    service: Service,
    who: Session,
    mood: str = "All",
    mode: RadioMode | None = None,
    style: MixStyle = "natural",
    seed: int | None = None,
    refresh: bool = False,
    local_hour: LocalHour = None,
) -> MixDetailResponse:
    return await service.mix(
        who,
        mix_id,
        mood=mood,
        mode=mode,
        style=style,
        refresh=refresh,
        seed=seed,
        local_hour=local_hour,
    )


@router.post("/radio/start")
async def start_radio(payload: RadioStartRequest, service: Service, who: Session) -> RadioResponse:
    return await service.start_radio(who, payload)


@router.post("/radio/next")
async def next_radio(payload: RadioNextRequest, service: Service, who: Session) -> RadioResponse:
    return await service.next_radio(who, payload)


@router.post("/events/play")
async def record_event(
    payload: ListeningEventRequest, service: Service, who: Session
) -> ListeningEventResponse:
    ids = await service.record_events(who, [payload])
    return ListeningEventResponse(event_id=ids[0])


@router.post("/events/batch")
async def record_events(
    payload: ListeningEventBatchRequest, service: Service, who: Session
) -> ListeningEventBatchResponse:
    ids = await service.record_events(who, payload.events)
    return ListeningEventBatchResponse(recorded=len(ids))


@router.get("/insights")
async def get_insights(
    service: Service, who: Session, local_hour: LocalHour = None
) -> ListeningPulseDTO:
    return await service.engine.build_insights(who.username, who.password, local_hour)


@router.get("/stats")
async def get_stats(
    service: Service,
    who: Session,
    range: StatsRange = "week",
    local_hour: LocalHour = None,
) -> StatsResponse:
    return await service.engine.build_stats(who.username, who.password, range, local_hour)


# Search


@router.get("/search/home")
async def get_search_home(
    service: Service, who: Session, local_hour: LocalHour = None
) -> SearchHomeResponse:
    return await service.engine.build_search_home(who.username, who.password, local_hour)


@router.post("/search/history")
async def add_search_history(
    payload: SearchHistoryRequest, service: Service, who: Session
) -> dict[str, str]:
    await service.add_search(who, payload)
    return {"status": "saved"}


@router.delete("/search/history")
async def remove_search_history(
    service: Service, who: Session, q: str | None = None
) -> dict[str, int]:
    return {"deleted": await service.db.delete_search_history(who.username, query=q)}


@router.get("/search/suggest")
async def search_suggest(q: SearchText, service: Service, who: Session) -> SearchSuggestResponse:
    return await service.suggest(who, q)


@router.get("/search")
async def search(q: SearchText, service: Service, who: Session) -> SearchResponse:
    return await service.search(who, q)


@router.get("/lyrics")
async def get_lyrics(
    service: Service,
    who: Session,
    artist: Annotated[str, Query(min_length=1)],
    title: Annotated[str, Query(min_length=1)],
    duration_sec: int | None = None,
) -> LyricsResponse:
    return await service.lyrics(who, artist, title, duration_sec)


# Releases, albums and artists


@router.get("/releases")
async def get_releases(
    service: Service, who: Session, days: Annotated[int, Query(ge=1, le=365)] = 120
) -> ReleasesResponse:
    return await service.releases(who, days)


@router.get("/albums/{album_id}")
async def get_album(album_id: str, service: Service, who: Session) -> AlbumDetailResponse:
    return await service.album(who, album_id)


@router.get("/artists/profile")
async def get_artist(
    service: Service, who: Session, name: Annotated[str, Query(min_length=1, max_length=200)]
) -> ArtistProfileResponse:
    return await service.artist(who, name)


@router.get("/artists/songs")
async def get_artist_songs(
    service: Service, who: Session, name: Annotated[str, Query(min_length=1, max_length=200)]
) -> ArtistSongsResponse:
    return await service.artist_songs(who, name)


# "Don't play this again"


@router.get("/feedback")
async def get_feedback(service: Service, who: Session) -> FeedbackResponse:
    return await service.feedback(who)


@router.post("/feedback")
async def add_feedback(
    payload: FeedbackRequest, service: Service, who: Session
) -> FeedbackResponse:
    return await service.block(who, payload)


@router.delete("/feedback/{kind}")
async def remove_feedback(
    kind: FeedbackKind,
    service: Service,
    who: Session,
    key: Annotated[str, Query(min_length=1)],
) -> FeedbackResponse:
    return await service.unblock(who, kind, key)


# Carry on from another device


@router.get("/playback/state")
async def get_playback_state(service: Service, who: Session) -> PlaybackStateResponse:
    return await service.playback_state(who)


@router.put("/playback/state")
async def put_playback_state(
    payload: PlaybackStateRequest, service: Service, who: Session
) -> PlaybackStateResponse:
    return await service.set_playback_state(who, payload)


# Audio and covers


@router.get("/stream/{track_id}")
async def stream_track(
    track_id: str,
    request: Request,
    service: Service,
    who: Session,
    max_bitrate: Annotated[int | None, Query(ge=32, le=320)] = None,
) -> Response:
    return await stream(service, who, track_id, request, max_bitrate)


@router.post("/stream/prefetch")
async def prefetch_streams(
    payload: PrefetchRequest, service: Service, who: Session
) -> dict[str, int]:
    return {"queued": await service.prefetch(payload.track_ids)}


@router.get("/artwork/{art_id}")
async def get_artwork(
    art_id: str,
    service: Service,
    who: Session,
    size: Annotated[int, Query(ge=64, le=1200)] = 600,
) -> Response:
    art = await service.artwork(who, art_id, size)
    headers = {"cache-control": f"private, max-age={art.max_age}"}
    if art.path is not None:
        return FileResponse(art.path, media_type=art.media_type, headers=headers)
    return Response(art.content, media_type=art.media_type, headers=headers)


# The library


@router.get("/library/likes")
async def get_likes(service: Service, who: Session) -> LikesResponse:
    return await service.likes(who)


@router.post("/library/star-album")
async def star_album(
    payload: StarAlbumRequest, service: Service, who: Session
) -> StarAlbumResponse:
    return await service.star_album(who, payload.album_id, starred=payload.starred)


@router.post("/library/save")
async def save_track(
    payload: SaveTrackRequest, service: Service, who: Session
) -> SaveTrackResponse:
    return await service.save(who, payload.track_id, star=payload.star)


@router.post("/library/star")
async def star_track(
    payload: StarTrackRequest, service: Service, who: Session
) -> StarTrackResponse:
    return await service.star(
        who, payload.track_id, starred=payload.starred, auto_save=payload.auto_save
    )


@router.delete("/library/tracks/{track_id}")
async def delete_track(track_id: str, service: Service, who: Session) -> DeleteTrackResponse:
    return await service.delete(who, track_id)


@router.post("/playlists")
async def create_playlist(
    payload: PlaylistCreateRequest, service: Service, who: Session
) -> PlaylistChangeResponse:
    return await service.create_playlist(who, payload.name, payload.track_ids)


@router.post("/playlists/sync-to-navidrome")
async def sync_mixes(service: Service, who: Session) -> dict[str, int]:
    """Copy the owned songs of the main mixes into playlists, so other players see them too."""
    return {"synced_playlists": await service.sync_mixes(who)}


@router.post("/playlists/{playlist_id}/tracks")
async def add_to_playlist(
    playlist_id: str, payload: PlaylistAddRequest, service: Service, who: Session
) -> PlaylistChangeResponse:
    return await service.add_to_playlist(who, playlist_id, payload.track_ids)
