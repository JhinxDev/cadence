"""Standardized JSON-RPC 2.0 MCP server for Cadence Discovery Companion.

Exposes core library, search, personalized mixes, listening pulse, worth-saving
discovery tracks, playback history, lyrics, and library mutation tools over
Streamable HTTP (``POST /mcp``) and stdio (``cadence mcp``).
"""

from __future__ import annotations

import json
import sys
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from datetime import datetime
from typing import Any

from fastapi import APIRouter, Request, Response
from fastapi.responses import JSONResponse

from cadence import __version__
from cadence.auth import unseal_password, verify_session_token
from cadence.clients.catalog import ExternalCatalogClient, normalize_key
from cadence.clients.navidrome import NavidromeClient
from cadence.config import Settings
from cadence.db import Database
from cadence.engine.mixes import DiscoveryEngine
from cadence.engine.saver import save_discovery_track
from cadence.models import (
    CapabilitiesResponse,
    MixStyle,
    RadioMode,
)
from cadence.providers.base import AudioProvider

DEFAULT_PROTOCOL_VERSION = "2025-03-26"

router = APIRouter(tags=["mcp"])


@dataclass(frozen=True, slots=True)
class McpAuthContext:
    """Resolved credentials for user-scoped Cadence MCP tools."""

    username: str
    password: str


def _capabilities_dict(settings: Settings, provider: AudioProvider | None) -> dict[str, Any]:
    if provider is not None:
        full_enabled = bool(getattr(provider, "supports_full_save", False))
        provider_name = str(getattr(provider, "name", "preview"))
    else:
        full_enabled = settings.effective_provider == "command"
        provider_name = settings.effective_provider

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
    ).model_dump(mode="json")


CADENCE_MCP_TOOLS: list[dict[str, Any]] = [
    {
        "name": "cadence_health",
        "description": (
            "Return Cadence server health, version, active audio provider, "
            "and Navidrome reachability."
        ),
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    },
    {
        "name": "cadence_capabilities",
        "description": (
            "Return Cadence server capabilities (discovery, full streaming, "
            "save-to-library, delete, lyrics, and Subsonic proxy)."
        ),
        "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
    },
    {
        "name": "cadence_discovery_recent",
        "description": (
            "List recently cached external discovery tracks that have not yet "
            "been saved into Navidrome."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "limit": {"type": "integer", "minimum": 1, "maximum": 100, "default": 25},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_home",
        "description": (
            "Build the personalized Cadence home feed including speed dial, quick picks, "
            "Made For You mixes, worth-saving discoveries, and listening pulse."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "mood": {"type": "string", "default": "All"},
                "refresh": {"type": "boolean", "default": False},
                "local_hour": {"type": "integer", "minimum": 0, "maximum": 23},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_list_mixes",
        "description": (
            "List personalized Made For You mixes with IDs, descriptions, moods, "
            "track counts, and featured artists."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "mood": {"type": "string", "default": "All"},
                "refresh": {"type": "boolean", "default": False},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_get_mix",
        "description": "Fetch the full tracklist and metadata for a specific personalized mix ID.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "mix_id": {"type": "string"},
                "mood": {"type": "string", "default": "All"},
                "mode": {"type": "string", "enum": ["familiar", "balanced", "discover"]},
                "style": {
                    "type": "string",
                    "enum": ["natural", "deep_cuts", "upbeat", "chill"],
                    "default": "natural",
                },
                "seed": {"type": "integer"},
                "refresh": {"type": "boolean", "default": False},
            },
            "required": ["mix_id"],
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_search",
        "description": (
            "Run unified search across Navidrome library tracks/albums and external "
            "discovery catalog tracks and artists."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "minLength": 1, "maxLength": 120},
                "limit": {"type": "integer", "minimum": 1, "maximum": 30, "default": 15},
            },
            "required": ["query"],
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_search_suggest",
        "description": "Return fast search suggestions, top tracks, and top artists for a query.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "minLength": 1, "maxLength": 120},
            },
            "required": ["query"],
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_listening_pulse",
        "description": (
            "Return 7-day listening insights including play count, minutes listened, "
            "completion rate, top artists/genres/tracks, and vibe breakdown."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "local_hour": {"type": "integer", "minimum": 0, "maximum": 23},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_worth_saving",
        "description": (
            "Return discovery tracks recommended as worth saving into the Navidrome library."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "mood": {"type": "string", "default": "All"},
                "limit": {"type": "integer", "minimum": 1, "maximum": 50, "default": 20},
                "refresh": {"type": "boolean", "default": False},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_playback_history",
        "description": (
            "Read recent playback and interaction history events (play_start, play_complete, "
            "skip, save, star, unstar, radio_seed) from Cadence SQLite."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "limit": {"type": "integer", "minimum": 1, "maximum": 500, "default": 50},
                "since_hours": {"type": "integer", "minimum": 1, "maximum": 8760},
                "event_type": {
                    "type": "string",
                    "enum": [
                        "play_start",
                        "play_complete",
                        "skip",
                        "save",
                        "star",
                        "unstar",
                        "radio_seed",
                    ],
                },
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_lyrics",
        "description": "Fetch synced or plain lyrics for a track from LRCLIB or Navidrome.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "artist": {"type": "string", "minLength": 1},
                "title": {"type": "string", "minLength": 1},
                "duration_sec": {"type": "integer", "minimum": 1},
            },
            "required": ["artist", "title"],
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_star_track",
        "description": (
            "Star or unstar a library or discovery track. Optionally auto-save a discovery "
            "track when starred and a full-save provider is active."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "track_id": {"type": "string", "minLength": 1},
                "starred": {"type": "boolean", "default": True},
                "auto_save": {"type": "boolean", "default": False},
            },
            "required": ["track_id"],
            "additionalProperties": False,
        },
    },
    {
        "name": "cadence_save_track",
        "description": (
            "Save a discovery track (ext:*) into the Navidrome library when a full-save "
            "provider is enabled, or star an existing library track."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "track_id": {"type": "string", "minLength": 1},
                "star": {"type": "boolean", "default": False},
            },
            "required": ["track_id"],
            "additionalProperties": False,
        },
    },
]


