"""Measures how loud each song is, so the players can keep one volume.

Modern masters sit near -8 LUFS, older or quieter ones near -18. The apps play everything at
-14 LUFS, the level the big streaming services use. Songs are measured one at a time in the
background and never while the measuring tool (ffmpeg) is missing.
"""

import asyncio
import contextlib
import logging
import re
import shutil
import tempfile
from collections.abc import Awaitable, Callable, Iterable
from pathlib import Path
from statistics import median

from cadence.db import Database
from cadence.levels import level_change

logger = logging.getLogger("cadence.loudness")

_INTEGRATED_RE = re.compile(r"^\s*I:\s+(-?[\d.]+|-inf) LUFS", re.MULTILINE)
_PEAK_RE = re.compile(r"^\s*Peak:\s+(-?[\d.]+|-inf) dBFS", re.MULTILINE)
_SILENCE_LUFS = -60.0
_ENOUGH_SONGS = 20


class SongUnreadable(Exception):
    """A song could not be fetched. The message goes into the log, so it names no address."""


def parse_summary(output: str) -> tuple[float, float | None] | None:
    """Read the summary ffmpeg's ebur128 filter prints at the end."""
    summary = output[output.rfind("Summary:") :]
    loudness, peak = _INTEGRATED_RE.search(summary), _PEAK_RE.search(summary)
    if loudness is None or loudness[1] == "-inf":
        return None
    # No music reaches 0. A filter that failed to start still prints a summary full of zeros.
    if not _SILENCE_LUFS <= float(loudness[1]) < 0:
        return None
    return float(loudness[1]), float(peak[1]) if peak and peak[1] != "-inf" else None


class LoudnessMeter:
    def __init__(self, db: Database, work_dir: Path, ffmpeg: str | None = None) -> None:
        self.db = db
        self.work_dir = work_dir
        self.ffmpeg = ffmpeg or shutil.which("ffmpeg")
        self._gains: dict[str, float | None] = {}
        self._usual_gain: float | None = None
        self._busy = asyncio.Lock()
        self._library_run: asyncio.Task[None] | None = None
        self._single_runs: set[asyncio.Task[None]] = set()

    @property
    def enabled(self) -> bool:
        return self.ffmpeg is not None

    async def load(self) -> None:
        self._remember(await self.db.get_loudness())

    def gain_for(self, track_id: str) -> float | None:
        """The change for this song, or the usual one while nobody measured it yet."""
        gain = self._gains.get(track_id)
        return self._usual_gain if gain is None else gain

    def _remember(self, found: dict[str, tuple[float | None, float | None]]) -> None:
        for track_id, (loudness, peak) in found.items():
            self._gains[track_id] = None if loudness is None else level_change(loudness, peak)
        known = [gain for gain in self._gains.values() if gain is not None]
        self._usual_gain = round(median(known), 1) if len(known) >= _ENOUGH_SONGS else None

    async def _measure(self, path: Path) -> tuple[float, float | None] | None:
        command = [
            *([nice, "-n", "19"] if (nice := shutil.which("nice")) else []),
            str(self.ffmpeg),
            *("-nostdin", "-hide_banner", "-nostats", "-threads", "1"),
            # Not "quiet": ffmpeg 5, which Debian 12 has, doesn't know it
            *("-i", str(path), "-map", "0:a:0", "-af", "ebur128=peak=true:framelog=verbose"),
            *("-f", "null", "-"),
        ]
        proc = await asyncio.create_subprocess_exec(
            *command,
            stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.PIPE,
        )
        try:
            _, stderr = await asyncio.wait_for(proc.communicate(), timeout=180.0)
        except BaseException:
            if proc.returncode is None:
                with contextlib.suppress(ProcessLookupError):
                    proc.kill()
                await proc.wait()
            raise
        if proc.returncode != 0:
            return None
        return parse_summary(stderr.decode("utf-8", errors="replace"))

    async def measure_file(self, track_id: str, path: Path) -> None:
        async with self._busy:
            if track_id in self._gains or not self.enabled:
                return
            found = await self._measure(path)
            loudness, peak = found or (None, None)
            await self.db.set_loudness(track_id, loudness, peak)
            self._remember({track_id: (loudness, peak)})

    def measure_soon(self, track_id: str, path: Path) -> None:
        """Measure one finished file in the background."""
        if not self.enabled or track_id in self._gains:
            return

        async def _run() -> None:
            with contextlib.suppress(OSError, TimeoutError):
                await self.measure_file(track_id, path)

        task = asyncio.create_task(_run())
        self._single_runs.add(task)
        task.add_done_callback(self._single_runs.discard)

    def measure_library(
        self, track_ids: Iterable[str], fetch: Callable[[str, Path], Awaitable[bool]]
    ) -> None:
        """Work through the songs nobody measured yet. ``fetch`` writes one song to a path."""
        if not self.enabled or (self._library_run and not self._library_run.done()):
            return
        todo = [track_id for track_id in track_ids if track_id not in self._gains]
        if todo:
            self._library_run = asyncio.create_task(self._run_library(todo, fetch))

    async def _run_library(
        self, todo: list[str], fetch: Callable[[str, Path], Awaitable[bool]]
    ) -> None:
        self.work_dir.mkdir(parents=True, exist_ok=True)
        logger.info("Measuring the loudness of %d songs", len(todo))
        failures = 0
        with tempfile.TemporaryDirectory(dir=self.work_dir, prefix="loudness-") as folder:
            path = Path(folder) / "song"
            for track_id in todo:
                try:
                    if await fetch(track_id, path):
                        await self.measure_file(track_id, path)
                    failures = 0
                except Exception as exc:
                    failures += 1
                    # Other errors may quote the address, which holds sign-in details
                    why = str(exc) if isinstance(exc, SongUnreadable) else type(exc).__name__
                    logger.warning("Could not measure %s: %s", track_id, why)
                    if failures >= 5:
                        logger.warning("Loudness measuring stopped, the next Home starts it again")
                        return
                await asyncio.sleep(0.5)

    async def aclose(self) -> None:
        tasks = [*self._single_runs, *([self._library_run] if self._library_run else [])]
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
