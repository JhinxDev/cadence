# Cadence server API

Everything the Cadence server offers on top of the Navidrome (`/rest/*`) proxy. All routes below start with `/api/v1` and, except `capabilities` and `auth/login`, need `Authorization: Bearer <token>`. Audio elements that cannot send headers may use `?token=<token>` on `/stream` and `/artwork`.

## Feature flags

`GET /capabilities` returns `features`, a list of strings. A client only uses a route below when its flag is present, so new apps keep working with older servers and with plain Navidrome.

| Flag | What it unlocks |
| --- | --- |
| `events_batch` | `POST /events/batch`, plus `event_id`, `occurred_at` and `device` on events |
| `stream_errors` | Machine-readable stream failures |
| `feedback` | `/feedback` |
| `releases` | `/releases`, `new_releases` on Home, `/albums/{id}` |
| `artist_pages` | `/artists/profile` |
| `playback_state` | `/playback/state` |
| `playlists` | `/playlists` with library and discovery tracks mixed |
| `loudness` | `gain_db` on tracks |
| `stats` | `/stats` |
| `daily_mixes` | Mixes stay the same all day until the listener asks for a new one |
| `likes` | `/library/likes` and `/library/star-album`, `is_starred` on albums |
| `artist_songs` | `/artists/songs` |
| `discovery_playlists` | Mixes of the kind `discovery` on Home |

## Tracks

New optional fields on every track: `album_id`, `artist_id`, `track_number`, `disc_number` (library tracks only) and `gain_db`.

`gain_db` is the change that brings the track to the shared listening level (-14 LUFS), already limited so the peak never clips. Players multiply their volume by `10^(gain_db / 20)`. A song nobody measured yet gets the usual value of the measured ones, so it doesn't jump out. When the field is missing, play the track unchanged. A positive value may be ignored by players that cannot amplify.

`match_score` is no longer filled in: it was an invented percentage. Use `reason`.

## Listening events

`POST /events/play` takes one event, `POST /events/batch` takes `{"events": [...]}` with up to 200, oldest first, and returns `{"recorded": n}`.

```json
{
  "track": { "id": "...", "title": "...", "artist": "..." },
  "event_type": "play_start",
  "listened_sec": 0,
  "duration_sec": 213,
  "local_hour": 21,
  "mood": "Chill",
  "event_id": "a unique id made by the client",
  "occurred_at": 1798274400,
  "device": "iPhone"
}
```

- `event_type` is `play_start`, `play_complete`, `skip`, `save`, `star`, `unstar` or `radio_seed`.
- Send exactly one ending per play. `play_complete` means at least half the track or four minutes was heard. Anything shorter that the listener ended is a `skip`.
- A play that broke off because of the app or the network (a dead stream, a crash) sends no ending. The server works out from the next start whether it counts. That stays so when the listener presses Next on a stream that died.
- `event_id` (up to 64 characters) belongs to one event, so the start and the ending of a play need different ids, for example `<play>:start` and `<play>:end`. Sending the same id again is harmless, so clients keep events in an outbox and resend until they get a `200`.
- `occurred_at` may be up to 60 days old.
- The server does not scrobble. Apps still report library songs to Navidrome through `/rest/scrobble`.
- `duration_sec` may be fractional.

## Streaming

`GET /stream/{track_id}` supports byte ranges. `max_bitrate` (32 to 320, in kbit/s) asks Navidrome to convert library songs that are above it, for mobile data. Converted songs have no byte ranges.

A track that cannot be played answers `404` with:

```json
{ "detail": "This track isn't available right now.", "code": "track_unavailable" }
```

The server then leaves that track out of mixes for a while. Players show a short message and move on to the next track. A `503` with `code: "library_offline"` means Navidrome did not answer: keep the queue and retry. A `30-second preview` carries the header `X-Cadence-Preview: 1`.

`POST /stream/prefetch` takes `{"track_ids": [...]}` and prepares the next discovery tracks.

## Home and mixes

`GET /home?mood=&local_hour=&refresh=` keeps its shape and adds `new_releases` (see below).

`GET /mixes/{id}?mood=&mode=&style=&refresh=` returns the same tracks all day. `refresh=true` makes a new version and keeps that one. `generated_at` says when it was made.