_KNOWN_TOOL_NAMES = frozenset(tool["name"] for tool in CADENCE_MCP_TOOLS)


class CadenceMcpRuntime:
    """Adapter binding MCP tool calls directly to Cadence server state."""

    def __init__(
        self,
        *,
        settings: Settings,
        db: Database,
        navidrome: NavidromeClient,
        catalog: ExternalCatalogClient,
        engine: DiscoveryEngine,
        provider: AudioProvider | None,
    ) -> None:
        self.settings = settings
        self.db = db
        self.navidrome = navidrome
        self.catalog = catalog
        self.engine = engine
        self.provider = provider

    def _require_auth(self, auth: McpAuthContext | None) -> McpAuthContext:
        if auth is None:
            raise PermissionError(
                "Authentication required: send Authorization: Bearer <cadence_session_token> "
                "(from POST /api/v1/auth/login) or configure CADENCE_MCP_USERNAME and "
                "CADENCE_MCP_PASSWORD on the server."
            )
        return auth

    async def call_tool(
        self,
        name: str,
        args: dict[str, Any],
        auth: McpAuthContext | None,
    ) -> Any:
        if name not in _KNOWN_TOOL_NAMES:
            raise KeyError(name)

        if name == "cadence_health":
            nav_ok = await self.navidrome.server_reachable()
            provider_name = str(getattr(self.provider, "name", self.settings.effective_provider))
            full_streaming = bool(getattr(self.provider, "supports_full_save", False))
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

        if name == "cadence_capabilities":
            return _capabilities_dict(self.settings, self.provider)

        if name == "cadence_discovery_recent":
            limit = max(1, min(100, int(args.get("limit", 25))))
            tracks = await self.db.get_recent_discovery_tracks(limit=limit)
            return {
                "count": len(tracks),
                "tracks": [t.model_dump(mode="json") for t in tracks],
            }

        if name == "cadence_playback_history":
            limit = max(1, min(500, int(args.get("limit", 50))))
            since_hours = args.get("since_hours")
            event_type = str(args.get("event_type", "")).strip() or None
            since_ts = (
                int(time.time()) - max(1, int(since_hours)) * 3600
                if since_hours is not None
                else None
            )
            username = (
                auth.username
                if auth is not None
                else (self.settings.cadence_mcp_username.strip() or None)
            )
            if not username:
                self._require_auth(auth)
            events = await self.db.get_listening_events(
                username=str(username),
                since_ts=since_ts,
                limit=limit,
            )
            if event_type:
                events = [e for e in events if e.get("event_type") == event_type]
            return {"username": username, "count": len(events), "events": events}

        session = self._require_auth(auth)

        if name == "cadence_home":
            mood = str(args.get("mood", "All")).strip() or "All"
            refresh = bool(args.get("refresh", False))
            local_hour = args.get("local_hour")
            feed = await self.engine.build_home(
                session.username,
                session.password,
                mood=mood,
                force_refresh=refresh,
                local_hour=int(local_hour) if local_hour is not None else None,
            )
            return feed.model_dump(mode="json")

        if name == "cadence_list_mixes":
            mood = str(args.get("mood", "All")).strip() or "All"
            refresh = bool(args.get("refresh", False))
            feed = await self.engine.build_home(
                session.username,
                session.password,
                mood=mood,
                force_refresh=refresh,
            )
            return {
                "mood": feed.mood,
                "count": len(feed.made_for_you),
                "mixes": [m.model_dump(mode="json") for m in feed.made_for_you],
            }

        if name == "cadence_get_mix":
            mix_id = str(args.get("mix_id", "")).strip()
            if not mix_id:
                raise ValueError("mix_id is required")
            mood = str(args.get("mood", "All")).strip() or "All"
            mode_val = args.get("mode")
            mode: RadioMode | None = (
                str(mode_val)  # type: ignore[assignment]
                if mode_val in ("familiar", "balanced", "discover")
                else None
            )
            style_val = str(args.get("style", "natural")).strip()
            style: MixStyle = (
                style_val  # type: ignore[assignment]
                if style_val in ("natural", "deep_cuts", "upbeat", "chill")
                else "natural"
            )
            seed_val = args.get("seed")
            detail = await self.engine.build_mix(
                session.username,
                session.password,
                mix_id=mix_id,
                mood=mood,
                force_refresh=bool(args.get("refresh", False)),
                mode=mode,
                style=style,
                seed=int(seed_val) if seed_val is not None else None,
            )
            return detail.model_dump(mode="json")

        if name == "cadence_search":
            query = str(args.get("query", "")).strip()
            if not query:
                raise ValueError("query is required")
            limit = max(1, min(30, int(args.get("limit", 15))))
            nav_res = await self.navidrome.search(
                session.username,
                session.password,
                query,
                song_count=limit,
                album_count=min(8, limit),
            )
            profile = await self.engine.get_taste_profile(session.username, session.password)
            ext_raw = await self.catalog.search_tracks(query, limit=limit)
            lib_tracks = [self.navidrome.song_to_dto(s) for s in nav_res.get("song", [])]
            lib_albums = [self.navidrome.album_to_dto(a) for a in nav_res.get("album", [])]
            disc_tracks = [
                t for t in ext_raw if normalize_key(t.artist, t.title) not in profile.library_keys
            ]
            if disc_tracks:
                await self.db.upsert_discovery_tracks(disc_tracks)
            exact_artists = await self.catalog.search_artists(query, limit=4)
            return {
                "query": query,
                "library_tracks": [t.model_dump(mode="json") for t in lib_tracks],
                "discovery_tracks": [t.model_dump(mode="json") for t in disc_tracks],
                "library_albums": [a.model_dump(mode="json") for a in lib_albums],
                "artists": [a.model_dump(mode="json") for a in exact_artists],
            }

        if name == "cadence_search_suggest":
            query = str(args.get("query", "")).strip()
            if not query:
                raise ValueError("query is required")
            nav_res = await self.navidrome.search(
                session.username, session.password, query, song_count=5, album_count=3
            )
            ext_tracks = await self.catalog.search_tracks(query, limit=6)
            top_artists = await self.catalog.search_artists(query, limit=4)
            lib_tracks = [self.navidrome.song_to_dto(s) for s in nav_res.get("song", [])]
            suggestions: list[str] = []
            seen: set[str] = set()
            for candidate in [
                *(a.name for a in top_artists),
                *(f"{t.artist} - {t.title}" for t in lib_tracks[:3]),
                *(f"{t.artist} - {t.title}" for t in ext_tracks[:4]),
            ]:
                cleaned = " ".join(candidate.split()).strip()
                key = cleaned.lower()
                if cleaned and key not in seen and len(suggestions) < 6:
                    seen.add(key)
                    suggestions.append(cleaned)
            return {
                "query": query,
                "suggestions": suggestions,
                "top_tracks": [t.model_dump(mode="json") for t in [*lib_tracks, *ext_tracks][:5]],
                "top_artists": [a.model_dump(mode="json") for a in top_artists[:4]],
            }

        if name == "cadence_listening_pulse":
            local_hour = args.get("local_hour")
            pulse = await self.engine.build_insights(
                session.username,
                session.password,
                local_hour=int(local_hour) if local_hour is not None else None,
            )
            return pulse.model_dump(mode="json")

        if name == "cadence_worth_saving":
            mood = str(args.get("mood", "All")).strip() or "All"
            limit = max(1, min(50, int(args.get("limit", 20))))
            refresh = bool(args.get("refresh", False))
            feed = await self.engine.build_home(
                session.username,
                session.password,
                mood=mood,
                force_refresh=refresh,
            )
            items = feed.worth_saving[:limit]
            return {
                "mood": feed.mood,
                "count": len(items),
                "tracks": [t.model_dump(mode="json") for t in items],
            }

        if name == "cadence_lyrics":
            artist = str(args.get("artist", "")).strip()
            title = str(args.get("title", "")).strip()
            if not artist or not title:
                raise ValueError("artist and title are required")
            duration_sec = args.get("duration_sec")
            lyrics = await self.catalog.get_lyrics(
                artist,
                title,
                duration_sec=int(duration_sec) if duration_sec is not None else None,
            )
            if lyrics.lines:
                return lyrics.model_dump(mode="json")
            nav_lyrics = await self.navidrome.get_lyrics(
                session.username, session.password, artist, title
            )
            if nav_lyrics:
                return {
                    "title": title,
                    "artist": artist,
                    "synced": False,
                    "source": "navidrome",
                    "lines": [
                        {"time_ms": None, "text": ln}
                        for ln in nav_lyrics.splitlines()
                        if ln.strip()
                    ],
                    "plain_text": nav_lyrics,
                }
            return lyrics.model_dump(mode="json")

        if name == "cadence_star_track":
            track_id = str(args.get("track_id", "")).strip()
            if not track_id:
                raise ValueError("track_id is required")
            starred = bool(args.get("starred", True))
            auto_save = bool(args.get("auto_save", False))
            if not track_id.startswith("ext:"):
                await self.navidrome.star(
                    session.username, session.password, track_id, starred=starred
                )
                self.engine.invalidate_user(session.username)
                return {"track_id": track_id, "starred": starred, "saved_navidrome_id": track_id}
            track = await self.db.get_discovery_track(track_id)
            if track is None:
                raise ValueError(f"Discovery track not found: {track_id}")
            if track.navidrome_id:
                await self.navidrome.star(
                    session.username, session.password, track.navidrome_id, starred=starred
                )
                self.engine.invalidate_user(session.username)
                return {
                    "track_id": track_id,
                    "starred": starred,
                    "saved_navidrome_id": track.navidrome_id,
                }
            if starred and auto_save and getattr(self.provider, "supports_full_save", False):
                assert self.provider is not None
                saved = await save_discovery_track(
                    track=track,
                    username=session.username,
                    password=session.password,
                    db=self.db,
                    navidrome=self.navidrome,
                    provider=self.provider,
                    music_dir=self.settings.cadence_music_dir,
                    staging_dir=self.settings.stream_cache_dir,
                    star=True,
                )
                self.engine.invalidate_user(session.username)
                return {
                    "track_id": track_id,
                    "starred": True,
                    "saved_navidrome_id": saved.navidrome_id,
                }
            return {"track_id": track_id, "starred": starred, "saved_navidrome_id": None}

        if name == "cadence_save_track":
            track_id = str(args.get("track_id", "")).strip()
            if not track_id:
                raise ValueError("track_id is required")
            star = bool(args.get("star", False))
            if not track_id.startswith("ext:"):
                if star:
                    await self.navidrome.star(
                        session.username, session.password, track_id, starred=True
                    )
                    self.engine.invalidate_user(session.username)
                return {
                    "status": "already_in_library",
                    "track_id": track_id,
                    "navidrome_id": track_id,
                }
            track = await self.db.get_discovery_track(track_id)
            if track is None:
                raise ValueError(f"Discovery track not found: {track_id}")
            if not getattr(self.provider, "supports_full_save", False):
                raise RuntimeError("Full track saving requires a configured server audio provider.")
            assert self.provider is not None
            saved = await save_discovery_track(
                track=track,
                username=session.username,
                password=session.password,
                db=self.db,
                navidrome=self.navidrome,
                provider=self.provider,
                music_dir=self.settings.cadence_music_dir,
                staging_dir=self.settings.stream_cache_dir,
                star=star,
            )
            self.engine.invalidate_user(session.username)
            await self.db.record_listening_event(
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
            return saved.model_dump(mode="json")

        raise KeyError(name)


def _jsonrpc_result(req_id: Any, result: Any) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": req_id, "result": result}


def _jsonrpc_error(req_id: Any, code: int, message: str) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}


