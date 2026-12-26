"""Sends audio to the players: finished files from disk, or a stream passed on from elsewhere."""

import httpx
from fastapi import Request
from fastapi.responses import FileResponse, Response, StreamingResponse
from starlette.types import Receive, Scope, Send

from cadence.clients.navidrome import NavidromeError
from cadence.services import (
    CadenceService,
    Listener,
    StreamSource,
    library_offline,
    track_unavailable,
)

_PASS_ON = ("content-type", "content-length", "content-range", "accept-ranges", "last-modified")
_NOT_AUDIO = ("json", "xml", "text/")


class RelayResponse(StreamingResponse):
    """Passes an open upstream response on and always closes it, even if nobody reads it."""

    def __init__(self, upstream: httpx.Response, headers: dict[str, str]) -> None:
        super().__init__(
            upstream.aiter_bytes(1 << 16),
            status_code=upstream.status_code,
            headers=headers,
            media_type=headers.get("content-type"),
        )
        self.upstream = upstream

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        try:
            await super().__call__(scope, receive, send)
        finally:
            await self.upstream.aclose()


async def _relay(
    service: CadenceService, track_id: str, source: StreamSource, request: Request
) -> Response:
    client = service.http
    headers = {"accept-encoding": "identity"}
    if wanted := request.headers.get("range"):
        headers["range"] = wanted
    offline = library_offline() if source.from_library else track_unavailable()
    try:
        upstream = await client.send(
            client.build_request("GET", str(source.url), headers=headers), stream=True
        )
    except httpx.HTTPError as exc:
        raise offline from exc

    media_type = upstream.headers.get("content-type", "").lower()
    if upstream.status_code == 416:
        await upstream.aclose()
        size = upstream.headers.get("content-range", "bytes */*")
        return Response(status_code=416, headers={"content-range": size})
    if upstream.status_code >= 400 or any(kind in media_type for kind in _NOT_AUDIO):
        # Navidrome reports a missing file as a normal answer with an error text in it
        try:
            await upstream.aread()
            error = upstream.json()["subsonic-response"]["error"]
        except (httpx.HTTPError, ValueError, KeyError, TypeError):
            error = {}
        finally:
            await upstream.aclose()
        if error.get("code") == NavidromeError.WRONG_LOGIN:
            raise NavidromeError(str(error.get("message")), NavidromeError.WRONG_LOGIN)
        if not source.from_library and upstream.status_code < 500:
            await service.note_stream(track_id, works=False)
        raise offline if upstream.status_code >= 500 else track_unavailable()

    if not source.from_library:
        await service.note_stream(track_id, works=True)
    passed = {name: upstream.headers[name] for name in _PASS_ON if name in upstream.headers}
    if "content-encoding" in upstream.headers:
        passed.pop("content-length", None)
    passed.setdefault("content-type", source.mime_type)
    if source.is_preview:
        passed["x-cadence-preview"] = "1"
    return RelayResponse(upstream, passed)


async def stream(
    service: CadenceService,
    who: Listener,
    track_id: str,
    request: Request,
    max_bitrate: int | None = None,
) -> Response:
    source = await service.open_stream(who, track_id, max_bitrate)
    if source.file_path is not None:
        headers = {"x-cadence-preview": "1"} if source.is_preview else None
        return FileResponse(source.file_path, media_type=source.mime_type, headers=headers)
    if source.url is None:
        raise track_unavailable()
    return await _relay(service, track_id, source, request)
