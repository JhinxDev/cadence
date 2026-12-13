"""Core /api/v1 REST routes for the Cadence iOS client."""

import asyncio
from collections import OrderedDict
from collections.abc import AsyncIterator
from datetime import datetime
from pathlib import Path

import httpx
from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from fastapi.responses import Response, StreamingResponse

from cadence import __version__
from cadence.auth import UserSession, create_user_session, require_session
from cadence.clients.catalog import ExternalCatalogClient, normalize_key
from cadence.clients.navidrome import NavidromeClient
from cadence.config import Settings
from cadence.db import Database
from cadence.engine.mixes import DiscoveryEngine
from cadence.engine.saver import delete_library_track, save_discovery_track
from cadence.models import (
    CapabilitiesResponse,
    DeleteTrackResponse,
    HomeFeedResponse,
    ListeningEventRequest,
    ListeningEventResponse,
    ListeningPulseDTO,
    LoginRequest,
    LoginResponse,
    LyricsLineDTO,
    LyricsResponse,
    MixDetailResponse,
    MixStyle,
    PrefetchRequest,
    RadioMode,
    RadioNextRequest,
    RadioResponse,
    RadioStartRequest,
    SaveTrackRequest,
    SaveTrackResponse,
    SearchHistoryRequest,
    SearchHomeResponse,
    SearchResponse,
    SearchSuggestResponse,
    StarTrackRequest,
    StarTrackResponse,
    TrackDTO,
)
from cadence.providers.base import AudioProvider

router = APIRouter(prefix="/api/v1", tags=["cadence"])


class _ArtworkCache:
    def __init__(self, max_entries: int = 256, max_bytes: int = 20 * 1024 * 1024) -> None:
        self._max_entries = max_entries
        self._max_bytes = max_bytes
        self._entries: OrderedDict[tuple[str, int], tuple[bytes, str]] = OrderedDict()
        self._total_bytes = 0

    def get(self, key: tuple[str, int]) -> tuple[bytes, str] | None:
        val = self._entries.get(key)
        if val is None:
            return None
        self._entries.move_to_end(key)
        return val

    def put(self, key: tuple[str, int], content: bytes, media_type: str) -> None:
        if len(content) > self._max_bytes // 4:
            return
        old = self._entries.pop(key, None)
        if old is not None:
            self._total_bytes -= len(old[0])
        self._entries[key] = (content, media_type)
        self._total_bytes += len(content)
        while len(self._entries) > self._max_entries or self._total_bytes > self._max_bytes:
            _, evicted = self._entries.popitem(last=False)
            self._total_bytes -= len(evicted[0])


def _get_artwork_cache(request: Request) -> _ArtworkCache:
    cache: _ArtworkCache | None = getattr(request.app.state, "artwork_cache", None)
    if cache is None:
        cache = _ArtworkCache()
        request.app.state.artwork_cache = cache
    return cache


def _get_http_client(request: Request) -> httpx.AsyncClient | None:
    return getattr(request.app.state, "http_client", None)


def _capabilities(
    settings: Settings, provider: AudioProvider | None = None
) -> CapabilitiesResponse:
    if provider is not None:
        full_enabled = bool(getattr(provider, "supports_full_save", False))
        provider_name = str(getattr(provider, "name", "preview"))
    else:
        full_enabled = settings.cadence_provider.strip().lower() == "command" and bool(
            settings.cadence_provider_script.strip()
        )
        provider_name = "command" if full_enabled else "preview"

    return CapabilitiesResponse(
        service="cadence",
        version=__version__,
        mode="companion",
        provider=provider_name,
        discovery_enabled=True,
        full_discovery_streaming=full_enabled,
        save_to_library_enabled=full_enabled,
        library_delete_enabled=settings.cadence_music_dir.exists(),
        lyrics_enabled=True,
        subsonic_proxy_enabled=True,
    )


def _get_engine(request: Request) -> DiscoveryEngine:
    return request.app.state.engine