Home, mixes, radio and artist pages don't wait long for the catalog or your own song source. What isn't ready in a few seconds is left off for that visit, so a card may be missing or a mix shorter than usual, and it is there on a later one. A mix made that way isn't kept for the day.

An artist mix holds the listener's songs by the artist, songs that go with them and songs by the artist that they don't have. An artist with fewer than 15 songs for one gets no card, and the next favourite takes the place. Which artist `artist-mix-0` stands for can change from day to day, so show the card's `title`.

With `discovery_playlists`, `made_for_you` starts with cards of the kind `discovery`. They are playlists of new music, made from what the listener played, finished and liked lately, and they contain no song the listener owns. They open through `/mixes/{id}` like every other mix, always in the mode `discover`:

| Id | What it is | Changes |
| --- | --- | --- |
| `weekly-finds` | New songs from every corner of the listener's taste | Every Monday |
| `around-0` to `around-3` | New songs around a few songs the listener loves right now, one card for each kind of music they play | Every day |
| `small-artists` | New songs by artists few people know yet | Every day |

A card is left out when there is too little to fill it. A song is in only one of these playlists on a day, and songs they showed in the last two weeks rest unless too few others are left.

`POST /radio/start` and `POST /radio/next` take and return what they did. A radio never repeats a track within one session and leaves out songs heard in the last day, unless little else is left.

The listener's own songs in a radio belong to its seed: first those your song source names with it, then songs by the seed's artist and artists near them, then songs of its main genre. When too few fit, new songs take their place, so the share of library songs in a mode is a maximum. Songs that the last few radios played come later.

## Releases, albums and artists

| Route | Returns |
| --- | --- |
| `GET /releases?days=120` | `{"releases": [Release]}`, newest first, from artists you play or own |
| `GET /albums/{id}` | An album with `tracks`. Takes a library album id or `ext:deezer-album:<id>`. Tracks you already own are the library version |
| `GET /artists/profile?name=` | `name`, `picture_url`, `genres`, `fans`, `in_library`, `blocked`, `plays`, `library_tracks`, `top_tracks`, `releases`, `related_artists` |

| `GET /artists/songs?name=` | `name`, `songs` (tracks), `total` and `complete`. Every song by the artist: the most popular first, then the rest, newest release first. Songs the listener owns are the library version, and nothing is listed twice |

`complete` is `false` while the server is still reading a long discography. The songs so far can be shown and played at once, and the same request a few seconds later returns more. It is also `false` when your own song source failed. Such a list is kept for 10 minutes and then read again.

A `Release` has `id`, `title`, `artist`, `kind` (`album`, `ep` or `single`), `release_date` (`YYYY-MM-DD`), `artwork_url`, `track_count` and `in_library`.

## Likes

| Route | Body or answer |
| --- | --- |
| `GET /library/likes` | `{"songs": [Track], "albums": [Album]}`, the latest like first. Both have `liked_at` (seconds since 1970, or `null` when nobody knows) |
| `POST /library/star` | `{"track_id", "starred", "auto_save"}`, as before |
| `POST /library/star-album` | `{"album_id", "starred"}`. Takes a library album id or `ext:deezer-album:<id>`. Returns `{"album_id", "starred"}` |

The list holds library songs and albums liked in Navidrome or any other app, and catalog songs and albums that are liked but not saved. Those have `in_library: false`. Once such a song or album is in the library, the library version takes its place. An album has `id`, `title`, `artist`, `year`, `song_count`, `artwork_url`, `in_library` and `liked_at`. `GET /albums/{id}` says `is_starred`.

## "Don't play this again"

| Route | Body or query |
| --- | --- |
| `GET /feedback` | Returns `{"items": [{"kind", "key", "label", "subtitle", "artwork_url", "created_at"}]}` |
| `POST /feedback` | `{"kind": "track", "track": {...}}` or `{"kind": "artist", "artist": "Name"}`. Returns the same list |
| `DELETE /feedback/{kind}?key=` | Undo. Returns the same list |

Blocked songs and artists never appear in Home, mixes, radio or releases. They can still be searched and played on purpose.

## Carry on from another device

