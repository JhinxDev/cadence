"""What the listener liked: songs and albums, from the library and from the catalog."""

import pytest
from conftest import (
    DAY,
    OTHER,
    TESTER,
    Clock,
    catalog_track,
    song_id,
)

from cadence.services import CadenceService

# The invented library's likes, the latest first
LIKED = [song_id(a, n) for a, n in ((6, 1), (2, 1), (1, 1), (0, 2), (0, 1), (7, 1), (8, 2))]


async def _likes(client, auth) -> dict:
    answer = await client.get("/api/v1/library/likes", headers=auth)
    assert answer.status_code == 200, answer.text
    return answer.json()


async def _ids(client, auth, kind: str) -> list[str]:
    return [item["id"] for item in (await _likes(client, auth))[kind]]


async def _star(client, auth, track_id: str, starred: bool = True) -> None:
    answer = await client.post(
        "/api/v1/library/star", json={"track_id": track_id, "starred": starred}, headers=auth
    )
    assert answer.status_code == 200, answer.text


async def _star_album(client, auth, album_id: str, starred: bool = True) -> None:
    answer = await client.post(
        "/api/v1/library/star-album",
        json={"album_id": album_id, "starred": starred},
        headers=auth,
    )
    assert answer.status_code == 200, answer.text
    assert answer.json() == {"album_id": album_id, "starred": starred}


async def _album(client, auth, album_id: str) -> dict:
    answer = await client.get(f"/api/v1/albums/{album_id}", headers=auth)
    assert answer.status_code == 200, answer.text
    return answer.json()


async def _new_song(service: CadenceService, title: str = "Kite String", artist="Amber Vessel"):
    track = catalog_track(artist, title)
    await service.db.upsert_discovery_tracks([track])
    return track


async def _release(service: CadenceService, artist: str, kind: str = "ep"):
    releases = await service.catalog.get_artist_releases(artist)
    release = next(r for r in releases if r.kind == kind)
    return await service.catalog.get_release(release.id)


def _into_library(service: CadenceService, album, tracks, album_id: str = "al-new") -> None:
    """The songs arrive in the library, as they would after saving them."""
    for number, track in enumerate(tracks, start=1):
        service.navidrome.add_song(
            {
                "id": f"{album_id}-{number}",
                "title": track.title,
                "artist": track.artist,
                "album": album.title,
                "albumId": album_id,
            }
        )
    service.engine.library_changed("tester")


# Songs


async def test_liked_songs_are_listed_latest_first(client, auth) -> None:
    body = await _likes(client, auth)

    assert [t["id"] for t in body["songs"]] == LIKED
    days = [t["liked_at"] for t in body["songs"]]
    assert days == sorted(days, reverse=True) and days[0] - days[1] > 39 * DAY
    assert all(t["is_starred"] and t["in_library"] for t in body["songs"])
    assert body["albums"] == []


async def test_a_liked_catalog_song_is_listed_until_it_is_unliked(
    client, auth, service, clock: Clock
) -> None:
    track = await _new_song(service)
    await _star(client, auth, track.id)

    first = (await _likes(client, auth))["songs"][0]
    assert (first["id"], first["in_library"], first["is_starred"]) == (track.id, False, True)
    assert abs(first["liked_at"] - clock.now().timestamp()) < 5

    clock.advance(seconds=60)
    await _star(client, auth, track.id, False)
    assert await _ids(client, auth, "songs") == LIKED

    clock.advance(seconds=60)
    await _star(client, auth, track.id)
    assert await _ids(client, auth, "songs") == [track.id, *LIKED]


async def test_an_old_like_of_a_catalog_song_stays(client, auth, service, clock: Clock) -> None:
    track = await _new_song(service)
    await _star(client, auth, track.id)
    clock.advance(days=400)

    songs = (await service.likes(TESTER)).songs

    assert track.id in [t.id for t in songs] and songs[0].is_starred