def _get_navidrome(request: Request) -> NavidromeClient:
    return request.app.state.navidrome


def _get_catalog(request: Request) -> ExternalCatalogClient:
    return request.app.state.catalog


def _get_db(request: Request) -> Database:
    return request.app.state.db


def _get_provider(request: Request) -> AudioProvider:
    return request.app.state.provider


def _get_settings(request: Request) -> Settings:
    return request.app.state.settings


@router.get("/capabilities", response_model=CapabilitiesResponse)
async def get_capabilities(request: Request) -> CapabilitiesResponse:
    return _capabilities(_get_settings(request), _get_provider(request))


@router.post("/auth/login", response_model=LoginResponse)
async def login(
    payload: LoginRequest,
    request: Request,
) -> LoginResponse:
    settings = _get_settings(request)
    navidrome = _get_navidrome(request)
    ok = await navidrome.ping(payload.username, payload.password)
    if not ok:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid Navidrome username or password",
        )
    db = _get_db(request)
    token, expires_at = await create_user_session(db, settings, payload.username, payload.password)
    _get_engine(request).warm_home(payload.username, payload.password, mood="All")
    return LoginResponse(
        token=token,
        username=payload.username,
        expires_at=expires_at,
        capabilities=_capabilities(settings, _get_provider(request)),
    )


def _schedule_provider_prefetch(
    provider: AudioProvider, tracks: list[TrackDTO], limit: int = 3
) -> int:
    sched = getattr(provider, "schedule_prefetch", None)
    if callable(sched):
        return int(sched(tracks, limit=limit))
    return 0


@router.get("/home", response_model=HomeFeedResponse)
async def get_home(
    request: Request,
    mood: str = Query(default="All"),
    refresh: bool = Query(default=False),
    local_hour: int | None = Query(default=None, ge=0, le=23),
    session: UserSession = Depends(require_session),
) -> HomeFeedResponse:
    engine = _get_engine(request)
    feed = await engine.build_home(
        session.username,
        session.password,
        mood=mood,
        force_refresh=refresh,
        local_hour=local_hour,
    )
    _schedule_provider_prefetch(
        _get_provider(request),
        [t for t in feed.quick_picks if not t.in_library],
        limit=2,
    )
    return feed


@router.get("/mixes/{mix_id}", response_model=MixDetailResponse)
async def get_mix(
    mix_id: str,
    request: Request,
    mood: str = Query(default="All"),
    mode: RadioMode | None = Query(default=None),
    style: MixStyle = Query(default="natural"),
    seed: int | None = Query(default=None),
    refresh: bool = Query(default=False),
    local_hour: int | None = Query(default=None, ge=0, le=23),
    session: UserSession = Depends(require_session),
) -> MixDetailResponse:
    engine = _get_engine(request)
    detail = await engine.build_mix(
        session.username,
        session.password,
        mix_id=mix_id,
        mood=mood,
        force_refresh=refresh,
        local_hour=local_hour,
        mode=mode,
        style=style,
        seed=seed,
    )
    _schedule_provider_prefetch(
        _get_provider(request),
        [t for t in detail.tracks if not t.in_library],
        limit=3,
    )
    return detail


@router.post("/events/play", response_model=ListeningEventResponse)
async def record_listening_event(
    payload: ListeningEventRequest,
    request: Request,
    session: UserSession = Depends(require_session),
) -> ListeningEventResponse:
    db = _get_db(request)
    engine = _get_engine(request)
    track = payload.track
    if track.source == "discovery" or track.id.startswith("ext:"):
        await db.upsert_discovery_track(track)
    hour = payload.local_hour if payload.local_hour is not None else datetime.now().hour
    event_id = await db.record_listening_event(
        username=session.username,
        track_id=track.id,
        navidrome_id=track.navidrome_id,
        title=track.title,
        artist=track.artist,
        album=track.album,
        genre=track.genre,
        artwork_url=track.artwork_url,
        source=track.source,
        event_type=payload.event_type,
        listened_sec=payload.listened_sec,
        duration_sec=payload.duration_sec or track.duration_sec,
        hour_of_day=hour,
        mood=payload.mood,
    )
    engine.invalidate_home(session.username)
    return ListeningEventResponse(event_id=event_id)


