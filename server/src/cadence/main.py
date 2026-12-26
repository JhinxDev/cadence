"""FastAPI application entrypoint for Cadence Discovery Companion."""

import logging
from collections.abc import AsyncIterator, Callable, MutableMapping
from contextlib import asynccontextmanager
from typing import Any

import httpx
from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse

from cadence import __version__
from cadence.api.subsonic_proxy import router as subsonic_router
from cadence.api.v1 import router as v1_router
from cadence.clients.navidrome import NavidromeError
from cadence.config import Settings, get_settings
from cadence.logs import install_access_log_filter
from cadence.mcp import router as mcp_router
from cadence.services import CadenceService, ServiceError, explain_error, open_service

logger = logging.getLogger("cadence")


class _SecurityHeadersMiddleware:
    """Pure ASGI middleware adding safe non-buffering security headers."""

    def __init__(self, app: Any) -> None:
        self.app = app

    async def __call__(
        self,
        scope: MutableMapping[str, Any],
        receive: Callable[..., Any],
        send: Callable[..., Any],
    ) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        async def send_with_headers(message: MutableMapping[str, Any]) -> None:
            if message["type"] == "http.response.start":
                headers = list(message.get("headers", []))
                if not any(k.lower() == b"x-content-type-options" for k, _ in headers):
                    headers.append((b"x-content-type-options", b"nosniff"))
                message["headers"] = headers
            await send(message)

        await self.app(scope, receive, send_with_headers)


async def _known_error(request: Request, exc: Exception) -> JSONResponse:
    error = explain_error(exc)
    if error is None:
        raise exc
    content = {"detail": error.message, **({"code": error.code} if error.code else {})}
    return JSONResponse(content, status_code=error.status)


def create_app(settings: Settings | None = None) -> FastAPI:
    cfg = settings or get_settings()

    @asynccontextmanager
    async def lifespan(app: FastAPI) -> AsyncIterator[None]:
        install_access_log_filter()
        if cfg.is_insecure_secret_key:
            logger.warning(
                "CADENCE_SECRET_KEY is using a weak or placeholder value. "
                "Generate a random 64-character hex secret before exposing Cadence."
            )
        if (
            cfg.cadence_provider.strip().lower() == "command"
            and not cfg.cadence_provider_script.strip()
        ):
            logger.warning(
                "CADENCE_PROVIDER=command is set without CADENCE_PROVIDER_SCRIPT; "
                "falling back to the default preview provider."
            )
        async with open_service(cfg) as service:
            app.state.settings = cfg
            app.state.db = service.db
            app.state.http_client = service.http
            app.state.service = service
            yield

    app = FastAPI(
        title="Cadence Discovery Companion",
        version=__version__,
        lifespan=lifespan,
    )
    app.add_middleware(_SecurityHeadersMiddleware)
    app.add_middleware(
        CORSMiddleware,
        allow_origins=["*"],
        allow_credentials=False,
        allow_methods=["*"],
        allow_headers=["*"],
        expose_headers=["Content-Range", "Accept-Ranges", "Content-Length", "X-Cadence-Preview"],
    )
    for kind in (ServiceError, NavidromeError, httpx.HTTPError):
        app.add_exception_handler(kind, _known_error)
    app.include_router(v1_router)
    app.include_router(subsonic_router)
    app.include_router(mcp_router)

    @app.get("/health")
    @app.get("/api/health")
    async def health(request: Request) -> dict[str, object]:
        service: CadenceService = request.app.state.service
        return await service.health()

    return app


app = create_app()