async def test_a_liked_song_saved_later_is_listed_once_as_the_library_copy(
    client, auth, service, clock: Clock
) -> None:
    track = await _new_song(service)
    await _star(client, auth, track.id)
    liked_at = (await _likes(client, auth))["songs"][0]["liked_at"]
    clock.advance(seconds=60)

    saved = await service.save(TESTER, track.id)

    songs = (await _likes(client, auth))["songs"]
    assert [t["id"] for t in songs] == [saved.navidrome_id, *LIKED]
    assert songs[0]["in_library"] and songs[0]["is_starred"]
    assert songs[0]["liked_at"] == liked_at, "it was liked before it was saved"

    clock.advance(seconds=60)
    await _star(client, auth, saved.navidrome_id, False)
    assert await _ids(client, auth, "songs") == LIKED


async def test_saving_with_a_like_lists_the_library_copy_once(client, auth, service) -> None:
    track = await _new_song(service)
    await _star(client, auth, track.id)
    saved = await service.save(TESTER, track.id, star=True)

    assert await _ids(client, auth, "songs") == [saved.navidrome_id, *LIKED]


async def test_a_saved_copy_tagged_differently_can_still_be_unliked(
    client, auth, service, clock: Clock
) -> None:
    track = await _new_song(service)
    await _star(client, auth, track.id)
    # The file arrives with other tags than the catalog had
    service.navidrome.add_song(
        {"id": "new-1", "title": "Kite String (2024 Master)", "artist": "Amber Vessel"}
    )
    await service.db.mark_discovery_saved(track.id, "new-1")
    service.engine.library_changed("tester")
    assert (await _ids(client, auth, "songs"))[0] == "new-1"

    clock.advance(seconds=60)
    await _star(client, auth, "new-1", False)

    assert await _ids(client, auth, "songs") == LIKED


async def test_a_song_unliked_in_another_app_stays_unliked(client, auth, service) -> None:
    await _star(client, auth, song_id(5, 4))
    assert song_id(5, 4) in await _ids(client, auth, "songs")

    del service.navidrome.songs[song_id(5, 4)]["starred"]

    assert song_id(5, 4) not in await _ids(client, auth, "songs")


async def test_likes_belong_to_one_listener(client, auth, other_auth, service) -> None:
    track = await _new_song(service)
    album = await _release(service, "Amber Vessel")
    await _star(client, auth, track.id)
    await _star_album(client, auth, album.id)

    theirs = await service.likes(OTHER)

    assert track.id not in [t.id for t in theirs.songs]
    assert theirs.albums == []
    assert (await _album(client, other_auth, album.id))["is_starred"] is False


async def test_likes_say_when_the_library_is_away(client, auth, service) -> None:
    service.navidrome.offline = True
    answer = await client.get("/api/v1/library/likes", headers=auth)
    assert answer.status_code == 503 and answer.json()["code"] == "library_offline"


# Albums


async def test_a_library_album_is_liked_by_its_album_id(client, auth, service) -> None:
    await _star_album(client, auth, "al-03")

    assert service.navidrome.called("star") == [{"albumId": ["al-03"]}]
    [card] = (await _likes(client, auth))["albums"]
    assert (card["id"], card["title"], card["artist"]) == (
        "al-03",
        "Mirage Circuit",
        "Dune Palace",
    )
    assert card["in_library"] and card["song_count"] == 5 and card["liked_at"]
    assert (await _album(client, auth, "al-03"))["is_starred"] is True

    await _star_album(client, auth, "al-03", False)

    assert service.navidrome.called("unstar") == [{"albumId": ["al-03"]}]
    assert (await _likes(client, auth))["albums"] == []
    assert (await _album(client, auth, "al-03"))["is_starred"] is False