@router.get("/insights", response_model=ListeningPulseDTO)
async def get_listening_insights(
    request: Request,
    local_hour: int | None = Query(default=None, ge=0, le=23),
    session: UserSession = Depends(require_session),
) -> ListeningPulseDTO:
    engine = _get_engine(request)
    return await engine.build_insights(session.username, session.password, local_hour=local_hour)


@router.get("/search/home", response_model=SearchHomeResponse)
async def get_search_home(
    request: Request,
    local_hour: int | None = Query(default=None, ge=0, le=23),
    session: UserSession = Depends(require_session),
) -> SearchHomeResponse:
    engine = _get_engine(request)
    return await engine.build_search_home(session.username, session.password, local_hour=local_hour)


@router.post("/search/history")
async def add_search_history(
    payload: SearchHistoryRequest,
    request: Request,
    session: UserSession = Depends(require_session),
) -> dict[str, str]:
    db = _get_db(request)
    await db.record_search_history(
        username=session.username,
        query=payload.query,
        kind=payload.kind,
        artwork_url=payload.artwork_url,
        subtitle=payload.subtitle,
    )
    return {"status": "saved"}


@router.delete("/search/history")
async def remove_search_history(
    request: Request,
    q: str | None = Query(default=None),
    session: UserSession = Depends(require_session),
) -> dict[str, int]:
    db = _get_db(request)
    deleted = await db.delete_search_history(session.username, query=q)
    return {"deleted": deleted}


@router.post("/radio/start", response_model=RadioResponse)
async def start_radio(
    payload: RadioStartRequest,
    request: Request,
    session: UserSession = Depends(require_session),
) -> RadioResponse:
    engine = _get_engine(request)
    batch = await engine.start_radio(
        username=session.username,
        password=session.password,
        seed_track=payload.seed_track,
        seed_artist=payload.seed_artist,
        mood=payload.mood,
        mode=payload.mode,
        count=payload.count,
    )
    _schedule_provider_prefetch(
        _get_provider(request),
        [t for t in batch.tracks if not t.in_library],
        limit=3,
    )
    return batch


@router.post("/radio/next", response_model=RadioResponse)
async def next_radio(
    payload: RadioNextRequest,
    request: Request,
    session: UserSession = Depends(require_session),
) -> RadioResponse:
    engine = _get_engine(request)
    batch = await engine.next_radio(
        username=session.username,
        password=session.password,
        session_id=payload.session_id,
        mode_override=payload.mode,
        count=payload.count,
        replace=payload.replace,
    )
    _schedule_provider_prefetch(
        _get_provider(request),
        [t for t in batch.tracks if not t.in_library],
        limit=3,
    )
    return batch


@router.post("/stream/prefetch")
async def prefetch_streams(
    payload: PrefetchRequest,
    request: Request,
    session: UserSession = Depends(require_session),
) -> dict[str, int]:
    _ = session
    db = _get_db(request)
    provider = _get_provider(request)
    tracks: list[TrackDTO] = []
    for tid in payload.track_ids:
        if not tid.startswith("ext:"):
            continue
        track = await db.get_discovery_track(tid)
        if track is not None:
            tracks.append(track)
    queued = _schedule_provider_prefetch(provider, tracks, limit=3)
    return {"queued": queued}