`PUT /playback/state` stores what this device is playing. `GET /playback/state` returns `{"state": {...}}`, or `{"state": null}` when nothing is stored.

```json
{
  "device_id": "stable id per install",
  "device_name": "iPhone",
  "queue": [ { "id": "..." } ],
  "index": 3,
  "position_sec": 71.5,
  "is_playing": true,
  "context_label": "My Supermix",
  "radio_session_id": null,
  "updated_at": 1798274400
}
```

Send it when the track changes, on pause, and every 30 seconds while playing. Send at most 200 tracks around the current one. `updated_at` is seconds since 1970, and an older report never replaces a newer one. Clients offer "Continue from iPhone" only when `device_id` is another device and the state is less than 12 hours old. They never start playing on their own.

## Playlists

| Route | Body |
| --- | --- |
| `POST /playlists` | `{"name": "...", "track_ids": [...]}` |
| `POST /playlists/{id}/tracks` | `{"track_ids": [...]}` |

One request takes at most 500 `track_ids`.

Cadence orders playlists the most recently changed first, on Home and in the `cadence_playlists` tool (`cadence playlists`). The tool gives each one `id`, `name`, `song_count`, `duration_sec`, `changed_at` (seconds since 1970, or `null`) and `artwork_url` (or `null`). Apps that list them through `/rest/getPlaylists` can sort by `changed`.

Both take library and discovery ids. A discovery track is saved to the library first, which can take a minute. The answer is `{"playlist_id", "added", "already_there", "failed": [track ids]}`. Renaming, reordering, removing and deleting use the normal Subsonic routes through `/rest`.

## Stats

`GET /stats?range=week|month|year|all` returns `plays`, `minutes`, `previous_minutes` (the period before, or `null`), `distinct_tracks`, `distinct_artists`, `new_artists`, `finished_share` (0 to 1, or `null` when unknown), `streak_days`, `days` (`date`, `minutes`, `plays`), `hours` (24 play counts), `top_artists`, `top_tracks` and `top_genres` (`name`, `subtitle`, `artwork_url`, `plays`, `minutes`, `track`).

## Similar songs from your own source

Radio and the discovery playlists know which artists go together from the public catalog. A server owner can add a source that knows which *songs* go together: set `CADENCE_SIMILAR_SCRIPT` to a program. Cadence starts it for each question, writes one JSON object to its standard input and reads one from its standard output. It has 15 seconds. A failure is not taken for an answer: the catalog stands in, and the question is asked again later. After a few failures in a row the program gets a short rest.

| Question | Answer |
| --- | --- |
| `{"action": "similar", "artist", "title", "album", "duration_sec", "limit"}` | `{"songs": [Song]}`, the closest first |
| `{"action": "artist_songs", "artist", "titles": ["a song by them", ...], "limit"}` | `{"songs": [Song]}`. `titles` tells apart artists who share a name |

A `Song` has `artist` and `title`, and may have `album`, `duration_sec`, `artwork_url` and `year`. With `CADENCE_PROVIDER=command` every song is offered as it is, because the audio program finds it by its name. Otherwise each is looked up in the catalog, and one that isn't there is left out.

## Agents: MCP and the command line

`POST /mcp` speaks JSON-RPC 2.0 (MCP, Streamable HTTP without a stream: `GET` answers `405`,
`DELETE` `204`, notifications `202`). `cadence mcp` offers the same over stdin and stdout, and
every tool is also a command: `cadence_get_mix` is `cadence mix`. The list lives in
`server/src/cadence/tools.py`, and all three are generated from it.

| Part | Sign-in |
| --- | --- |
| `initialize`, `ping`, `tools/list`, `cadence_health` | None. They contain nothing about the listener |
| Every other tool | `Authorization: Bearer <token>` or `X-Cadence-Token: <token>` |

The token is either a session from `POST /api/v1/auth/login`, or the server's
`CADENCE_MCP_TOKEN` (24 characters or more), which acts for the account in
`CADENCE_MCP_USERNAME`. That key works on `/mcp` only, never on `/api/v1`. Without a key those two
settings do nothing.

A tool that fails or gets a wrong argument answers with `isError: true` and a sentence that says
what to do. An unknown tool is `-32602`.