async def test_a_catalog_album_is_liked_without_saving_it(client, auth, service, clock) -> None:
    album = await _release(service, "Amber Vessel")
    assert (await _album(client, auth, album.id))["is_starred"] is False

    await _star_album(client, auth, album.id)

    [card] = (await _likes(client, auth))["albums"]
    assert card == {
        "id": album.id,
        "title": album.title,
        "artist": "Amber Vessel",
        "year": album.year,
        "song_count": 4,
        "artwork_url": album.artwork_url,
        "in_library": False,
        "liked_at": card["liked_at"],
    }
    assert abs(card["liked_at"] - clock.now().timestamp()) < 5
    assert (await _album(client, auth, album.id))["is_starred"] is True
    assert service.navidrome.stars == [] and service.navidrome.starred_albums == {}

    await _star_album(client, auth, album.id, False)

    assert (await _likes(client, auth))["albums"] == []
    assert (await _album(client, auth, album.id))["is_starred"] is False


async def test_albums_of_both_kinds_are_listed_latest_first(client, auth, service, clock) -> None:
    album = await _release(service, "Amber Vessel")
    await _star_album(client, auth, "al-03")
    clock.advance(seconds=60)
    await _star_album(client, auth, album.id)
    clock.advance(seconds=60)
    await _star_album(client, auth, "al-05")

    assert await _ids(client, auth, "albums") == ["al-05", album.id, "al-03"]


async def test_liking_a_catalog_album_you_own_likes_the_library_one(client, auth, service) -> None:
    releases = await service.catalog.get_artist_releases("Amélie Korso")
    owned = await service.catalog.get_release(
        next(r for r in releases if r.title == "Cartes postales").id
    )

    await _star_album(client, auth, owned.id)

    assert list(service.navidrome.starred_albums) == ["al-00"]
    assert await service.db.get_liked_albums("tester") == []
    assert await _ids(client, auth, "albums") == ["al-00"]
    assert (await _album(client, auth, owned.id))["is_starred"] is True

    await _star_album(client, auth, owned.id, False)

    assert service.navidrome.starred_albums == {}
    assert (await _album(client, auth, owned.id))["is_starred"] is False


@pytest.mark.parametrize("suffix", ["(Deluxe Edition)", "(Remastered)"])
async def test_a_longer_edition_you_own_is_the_album(client, auth, service, suffix) -> None:
    album = await _release(service, "Amber Vessel")
    bonus = album.tracks[0].model_copy(update={"title": "Bonus Cut"})
    edition = album.model_copy(update={"title": f"{album.title} {suffix}"})
    _into_library(service, edition, [*album.tracks, bonus])

    await _star_album(client, auth, album.id)

    assert list(service.navidrome.starred_albums) == ["al-new"]
    assert await service.db.get_liked_albums("tester") == []
    assert (await _album(client, auth, album.id))["is_starred"] is True

    await _star_album(client, auth, album.id, False)

    assert service.navidrome.starred_albums == {}
    assert (await _album(client, auth, album.id))["is_starred"] is False


async def test_a_compilation_with_the_same_songs_is_another_album(client, auth, service) -> None:
    album = await _release(service, "Amber Vessel")
    _into_library(service, album.model_copy(update={"title": "Best Of"}), album.tracks)

    await _star_album(client, auth, album.id)

    assert service.navidrome.starred_albums == {}
    [card] = (await _likes(client, auth))["albums"]
    assert card["id"] == album.id


async def test_a_liked_album_saved_later_becomes_the_library_one(
    client, auth, service, clock: Clock
) -> None:
    album = await _release(service, "Amber Vessel")
    await _star_album(client, auth, album.id)
    liked_at = (await _likes(client, auth))["albums"][0]["liked_at"]
    clock.advance(seconds=60)

    _into_library(service, album, album.tracks[:2])
    [partly] = (await _likes(client, auth))["albums"]
    assert (partly["id"], partly["in_library"], partly["song_count"]) == (album.id, False, 4)
    assert (await _album(client, auth, "al-new"))["is_starred"] is False

    _into_library(service, album, album.tracks)
    [whole] = (await _likes(client, auth))["albums"]
    assert (whole["id"], whole["in_library"], whole["liked_at"]) == ("al-new", True, liked_at)
    assert (await _album(client, auth, "al-new"))["is_starred"] is True
    assert (await _album(client, auth, album.id))["is_starred"] is True