@router.get("/search/suggest", response_model=SearchSuggestResponse)
async def search_suggest(
    request: Request,
    q: str = Query(min_length=1, max_length=120),
    session: UserSession = Depends(require_session),
) -> SearchSuggestResponse:
    navidrome = _get_navidrome(request)
    catalog = _get_catalog(request)
    db = _get_db(request)
    engine = _get_engine(request)

    nav_res, ext_tracks_res, ext_artists_res, profile_res = await asyncio.gather(
        navidrome.search(session.username, session.password, q, song_count=5, album_count=3),
        catalog.search_tracks(q, limit=6),
        catalog.search_artists(q, limit=4),
        engine.get_taste_profile(session.username, session.password),
        return_exceptions=True,
    )

    res = nav_res if isinstance(nav_res, dict) else {}
    lib_tracks = [navidrome.song_to_dto(s) for s in res.get("song", [])]
    library_keys = profile_res.library_keys if not isinstance(profile_res, BaseException) else set()
    ext_raw = ext_tracks_res if isinstance(ext_tracks_res, list) else []
    disc_tracks = [t for t in ext_raw if normalize_key(t.artist, t.title) not in library_keys]
    if disc_tracks:
        await db.upsert_discovery_tracks(disc_tracks)

    top_artists = ext_artists_res if isinstance(ext_artists_res, list) else []

    seen_suggestions: set[str] = set()
    suggestions: list[str] = []

    def add_suggestion(candidate: str) -> None:
        cleaned = " ".join(candidate.split()).strip()
        key = cleaned.lower()
        if cleaned and key not in seen_suggestions and len(suggestions) < 6:
            seen_suggestions.add(key)
            suggestions.append(cleaned)

    for artist in top_artists:
        add_suggestion(artist.name)
    for track in lib_tracks[:3]:
        add_suggestion(f"{track.artist} - {track.title}")
    for track in disc_tracks[:4]:
        add_suggestion(f"{track.artist} - {track.title}")

    combined_tracks: list = []
    seen_track_keys: set[str] = set()
    for track in [*lib_tracks, *disc_tracks]:
        tk = normalize_key(track.artist, track.title)
        if tk in seen_track_keys:
            continue
        seen_track_keys.add(tk)
        combined_tracks.append(track)
        if len(combined_tracks) >= 5:
            break

    return SearchSuggestResponse(
        query=q,
        suggestions=suggestions[:6],
        top_tracks=combined_tracks,
        top_artists=top_artists[:4],
    )


@router.get("/search", response_model=SearchResponse)
async def unified_search(
    request: Request,
    q: str = Query(min_length=1, max_length=120),
    session: UserSession = Depends(require_session),
) -> SearchResponse:
    navidrome = _get_navidrome(request)
    catalog = _get_catalog(request)
    db = _get_db(request)
    engine = _get_engine(request)

    (
        res_raw,
        profile_res,
        ext_raw_res,
        exact_artists_res,
        related_artists_res,
    ) = await asyncio.gather(
        navidrome.search(session.username, session.password, q, song_count=15, album_count=8),
        engine.get_taste_profile(session.username, session.password),
        catalog.search_tracks(q, limit=15),
        catalog.search_artists(q, limit=4),
        catalog.get_related_artists(q, limit=6),
        return_exceptions=True,
    )

    res = res_raw if isinstance(res_raw, dict) else {}
    lib_tracks = [navidrome.song_to_dto(s) for s in res.get("song", [])]
    lib_albums = [navidrome.album_to_dto(a) for a in res.get("album", [])]

    library_keys = profile_res.library_keys if not isinstance(profile_res, BaseException) else set()
    ext_raw = ext_raw_res if isinstance(ext_raw_res, list) else []
    disc_tracks = [t for t in ext_raw if normalize_key(t.artist, t.title) not in library_keys]
    await db.upsert_discovery_tracks(disc_tracks)

    artists = []
    seen_artist_names: set[str] = set()
    for artist in [
        *(exact_artists_res if isinstance(exact_artists_res, list) else []),
        *(related_artists_res if isinstance(related_artists_res, list) else []),
    ]:
        key = artist.name.strip().lower()
        if key and key not in seen_artist_names:
            seen_artist_names.add(key)
            artists.append(artist)

    top_art = (
        (artists[0].artwork_url if artists else None)
        or (lib_tracks[0].artwork_url if lib_tracks else None)
        or (disc_tracks[0].artwork_url if disc_tracks else None)
    )
    top_sub = (
        f"Artist · {artists[0].name}"
        if artists and artists[0].name.lower() == q.strip().lower()
        else "Search query"
    )
    if lib_tracks or disc_tracks or artists or lib_albums:
        await db.record_search_history(
            username=session.username,
            query=q,
            kind="artist" if artists else "recent",
            artwork_url=top_art,
            subtitle=top_sub,
        )

    return SearchResponse(
        query=q,
        library_tracks=lib_tracks,
        discovery_tracks=disc_tracks,
        library_albums=lib_albums,
        artists=artists[:8],
    )


