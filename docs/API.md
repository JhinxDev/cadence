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

`POST /radio/start` and `POST /radio/next` are unchanged. A radio never repeats a track within one session and leaves out songs heard in the last day.

## Releases, albums and artists

| Route | Returns |
| --- | --- |
| `GET /releases?days=120` | `{"releases": [Release]}`, newest first, from artists you play or own |
| `GET /albums/{id}` | An album with `tracks`. Takes a library album id or `ext:deezer-album:<id>`. Tracks you already own are the library version |
| `GET /artists/profile?name=` | `name`, `picture_url`, `genres`, `fans`, `in_library`, `blocked`, `plays`, `library_tracks`, `top_tracks`, `releases`, `related_artists` |

A `Release` has `id`, `title`, `artist`, `kind` (`album`, `ep` or `single`), `release_date` (`YYYY-MM-DD`), `artwork_url`, `track_count` and `in_library`.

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

Both take library and discovery ids. A discovery track is saved to the library first, which can take a minute. The answer is `{"playlist_id", "added", "already_there", "failed": [track ids]}`. Renaming, reordering, removing and deleting use the normal Subsonic routes through `/rest`.

## Stats

`GET /stats?range=week|month|year|all` returns `plays`, `minutes`, `previous_minutes` (the period before, or `null`), `distinct_tracks`, `distinct_artists`, `new_artists`, `finished_share` (0 to 1, or `null` when unknown), `streak_days`, `days` (`date`, `minutes`, `plays`), `hours` (24 play counts), `top_artists`, `top_tracks` and `top_genres` (`name`, `subtitle`, `artwork_url`, `plays`, `minutes`, `track`).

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
