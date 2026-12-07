"""Transparent streaming-safe OpenSubsonic /rest/* proxy to Navidrome."""

from collections.abc import AsyncIterator
from pathlib import PurePosixPath

import httpx
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import Response, StreamingResponse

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
    navidrome_url = request.app.state.settings.navidrome_url.rstrip("/")
    target = f"{navidrome_url}/rest/{safe_subpath}"

    headers = {k: v for k, v in request.headers.items() if k.lower() not in _HOP_BY_HOP_REQUEST}
    headers["accept-encoding"] = "identity"
    body = await request.body()

    shared_client: httpx.AsyncClient | None = getattr(request.app.state, "http_client", None)
    owns_client = shared_client is None
    client = shared_client or httpx.AsyncClient(timeout=30.0, follow_redirects=True)
    req = client.build_request(
        method=request.method,
        url=target,
        params=request.query_params.multi_items(),
        headers=headers,
        content=body if body else None,
    )
    try:
        upstream = await client.send(req, stream=True)
    except httpx.HTTPError as exc:
        if owns_client:
            await client.aclose()
        raise HTTPException(status_code=502, detail="Navidrome server unreachable") from exc

    excluded = set(_HOP_BY_HOP_RESPONSE)
    if "content-encoding" in {k.lower() for k in upstream.headers}:
        excluded.add("content-length")
    resp_headers = {k: v for k, v in upstream.headers.items() if k.lower() not in excluded}

    async def stream_body() -> AsyncIterator[bytes]:
        try:
            async for chunk in upstream.aiter_bytes(65536):
                yield chunk
        finally:
            await upstream.aclose()
            if owns_client:
                await client.aclose()

    return StreamingResponse(
        stream_body(),
        status_code=upstream.status_code,
        headers=resp_headers,
        media_type=upstream.headers.get("content-type"),
    )