@router.get("/lyrics", response_model=LyricsResponse)
async def get_lyrics(
    request: Request,
    artist: str = Query(min_length=1),
    title: str = Query(min_length=1),
    duration_sec: int | None = Query(default=None),
    session: UserSession = Depends(require_session),
) -> LyricsResponse:
    catalog = _get_catalog(request)
    lrclib = await catalog.get_lyrics(artist, title, duration_sec=duration_sec)
    if lrclib.lines:
        return lrclib

    navidrome = _get_navidrome(request)
    nav_lyrics = await navidrome.get_lyrics(session.username, session.password, artist, title)
    if nav_lyrics:
        lines = [LyricsLineDTO(text=line) for line in nav_lyrics.splitlines() if line.strip()]
        return LyricsResponse(
            title=title,
            artist=artist,
            synced=False,
            source="navidrome",
            lines=lines,
            plain_text=nav_lyrics,
        )
    return lrclib


def _stream_file_range(
    path: Path, start: int, end: int, chunk_size: int = 65536
) -> AsyncIterator[bytes]:
    async def iterator() -> AsyncIterator[bytes]:
        remaining = end - start + 1
        with path.open("rb") as f:
            f.seek(start)
            while remaining > 0:
                chunk = f.read(min(chunk_size, remaining))
                if not chunk:
                    break
                remaining -= len(chunk)
                yield chunk

    return iterator()


def _parse_byte_range(range_header: str, size: int) -> tuple[int, int]:
    """Parse an HTTP Range header ('bytes=...') against a file size, or raise 416."""
    spec = range_header[6:].split(",")[0].strip()
    if "-" not in spec:
        raise HTTPException(
            status_code=416,
            detail="Requested range not satisfiable",
            headers={"Content-Range": f"bytes */{size}"},
        )
    if size <= 0:
        raise HTTPException(
            status_code=416,
            detail="Requested range not satisfiable",
            headers={"Content-Range": "bytes */0"},
        )
    start_str, _, end_str = spec.partition("-")
    start_str = start_str.strip()
    end_str = end_str.strip()
    if not start_str and not end_str:
        raise HTTPException(
            status_code=416,
            detail="Requested range not satisfiable",
            headers={"Content-Range": f"bytes */{size}"},
        )
    if not start_str:
        # Suffix byte range: bytes=-N means the last N bytes
        if not end_str.isdigit():
            raise HTTPException(
                status_code=416,
                detail="Requested range not satisfiable",
                headers={"Content-Range": f"bytes */{size}"},
            )
        suffix_len = int(end_str)
        if suffix_len <= 0:
            raise HTTPException(
                status_code=416,
                detail="Requested range not satisfiable",
                headers={"Content-Range": f"bytes */{size}"},
            )
        return max(0, size - suffix_len), size - 1

    if not start_str.isdigit() or (end_str and not end_str.isdigit()):
        raise HTTPException(
            status_code=416,
            detail="Requested range not satisfiable",
            headers={"Content-Range": f"bytes */{size}"},
        )
    start = int(start_str)
    end = int(end_str) if end_str else size - 1
    end = min(end, size - 1)
    if start < 0 or start > end or start >= size:
        raise HTTPException(
            status_code=416,
            detail="Requested range not satisfiable",
            headers={"Content-Range": f"bytes */{size}"},
        )
    return start, end


