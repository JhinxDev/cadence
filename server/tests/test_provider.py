"""The command provider: an operator's own program fetches full songs."""

import asyncio
import json
import os
import sys
import textwrap
import time
from pathlib import Path
from typing import Any

import pytest
from conftest import TESTER, catalog_track, login, make_settings, settle

from cadence.providers import command
from cadence.providers.base import ProviderBroken, TrackUnavailable
from cadence.providers.cache import enforce_cache_limit
from cadence.providers.command import CommandAudioProvider
from cadence.providers.preview import PreviewAudioProvider
from cadence.services import build_provider

# The song's title tells the program how to behave. Every run is written to runs.jsonl
SCRIPT = textwrap.dedent(
    """
    import json, os, sys, time
    from pathlib import Path

    here = Path(__file__).parent
    request = json.load(sys.stdin)
    with open(here / "runs.jsonl", "a", encoding="utf-8") as log:
        log.write(json.dumps({**request, "pid": os.getpid()}) + "\\n")

    title = request["title"]
    stem = request["output_stem"]
    target = Path(stem + ".mp3")
    size = 400_000 if "Big" in title else 20_000
    answer = {"file_path": str(target), "mime_type": "audio/mpeg", "source_label": "test"}

    def wait_for(name):
        while not (here / name).exists():
            time.sleep(0.01)

    if "Not Available" in title:
        print("no such song anywhere", file=sys.stderr)
        sys.exit(3)
    if "Crash" in title:
        target.write_bytes(b"x" * size)
        raise RuntimeError("the program fell over")
    if "Hang" in title:
        target.write_bytes(b"x" * size)
        time.sleep(30)
    if "Gibberish" in title:
        print("done!")
        sys.exit(0)
    if "Wrong Shape" in title:
        print(json.dumps(["no"]))
        sys.exit(0)
    if "No File" in title:
        print(json.dumps(answer))
        sys.exit(0)
    if "Empty" in title:
        target.write_bytes(b"")
    elif "Tiny" in title:
        target.write_bytes(b"x" * 100)
    elif "Slowly" in title:
        with target.open("wb") as file:
            file.write(b"a" * 10_000)
            file.flush()
            (here / "halfway").touch()
            wait_for("finish")
            file.write(b"b" * 10_000)
    else:
        target.write_bytes(b"x" * size)
    if "Snippet" in title:
        answer["is_preview"] = True
    if "Old Upload" in title:
        os.utime(target, (946684800, 946684800))
    print(json.dumps(answer))
    """
)


class _Asyncio:
    """``asyncio`` that starts a .py program with this Python, on every operating system."""

    def __getattr__(self, name: str) -> Any:
        return getattr(asyncio, name)

    async def create_subprocess_exec(self, program: str, **kwargs: Any):
        return await asyncio.create_subprocess_exec(sys.executable, program, **kwargs)


