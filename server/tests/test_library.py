"""Saving new songs into the music folder, liking songs, and deleting them again."""

import asyncio
import threading
from pathlib import Path

import mutagen
import pytest
from conftest import (
    OTHER,
    TESTER,
    FakeProvider,
    FakeUpstream,
    catalog_track,
    login,
    settle,
    song_id,
)

from cadence.clients.catalog import normalize_key
from cadence.engine import saver
from cadence.providers.preview import PreviewAudioProvider
from cadence.services import CadenceService

SONG = song_id(0, 1)


async def _discovery(service: CadenceService, artist="Amber Vessel", title="Kite String", **extra):
    track = catalog_track(artist, title, **extra)
    await service.db.upsert_discovery_tracks([track])
    return track


async def _save(client, auth, track_id: str, **body):
    return await client.post(
        "/api/v1/library/save", json={"track_id": track_id, **body}, headers=auth
    )


async def _star(client, auth, track_id: str, **body):
    return await client.post(
        "/api/v1/library/star", json={"track_id": track_id, **body}, headers=auth
    )


async def _events(service: CadenceService, user: str = "tester") -> list[str]:
    return [r["event_type"] for r in await service.db.get_listening_events(user)]


def _files(folder: Path) -> list[str]:
    return sorted(p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file())


@pytest.fixture
def music(settings) -> Path:
    return settings.cadence_music_dir


# Saving


async def test_saving_puts_a_tagged_song_into_the_library(
    client, auth, service, music: Path, upstream: FakeUpstream
) -> None:
    track = await _discovery(service, year=2025, genre="Pop", album="First Light")

    answer = await _save(client, auth, track.id)

    body = answer.json()
    target = music / "Cadence" / "Amber Vessel" / "First Light" / "Kite String.mp3"
    assert answer.status_code == 200, answer.text
    assert (body["status"], body["file_path"]) == ("saved", str(target.resolve()))
    assert _files(music) == [
        "Cadence/Amber Vessel/First Light/Kite String.mp3",
        "Cadence/Amber Vessel/First Light/cover.jpg",
    ]
    assert (target.parent / "cover.jpg").read_bytes() == upstream.JPEG
    tags = mutagen.File(target, easy=True)
    assert (tags["title"], tags["artist"], tags["album"]) == (
        ["Kite String"],
        ["Amber Vessel"],
        ["First Light"],
    )
    assert (tags["date"], tags["genre"]) == (["2025"], ["Pop"])
    assert mutagen.File(target).tags.getall("APIC")[0].data == upstream.JPEG

    assert service.navidrome.scans == 1
    assert body["navidrome_id"] in service.navidrome.songs
    assert (await service.db.get_discovery_track(track.id)).navidrome_id == body["navidrome_id"]
    assert await _events(service) == ["save"]


@pytest.mark.parametrize("suffix", [".mp3", ".flac", ".m4a", ".opus"])
async def test_every_audio_format_is_tagged(
    client, app, make_service, tmp_path, audio_samples, music: Path, suffix: str
) -> None:
    if suffix not in audio_samples:
        pytest.skip("ffmpeg is needed to make this kind of file")
    provider = FakeProvider(tmp_path / "audio", audio_samples[suffix])
    app.state.service = service = await make_service(provider=provider)
    auth = await login(client)
    track = await _discovery(service, album="First Light")

    answer = await _save(client, auth, track.id)

    target = music / "Cadence" / "Amber Vessel" / "First Light" / f"Kite String{suffix}"
    tags = mutagen.File(target, easy=True)
    assert (tags["title"], tags["artist"], tags["album"]) == (
        ["Kite String"],
        ["Amber Vessel"],
        ["First Light"],
    )
    assert answer.json()["navidrome_id"], "Navidrome only finds a song that is tagged"


async def test_promotional_words_are_left_out_of_the_saved_title(
    client, auth, service, music: Path
) -> None:
    track = await _discovery(service, title="Kite String (Official Video)", album="")
    await _save(client, auth, track.id)
    assert "Cadence/Amber Vessel/Kite String/Kite String.mp3" in _files(music)


async def test_a_cover_is_only_taken_from_the_catalog(
    client, auth, service, music: Path, upstream: FakeUpstream
) -> None:
    track = await _discovery(service, artwork_url="http://192.168.0.1/admin.jpg")
    assert (await _save(client, auth, track.id)).status_code == 200
    assert not [p for p in _files(music) if p.endswith(".jpg")]
    assert upstream.requests == []