@router.get("/stream/{track_id}")
async def stream_track(
    track_id: str,
    request: Request,
    session: UserSession = Depends(require_session),
) -> Response:
    navidrome = _get_navidrome(request)
    db = _get_db(request)
    provider = _get_provider(request)

    if not track_id.startswith("ext:"):
        url = navidrome.build_url(
            "stream.view", session.username, session.password, {"id": track_id}
        )
        return await _proxy_upstream_stream(
            url, request.headers.get("range"), http_client=_get_http_client(request)
        )

    track = await db.get_discovery_track(track_id)
    if track is None:
        raise HTTPException(status_code=404, detail="Unknown discovery track")

    if track.navidrome_id:
        url = navidrome.build_url(
            "stream.view", session.username, session.password, {"id": track.navidrome_id}
        )
        return await _proxy_upstream_stream(
            url, request.headers.get("range"), http_client=_get_http_client(request)
        )

    try:
        resolved = await provider.resolve_stream(track)
    except ValueError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    except (FileNotFoundError, RuntimeError, OSError) as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc

    if resolved.file_path is not None and resolved.file_path.exists():
        size = resolved.file_path.stat().st_size
        range_header = request.headers.get("range")
        if range_header and range_header.lower().startswith("bytes="):
            start, end = _parse_byte_range(range_header, size)
            headers = {
                "Content-Range": f"bytes {start}-{end}/{size}",
                "Accept-Ranges": "bytes",
                "Content-Length": str(end - start + 1),
            }
            return StreamingResponse(
                _stream_file_range(resolved.file_path, start, end),
                status_code=206,
                media_type=resolved.mime_type,
                headers=headers,
            )

        if size == 0:
            return Response(
                content=b"",
                status_code=200,
                media_type=resolved.mime_type,
                headers={"Accept-Ranges": "bytes", "Content-Length": "0"},
            )

        return StreamingResponse(
            _stream_file_range(resolved.file_path, 0, size - 1),
            status_code=200,
            media_type=resolved.mime_type,
            headers={"Accept-Ranges": "bytes", "Content-Length": str(size)},
        )

    if resolved.remote_url:
        return await _proxy_upstream_stream(
            resolved.remote_url,
            request.headers.get("range"),
            http_client=_get_http_client(request),
        )

    raise HTTPException(status_code=502, detail="Unable to resolve discovery stream")


async def _proxy_upstream_stream(
    url: str,
    range_header: str | None,
    http_client: httpx.AsyncClient | None = None,
) -> Response:
    req_headers: dict[str, str] = {}
    if range_header:
        req_headers["Range"] = range_header

    owns_client = http_client is None
    client = http_client or httpx.AsyncClient(timeout=30.0, follow_redirects=True)
    req = client.build_request("GET", url, headers=req_headers)
    try:
        upstream = await client.send(req, stream=True)
    except httpx.HTTPError as exc:
        if owns_client:
            await client.aclose()
        raise HTTPException(status_code=502, detail="Upstream audio stream unavailable") from exc

    has_content_encoding = "content-encoding" in {k.lower() for k in upstream.headers}
    allowed = (
        ("content-type", "content-range", "accept-ranges")
        if has_content_encoding
        else ("content-type", "content-length", "content-range", "accept-ranges")
    )
    passthrough = {}
    for hdr in allowed:
        if hdr in upstream.headers:
            passthrough[hdr.title()] = upstream.headers[hdr]

    async def body_iter() -> AsyncIterator[bytes]:
        try:
            async for chunk in upstream.aiter_bytes(65536):
                yield chunk
        finally:
            await upstream.aclose()
            if owns_client:
                await client.aclose()

    return StreamingResponse(
        body_iter(),
        status_code=upstream.status_code,
        headers=passthrough,
        media_type=upstream.headers.get("content-type", "audio/mpeg"),
    )


