"""Transparent streaming-safe OpenSubsonic /rest/* proxy to Navidrome."""

from pathlib import PurePosixPath
from urllib.parse import parse_qsl

import httpx
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import Response

from cadence.api.streaming import RelayResponse
from cadence.services import CadenceService, library_offline

router = APIRouter(tags=["subsonic-proxy"])

# Only these reach Navidrome. A Cadence sign-in stays here, and so do headers such as Remote-User,
# which Navidrome may trust when they come from this server
_PASSED_ON = {
    "accept",
    "accept-language",
    "cache-control",
    "content-type",
    "if-modified-since",
    "if-none-match",
    "if-range",
    "range",
    "user-agent",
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
    # The path arrives decoded once, so a "%" left in it was encoded twice to slip past this check
    if not clean or any(sign in clean for sign in "\\?#%") or not clean.isprintable():
        raise HTTPException(status_code=400, detail="Invalid Subsonic endpoint path")
    parts = PurePosixPath(clean).parts
    if any(part in ("", ".", "..") for part in parts):
        raise HTTPException(status_code=400, detail="Invalid Subsonic endpoint path")
    return clean


def _username(request: Request, body: bytes) -> str | None:
    """Who signed the request. Apps put it in the address or in a posted form."""
    if found := request.query_params.get("u"):
        return found
    if request.headers.get("content-type", "").startswith("application/x-www-form-urlencoded"):
        return dict(parse_qsl(body.decode("utf-8", errors="replace"))).get("u")
    return None


@router.api_route("/rest/{subpath:path}", methods=["GET", "POST"])
async def proxy_subsonic(subpath: str, request: Request) -> Response:
    safe_subpath = _validate_subpath(subpath)
    service: CadenceService = request.app.state.service
    client: httpx.AsyncClient = request.app.state.http_client
    target = f"{service.settings.navidrome_url.rstrip('/')}/rest/{safe_subpath}"

    headers = {k: v for k, v in request.headers.items() if k.lower() in _PASSED_ON}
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
    username = _username(request, body)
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