async def test_unliking_a_saved_album_by_its_library_id(client, auth, service) -> None:
    album = await _release(service, "Amber Vessel")
    await _star_album(client, auth, album.id)
    _into_library(service, album, album.tracks)

    await _star_album(client, auth, "al-new", False)

    assert (await _likes(client, auth))["albums"] == []
    assert (await _album(client, auth, album.id))["is_starred"] is False


async def test_unliking_a_saved_album_by_its_catalog_id(client, auth, service) -> None:
    album = await _release(service, "Amber Vessel")
    await _star_album(client, auth, album.id)
    _into_library(service, album, album.tracks)
    # Liked in another app as well
    await service.navidrome.star("tester", "secret123", "al-new", album=True)

    await _star_album(client, auth, album.id, False)

    assert service.navidrome.starred_albums == {}
    assert (await _likes(client, auth))["albums"] == []


async def test_a_single_never_stands_for_the_album_of_the_same_name(client, auth, service) -> None:
    single = await _release(service, "Amber Vessel", "single")
    await _star_album(client, auth, single.id)

    titles = [single.tracks[0].model_copy(update={"title": f"Deep Cut {n}"}) for n in range(8)]
    _into_library(service, single, [single.tracks[0], *titles])

    [card] = (await _likes(client, auth))["albums"]
    assert (card["id"], card["song_count"], card["in_library"]) == (single.id, 1, False)
    assert (await _album(client, auth, "al-new"))["is_starred"] is False


async def test_two_editions_of_one_record_are_one_like(client, auth, service) -> None:
    album = await _release(service, "Amber Vessel")
    await _star_album(client, auth, album.id)
    await service.db.like_album(
        "tester",
        "ext:deezer-album:999",
        title=album.title,
        artist=album.artist,
        year=album.year,
        song_count=4,
        artwork_url=None,
    )

    assert len((await _likes(client, auth))["albums"]) == 1

    await _star_album(client, auth, album.id, False)
    assert await service.db.get_liked_albums("tester") == []


async def test_editions_that_became_one_library_album_are_listed_once(
    client, auth, service
) -> None:
    album = await _release(service, "Amber Vessel")
    await _star_album(client, auth, album.id)
    await service.db.like_album(
        "tester",
        "ext:deezer-album:999",
        title=album.title,
        artist=album.artist,
        year=album.year,
        song_count=5,
        artwork_url=None,
    )
    bonus = album.tracks[0].model_copy(update={"title": "Bonus Cut"})
    _into_library(service, album, [*album.tracks, bonus])

    assert await _ids(client, auth, "albums") == ["al-new"]


async def test_albums_nobody_has_cannot_be_liked(client, auth) -> None:
    for album_id in ("al-nope", "ext:deezer-album:0"):
        for starred in (True, False):
            answer = await client.post(
                "/api/v1/library/star-album",
                json={"album_id": album_id, "starred": starred},
                headers=auth,
            )
            assert answer.status_code == 404, (album_id, starred, answer.text)


async def test_the_library_snapshot_knows_the_liked_albums(service, clock: Clock) -> None:
    await service.star_album(TESTER, "al-03", starred=True)
    clock.advance(seconds=60)
    await service.star_album(TESTER, "al-05", starred=True)

    library = await service.engine.library("tester", "secret123")

    assert [(a.id, a.in_library) for a in library.liked_albums] == [
        ("al-05", True),
        ("al-03", True),
    ]
    assert library.liked_albums[0].liked_at > library.liked_albums[1].liked_at
    assert library.liked_album_ids == {"al-03", "al-05"}


async def test_the_library_loads_even_when_likes_dont(service, monkeypatch) -> None:
    async def _refuse(username: str, password: str):
        raise RuntimeError("no likes today")

    monkeypatch.setattr(service.navidrome, "get_starred", _refuse)

    library = await service.engine.library("tester", "secret123")

    assert library.songs and library.liked_albums == [] and library.liked_album_ids == set()
