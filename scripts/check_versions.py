#!/usr/bin/env python3
"""Fail unless every Cadence version field, and the release tag when given, is the same.

Usage: python scripts/check_versions.py [TAG]

The server, desktop and iOS apps share one version. The Windows installer takes its name and
program version from the desktop files, so a tag that runs ahead of them would publish an old
installer under a new release.
"""

from __future__ import annotations

import json
import re
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def read(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


def first_match(path: str, pattern: str) -> str | None:
    """Return the first captured group, for files the standard library cannot parse."""
    match = re.search(pattern, read(path), re.MULTILINE)
    return match.group(1) if match else None


def locked(path: str, package: str) -> str | None:
    """Return the version that a TOML lock file records for one of our own packages."""
    packages = tomllib.loads(read(path))["package"]
    return next((entry["version"] for entry in packages if entry["name"] == package), None)


def collect() -> dict[str, str | None]:
    npm_lock = json.loads(read("desktop/package-lock.json"))
    return {
        "desktop/package.json": json.loads(read("desktop/package.json"))["version"],
        "desktop/package-lock.json": npm_lock["version"],
        "desktop/package-lock.json, root package": npm_lock["packages"][""]["version"],
        "desktop/src-tauri/tauri.conf.json": json.loads(read("desktop/src-tauri/tauri.conf.json"))[
            "version"
        ],
        "desktop/src-tauri/Cargo.toml": tomllib.loads(read("desktop/src-tauri/Cargo.toml"))[
            "package"
        ]["version"],
        "desktop/src-tauri/Cargo.lock": locked("desktop/src-tauri/Cargo.lock", "cadence-desktop"),
        "server/pyproject.toml": tomllib.loads(read("server/pyproject.toml"))["project"]["version"],
        "server/src/cadence/__init__.py": first_match(
            "server/src/cadence/__init__.py", r'^__version__ = "([^"]+)"'
        ),
        "server/uv.lock": locked("server/uv.lock", "cadence-server"),
        "ios/project.yml": first_match("ios/project.yml", r'^\s*MARKETING_VERSION: "?([^"\s]+)'),
        "CHANGELOG.md, newest release": first_match("CHANGELOG.md", r"^## \[(\d[^\]]*)\]"),
    }


def main(argv: list[str]) -> int:
    versions = collect()
    tag = argv[1] if len(argv) > 1 else ""
    if tag:
        versions[f"release tag {tag}"] = tag.removeprefix("v")

    if None not in versions.values() and len(set(versions.values())) == 1:
        print(f"All {len(versions)} version fields say {versions['desktop/package.json']}.")
        return 0

    print(
        "The version fields differ. Set them all to the same version before releasing:",
        file=sys.stderr,
    )
    for field, version in versions.items():
        print(f"  {version or 'missing':<10} {field}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
