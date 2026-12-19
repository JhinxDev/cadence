"""Scriptable CLI and stdio MCP entrypoint for Cadence Discovery Companion."""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import sys
from typing import Any

import httpx

from cadence import __version__
from cadence.clients.catalog import ExternalCatalogClient
from cadence.clients.navidrome import NavidromeClient
from cadence.config import Settings, get_settings
from cadence.db import Database
from cadence.engine.mixes import DiscoveryEngine
from cadence.main import _build_provider
from cadence.mcp import (
    CadenceMcpRuntime,
    McpAuthContext,
    handle_mcp_request,
    run_mcp_stdio,
)


def _default_url() -> str:
    return os.environ.get("CADENCE_URL", "").strip()


def _default_token() -> str:
    return os.environ.get("CADENCE_TOKEN", "").strip()


def _auth_headers(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"} if token else {}


def _emit(data: Any, *, as_json: bool) -> None:
    if as_json or isinstance(data, (dict, list)):
        print(json.dumps(data, indent=2))
    else:
        print(data)


async def _run_local_mcp() -> None:
    settings: Settings = get_settings()
    db = Database(settings.db_path)
    await db.connect()
    http_client = httpx.AsyncClient(
        timeout=httpx.Timeout(12.0, read=30.0),
        limits=httpx.Limits(max_connections=32, max_keepalive_connections=12),
        follow_redirects=True,
    )
    navidrome = NavidromeClient(settings.navidrome_url, http_client=http_client)
    catalog = ExternalCatalogClient(db=db, http_client=http_client)
    engine = DiscoveryEngine(db=db, navidrome=navidrome, catalog=catalog)
    provider = _build_provider(settings)
    runtime = CadenceMcpRuntime(
        settings=settings,
        db=db,
        navidrome=navidrome,
        catalog=catalog,
        engine=engine,
        provider=provider,
    )
    env_user = settings.cadence_mcp_username.strip()
    env_pass = settings.cadence_mcp_password
    auth = McpAuthContext(username=env_user, password=env_pass) if env_user and env_pass else None
    try:

        async def dispatch(payload: Any) -> dict[str, Any] | None:
            return await handle_mcp_request(runtime, payload, auth)

        await run_mcp_stdio(dispatch)
    finally:
        await engine.aclose()
        await http_client.aclose()
        await db.close()


async def _run_remote_mcp(base_url: str, token: str) -> None:
    endpoint = base_url.rstrip("/") + "/mcp"
    headers = {"Content-Type": "application/json", **_auth_headers(token)}
    async with httpx.AsyncClient(timeout=30.0) as client:

        async def dispatch(payload: Any) -> dict[str, Any] | None:
            resp = await client.post(endpoint, json=payload, headers=headers)
            if resp.status_code in (202, 204) or not resp.content:
                return None
            resp.raise_for_status()
            return resp.json()

        await run_mcp_stdio(dispatch)


async def _remote_mcp_tool(base_url: str, token: str, name: str, args: dict[str, Any]) -> Any:
    endpoint = base_url.rstrip("/") + "/mcp"
    headers = {"Content-Type": "application/json", **_auth_headers(token)}
    rpc = {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": {"name": name, "arguments": args},
    }
    async with httpx.AsyncClient(timeout=30.0) as client:
        resp = await client.post(endpoint, json=rpc, headers=headers)
        resp.raise_for_status()
        body = resp.json()
    if "error" in body:
        raise RuntimeError(body["error"].get("message", "MCP error"))
    result = body.get("result", {})
    text = (result.get("content") or [{}])[0].get("text", "")
    if result.get("isError"):
        raise RuntimeError(text or "MCP tool error")
    return json.loads(text) if text else result


async def _local_tool(name: str, args: dict[str, Any]) -> Any:
    settings: Settings = get_settings()
    db = Database(settings.db_path)
    await db.connect()
    http_client = httpx.AsyncClient(timeout=httpx.Timeout(12.0, read=30.0), follow_redirects=True)
    navidrome = NavidromeClient(settings.navidrome_url, http_client=http_client)
    catalog = ExternalCatalogClient(db=db, http_client=http_client)
    engine = DiscoveryEngine(db=db, navidrome=navidrome, catalog=catalog)
    provider = _build_provider(settings)
    runtime = CadenceMcpRuntime(
        settings=settings,
        db=db,
        navidrome=navidrome,
        catalog=catalog,
        engine=engine,
        provider=provider,
    )
    env_user = settings.cadence_mcp_username.strip()
    env_pass = settings.cadence_mcp_password
    auth = McpAuthContext(username=env_user, password=env_pass) if env_user and env_pass else None
    try:
        return await runtime.call_tool(name, args, auth)
    finally:
        await engine.aclose()
        await http_client.aclose()
        await db.close()


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="cadence",
        description="Cadence Discovery Companion CLI and MCP server",
    )
    parser.add_argument("--version", action="version", version=f"cadence {__version__}")
    parser.add_argument(
        "--url",
        default=_default_url(),
        help="Remote Cadence server base URL (or set CADENCE_URL)",
    )
    parser.add_argument(
        "--token",
        default=_default_token(),
        help="Cadence Bearer session token (or set CADENCE_TOKEN)",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        dest="as_json",
        help="Emit machine-readable JSON output",
    )

    sub = parser.add_subparsers(dest="command", required=True)

    mcp_p = sub.add_parser("mcp", help="Run Cadence MCP server over stdio")
    mcp_p.add_argument("--local", action="store_true", help="Force local SQLite/engine mode")

    sub.add_parser("health", help="Check Cadence server health")
    sub.add_parser("capabilities", help="Show Cadence server capabilities")

    home_p = sub.add_parser("home", help="Build the personalized home feed")
    home_p.add_argument("--mood", default="All")
    home_p.add_argument("--refresh", action="store_true")

    mixes_p = sub.add_parser("mixes", help="List personalized mixes")
    mixes_p.add_argument("--mood", default="All")
    mixes_p.add_argument("--refresh", action="store_true")

    mix_p = sub.add_parser("mix", help="Fetch a single personalized mix tracklist")
    mix_p.add_argument("mix_id")
    mix_p.add_argument("--mood", default="All")
    mix_p.add_argument("--mode", choices=["familiar", "balanced", "discover"])
    mix_p.add_argument(
        "--style",
        choices=["natural", "deep_cuts", "upbeat", "chill"],
        default="natural",
    )
    mix_p.add_argument("--seed", type=int)
    mix_p.add_argument("--refresh", action="store_true")

    search_p = sub.add_parser("search", help="Unified search across library and discovery")
    search_p.add_argument("query")
    search_p.add_argument("--limit", type=int, default=15)

    pulse_p = sub.add_parser("pulse", help="Show 7-day Listening Pulse insights")
    pulse_p.add_argument("--hour", type=int, dest="local_hour")

    ws_p = sub.add_parser("worth-saving", help="Show Worth Saving discovery tracks")
    ws_p.add_argument("--mood", default="All")
    ws_p.add_argument("--limit", type=int, default=20)
    ws_p.add_argument("--refresh", action="store_true")

    hist_p = sub.add_parser("history", help="Show recent playback and interaction events")
    hist_p.add_argument("--limit", type=int, default=50)
    hist_p.add_argument("--since-hours", type=int, dest="since_hours")
    hist_p.add_argument(
        "--event-type",
        choices=["play_start", "play_complete", "skip", "save", "star", "unstar", "radio_seed"],
    )

    disc_p = sub.add_parser("discovery", help="List recent cached discovery tracks")
    disc_p.add_argument("--limit", type=int, default=25)

    star_p = sub.add_parser("star", help="Star or unstar a track")
    star_p.add_argument("track_id")
    star_p.add_argument("--unstar", action="store_true")
    star_p.add_argument("--auto-save", action="store_true")

    save_p = sub.add_parser("save", help="Save a discovery track to Navidrome")
    save_p.add_argument("track_id")
    save_p.add_argument("--star", action="store_true")

    lyr_p = sub.add_parser("lyrics", help="Fetch synced or plain lyrics for a track")
    lyr_p.add_argument("--artist", required=True)
    lyr_p.add_argument("--title", required=True)
    lyr_p.add_argument("--duration", type=int, dest="duration_sec")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)

    if args.command == "mcp":
        if not args.local and args.url:
            asyncio.run(_run_remote_mcp(args.url, args.token))
        else:
            asyncio.run(_run_local_mcp())
        return 0

    tool_map: dict[str, tuple[str, dict[str, Any]]] = {
        "health": ("cadence_health", {}),
        "capabilities": ("cadence_capabilities", {}),
        "home": ("cadence_home", {"mood": args.mood, "refresh": args.refresh})
        if args.command == "home"
        else ("", {}),
        "mixes": ("cadence_list_mixes", {"mood": args.mood, "refresh": args.refresh})
        if args.command == "mixes"
        else ("", {}),
        "mix": (
            "cadence_get_mix",
            {
                "mix_id": args.mix_id,
                "mood": args.mood,
                "mode": args.mode,
                "style": args.style,
                "seed": args.seed,
                "refresh": args.refresh,
            },
        )
        if args.command == "mix"
        else ("", {}),
        "search": ("cadence_search", {"query": args.query, "limit": args.limit})
        if args.command == "search"
        else ("", {}),
        "pulse": ("cadence_listening_pulse", {"local_hour": args.local_hour})
        if args.command == "pulse"
        else ("", {}),
        "worth-saving": (
            "cadence_worth_saving",
            {"mood": args.mood, "limit": args.limit, "refresh": args.refresh},
        )
        if args.command == "worth-saving"
        else ("", {}),
        "history": (
            "cadence_playback_history",
            {
                "limit": args.limit,
                "since_hours": args.since_hours,
                "event_type": args.event_type,
            },
        )
        if args.command == "history"
        else ("", {}),
        "discovery": ("cadence_discovery_recent", {"limit": args.limit})
        if args.command == "discovery"
        else ("", {}),
        "star": (
            "cadence_star_track",
            {
                "track_id": args.track_id,
                "starred": not args.unstar,
                "auto_save": args.auto_save,
            },
        )
        if args.command == "star"
        else ("", {}),
        "save": ("cadence_save_track", {"track_id": args.track_id, "star": args.star})
        if args.command == "save"
        else ("", {}),
        "lyrics": (
            "cadence_lyrics",
            {
                "artist": args.artist,
                "title": args.title,
                "duration_sec": args.duration_sec,
            },
        )
        if args.command == "lyrics"
        else ("", {}),
    }

    tool_name, raw_params = tool_map[args.command]
    clean_params = {k: v for k, v in raw_params.items() if v is not None}

    try:
        if args.url:
            result = asyncio.run(_remote_mcp_tool(args.url, args.token, tool_name, clean_params))
        else:
            result = asyncio.run(_local_tool(tool_name, clean_params))
    except Exception as exc:
        if args.as_json:
            print(json.dumps({"error": str(exc)}))
        else:
            print(f"Error: {exc}", file=sys.stderr)
        return 1

    _emit(result, as_json=args.as_json)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
