"""FastAPI application entrypoint for Cadence Discovery Companion."""

import logging
from collections.abc import AsyncIterator, Callable, MutableMapping
from contextlib import asynccontextmanager
from typing import Any

import httpx
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from cadence import __version__
from cadence.api.subsonic_proxy import router as subsonic_router
from cadence.api.v1 import router as v1_router
from cadence.clients.catalog import ExternalCatalogClient
from cadence.clients.navidrome import NavidromeClient
from cadence.config import Settings, get_settings
from cadence.db import Database
from cadence.engine.mixes import DiscoveryEngine
from cadence.mcp import router as mcp_router
from cadence.providers.base import AudioProvider
from cadence.providers.command import CommandAudioProvider
from cadence.providers.preview import PreviewAudioProvider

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


def _build_provider(settings: Settings) -> AudioProvider:
    if (
        settings.cadence_provider.strip().lower() == "command"
        and settings.cadence_provider_script.strip()
    ):
        return CommandAudioProvider(
            script_path=settings.cadence_provider_script.strip(),
            cache_dir=settings.stream_cache_dir,
            max_cache_mb=settings.cadence_cache_max_mb,
        )
    return PreviewAudioProvider()


def create_app(settings: Settings | None = None) -> FastAPI:
    cfg = settings or get_settings()

    @asynccontextmanager
    async def lifespan(app: FastAPI) -> AsyncIterator[None]:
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

        db = Database(cfg.db_path)
        await db.connect()
        http_client = httpx.AsyncClient(
            timeout=httpx.Timeout(12.0, read=30.0),
            limits=httpx.Limits(max_connections=64, max_keepalive_connections=24),
            follow_redirects=True,
        )
        navidrome = NavidromeClient(cfg.navidrome_url, http_client=http_client)
        catalog = ExternalCatalogClient(db=db, http_client=http_client)
        engine = DiscoveryEngine(db=db, navidrome=navidrome, catalog=catalog)
        provider = _build_provider(cfg)

        app.state.settings = cfg
        app.state.db = db
        app.state.http_client = http_client
        app.state.navidrome = navidrome
        app.state.catalog = catalog
        app.state.engine = engine
        app.state.provider = provider
        try:
            yield
        finally:
            await engine.aclose()
            await http_client.aclose()
            await db.close()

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
        expose_headers=["Content-Range", "Accept-Ranges", "Content-Length"],
    )
    app.include_router(v1_router)
    app.include_router(subsonic_router)
    app.include_router(mcp_router)

    @app.get("/health")
    @app.get("/api/health")
    async def health() -> dict[str, object]:
        provider = getattr(app.state, "provider", None)
        provider_name = str(getattr(provider, "name", cfg.effective_provider))
        full_streaming = bool(getattr(provider, "supports_full_save", False))
        nav_ok = await app.state.navidrome.server_reachable()
        return {
            "status": "ok",
            "service": "cadence",
            "version": __version__,
            "mode": "companion",
            "provider": provider_name,
            "discovery_enabled": True,
            "full_discovery_streaming": full_streaming,
            "navidrome_reachable": nav_ok,
            "mcp_enabled": True,
        }

    return app


app = create_app()