async def test_saving_twice_at_once_fetches_the_song_once(
    client, auth, service, provider: FakeProvider, music: Path
) -> None:
    provider.gate = asyncio.Event()
    track = await _discovery(service)

    both = [asyncio.create_task(_save(client, auth, track.id)) for _ in range(2)]
    while not provider.acquired:
        await asyncio.sleep(0.01)
    await asyncio.sleep(0.05)
    provider.gate.set()
    first, second = await asyncio.gather(*both)

    assert first.status_code == second.status_code == 200
    assert first.json() == second.json()
    assert provider.acquired == [track.id]
    assert await _events(service) == ["save"]
    assert service.navidrome.scans == 1


async def test_two_listeners_saving_the_same_song_at_once_both_succeed(
    service, provider: FakeProvider, music: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    both_copied = threading.Barrier(2, timeout=5)
    embed = saver._embed_tags
    written: list[Path] = []

    def _wait_for_the_other(file_path, *args) -> None:
        written.append(file_path)
        both_copied.wait()
        embed(file_path, *args)

    monkeypatch.setattr(saver, "_embed_tags", _wait_for_the_other)
    track = await _discovery(service)

    first, second = await asyncio.gather(
        service.save(TESTER, track.id), service.save(OTHER, track.id)
    )

    assert first.status == second.status == "saved"
    assert len(set(written)) == 2, "each writes into its own unfinished file"
    assert [f for f in _files(music) if "mp3" in f] == [
        "Cadence/Amber Vessel/Kite String Single/Kite String.mp3"
    ], "one file, and nothing half-written left behind"
    assert mutagen.File(first.file_path, easy=True)["title"] == ["Kite String"]


async def test_a_song_already_owned_is_not_fetched(
    client, auth, service, provider: FakeProvider, music: Path
) -> None:
    owned = service.navidrome.track(SONG)
    track = await _discovery(service, owned.artist, "Ete indien")

    answer = await _save(client, auth, track.id)

    assert answer.json()["status"] == "already_in_library"
    assert answer.json()["navidrome_id"] == SONG
    assert provider.acquired == [] and _files(music) == []


async def test_saving_a_library_song_changes_nothing(client, auth, service) -> None:
    answer = await _save(client, auth, SONG)
    assert answer.json() == {
        "status": "already_in_library",
        "track_id": SONG,
        "navidrome_id": SONG,
        "file_path": None,
    }
    assert await _events(service) == []


async def test_a_song_that_cannot_be_fetched_leaves_no_file(
    client, auth, service, provider: FakeProvider, music: Path
) -> None:
    track = await _discovery(service)
    provider.unavailable.add(track.id)

    answer = await _save(client, auth, track.id)

    assert answer.status_code == 404 and answer.json()["code"] == "track_unavailable"
    assert _files(music) == [] and await _events(service) == []
    assert service.navidrome.scans == 0


async def test_a_broken_provider_is_reported_as_such(
    client, auth, service, provider: FakeProvider, music: Path
) -> None:
    track = await _discovery(service)
    provider.broken = True
    assert (await _save(client, auth, track.id)).status_code == 502
    assert _files(music) == []


async def test_a_music_folder_that_refuses_writes_is_named(
    client, auth, service, monkeypatch: pytest.MonkeyPatch
) -> None:
    def _refuse(*args) -> None:
        raise PermissionError("read-only")

    monkeypatch.setattr(saver, "_file_into_library", _refuse)
    track = await _discovery(service)
    answer = await _save(client, auth, track.id)
    assert answer.status_code == 403
    assert "music folder" in answer.json()["detail"]


async def test_without_a_full_provider_saving_is_not_offered(client, app, make_service) -> None:
    app.state.service = service = await make_service(provider=PreviewAudioProvider())
    auth = await login(client)
    track = await _discovery(service)

    assert (await _save(client, auth, track.id)).status_code == 501
    capabilities = (await client.get("/api/v1/capabilities")).json()
    assert capabilities["save_to_library_enabled"] is False


@pytest.mark.parametrize(
    "name",
    [
        "..",
        "../..",
        "../../etc/passwd",
        "..\\..\\windows",
        "/etc/shadow",
        "C:\\Windows\\System32",
        "a/../../b",
        " . . ",
        "\x00name",
        'con<>:"|?*',
    ],
)
@pytest.mark.parametrize("field", ["artist", "title", "album"])
async def test_names_cannot_lead_out_of_the_music_folder(
    service, music: Path, tmp_path: Path, field: str, name: str
) -> None:
    values = {"artist": "Amber Vessel", "title": "Kite String", "album": "Album"}
    values[field] = name
    track = await _discovery(service, **values)
    outside = set(_files(tmp_path))

    saved = await service.save(TESTER, track.id)

    target = Path(saved.file_path)
    assert target.is_file()
    assert target.is_relative_to((music / "Cadence").resolve())
    assert len(target.relative_to(music.resolve()).parts) == 4
    new = set(_files(tmp_path)) - outside
    assert all(f.startswith(("music/Cadence/", "data/", "provider/")) for f in new), new


@pytest.mark.parametrize("letter", ["長", "é", "a"])
async def test_very_long_names_still_fit_a_linux_file_system(
    service, music: Path, letter: str
) -> None:
    track = await _discovery(service, letter * 300, letter * 300, album=letter * 300)

    saved = await service.save(TESTER, track.id)

    target = Path(saved.file_path)
    assert target.is_file()
    for part in target.relative_to(music.resolve()).parts:
        # 255 bytes is the limit, and the file has a longer name while it is being written
        assert len(part.encode()) <= 230


# Liking


async def test_liking_and_unliking_a_library_song(client, auth, service) -> None:
    liked = await _star(client, auth, song_id(5, 4))
    assert liked.json() == {
        "track_id": song_id(5, 4),
        "starred": True,
        "saved_navidrome_id": song_id(5, 4),
    }
    assert service.navidrome.songs[song_id(5, 4)]["starred"]
    await _star(client, auth, song_id(5, 4), starred=False)
    assert "starred" not in service.navidrome.songs[song_id(5, 4)]
    assert await _events(service) == ["unstar", "star"]


async def test_liking_a_new_song_remembers_it_without_saving(
    client, auth, service, provider: FakeProvider
) -> None:
    track = await _discovery(service)
    answer = await _star(client, auth, track.id)
    assert answer.json()["saved_navidrome_id"] is None
    assert provider.acquired == [] and service.navidrome.stars == []
    assert await _events(service) == ["star"]


@pytest.mark.parametrize(
    ("one", "other", "same"),
    [
        ("Kite", "Kite [Live]", False),
        ("Kite", "Kite [Amber Remix]", False),
        ("Kite (Live)", "Kite [Live]", True),
        ("Kite", "Kite [Remastered 2011]", True),
        ("Kite", "Kite [Bonus Track]", True),
        ("Kite", "Kite [Remastered Version]", True),
        ("Kite", "Kite [Original Mix]", True),
    ],
)
def test_brackets_that_name_another_recording_count(one, other, same) -> None:
    assert (normalize_key("A", one) == normalize_key("A", other)) is same


async def test_liking_a_new_song_can_save_it_too(client, auth, service) -> None:
    track = await _discovery(service)
    answer = await _star(client, auth, track.id, auto_save=True)
    new_id = answer.json()["saved_navidrome_id"]
    assert new_id and service.navidrome.songs[new_id]["starred"]
    assert sorted(await _events(service)) == ["save", "star"]


async def test_liking_a_new_song_the_listener_owns_likes_the_owned_one(
    client, auth, service
) -> None:
    track = await _discovery(service, "Amélie Korso", "Slow Tide")
    await _star(client, auth, track.id)
    assert service.navidrome.stars == [(song_id(0, 4), True)]


async def test_save_and_like_in_one_step(client, auth, service) -> None:
    track = await _discovery(service)
    answer = await _save(client, auth, track.id, star=True)
    assert service.navidrome.songs[answer.json()["navidrome_id"]]["starred"]


@pytest.mark.parametrize("starred", [True, False])
async def test_liking_a_song_navidrome_doesnt_have_is_a_404(client, auth, starred) -> None:
    assert (await _star(client, auth, "nope", starred=starred)).status_code == 404


# Deleting


def _place(music: Path, relative: str) -> Path:
    path = music / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"audio")
    return path


