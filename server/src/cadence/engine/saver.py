"""Permanent save-to-Navidrome pipeline with metadata tagging and library scan."""

import asyncio
import contextlib
import os
import re
import shutil
from pathlib import Path

import httpx
from mutagen.flac import FLAC, Picture
from mutagen.id3 import APIC, COMM, TALB, TCON, TDRC, TIT2, TPE1
from mutagen.mp3 import MP3
from mutagen.mp4 import MP4, MP4Cover

from cadence.clients.catalog import clean_display_title, normalize_key
from cadence.clients.navidrome import NavidromeClient
from cadence.db import Database
from cadence.models import DeleteTrackResponse, SaveTrackResponse, TrackDTO
from cadence.providers.base import AudioProvider

INVALID_PATH_CHARS = re.compile(r'[<>:"/\\|?*\x00-\x1f]')
AUDIO_EXTENSIONS = {
    ".mp3",
    ".m4a",
    ".mp4",
    ".flac",
    ".ogg",
    ".opus",
    ".wav",
    ".aac",
    ".alac",
    ".wma",
}
SIDECAR_NAMES = {"cover.jpg", "cover.png", "folder.jpg", "source.txt", ".ds_store"}


def sanitize_segment(value: str, fallback: str = "Unknown") -> str:
    cleaned = INVALID_PATH_CHARS.sub("_", value.strip()).strip(". ")
    return cleaned[:100] or fallback


def _embed_tags(
    file_path: Path, track: TrackDTO, cover_bytes: bytes | None, cover_mime: str
) -> None:
    ext = file_path.suffix.lower()
    if ext in (".m4a", ".mp4", ".aac"):
        audio = MP4(file_path)
        audio["\xa9nam"] = [track.title]
        audio["\xa9ART"] = [track.artist]
        audio["aART"] = [track.artist]
        audio["\xa9alb"] = [track.album or track.title]
        audio["\xa9cmt"] = ["Cadence Discovery"]
        if track.year:
            audio["\xa9day"] = [str(track.year)]
        if track.genre:
            audio["\xa9gen"] = [track.genre]
        if cover_bytes:
            fmt = MP4Cover.FORMAT_PNG if "png" in cover_mime else MP4Cover.FORMAT_JPEG
            audio["covr"] = [MP4Cover(cover_bytes, imageformat=fmt)]
        audio.save()
    elif ext == ".mp3":
        audio = MP3(file_path)
        if audio.tags is None:
            audio.add_tags()
        audio.tags["TIT2"] = TIT2(encoding=3, text=track.title)
        audio.tags["TPE1"] = TPE1(encoding=3, text=track.artist)
        audio.tags["TALB"] = TALB(encoding=3, text=track.album or track.title)
        audio.tags["COMM::eng"] = COMM(encoding=3, lang="eng", desc="", text="Cadence Discovery")
        if track.year:
            audio.tags["TDRC"] = TDRC(encoding=3, text=str(track.year))
        if track.genre:
            audio.tags["TCON"] = TCON(encoding=3, text=track.genre)
        if cover_bytes:
            audio.tags["APIC:Cover"] = APIC(
                encoding=3, mime=cover_mime, type=3, desc="Cover", data=cover_bytes
            )
        audio.save()
    elif ext == ".flac":
        audio = FLAC(file_path)
        audio["title"] = track.title
        audio["artist"] = track.artist
        audio["albumartist"] = track.artist
        audio["album"] = track.album or track.title
        audio["comment"] = "Cadence Discovery"
        if track.year:
            audio["date"] = str(track.year)
        if track.genre:
            audio["genre"] = track.genre
        if cover_bytes:
            pic = Picture()
            pic.type = 3
            pic.mime = cover_mime
            pic.data = cover_bytes
            audio.clear_pictures()
            audio.add_picture(pic)
        audio.save()


async def _fetch_cover(url: str | None) -> tuple[bytes | None, str]:
    if not url or not url.startswith(("http://", "https://")):
        return None, "image/jpeg"
    try:
        async with httpx.AsyncClient(timeout=8.0, follow_redirects=True) as client:
            resp = await client.get(url)
            if resp.status_code == 200 and 256 < len(resp.content) <= 10 * 1024 * 1024:
                mime = resp.headers.get("content-type", "image/jpeg").split(";")[0].strip()
                if mime.startswith("image/"):
                    return resp.content, mime
    except Exception:
        pass
    return None, "image/jpeg"