async def handle_mcp_request(
    runtime: CadenceMcpRuntime,
    payload: Any,
    auth: McpAuthContext | None = None,
) -> dict[str, Any] | None:
    """Process one JSON-RPC 2.0 MCP request; return None for notifications."""
    if not isinstance(payload, dict) or payload.get("jsonrpc") != "2.0":
        req_id = payload.get("id") if isinstance(payload, dict) else None
        return _jsonrpc_error(req_id, -32600, "Invalid JSON-RPC 2.0 request")

    req_id = payload.get("id")
    method = str(payload.get("method", ""))
    params = payload.get("params") if isinstance(payload.get("params"), dict) else {}

    if method.startswith("notifications/") or (
        req_id is None and method in {"initialized", "cancelled"}
    ):
        return None

    if method == "initialize":
        raw_ver = params.get("protocolVersion")
        protocol_version = (
            raw_ver.strip()
            if isinstance(raw_ver, str) and raw_ver.strip()
            else DEFAULT_PROTOCOL_VERSION
        )
        return _jsonrpc_result(
            req_id,
            {
                "protocolVersion": protocol_version,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "cadence", "version": __version__},
            },
        )

    if method == "ping":
        return _jsonrpc_result(req_id, {})

    if method == "tools/list":
        return _jsonrpc_result(req_id, {"tools": CADENCE_MCP_TOOLS})

    if method == "tools/call":
        name = str(params.get("name", "")).strip()
        args = params.get("arguments") if isinstance(params.get("arguments"), dict) else {}
        if not name:
            return _jsonrpc_error(req_id, -32602, "Missing tool name")
        try:
            data = await runtime.call_tool(name, args, auth)
        except KeyError:
            return _jsonrpc_error(req_id, -32601, f"Unknown MCP tool: {name}")
        except Exception as exc:
            return _jsonrpc_result(
                req_id,
                {
                    "isError": True,
                    "content": [{"type": "text", "text": str(exc)}],
                },
            )
        return _jsonrpc_result(
            req_id,
            {"content": [{"type": "text", "text": json.dumps(data, indent=2)}]},
        )

    return _jsonrpc_error(req_id, -32601, f"Unsupported MCP method: {method}")