def _song_at(service, ident: str, relative: str) -> None:
    service.navidrome.add_song({"id": ident, "title": ident, "artist": "A", "path": relative})


async def test_deleting_removes_the_file_and_the_folders_it_emptied(
    client, auth, service, music: Path
) -> None:
    target = _place(music, "Amber Vessel/First Light/01 - Kite.mp3")
    _place(music, "Amber Vessel/First Light/cover.jpg")
    _place(music, "Amber Vessel/.DS_Store")
    _place(music, "Other/Keep/song.mp3")
    _song_at(service, "doomed", "Amber Vessel/First Light/01 - Kite.mp3")

    answer = await client.delete("/api/v1/library/tracks/doomed", headers=auth)

    assert answer.status_code == 200, answer.text
    assert answer.json()["deleted_path"] == "Amber Vessel/First Light/01 - Kite.mp3"
    assert not target.parent.exists()
    assert _files(music) == ["Amber Vessel/.DS_Store", "Other/Keep/song.mp3"]
    assert (music / "Amber Vessel").is_dir(), "a top-level folder stays"
    assert service.navidrome.scans == 1


async def test_deleting_keeps_folders_that_still_hold_music_or_other_files(
    client, auth, service, music: Path
) -> None:
    _place(music, "A/B/one.mp3")
    _place(music, "A/B/two.flac")
    _place(music, "A/B/cover.jpg")
    _place(music, "C/D/only.mp3")
    _place(music, "C/D/booklet.pdf")
    _song_at(service, "one", "A/B/one.mp3")
    _song_at(service, "only", "C/D/only.mp3")

    for ident in ("one", "only"):
        assert (await client.delete(f"/api/v1/library/tracks/{ident}", headers=auth)).is_success

    assert _files(music) == ["A/B/cover.jpg", "A/B/two.flac", "C/D/booklet.pdf"]


