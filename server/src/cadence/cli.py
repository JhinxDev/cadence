"""The `cadence` command: every agent tool in the terminal, signing in, and the stdio MCP server.

It talks to a server over HTTP after `cadence login`, or works on the database of this machine
with `--local` (used inside the server's container).
"""

import argparse
import asyncio
import getpass
import json
import os
import sys
import time
from pathlib import Path
from typing import Any, Literal, get_args, get_origin

import httpx
from pydantic.fields import FieldInfo

from cadence import __version__
from cadence.config import get_settings
from cadence.mcp import handle_mcp_request, rpc_error, run_mcp_stdio, server_listener
from cadence.services import open_service
from cadence.tools import TOOLS, Tool, ToolError, call_tool

# Saving a song or a playlist downloads audio first
_TIMEOUT = httpx.Timeout(20.0, read=300.0)


class CliError(Exception):
    """Something to tell the person at the terminal, without a stack trace."""


# Signing in


def login_file() -> Path:
    base = os.environ.get("APPDATA") if os.name == "nt" else os.environ.get("XDG_CONFIG_HOME")
    return (Path(base) if base else Path.home() / ".config") / "cadence" / "login.json"


def read_login() -> dict[str, Any]:
    try:
        saved = json.loads(login_file().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return saved if isinstance(saved, dict) else {}


def saved_token(url: str) -> str:
    """The saved token, but only for the server it belongs to."""
    saved = read_login()
    return str(saved.get("token") or "") if saved.get("url") == url.rstrip("/") else ""


def write_login(login: dict[str, Any]) -> None:
    path = login_file()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fresh = path.with_suffix(".new")
    fresh.unlink(missing_ok=True)
    # Only this user may read the token, from the first byte on
    with os.fdopen(os.open(fresh, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as file:
        json.dump(login, file)
    fresh.replace(path)


async def _try_token(url: str, token: str) -> None:
    async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
        await Remote(url, token, client).call("cadence_capabilities", {})


def _login(args: argparse.Namespace) -> dict[str, Any]:
    url = (args.url or read_login().get("url") or input("Server address: ")).strip().rstrip("/")
    if not url.startswith(("http://", "https://")):
        url = f"https://{url}"
    if args.with_token:
        token = sys.stdin.readline().strip()
        if not token:
            raise CliError("No token arrived on standard input.")
        asyncio.run(_try_token(url, token))
        write_login({"url": url, "token": token})
        return {"status": "signed in", "url": url}

    username = args.username or input("Username: ").strip()
    password = getpass.getpass("Password: ")
    try:
        resp = httpx.post(
            f"{url}/api/v1/auth/login",
            json={"username": username, "password": password},
            timeout=_TIMEOUT,
        )
    except (httpx.HTTPError, httpx.InvalidURL) as exc:
        raise CliError(f"{url} doesn't answer ({exc}).") from exc
    if resp.status_code == 401:
        raise CliError("Wrong username or password.")
    if resp.status_code != 200:
        raise CliError(f"{url} answered with status {resp.status_code}.")
    try:
        body = resp.json()
        login = {key: body[key] for key in ("username", "token", "expires_at")}
        until = time.strftime("%Y-%m-%d", time.localtime(login["expires_at"]))
    except (ValueError, KeyError, TypeError) as exc:
        raise CliError(f"{url} doesn't answer like a Cadence server.") from exc
    write_login({"url": url, **login})
    return {"status": "signed in", "url": url, "username": login["username"], "until": until}


def _logout() -> dict[str, Any]:
    login_file().unlink(missing_ok=True)
    return {"status": "signed out"}


# Talking to a server


class Remote:
    def __init__(self, url: str, token: str, client: httpx.AsyncClient) -> None:
        self.url = url.rstrip("/")
        self.token = token
        self.client = client

    async def send(self, payload: Any) -> Any:
        headers = {"Accept": "application/json, text/event-stream"}
        # Read again each time, so a running `cadence mcp` notices a new sign-in
        if token := self.token or saved_token(self.url):
            headers["Authorization"] = f"Bearer {token}"
        resp = await self.client.post(f"{self.url}/mcp", json=payload, headers=headers)
        if resp.status_code in (202, 204):
            return None
        resp.raise_for_status()
        return resp.json()

    async def relay(self, payload: Any) -> Any:
        """Pass a message on for a stdio client, which must always get an answer."""
        try:
            return await self.send(payload)
        except (httpx.HTTPError, ValueError) as exc:
            if not isinstance(payload, dict) or "id" not in payload:
                return None
            return rpc_error(payload["id"], -32000, f"The Cadence server didn't answer: {exc}")

    async def call(self, name: str, arguments: dict[str, Any]) -> Any:
        message = {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {"name": name, "arguments": arguments},
        }
        try:
            reply = await self.send(message)
        except (httpx.HTTPError, httpx.InvalidURL, ValueError) as exc:
            raise CliError(f"The Cadence server didn't answer: {exc}") from exc
        try:
            if "error" in reply:
                raise CliError(reply["error"].get("message", "The server refused the request."))
            text = reply["result"]["content"][0]["text"]
            if reply["result"].get("isError"):
                raise CliError(text)
            return json.loads(text)
        except (AttributeError, IndexError, KeyError, TypeError, ValueError) as exc:
            raise CliError(f"{self.url} doesn't answer like a Cadence server.") from exc


async def _run_tool(args: argparse.Namespace, tool: Tool, arguments: dict[str, Any]) -> Any:
    if args.local:
        settings = get_settings()
        async with open_service(settings) as service:
            try:
                return await call_tool(service, server_listener(settings), tool.name, arguments)
            except ToolError as exc:
                raise CliError(str(exc)) from exc
    async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
        return await Remote(args.url, args.token, client).call(tool.name, arguments)


async def _run_mcp(args: argparse.Namespace) -> None:
    if args.local:
        settings = get_settings()
        async with open_service(settings) as service:
            who = server_listener(settings)
            await run_mcp_stdio(lambda payload: handle_mcp_request(service, payload, who))
        return
    async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
        await run_mcp_stdio(Remote(args.url, args.token, client).relay)


# Commands


def _choices(field: FieldInfo) -> list[str] | None:
    options = [field.annotation, *get_args(field.annotation)]
    return next((list(get_args(o)) for o in options if get_origin(o) is Literal), None)


def _add_argument(parser: argparse.ArgumentParser, tool: Tool, name: str, field: FieldInfo) -> None:
    flags = tool.flags.get(name)
    options: dict[str, Any] = {"help": field.description, "default": argparse.SUPPRESS}
    kinds = [field.annotation, *get_args(field.annotation)]
    if field.annotation is bool:
        options["action"] = "store_false" if field.default is True else "store_true"
    elif get_origin(field.annotation) is list:
        parser.add_argument(name, nargs="+" if field.is_required() else "*", help=field.description)
        return
    else:
        options["type"] = int if int in kinds else str
        options["choices"] = _choices(field)
    if field.is_required() and not flags:
        options.pop("default")
        parser.add_argument(name, **options)
        return
    if field.is_required():
        options["required"] = True
    parser.add_argument(*(flags or (f"--{name.replace('_', '-')}",)), dest=name, **options)


_EVERYWHERE: tuple[tuple[str, dict[str, Any]], ...] = (
    ("--url", {"help": "Server address (or CADENCE_URL)"}),
    ("--token", {"help": "Sign-in token (or CADENCE_TOKEN)"}),
    ("--local", {"action": "store_true", "help": "Use this machine's database"}),
    ("--json", {"action": "store_true", "dest": "as_json", "help": "Print JSON"}),
)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="cadence", description="Cadence in the terminal")
    parser.add_argument("--version", action="version", version=f"cadence {__version__}")
    # These work before and after the command. After it they default to nothing, so that they
    # don't overwrite what was given before it
    after = argparse.ArgumentParser(add_help=False)
    for flag, options in _EVERYWHERE:
        parser.add_argument(flag, **options)
        after.add_argument(flag, **{**options, "default": argparse.SUPPRESS})
    commands = parser.add_subparsers(dest="command", required=True, metavar="command")

    def _command(name: str, help: str) -> argparse.ArgumentParser:
        return commands.add_parser(name, help=help, parents=[after])

    login = _command("login", "Sign in to a server and remember it")
    login.add_argument("--username")
    login.add_argument(
        "--with-token", action="store_true", help="Read a token or key from standard input"
    )
    _command("logout", "Forget the sign-in")
    _command("mcp", "Run the MCP server over stdin and stdout")
    for tool in TOOLS:
        command = _command(tool.command, tool.description)
        command.set_defaults(tool=tool)
        for name, info in tool.args.model_fields.items():
            _add_argument(command, tool, name, info)
    return parser


# Output


def _one_line(item: Any) -> str:
    if not isinstance(item, dict):
        return str(item)
    name = item.get("title") or item.get("name") or item.get("label") or item.get("text")
    if name is None:
        return ", ".join(f"{k}: {v}" for k, v in item.items() if not isinstance(v, (dict, list)))
    parts = [str(name)]
    for key in ("artist", "subtitle", "event_type", "release_date", "plays", "reason"):
        if item.get(key):
            parts.append(f"{item[key]} plays" if key == "plays" else str(item[key]))
    text = " · ".join(dict.fromkeys(parts))
    ref = item.get("id") or item.get("track_id") or item.get("key")
    return f"{text}  [{ref}]" if ref else text


def as_text(data: Any) -> str:
    """A short readable version. `--json` has everything."""
    if not isinstance(data, dict):
        return str(data)
    lines: list[str] = []
    for key, value in data.items():
        label = key.replace("_", " ").capitalize()
        if isinstance(value, dict):
            lines.append(f"{label}: {_one_line(value)}")
        elif isinstance(value, list) and value:
            if all(not isinstance(item, (dict, list)) for item in value):
                lines.append(f"{label}: {', '.join(map(str, value))}")
                continue
            lines += ["", f"{label}:", *(f"  {_one_line(item)}" for item in value)]
        elif not isinstance(value, list):
            lines.append(f"{label}: {value}")
    return "\n".join(lines).strip()


def _find_server(args: argparse.Namespace) -> None:
    if args.local:
        return
    args.url = (args.url or os.environ.get("CADENCE_URL") or read_login().get("url") or "").strip()
    args.token = (args.token or os.environ.get("CADENCE_TOKEN") or "").strip()
    if not args.url:
        args.local = True


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8")
    try:
        if args.command == "login":
            result = _login(args)
        elif args.command == "logout":
            result = _logout()
        else:
            _find_server(args)
            if args.command == "mcp":
                asyncio.run(_run_mcp(args))
                return 0
            tool: Tool = args.tool
            given = {k: v for k, v in vars(args).items() if k in tool.args.model_fields}
            result = asyncio.run(_run_tool(args, tool, given))
    except CliError as exc:
        if args.as_json:
            print(json.dumps({"error": str(exc)}, ensure_ascii=False))
        else:
            print(f"Error: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    print(json.dumps(result, indent=2, ensure_ascii=False) if args.as_json else as_text(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