@pytest.fixture
def script(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    folder = tmp_path / "program"
    folder.mkdir()
    path = folder / "fetch.py"
    path.write_text(SCRIPT, encoding="utf-8")
    monkeypatch.setattr(command, "asyncio", _Asyncio())
    return path


@pytest.fixture
async def full(script: Path, tmp_path: Path):
    provider = CommandAudioProvider(str(script), tmp_path / "cache")
    yield provider
    (script.parent / "finish").touch()
    await provider.aclose()


def _runs(script: Path) -> list[dict]:
    log = script.parent / "runs.jsonl"
    if not log.exists():
        return []
    return [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]


def _song(title: str = "Kite String", **extra: Any):
    return catalog_track("Amber Vessel", title, **extra)


def _files(folder: Path) -> list[Path]:
    return [path for path in folder.rglob("*") if path.is_file()]


async def _until(condition) -> None:
    for _ in range(1000):
        if condition():
            return
        await asyncio.sleep(0.01)
    raise AssertionError("Waited too long")


# Success


async def test_the_program_is_told_what_to_fetch(full, script: Path) -> None:
    track = _song(isrc="XX0000000001", album="First Light", duration=201)

    found = await full.resolve_stream(track)

    [run] = _runs(script)
    run.pop("pid")
    stem = Path(run.pop("output_stem"))
    assert stem.is_relative_to(full.cache_dir) and stem.parent != full.cache_dir
    assert stem.name == found.file_path.stem == full._safe_stem(track.id)
    assert run == {
        "action": "resolve",
        "track_id": track.id,
        "artist": "Amber Vessel",
        "title": "Kite String",
        "album": "First Light",
        "duration_sec": 201,
        "isrc": "XX0000000001",
    }
    assert found.file_path.parent == full.cache_dir
    assert (found.mime_type, found.is_preview, found.source_label) == ("audio/mpeg", False, "test")


async def test_a_fetched_song_is_kept(full, script: Path) -> None:
    track = _song()
    assert not full.is_ready(track)

    first = await full.resolve_stream(track)
    again = await full.resolve_stream(track)

    assert full.is_ready(track)
    assert again.file_path == first.file_path and again.source_label == "cache"
    assert (await full.acquire_for_library(track, full.cache_dir)).file_path == first.file_path
    assert len(_runs(script)) == 1


async def test_fetching_for_the_library_says_so(full, script: Path, tmp_path: Path) -> None:
    found = await full.acquire_for_library(_song(), tmp_path / "staging")
    assert [r["action"] for r in _runs(script)] == ["acquire"]
    assert found.file_path.parent == tmp_path / "staging"
    assert _files(tmp_path / "staging") == [found.file_path]


@pytest.mark.parametrize("ident", ["ext:deezer:../../../etc/passwd", "ext:x:..", "..", "a/b\\c"])
async def test_an_odd_id_stays_inside_the_cache(full, ident: str) -> None:
    found = await full.resolve_stream(_song().model_copy(update={"id": ident}))
    assert found.file_path.resolve().parent == full.cache_dir.resolve()


async def test_a_snippet_is_never_taken_for_the_whole_song(full, script: Path) -> None:
    track = _song("Snippet")

    heard = await full.resolve_stream(track)

    assert heard.is_preview and heard.file_path.is_file()
    assert not full.is_ready(track)
    with pytest.raises(TrackUnavailable, match="only has a preview"):
        await full.acquire_for_library(track, full.cache_dir)
    assert len(_runs(script)) == 2


# Failure


@pytest.mark.parametrize(
    ("title", "says"),
    [
        ("Not Available", "exited 3: no such song anywhere"),
        ("Crash", "the program fell over"),
        ("Gibberish", "unreadable"),
        ("Wrong Shape", "unreadable"),
        ("No File", "missing audio file"),
        ("Empty", "missing audio file"),
    ],
)
async def test_a_song_the_program_cannot_deliver_is_unavailable(full, title, says) -> None:
    with pytest.raises(TrackUnavailable, match=says):
        await full.resolve_stream(_song(title))
    assert not full.is_ready(_song(title))


async def test_a_program_that_takes_too_long_is_stopped(
    full, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(command, "_TIMEOUT_SEC", 1.0)
    started = time.monotonic()
    with pytest.raises(TrackUnavailable, match="longer than"):
        await full.resolve_stream(_song("Hang"))
    assert time.monotonic() - started < 10


@pytest.mark.parametrize("title", ["Crash", "Hang"])
async def test_half_a_song_is_never_served_as_a_whole_one(
    full, script: Path, monkeypatch: pytest.MonkeyPatch, title: str
) -> None:
    monkeypatch.setattr(command, "_TIMEOUT_SEC", 1.0)
    for _ in range(2):
        with pytest.raises(TrackUnavailable):
            await full.resolve_stream(_song(title))

    assert len(_runs(script)) == 2, "it was asked for again instead of using the leftovers"
    assert _files(full.cache_dir) == []


async def test_only_old_leftovers_are_cleared(script: Path, tmp_path: Path) -> None:
    unfinished = tmp_path / "cache" / ".unfinished"
    left, running = unfinished / "left", unfinished / "running"
    for folder in (left, running):
        folder.mkdir(parents=True)
        (folder / "song.m4a").write_bytes(b"half")
    for folder, age in ((left, 7200), (running, 60)):
        os.utime(folder, (time.time() - age, time.time() - age))

    provider = CommandAudioProvider(str(script), tmp_path / "cache")
    assert not left.exists()
    assert running.exists(), "another Cadence may still be writing it"
    await provider.aclose()


async def test_a_missing_program_is_the_providers_fault(tmp_path: Path) -> None:
    provider = CommandAudioProvider(str(tmp_path / "gone.py"), tmp_path / "cache")
    with pytest.raises(ProviderBroken, match="not found"):
        await provider.resolve_stream(_song())


async def test_a_program_that_cannot_start_is_the_providers_fault(
    full, monkeypatch: pytest.MonkeyPatch
) -> None:
    async def _refuse(*args, **kwargs):
        raise PermissionError("not executable")

    shim = _Asyncio()
    shim.create_subprocess_exec = _refuse
    monkeypatch.setattr(command, "asyncio", shim)
    with pytest.raises(ProviderBroken, match="could not be started"):
        await full.resolve_stream(_song())


# Sharing one run


async def test_callers_asking_together_share_one_run(full, script: Path) -> None:
    track = _song("Slowly")
    first = asyncio.create_task(full.resolve_stream(track))
    await _until((script.parent / "halfway").exists)

    others = [
        asyncio.create_task(full.resolve_stream(track)),
        asyncio.create_task(full.acquire_for_library(track, full.cache_dir)),
    ]
    await asyncio.sleep(0.1)
    early = [t for t in others if t.done()]
    ready = full.is_ready(track)
    (script.parent / "finish").touch()
    results = await asyncio.gather(first, *others)

    assert not early and not ready, "nobody may be handed a half-written file"
    assert len({r.file_path for r in results}) == 1
    assert results[0].file_path.stat().st_size == 20_000
    assert len(_runs(script)) == 1


async def test_a_caller_that_gives_up_doesnt_stop_the_download(full, script: Path) -> None:
    track = _song("Slowly")
    gone = asyncio.create_task(full.resolve_stream(track))
    await _until((script.parent / "halfway").exists)

    gone.cancel()
    with pytest.raises(asyncio.CancelledError):
        await gone
    (script.parent / "finish").touch()
    found = await full.resolve_stream(track)

    assert found.file_path.stat().st_size == 20_000
    assert len(_runs(script)) == 1


async def test_closing_stops_the_program_and_clears_up(full, script: Path) -> None:
    track = _song("Slowly")
    waiting = asyncio.create_task(full.resolve_stream(track))
    await _until((script.parent / "halfway").exists)

    await full.aclose()

    with pytest.raises(asyncio.CancelledError):
        await waiting
    assert _files(full.cache_dir) == []


async def test_what_a_stopped_server_left_behind_is_removed(script: Path, tmp_path: Path) -> None:
    provider = CommandAudioProvider(str(script), tmp_path / "cache")
    waiting = asyncio.create_task(provider.resolve_stream(_song("Slowly")))
    await _until((script.parent / "halfway").exists)
    [folder] = (tmp_path / "cache" / ".unfinished").iterdir()
    os.utime(folder, (time.time() - 7200, time.time() - 7200))

    restarted = CommandAudioProvider(str(script), tmp_path / "cache")
    ready, leftovers = restarted.is_ready(_song("Slowly")), _files(tmp_path / "cache")
    await provider.aclose()

    assert not ready
    if os.name == "posix":  # Windows won't delete a file the old program still holds
        assert leftovers == []
    with pytest.raises(asyncio.CancelledError):
        await waiting


# The cache limit


async def test_the_songs_played_longest_ago_make_room(script: Path, tmp_path: Path) -> None:
    provider = CommandAudioProvider(str(script), tmp_path / "cache", max_cache_mb=1)
    one, two, three = (_song(f"Big {n}") for n in (1, 2, 3))
    for age, track in ((300, one), (200, two)):
        found = await provider.resolve_stream(track)
        then = found.file_path.stat().st_mtime - age
        os.utime(found.file_path, (then, then))

    await provider.resolve_stream(one)  # Played again, so it is now the freshest
    await provider.resolve_stream(three)

    assert [provider.is_ready(t) for t in (one, two, three)] == [True, False, True]


async def test_a_download_dated_long_ago_isnt_thrown_out_at_once(
    script: Path, tmp_path: Path
) -> None:
    provider = CommandAudioProvider(str(script), tmp_path / "cache", max_cache_mb=1)
    for n in (1, 2):
        await provider.resolve_stream(_song(f"Big {n}"))

    newest = await provider.resolve_stream(_song("Big Old Upload"))

    assert newest.file_path.exists()


async def test_a_limit_of_zero_keeps_everything(tmp_path: Path) -> None:
    (tmp_path / "a.mp3").write_bytes(bytes(2_000_000))
    enforce_cache_limit(tmp_path, 0)
    enforce_cache_limit(tmp_path / "missing", 1)
    assert (tmp_path / "a.mp3").exists()


async def test_a_tiny_file_is_not_taken_for_a_song_next_time(full, script: Path) -> None:
    for _ in range(2):
        await full.resolve_stream(_song("Tiny"))
    assert len(_runs(script)) == 2


# In the server


@pytest.fixture
async def served(client, app, make_service, script: Path, tmp_path: Path):
    settings = make_settings(
        tmp_path, CADENCE_PROVIDER="command", CADENCE_PROVIDER_SCRIPT=str(script)
    )
    provider = build_provider(settings)
    assert isinstance(provider, CommandAudioProvider)
    app.state.service = service = await make_service(settings=settings, provider=provider)
    yield service, await login(client)
    (script.parent / "finish").touch()


async def test_two_players_asking_at_once_start_one_download(client, served, script: Path) -> None:
    service, auth = served
    track = _song("Slowly")
    await service.db.upsert_discovery_tracks([track])
    url = f"/api/v1/stream/{track.id}"

    first = asyncio.create_task(client.get(url, headers=auth))
    await _until((script.parent / "halfway").exists)
    second = asyncio.create_task(client.get(url, headers={**auth, "Range": "bytes=15000-"}))
    await asyncio.sleep(0.1)
    (script.parent / "finish").touch()
    whole, tail = await asyncio.gather(first, second)

    assert (whole.status_code, len(whole.content)) == (200, 20_000)
    assert (tail.status_code, tail.content) == (206, b"b" * 5_000)
    assert "x-cadence-preview" not in whole.headers
    assert len(_runs(script)) == 1


async def test_a_player_that_leaves_doesnt_stop_the_download(client, served, script: Path) -> None:
    service, auth = served
    track = _song("Slowly")
    await service.db.upsert_discovery_tracks([track])

    gone = asyncio.create_task(client.get(f"/api/v1/stream/{track.id}", headers=auth))
    await _until((script.parent / "halfway").exists)
    gone.cancel()
    with pytest.raises(asyncio.CancelledError):
        await gone
    (script.parent / "finish").touch()
    answer = await client.get(f"/api/v1/stream/{track.id}", headers=auth)

    assert len(answer.content) == 20_000
    assert len(_runs(script)) == 1


async def test_saving_a_song_that_is_still_streaming_waits_for_all_of_it(
    served, script: Path
) -> None:
    service, _ = served
    track = _song("Slowly")
    await service.db.upsert_discovery_tracks([track])

    assert service.prepare([track]) == 1
    await _until((script.parent / "halfway").exists)
    saving = asyncio.create_task(service.save(TESTER, track.id))
    await asyncio.sleep(0.1)
    assert not saving.done()
    (script.parent / "finish").touch()
    saved = await saving
    await settle(service)

    assert Path(saved.file_path).read_bytes().endswith(b"b" * 10_000)


@pytest.mark.parametrize(
    ("provider", "script_path", "expected"),
    [
        ("command", "fetch.py", CommandAudioProvider),
        ("COMMAND", "fetch.py", CommandAudioProvider),
        ("command", "  ", PreviewAudioProvider),
        ("preview", "fetch.py", PreviewAudioProvider),
        ("something", "", PreviewAudioProvider),
    ],
)
def test_the_provider_follows_the_settings(tmp_path, provider, script_path, expected) -> None:
    settings = make_settings(
        tmp_path, CADENCE_PROVIDER=provider, CADENCE_PROVIDER_SCRIPT=script_path
    )
    assert type(build_provider(settings)) is expected


async def test_a_command_provider_without_a_program_is_honestly_a_preview_one(
    client, app, make_service, tmp_path: Path
) -> None:
    settings = make_settings(tmp_path, CADENCE_PROVIDER="command", CADENCE_PROVIDER_SCRIPT="")
    app.state.settings = settings
    app.state.service = service = await make_service(
        settings=settings, provider=build_provider(settings)
    )
    auth = await login(client)
    new = _song()
    await service.db.upsert_discovery_tracks([new])

    for path in ("/api/v1/capabilities", "/health"):
        said = (await client.get(path)).json()
        assert (said["provider"], said["full_discovery_streaming"]) == ("preview", False), path
    caps = (await client.get("/api/v1/capabilities")).json()
    assert caps["save_to_library_enabled"] is False
    saved = await client.post("/api/v1/library/save", json={"track_id": new.id}, headers=auth)
    assert saved.status_code == 501
