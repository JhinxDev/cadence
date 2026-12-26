"""Transparent streaming-safe OpenSubsonic /rest/* proxy to Navidrome."""

from pathlib import PurePosixPath

import httpx
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import Response

from cadence.api.streaming import RelayResponse
from cadence.services import CadenceService, library_offline

router = APIRouter(tags=["subsonic-proxy"])

_HOP_BY_HOP_REQUEST = {
    "host",
    "connection",
    "keep-alive",
    "proxy-connection",
    "te",
    "trailer",
    "transfer-encoding",
    "upgrade",
    "content-length",
    "accept-encoding",
}
_HOP_BY_HOP_RESPONSE = {
    "transfer-encoding",
    "connection",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailer",
    "upgrade",
    "content-encoding",
}
_CHANGES_LIBRARY = {
    "star",
    "unstar",
    "createPlaylist",
    "updatePlaylist",
    "deletePlaylist",
}


def _validate_subpath(subpath: str) -> str:
    clean = subpath.lstrip("/")
    if not clean or "\\" in clean or "?" in clean or "#" in clean:
        raise HTTPException(status_code=400, detail="Invalid Subsonic endpoint path")
    parts = PurePosixPath(clean).parts
    if any(part in ("", ".", "..") for part in parts):
        raise HTTPException(status_code=400, detail="Invalid Subsonic endpoint path")
    return clean


@router.api_route("/rest/{subpath:path}", methods=["GET", "POST"])
async def proxy_subsonic(subpath: str, request: Request) -> Response:
    safe_subpath = _validate_subpath(subpath)
    service: CadenceService = request.app.state.service
    client: httpx.AsyncClient = request.app.state.http_client
    target = f"{service.settings.navidrome_url.rstrip('/')}/rest/{safe_subpath}"

    headers = {k: v for k, v in request.headers.items() if k.lower() not in _HOP_BY_HOP_REQUEST}
    headers["accept-encoding"] = "identity"
    body = await request.body()
    try:
        upstream = await client.send(
            client.build_request(
                method=request.method,
                url=target,
                params=request.query_params.multi_items(),
                headers=headers,
                content=body if body else None,
            ),
            stream=True,
        )
    except httpx.HTTPError as exc:
        raise library_offline() from exc

    excluded = set(_HOP_BY_HOP_RESPONSE)
    if "content-encoding" in upstream.headers:
        excluded.add("content-length")
    passed = {k: v for k, v in upstream.headers.items() if k.lower() not in excluded}
    username = request.query_params.get("u")
    if username and safe_subpath.removesuffix(".view") in _CHANGES_LIBRARY:
        # These answers are short. Reading them tells whether the mixes need a fresh library
        try:
            content = await upstream.aread()
        except httpx.HTTPError as exc:
            raise library_offline() from exc
        finally:
            await upstream.aclose()
        if b'"ok"' in content:
            service.engine.library_changed(username)
        passed.pop("content-length", None)
        return Response(content, status_code=upstream.status_code, headers=passed)
    return RelayResponse(upstream, passed)
