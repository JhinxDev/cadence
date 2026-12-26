"""Puts new songs into the music folder, and takes songs out of it."""

import asyncio
import base64
import contextlib
import logging
import os
import re
import secrets
import shutil
import threading
from pathlib import Path

import httpx
import mutagen
from mutagen import MutagenError
from mutagen.flac import FLAC, Picture
from mutagen.id3 import APIC, COMM, TALB, TCON, TDRC, TIT2, TPE1
from mutagen.mp3 import MP3
from mutagen.mp4 import MP4, MP4Cover

from cadence.clients.catalog import clean_display_title, is_catalog_media_url, normalize_key
from cadence.clients.navidrome import NavidromeClient, NavidromeError
from cadence.db import Database
from cadence.models import DeleteTrackResponse, SaveTrackResponse, TrackDTO
from cadence.providers.base import AudioProvider, TrackUnavailable

logger = logging.getLogger("cadence.saver")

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


# One at a time, because two people may save the same song at the same moment
_filing = threading.Lock()


def sanitize_segment(value: str, fallback: str = "Unknown") -> str:
    cleaned = INVALID_PATH_CHARS.sub("_", value.strip()).strip(". ")[:100]
    # A Linux file name holds 255 bytes, which 100 characters of some scripts already pass
    cleaned = cleaned.encode()[:200].decode(errors="ignore").rstrip(". ")
    return cleaned or fallback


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
    elif ext in (".flac", ".ogg", ".opus"):
        # All three hold Vorbis comments. Only the way a cover is attached differs
        audio = FLAC(file_path) if ext == ".flac" else mutagen.File(file_path)
        if audio is None:
            raise ValueError("Not a recognisable Ogg file")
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
            if isinstance(audio, FLAC):
                audio.clear_pictures()
                audio.add_picture(pic)
            else:
                audio["metadata_block_picture"] = base64.b64encode(pic.write()).decode("ascii")
        audio.save()


async def _fetch_cover(client: httpx.AsyncClient, url: str | None) -> tuple[bytes | None, str]:
    if not url or not is_catalog_media_url(url):
        return None, "image/jpeg"
    with contextlib.suppress(httpx.HTTPError):
        resp = await client.get(url, timeout=8.0)
        mime = resp.headers.get("content-type", "image/jpeg").split(";")[0].strip()
        fits = 256 < len(resp.content) <= 10 * 1024 * 1024
        if resp.status_code == 200 and mime.startswith("image/") and fits:
            return resp.content, mime
    return None, "image/jpeg"


def _file_into_library(
    source: Path, track: TrackDTO, music_dir: Path, cover: bytes | None, cover_mime: str
) -> Path:
    """Copy the audio into the music folder with its tags. It appears there complete or not."""
    # One at a time: Windows spells a path differently when it is created during the check
    with _filing:
        root = (music_dir / "Cadence").resolve()
        artist, album = sanitize_segment(track.artist), sanitize_segment(track.album or track.title)
        folder = root / artist / album
        if not folder.resolve().is_relative_to(root):
            raise PermissionError("Refusing to write outside the Cadence music folder")
        folder.mkdir(parents=True, exist_ok=True)
    for parent in (root, folder.parent, folder):
        with contextlib.suppress(OSError):
            os.chmod(parent, 0o755)

    suffix = source.suffix or ".m4a"
    stem = sanitize_segment(track.title)
    target = folder / f"{stem}{suffix}"
    # Its own name, so two people saving the same song don't write into one file
    unfinished = folder / f".{stem}.{secrets.token_hex(4)}.tmp{suffix}"
    try:
        shutil.copyfile(source, unfinished)
        try:
            _embed_tags(unfinished, track, cover, cover_mime)
        except (MutagenError, ValueError, KeyError) as exc:
            # The song still plays without its tags
            logger.warning("No tags for %s: %s", target.name, exc)
            shutil.copyfile(source, unfinished)
        os.chmod(unfinished, 0o644)
        with _filing:
            unfinished.replace(target)
    finally:
        unfinished.unlink(missing_ok=True)
    if cover and not (folder / "cover.jpg").exists():
        with contextlib.suppress(OSError):
            (folder / "cover.jpg").write_bytes(cover)
            os.chmod(folder / "cover.jpg", 0o644)
    return target


async def _ask_for_scan(navidrome: NavidromeClient, username: str, password: str) -> None:
    """The change on disk is done, so a refused scan is no reason to report a failure."""
    try:
        await navidrome.start_scan(username, password)
    except (NavidromeError, httpx.HTTPError) as exc:
        # Only Navidrome's administrators may start one. Its own schedule finds the change too
        logger.warning("Navidrome did not start a scan: %s", exc or type(exc).__name__)


async def _find_after_scan(
    navidrome: NavidromeClient, username: str, password: str, track: TrackDTO
) -> str | None:
    """Wait until Navidrome lists the new file and return its id."""
    wanted = normalize_key(track.artist, track.title)
    for attempt in range(16):
        await asyncio.sleep(0.5)
        scanning = await navidrome.get_scan_status(username, password)
        found = await navidrome.search(
            username, password, f"{track.artist} {track.title}", song_count=20, album_count=0
        )
        for song in found.get("song", []):
            if normalize_key(str(song.get("artist") or ""), str(song.get("title") or "")) == wanted:
                return str(song["id"])
        if not scanning and attempt >= 3:
            break
    return None


async def save_discovery_track(
    *,
    track: TrackDTO,
    username: str,
    password: str,
    db: Database,
    navidrome: NavidromeClient,
    provider: AudioProvider,
    http_client: httpx.AsyncClient,
    music_dir: Path,
    staging_dir: Path,
) -> SaveTrackResponse:
    """Get the full song, tag it, put it in the music folder and have Navidrome pick it up."""
    acquired = await provider.acquire_for_library(track, staging_dir)
    if acquired.file_path is None or not acquired.file_path.exists():
        raise TrackUnavailable("The provider returned no audio file")
    tagged = track.model_copy(
        update={
            "title": clean_display_title(track.title),
            "album": clean_display_title(track.album) if track.album else "",
        }
    )
    cover, cover_mime = await _fetch_cover(http_client, track.artwork_url)
    target = await asyncio.to_thread(
        _file_into_library, acquired.file_path, tagged, music_dir, cover, cover_mime
    )
    await _ask_for_scan(navidrome, username, password)
    song_id = None
    with contextlib.suppress(NavidromeError, httpx.HTTPError):
        song_id = await _find_after_scan(navidrome, username, password, tagged)
    if song_id:
        await db.mark_discovery_saved(track.id, song_id)
    return SaveTrackResponse(
        status="saved", track_id=track.id, navidrome_id=song_id, file_path=str(target)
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
    await _ask_for_scan(navidrome, username, password)
    return DeleteTrackResponse(
        status="deleted",
        track_id=track_id,
        deleted_path=str(rel_path),
    )