@router.get("/artwork/{art_id}")
async def get_artwork(
    art_id: str,
    request: Request,
    size: int = Query(default=600, ge=64, le=1200),
    session: UserSession = Depends(require_session),
) -> Response:
    art_cache = _get_artwork_cache(request)
    cache_key = (art_id, size)
    cached = art_cache.get(cache_key)
    if cached is not None:
        return Response(
            content=cached[0],
            media_type=cached[1],
            headers={"Cache-Control": "public, max-age=86400"},
        )

    navidrome = _get_navidrome(request)
    url = navidrome.build_url(
        "getCoverArt.view",
        session.username,
        session.password,
        {"id": art_id, "size": size},
    )
    shared_client = _get_http_client(request)
    try:
        if shared_client is not None:
            resp = await shared_client.get(url, timeout=10.0)
        else:
            async with httpx.AsyncClient(timeout=10.0) as client:
                resp = await client.get(url)
    except httpx.HTTPError as exc:
        raise HTTPException(
            status_code=502, detail="Unable to fetch artwork from Navidrome"
        ) from exc

    media_type = resp.headers.get("content-type", "image/jpeg").split(";")[0].strip()
    if resp.status_code != 200 or not media_type.lower().startswith("image/"):
        raise HTTPException(status_code=404, detail="Artwork not found")
    art_cache.put(cache_key, resp.content, media_type)
    return Response(
        content=resp.content,
        media_type=media_type,
        headers={"Cache-Control": "public, max-age=86400"},
    )


@router.post("/library/save", response_model=SaveTrackResponse)
async def save_track(
    payload: SaveTrackRequest,
    request: Request,
    session: UserSession = Depends(require_session),
) -> SaveTrackResponse:
    settings = _get_settings(request)
    db = _get_db(request)
    navidrome = _get_navidrome(request)
    provider = _get_provider(request)

    if not payload.track_id.startswith("ext:"):
        if payload.star:
            await navidrome.star(session.username, session.password, payload.track_id, starred=True)
            _get_engine(request).invalidate_user(session.username)
        return SaveTrackResponse(
            status="already_in_library",
            track_id=payload.track_id,
            navidrome_id=payload.track_id,
        )

    track = await db.get_discovery_track(payload.track_id)
    if track is None:
        raise HTTPException(status_code=404, detail="Discovery track not found")

    if not getattr(provider, "supports_full_save", False):
        raise HTTPException(
            status_code=501,
            detail="Full track saving requires a configured server audio provider.",
        )

    try:
        saved = await save_discovery_track(
            track=track,
            username=session.username,
            password=session.password,
            db=db,
            navidrome=navidrome,
            provider=provider,
            music_dir=settings.cadence_music_dir,
            staging_dir=settings.stream_cache_dir,
            star=payload.star,
        )
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    except (RuntimeError, FileNotFoundError, OSError) as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from exc
    _get_engine(request).invalidate_user(session.username)
    await db.record_listening_event(
        username=session.username,
        track_id=track.id,
        navidrome_id=saved.navidrome_id,
        title=track.title,
        artist=track.artist,
        album=track.album,
        genre=track.genre,
        artwork_url=track.artwork_url,
        source=track.source,
        event_type="save",
        listened_sec=0.0,
        duration_sec=track.duration_sec,
        hour_of_day=datetime.now().hour,
        mood=None,
    )
    return saved


