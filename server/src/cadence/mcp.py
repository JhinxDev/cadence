"""MCP server for agents, over Streamable HTTP (`POST /mcp`) and stdio (`cadence mcp`)."""

import asyncio
import contextlib
import hmac
import json
import logging
import sys
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Any

from fastapi import APIRouter, HTTPException, Request, Response
from fastapi.responses import JSONResponse

from cadence import __version__
from cadence.auth import session_for_token
from cadence.config import Settings
from cadence.services import CadenceService, Listener
from cadence.tools import TOOLS, TOOLS_BY_NAME, ToolError, call_tool, to_text

logger = logging.getLogger("cadence.mcp")

PROTOCOL_VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
_SHORTEST_KEY = 24
_LARGEST_BATCH = 50

router = APIRouter(tags=["mcp"])


@dataclass(frozen=True, slots=True)
class ServerListener:
    """The account the server itself uses for agents that hold its private key."""

    username: str
    password: str


def server_listener(settings: Settings) -> ServerListener | None:
    username, password = settings.cadence_mcp_username.strip(), settings.cadence_mcp_password
    return ServerListener(username, password) if username and password else None


def _result(req_id: Any, result: Any) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": req_id, "result": result}


def rpc_error(req_id: Any, code: int, message: str) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}


def _said(req_id: Any, text: str, *, failed: bool = False) -> dict[str, Any]:
    content = {"content": [{"type": "text", "text": text}]}
    return _result(req_id, {**content, "isError": True} if failed else content)


async def handle_mcp_request(
    service: CadenceService, payload: Any, who: Listener | None
) -> dict[str, Any] | None:
    """Answer one JSON-RPC message. Notifications get no answer."""
    if not isinstance(payload, dict) or payload.get("jsonrpc") != "2.0":
        req_id = payload.get("id") if isinstance(payload, dict) else None
        return rpc_error(req_id, -32600, "Invalid JSON-RPC 2.0 request")
    if "id" not in payload:
        return None
    req_id, method = payload["id"], str(payload.get("method") or "")
    params = payload.get("params") if isinstance(payload.get("params"), dict) else {}

    if method == "initialize":
        asked = params.get("protocolVersion")
        return _result(
            req_id,
            {
                "protocolVersion": asked if asked in PROTOCOL_VERSIONS else PROTOCOL_VERSIONS[0],
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "cadence", "version": __version__},
            },
        )
    if method == "ping":
        return _result(req_id, {})
    if method == "tools/list":
        return _result(req_id, {"tools": [tool.listing() for tool in TOOLS]})
    if method != "tools/call":
        return rpc_error(req_id, -32601, f"Unsupported MCP method: {method}")

    name, arguments = params.get("name"), params.get("arguments") or {}
    if not isinstance(name, str) or name not in TOOLS_BY_NAME:
        return rpc_error(req_id, -32602, f"Unknown tool: {name}")
    if not isinstance(arguments, dict):
        return rpc_error(req_id, -32602, "Tool arguments must be an object")
    try:
        data = await call_tool(service, who, name, arguments)
    except ToolError as exc:
        return _said(req_id, str(exc), failed=True)
    except Exception:
        logger.exception("%s failed", name)
        return _said(req_id, "Something went wrong on the server. Its log has more.", failed=True)
    return _said(req_id, to_text(data))


async def _who_is_asking(request: Request) -> Listener | None:
    """The signed-in listener, or the server's own account for whoever holds its key."""
    scheme, _, token = request.headers.get("Authorization", "").partition(" ")
    if scheme.lower() != "bearer":
        token = request.headers.get("X-Cadence-Token", "")
    token = token.strip()
    if not token:
        return None
    settings: Settings = request.app.state.settings
    key = settings.cadence_mcp_token.strip()
    if len(key) >= _SHORTEST_KEY and hmac.compare_digest(token.encode(), key.encode()):
        return server_listener(settings)
    with contextlib.suppress(HTTPException):
        return await session_for_token(request.app.state.db, settings, token)
    return None


@router.api_route("/mcp", methods=["GET", "POST", "DELETE"])
async def mcp_http_endpoint(request: Request) -> Response:
    if request.method == "DELETE":
        return Response(status_code=204)
    if request.method == "GET":
        return JSONResponse(
            {"error": "Send JSON-RPC 2.0 messages with POST /mcp."}, status_code=405
        )
    try:
        payload = await request.json()
    except (ValueError, RecursionError):
        return JSONResponse(rpc_error(None, -32700, "The body is not JSON"), status_code=400)

    service: CadenceService = request.app.state.service
    who = await _who_is_asking(request)
    if isinstance(payload, list):
        if len(payload) > _LARGEST_BATCH:
            return JSONResponse(rpc_error(None, -32600, "Too many messages"), status_code=400)
        answers = [await handle_mcp_request(service, entry, who) for entry in payload]
        replies = [answer for answer in answers if answer is not None]
        return JSONResponse(replies) if replies else Response(status_code=202)
    reply = await handle_mcp_request(service, payload, who)
    return JSONResponse(reply) if reply is not None else Response(status_code=202)


async def run_mcp_stdio(dispatch: Callable[[Any], Awaitable[Any]]) -> None:
    """Serve JSON-RPC messages, one per line, over stdin and stdout."""
    for stream in (sys.stdin, sys.stdout):
        stream.reconfigure(encoding="utf-8")  # type: ignore[union-attr]

    def _write(reply: Any) -> None:
        sys.stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
        sys.stdout.flush()

    while line := await asyncio.to_thread(sys.stdin.readline):
        if not line.strip():
            continue
        try:
            payload = json.loads(line)
        except ValueError:
            _write(rpc_error(None, -32700, "The line is not JSON"))
            continue
        reply = await dispatch(payload)
        if reply is not None:
            _write(reply)