async def save_discovery_track(
    *,
    track: TrackDTO,
    username: str,
    password: str,
    db: Database,
    navidrome: NavidromeClient,
    provider: AudioProvider,
    music_dir: Path,
    staging_dir: Path,
    star: bool = False,
) -> SaveTrackResponse:
    """Acquire full audio, tag, save under /music/Cadence, scan Navidrome, and optionally star."""
    if track.navidrome_id:
        if star:
            await navidrome.star(username, password, track.navidrome_id, starred=True)
        return SaveTrackResponse(
            status="already_in_library",
            track_id=track.id,
            navidrome_id=track.navidrome_id,
        )

    acquired = await provider.acquire_for_library(track, staging_dir)
    if acquired.file_path is None or not acquired.file_path.exists():
        raise RuntimeError("Provider failed to deliver a local audio file")

    clean_title = clean_display_title(track.title)
    clean_album = clean_display_title(track.album) if track.album else ""
    tagged_track = track.model_copy(update={"title": clean_title, "album": clean_album})

    artist_dir = sanitize_segment(tagged_track.artist)
    album_dir = sanitize_segment(tagged_track.album or tagged_track.title)
    title_stem = sanitize_segment(tagged_track.title)
    ext = acquired.file_path.suffix or ".m4a"

    cadence_root = (music_dir / "Cadence").resolve()
    cadence_root.mkdir(parents=True, exist_ok=True)
    dest_dir = (cadence_root / artist_dir / album_dir).resolve()
    if not dest_dir.is_relative_to(cadence_root):
        raise PermissionError("Refusing to write outside Cadence music directory")
    dest_dir.mkdir(parents=True, exist_ok=True)
    for parent in (cadence_root, cadence_root / artist_dir, dest_dir):
        with contextlib.suppress(OSError):
            os.chmod(parent, 0o755)

    dest_path = (dest_dir / f"{title_stem}{ext}").resolve()
    if not dest_path.is_relative_to(dest_dir):
        raise PermissionError("Invalid destination filename")
    tmp_path = dest_dir / f".{title_stem}.tmp{ext}"
    try:
        shutil.copy2(acquired.file_path, tmp_path)

        cover_bytes, cover_mime = await _fetch_cover(tagged_track.artwork_url)
        with contextlib.suppress(Exception):
            # Keep valid audio even if a container format rejects a specific tag field
            _embed_tags(tmp_path, tagged_track, cover_bytes, cover_mime)

        if cover_bytes and not (dest_dir / "cover.jpg").exists():
            cover_path = dest_dir / "cover.jpg"
            cover_path.write_bytes(cover_bytes)
            with contextlib.suppress(OSError):
                os.chmod(cover_path, 0o644)

        tmp_path.replace(dest_path)
    except BaseException:
        with contextlib.suppress(OSError):
            if tmp_path.exists():
                tmp_path.unlink()
        raise
    with contextlib.suppress(OSError):
        os.chmod(dest_path, 0o644)

    await navidrome.start_scan(username, password)
    target_key = normalize_key(tagged_track.artist, tagged_track.title)
    nav_id: str | None = None
    for attempt in range(12):
        await asyncio.sleep(0.6)
        scanning = await navidrome.get_scan_status(username, password)
        res = await navidrome.search(
            username,
            password,
            f"{tagged_track.artist} {tagged_track.title}",
            song_count=8,
            album_count=0,
            artist_count=0,
        )
        songs = res.get("song", [])
        match = next(
            (
                s
                for s in songs
                if normalize_key(str(s.get("artist") or ""), str(s.get("title") or ""))
                == target_key
            ),
            None,
        )
        if match is None:
            match = next(
                (
                    s
                    for s in songs
                    if tagged_track.title.lower() in (s.get("title") or "").lower()
                    and tagged_track.artist.lower().split(",")[0].strip()
                    in (s.get("artist") or "").lower()
                ),
                None,
            )
        if match:
            nav_id = str(match["id"])
            break
        if not scanning and attempt >= 1:
            break

    if nav_id:
        await db.mark_discovery_saved(track.id, nav_id)
        if star:
            await navidrome.star(username, password, nav_id, starred=True)

    return SaveTrackResponse(
        status="saved",
        track_id=track.id,
        navidrome_id=nav_id,
        file_path=str(dest_path),
    )


async def delete_library_track(
    *,
    track_id: str,
    username: str,
    password: str,
    db: Database,
    navidrome: NavidromeClient,
    music_dir: Path,
) -> DeleteTrackResponse:
    """Remove an owned audio file from /music safely and trigger a Navidrome rescan."""
    song = await navidrome.get_song(username, password, track_id)
    rel_path = song.get("path") if song else None
    if not song or not rel_path:
        raise FileNotFoundError("Track not found in Navidrome")

    music_root = music_dir.resolve()
    raw_path = Path(str(rel_path))
    target = (raw_path if raw_path.is_absolute() else music_root / raw_path).resolve()
    if not target.is_relative_to(music_root) or target == music_root:
        raise PermissionError("Refusing to delete path outside music library")

    if not target.exists() or not target.is_file():
        raise FileNotFoundError("Track audio file not found on disk")
    target.unlink()

    # Prune empty album / artist leaf folders safely without touching top-level roots
    parent = target.parent
    for _ in range(2):
        if parent == music_root or not parent.exists() or not parent.is_relative_to(music_root):
            break
        if len(parent.relative_to(music_root).parts) < 2:
            break
        entries = list(parent.iterdir())
        has_subdirs = any(e.is_dir() for e in entries)
        has_audio = any(e.is_file() and e.suffix.lower() in AUDIO_EXTENSIONS for e in entries)
        if has_subdirs or has_audio:
            break
        for entry in entries:
            if entry.is_file() and entry.name.lower() in SIDECAR_NAMES:
                with contextlib.suppress(OSError):
                    entry.unlink()
        try:
            parent.rmdir()
        except OSError:
            break
        parent = parent.parent

    await db.clear_navidrome_link(track_id)
    await navidrome.start_scan(username, password)
    return DeleteTrackResponse(
        status="deleted",
        track_id=track_id,
        deleted_path=str(rel_path),
    )
