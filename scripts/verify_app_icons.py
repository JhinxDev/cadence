#!/usr/bin/env python3
"""Verify Cadence iOS and CarPlay AppIcon.appiconset assets without external dependencies."""

from __future__ import annotations

import json
import struct
import sys
from pathlib import Path

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


def inspect_png(path: Path) -> tuple[int, int, int, bool]:
    """Return ``(width, height, color_type, has_transparency_chunk)`` for a PNG file."""
    data = path.read_bytes()
    if len(data) < 33 or data[:8] != PNG_SIGNATURE:
        raise ValueError(f"{path.name}: not a valid PNG file")

    offset = 8
    width = height = color_type = -1
    has_trns = False

    while offset + 8 <= len(data):
        length = struct.unpack(">I", data[offset : offset + 4])[0]
        chunk_type = data[offset + 4 : offset + 8]
        chunk_start = offset + 8
        chunk_end = chunk_start + length
        if chunk_end + 4 > len(data):
            raise ValueError(f"{path.name}: truncated PNG chunk {chunk_type!r}")

        if chunk_type == b"IHDR":
            if length != 13:
                raise ValueError(f"{path.name}: invalid IHDR length {length}")
            width, height, _bit_depth, color_type, _comp, _filt, _interlace = struct.unpack(
                ">IIBBBBB", data[chunk_start:chunk_end]
            )
        elif chunk_type == b"tRNS":
            has_trns = True
        elif chunk_type == b"IEND":
            break

        offset = chunk_end + 4

    if width <= 0 or height <= 0 or color_type < 0:
        raise ValueError(f"{path.name}: missing IHDR chunk")
    return width, height, color_type, has_trns


def verify_appiconset(appiconset_dir: Path) -> None:
    contents_path = appiconset_dir / "Contents.json"
    if not contents_path.is_file():
        raise SystemExit(f"Missing AppIcon Contents.json at {contents_path}")

    try:
        contents = json.loads(contents_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise SystemExit(f"Invalid JSON in {contents_path}: {exc}") from exc

    images = contents.get("images")
    if not isinstance(images, list) or not images:
        raise SystemExit(f"{contents_path}: 'images' must be a non-empty list")

    required_slots = {
        ("universal", "ios", "1024x1024", None): (1024, 1024),
        ("car", None, "60x60", "2x"): (120, 120),
        ("car", None, "60x60", "3x"): (180, 180),
    }
    found: dict[tuple[str | None, str | None, str | None, str | None], str] = {}

    for entry in images:
        if not isinstance(entry, dict):
            raise SystemExit(f"{contents_path}: image entry must be an object")
        key = (
            entry.get("idiom"),
            entry.get("platform"),
            entry.get("size"),
            entry.get("scale"),
        )
        filename = entry.get("filename")
        if key in required_slots:
            if not isinstance(filename, str) or not filename:
                raise SystemExit(f"{contents_path}: slot {key} is missing a filename")
            found[key] = filename

    missing = [slot for slot in required_slots if slot not in found]
    if missing:
        raise SystemExit(f"{contents_path}: missing required icon slots: {missing}")

    for slot, expected_size in required_slots.items():
        filename = found[slot]
        icon_path = appiconset_dir / filename
        if not icon_path.is_file():
            raise SystemExit(f"Missing icon file: {icon_path}")
        try:
            width, height, color_type, has_trns = inspect_png(icon_path)
        except ValueError as exc:
            raise SystemExit(str(exc)) from exc

        if (width, height) != expected_size:
            raise SystemExit(
                f"{icon_path.name}: expected {expected_size[0]}x{expected_size[1]}, got {width}x{height}"
            )
        # PNG color_type 2 == truecolor RGB (no alpha channel)
        if color_type != 2 or has_trns:
            raise SystemExit(
                f"{icon_path.name}: must be opaque RGB (color_type=2, no alpha/tRNS), "
                f"got color_type={color_type}, has_tRNS={has_trns}"
            )
        print(f"Verified {icon_path.name}: {width}x{height} opaque RGB")


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("Usage: verify_app_icons.py PATH_TO_APPICON_APPICONSET", file=sys.stderr)
        return 2
    verify_appiconset(Path(argv[1]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