@router.post("/library/star", response_model=StarTrackResponse)
async def star_track(
    payload: StarTrackRequest,
    request: Request,
    session: UserSession = Depends(require_session),
) -> StarTrackResponse:
    settings = _get_settings(request)
    navidrome = _get_navidrome(request)
    db = _get_db(request)
    provider = _get_provider(request)

    if not payload.track_id.startswith("ext:"):
        await navidrome.star(
            session.username, session.password, payload.track_id, starred=payload.starred
        )
        song = await navidrome.get_song(session.username, session.password, payload.track_id)
        if song:
            dto = navidrome.song_to_dto(song)
            await db.record_listening_event(
                username=session.username,
                track_id=dto.id,
                navidrome_id=dto.navidrome_id,
                title=dto.title,
                artist=dto.artist,
                album=dto.album,
                genre=dto.genre,
                artwork_url=dto.artwork_url,
                source="library",
                event_type="star" if payload.starred else "unstar",
                listened_sec=0.0,
                duration_sec=dto.duration_sec,
                hour_of_day=datetime.now().hour,
                mood=None,
            )
        _get_engine(request).invalidate_user(session.username)
        return StarTrackResponse(
            track_id=payload.track_id,
            starred=payload.starred,
            saved_navidrome_id=payload.track_id,
        )

    track = await db.get_discovery_track(payload.track_id)
    if track is None:
        raise HTTPException(status_code=404, detail="Discovery track not found")

    if track.navidrome_id:
        await navidrome.star(
            session.username, session.password, track.navidrome_id, starred=payload.starred
        )
        _get_engine(request).invalidate_user(session.username)
        return StarTrackResponse(
            track_id=payload.track_id,
            starred=payload.starred,
            saved_navidrome_id=track.navidrome_id,
        )

    if payload.starred and payload.auto_save and getattr(provider, "supports_full_save", False):
        saved = await save_discovery_track(
            track=track,
            username=session.username,
            password=session.password,
            db=db,
            navidrome=navidrome,
            provider=provider,
            music_dir=settings.cadence_music_dir,
            staging_dir=settings.stream_cache_dir,
            star=True,
        )
        _get_engine(request).invalidate_user(session.username)
        return StarTrackResponse(
            track_id=payload.track_id,
            starred=True,
            saved_navidrome_id=saved.navidrome_id,
        )

    return StarTrackResponse(track_id=payload.track_id, starred=payload.starred)


@router.delete("/library/tracks/{track_id}", response_model=DeleteTrackResponse)
async def delete_track(
    track_id: str,
    request: Request,
    session: UserSession = Depends(require_session),
) -> DeleteTrackResponse:
    if track_id.startswith("ext:"):
        raise HTTPException(status_code=400, detail="Only Navidrome library tracks can be deleted")
    settings = _get_settings(request)
    if not settings.cadence_music_dir.exists():
        raise HTTPException(
            status_code=501,
            detail="Music directory is unavailable on this server.",
        )
    db = _get_db(request)
    navidrome = _get_navidrome(request)
    try:
        result = await delete_library_track(
            track_id=track_id,
            username=session.username,
            password=session.password,
            db=db,
            navidrome=navidrome,
            music_dir=settings.cadence_music_dir,
        )
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    _get_engine(request).invalidate_user(session.username)
    return result


@router.post("/playlists/sync-to-navidrome")
async def sync_mixes_to_navidrome(
    request: Request,
    session: UserSession = Depends(require_session),
) -> dict[str, int]:
    """Sync library-only portions of Cadence mixes so desktop clients see them too."""
    settings = _get_settings(request)
    if not settings.cadence_sync_playlists:
        return {"synced_playlists": 0}
    engine = _get_engine(request)
    navidrome = _get_navidrome(request)
    synced = 0
    for mix_id in ("supermix", "replay-mix", "forgotten-favorites"):
        detail = await engine.build_mix(session.username, session.password, mix_id=mix_id)
        ids = [t.navidrome_id for t in detail.tracks if t.navidrome_id]
        if ids:
            await navidrome.sync_playlist(
                session.username,
                session.password,
                f"Cadence · {detail.mix.title}",
                ids,
            )
            synced += 1
    return {"synced_playlists": synced}