async def resolve_mcp_auth_from_request(request: Request) -> McpAuthContext | None:
    """Resolve optional user credentials from Bearer token, X-Cadence-Token, or env defaults."""
    settings: Settings = request.app.state.settings
    token = ""
    auth_header = request.headers.get("Authorization", "")
    scheme, _, creds = auth_header.partition(" ")
    if scheme.lower() == "bearer" and creds.strip():
        token = creds.strip()
    elif request.headers.get("X-Cadence-Token"):
        token = request.headers["X-Cadence-Token"].strip()

    if token:
        session_id = verify_session_token(settings.cadence_secret_key, token)
        if session_id:
            db: Database = request.app.state.db
            row = await db.get_auth_session(session_id)
            if row is not None:
                try:
                    password = unseal_password(settings.cadence_secret_key, row["secret_blob"])
                    return McpAuthContext(username=str(row["username"]), password=password)
                except ValueError:
                    return None

    env_user = settings.cadence_mcp_username.strip()
    env_pass = settings.cadence_mcp_password
    if env_user and env_pass:
        return McpAuthContext(username=env_user, password=env_pass)

    return None


@router.api_route("/mcp", methods=["GET", "POST", "DELETE"])
async def mcp_http_endpoint(request: Request) -> Response:
    """Streamable HTTP MCP endpoint matching Vantage and Lumen Home conventions."""
    if request.method == "DELETE":
        return Response(status_code=204)

    if request.method == "GET":
        return JSONResponse(
            status_code=405,
            content={"error": "Use POST /mcp with JSON-RPC 2.0 payloads for Streamable HTTP MCP."},
        )

    try:
        payload = await request.json()
    except Exception as exc:
        return JSONResponse(
            status_code=400,
            content=_jsonrpc_error(None, -32700, f"Invalid JSON payload: {exc}"),
        )

    runtime = CadenceMcpRuntime(
        settings=request.app.state.settings,
        db=request.app.state.db,
        navidrome=request.app.state.navidrome,
        catalog=request.app.state.catalog,
        engine=request.app.state.engine,
        provider=getattr(request.app.state, "provider", None),
    )
    auth = await resolve_mcp_auth_from_request(request)

    if isinstance(payload, list):
        replies = []
        for entry in payload:
            reply = await handle_mcp_request(runtime, entry, auth)
            if reply is not None:
                replies.append(reply)
        if not replies:
            return Response(status_code=202)
        return JSONResponse(status_code=200, content=replies)

    reply = await handle_mcp_request(runtime, payload, auth)
    if reply is None:
        return Response(status_code=202)
    return JSONResponse(status_code=200, content=reply)


async def run_mcp_stdio(
    dispatch: Callable[[Any], Awaitable[dict[str, Any] | None]],
) -> None:
    """Serve newline-delimited JSON-RPC 2.0 MCP messages over stdin/stdout."""
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            payload = json.loads(line)
        except json.JSONDecodeError as exc:
            sys.stdout.write(json.dumps(_jsonrpc_error(None, -32700, str(exc))) + "\n")
            sys.stdout.flush()
            continue

        if isinstance(payload, list):
            replies = []
            for entry in payload:
                reply = await dispatch(entry)
                if reply is not None:
                    replies.append(reply)
            if replies:
                sys.stdout.write(json.dumps(replies) + "\n")
                sys.stdout.flush()
            continue

        reply = await dispatch(payload)
        if reply is not None:
            sys.stdout.write(json.dumps(reply) + "\n")
            sys.stdout.flush()