async def test_deleting_forgets_that_the_catalog_song_was_saved(client, auth, service) -> None:
    track = await _discovery(service)
    saved = (await _save(client, auth, track.id)).json()["navidrome_id"]
    service.navidrome.songs[saved]["path"] = (
        "Cadence/Amber Vessel/Kite String Single/Kite String.mp3"
    )

    assert (await client.delete(f"/api/v1/library/tracks/{saved}", headers=auth)).is_success

    assert (await service.db.get_discovery_track(track.id)).navidrome_id is None
    assert saved not in service.navidrome.songs


@pytest.mark.parametrize(
    "path", ["../outside.mp3", "A/../../outside.mp3", "{outside}", ".", "A/.."]
)
async def test_deleting_never_leaves_the_music_folder(
    client, auth, service, music: Path, tmp_path: Path, path: str
) -> None:
    outside = _place(tmp_path, "outside.mp3")
    _place(music, "A/keep.mp3")
    _song_at(service, "trick", path.format(outside=outside))

    answer = await client.delete("/api/v1/library/tracks/trick", headers=auth)

    assert answer.status_code == 403
    assert outside.exists() and _files(music) == ["A/keep.mp3"]
    assert service.navidrome.scans == 0


@pytest.mark.parametrize("ident", ["nope", SONG])
async def test_deleting_what_is_not_there_is_a_404(client, auth, ident) -> None:
    answer = await client.delete(f"/api/v1/library/tracks/{ident}", headers=auth)
    assert answer.status_code == 404


async def test_only_library_songs_can_be_deleted(client, auth) -> None:
    answer = await client.delete("/api/v1/library/tracks/ext:deezer:1", headers=auth)
    assert answer.status_code == 400


async def test_without_a_music_folder_there_is_no_deleting(client, auth, music: Path) -> None:
    music.rmdir()
    answer = await client.delete(f"/api/v1/library/tracks/{SONG}", headers=auth)
    assert answer.status_code == 501
    capabilities = (await client.get("/api/v1/capabilities")).json()
    assert capabilities["library_delete_enabled"] is False


async def test_a_saved_song_is_in_the_mixes_as_an_owned_one(client, auth, service) -> None:
    track = await _discovery(service)
    saved = (await _save(client, auth, track.id)).json()["navidrome_id"]
    await settle(service)
    album = await service.track(TESTER, saved)
    assert album.in_library and album.title == "Kite String"


async def test_deleting_while_navidrome_is_down_says_so(client, auth, service) -> None:
    service.navidrome.offline = True
    answer = await client.delete(f"/api/v1/library/tracks/{song_id(0, 1)}", headers=auth)
    assert (answer.status_code, answer.json()["code"]) == (503, "library_offline")
