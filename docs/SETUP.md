# Setting up Cadence

Cadence connects to your music in one of two ways: straight to Navidrome with nothing else to install, or through the Cadence server, a small container that adds mixes, radio, new music and statistics.

---

## 1. Choose a setup

| | What you run | Good for |
| --- | --- | --- |
| **A: Straight to Navidrome** | Your Navidrome or OpenSubsonic server and the app | Playing your own library on iPhone, CarPlay and Windows |
| **B: With the Cadence server** | Navidrome, the container in `server/` and the app | The same, plus Discover, mixes, radio, new releases, synced lyrics and statistics |

---

## 2. Setup A: straight to Navidrome

1. Make sure your Navidrome (or another OpenSubsonic 1.16.1 server) can be reached. Away from home it needs HTTPS. At home, plain `http://` works on the iPhone with an IP address or a name that ends in `.local`. Airsonic is too old and not supported.
2. Open Cadence and enter its address, for example `https://music.example.com`, with your username and password.
3. Cadence sees what kind of server it is and opens your library.

Playlists, albums, artists, liked songs, downloads, crossfade, media keys, the mini player and CarPlay all work this way.

---

## 3. The Windows app

### Install it

Download the latest `Cadence_x.y.z_x64-setup.exe` NSIS installer (and verify against `SHA256SUMS.txt`) from GitHub Releases. The installer targets the current user (`WebView2` runtime is built into Windows 10/11).

### Build it yourself

Prerequisites: **Node.js 22+**, **Rust stable toolchain**, and **Visual Studio C++ Build Tools** (plus Windows WebView2 runtime).

```powershell
cd desktop
npm ci
npm test
npm run typecheck
npm run build
cd src-tauri
cargo check
cd ..
npm run tauri build
```

The NSIS installer is written to `desktop/src-tauri/target/release/bundle/nsis/`.

Good to know:

- Closing the window keeps the music playing in the tray. You can switch that off in the settings.
- The mini player opens from the player bar or the tray and can stay on top of other windows.
- Media keys and the Windows volume flyout control Cadence, and downloaded songs play without a connection.

---

## 4. Setup B: the Cadence server

### Prerequisites

- **Navidrome** (or OpenSubsonic 1.16.1+ compatible server) reachable from Docker.
- **Docker** and **Docker Compose**.
- **HTTPS domain or tunnel** (required by iOS App Transport Security for remote connections).

### Configure and Launch

```bash
git clone https://github.com/JhinxDev/cadence.git
cd cadence
cp .env.example .env
```

Generate a random 64-character signing secret:

```bash
openssl rand -hex 32
```

Set your values in `.env`:

| Variable | Required | Default | Purpose |
| --- | --- | --- | --- |
| `NAVIDROME_URL` | Yes | `http://navidrome:4533` | URL Navidrome is reachable at from inside the `cadence` container |
| `CADENCE_SECRET_KEY` | Yes | (change me) | Signs the sessions and seals the stored Navidrome passwords. Changing it signs everybody out |
| `CADENCE_PROVIDER` | No | `preview` | `preview` serves legal 30s catalog previews; `command` calls `CADENCE_PROVIDER_SCRIPT` |
| `CADENCE_PROVIDER_SCRIPT` | If `command` | empty | Executable path inside container implementing the JSON stdin/stdout provider contract |
| `CADENCE_SIMILAR_SCRIPT` | No | empty | Executable path inside the container that knows which songs go together. Without it the music catalog decides, artist by artist. See [Your own source for similar songs](#your-own-source-for-similar-songs) |
| `CADENCE_DATA_DIR` | No | `/data` | SQLite cache database (`cadence.db`) and stream cache directory |
| `CADENCE_MUSIC_DIR` | No | `/music` | Music library mount target used when saving or deleting tracks in Navidrome |
| `CADENCE_CACHE_MAX_MB` | No | `2048` | LRU disk cap in MB for cached discovery streams |
| `CADENCE_ARTWORK_CACHE_MB` | No | `512` | Disk space in MB for covers |
| `CADENCE_LOUDNESS` | No | `true` | Measures how loud songs are, so the apps can play them at one volume. Does nothing without ffmpeg |
| `CADENCE_SYNC_PLAYLISTS` | No | `true` | Lets the apps write mixes into Navidrome as playlists |
| `CADENCE_SESSION_TTL` | No | `2592000` | How long a sign-in lasts, in seconds (30 days) |
| `CADENCE_MCP_TOKEN` | No | empty | Private key for agents, at least 24 characters. See [Agents and scripts](#agents-and-scripts) |
| `CADENCE_MCP_USERNAME`, `CADENCE_MCP_PASSWORD` | With the key | empty | The Navidrome account that key acts for |

If Navidrome runs in a separate Docker Compose stack on the same host, attach `docker-compose.yml` to that external Docker network (or point `NAVIDROME_URL` at your LAN/container host address), then start the service:

```bash
docker compose up -d --build
curl -fsS http://localhost:4545/health
curl -fsS http://localhost:4545/api/v1/capabilities
```

Confirm `"navidrome_reachable": true` in `/health` before connecting clients.

### Even volume

Old and new recordings differ a lot in loudness. With ffmpeg in the image, the server measures every song once in the background and the apps play them all at the same level (-14 LUFS). Set `WITH_FFMPEG=true` in `.env` and rebuild with `docker compose up -d --build`. The image grows by about 400 MB.

### Agents and scripts

The `cadence` command and the MCP address `POST /mcp` offer the same tools. Both need a sign-in for everything except the health check.

Install the command on the computer you want to use it from:

```bash
uv tool install ./server
cadence login --url https://cadence.example.com
cadence home
cadence stats --range month --json
```

`cadence login` asks for your Navidrome username and password and keeps only the session it gets back, in a file that belongs to your user. To connect an agent, let it start `cadence mcp`, which uses the same sign-in:

```json
{ "mcpServers": { "cadence": { "command": "cadence", "args": ["mcp"] } } }
```

A sign-in ends after 30 days. For an agent that should keep working, create a key instead (`openssl rand -hex 32`), put it into `.env` as `CADENCE_MCP_TOKEN` together with `CADENCE_MCP_USERNAME` and `CADENCE_MCP_PASSWORD`, restart the container, and store the same key on the computer:

```bash
cadence login --url https://cadence.example.com --with-token < key.txt
```

Agents that talk to `/mcp` directly send it as `Authorization: Bearer <key>`. The key opens only `/mcp`, not the REST routes the apps use.

### Tip: name playlists after moods

Cadence learns which songs belong to a mood from the names of your playlists, even when the files have no genre or tempo:

- **Chill / Late Night:** playlists whose names include `Chill`, `Late Night`, `Soft`, `Jazz`, or `Acoustic`
- **Energize / Workout:** playlists whose names include `Energize`, `Club`, `Pop`, `Heavy`, `Fast`, or `Workout`
- **Focus:** playlists whose names include `Focus`, `Cinematic`, `LoFi`, `Ambient`, or `Study`
- **Rap & Street:** playlists whose names include `Rap`, `Street`, `Hip Hop`, or `Trap`

You choose which moods appear on Home in the settings of the app.

---

## 5. Expose Over HTTPS

iOS requires HTTPS for remote playback outside local HTTP development. Point your reverse proxy or tunnel to port `4545` on the host that runs the Cadence server (or port `4533` for Navidrome itself).

### Option A: Nginx Proxy Manager / Caddy / Nginx

Forward `https://cadence.example.com` to `http://<host-ip>:4545` with:
- SSL/TLS certificate (Let's Encrypt) with **Force SSL** and **HTTP/2** enabled
- **WebSockets Support** enabled
- HTTP `Range` headers preserved (`Accept-Ranges: bytes` / `206 Partial Content` for `AVPlayer` and WebView2 scrubbing)

### Option B: Cloudflare Tunnel (Zero Open Router Ports)

Create a tunnel ingress hostname:
- **Hostname:** `cadence.example.com`
- **Service:** `http://<host-ip>:4545`

With local split-horizon DNS (such as AdGuard Home or Pi-hole resolving `cadence.example.com` locally to your reverse proxy while public DNS points to Cloudflare), your iPhone uses fast LAN at home and the encrypted tunnel away from home seamlessly.

---

## 6. Custom `CADENCE_PROVIDER=command` Contract (Optional)

The repository ships with `CADENCE_PROVIDER=preview` enabled by default and zero third-party downloader code inside the project. Self-hosters who supply their own licensed external audio resolver can set `CADENCE_PROVIDER=command` and point `CADENCE_PROVIDER_SCRIPT` to an executable inside the container.

Cadence pipes one JSON object into stdin:

```json
{
  "action": "resolve",
  "track_id": "ext:deezer:2001",
  "artist": "Artist Name",
  "title": "Track Title",
  "album": "Album Title",
  "duration_sec": 210,
  "isrc": "OPTIONAL_ISRC",
  "output_stem": "/data/stream_cache/.unfinished/4f1c09ab2d7e/ext_deezer_2001"
}
```

`action` is `resolve` for playback and `acquire` for a song that will be saved. The script writes its file to `output_stem` plus an extension (`.m4a`, `.flac`, `.mp3`, `.opus` or `.ogg`). The folder exists, is new for every run and is deleted afterwards. Cadence moves the finished file out of it, so a download that breaks off is never played or saved.

The script must exit `0` within 90 seconds and print one JSON object to stdout:

```json
{
  "file_path": "/data/stream_cache/.unfinished/4f1c09ab2d7e/ext_deezer_2001.m4a",
  "mime_type": "audio/mp4",
  "is_preview": false,
  "source_label": "custom-command"
}
```

With `"is_preview": true` the file is played, but never saved to the library.

### Your own source for similar songs

Recommendations are only as good as the source behind them. Out of the box Cadence asks an open music catalog, which knows artists whose fans overlap, but not which songs go together, and which misses many small artists. If you have a better source, point `CADENCE_SIMILAR_SCRIPT` to a program inside the container. Radio, mixes, the playlists of new music and the list of all songs by an artist then use it, and fall back to the catalog when it has no answer.

It works like the provider script: one JSON question on stdin, one JSON answer on stdout, exit code `0`, within 15 seconds. [API.md](API.md) describes both questions, `similar` and `artist_songs`. Answers are kept for days, so each song is asked about only now and then. After three failures in a row Cadence leaves the program alone for five minutes.

---

## 7. The iPhone app

Get [Cadence for Navidrome](https://apps.apple.com/app/id6840114108) from the App Store. It is free and needs iOS 17 or later. The rest of this part is only for building the app yourself.

### Local Xcode Build

1. Open `ios/project.yml` and set your `PRODUCT_BUNDLE_IDENTIFIER` (`dev.example.cadence`) and `DEVELOPMENT_TEAM`.
2. Verify app icons and generate the Xcode project:

```bash
python3 scripts/verify_app_icons.py ios/Cadence/Resources/Assets.xcassets/AppIcon.appiconset
cd ios
xcodegen generate
open Cadence.xcodeproj
```

3. Select your connected iPhone (or iOS Simulator) and press **Run (`Cmd+R`)**.

### Automated GitHub Actions -> TestFlight

If you have an Apple Developer account and want automated updates via Apple TestFlight:

1. Register an explicit App ID in Apple Developer matching your bundle identifier and create the app record in **App Store Connect** with an Internal Testing group (`Enable automatic distribution`).
2. Generate an **App Store Connect API Key** (`Users and Access -> Integrations -> App Store Connect API`, `Admin` role) and download its `.p8` file once.
3. Add these **Repository Secrets** on GitHub (**Settings -> Secrets and variables -> Actions**):

| Secret | Value |
| --- | --- |
| `APPLE_TEAM_ID` | Your 10-character Apple Developer Team ID |
| `ASC_KEY_ID` | The 10-character Key ID of your App Store Connect API Key |
| `ASC_ISSUER_ID` | Issuer UUID shown at the top of the Team Keys page |
| `ASC_KEY_P8_BASE64` | Base64-encoded contents of `AuthKey_<KEY_ID>.p8` (`base64 -w0` on Linux, `[Convert]::ToBase64String([IO.File]::ReadAllBytes(...))` on PowerShell) |
| `CADENCE_DEFAULT_SERVER_URL` | Optional `https://cadence.example.com`, filled in on the iOS sign-in screen when you run the workflow with `prefill_server: true`. Leave that off for a build that goes to App Review: the address can be read by everyone who has the app. |

4. Run **Actions -> TestFlight iOS Build** (`mode: upload`). To enable Apple CarPlay on physical vehicles, see **[docs/CARPLAY.md](docs/CARPLAY.md)** before toggling `enable_carplay_entitlement: true`.

---

## 8. Troubleshooting

- **`navidrome_reachable: false` in `/health`:** Check `NAVIDROME_URL` in `.env` and ensure both containers share a Docker network or the host firewall allows port `4533`.
- **Discover and the mixes are missing:** The app is connected to Navidrome instead of the Cadence server. Open `https://your-host/api/v1/capabilities`: the Cadence server answers with `"service": "cadence"`, Navidrome with `404`.
- **Library tabs empty behind a reverse proxy:** Ensure your proxy does not mismatch gzip `Content-Encoding` headers on `/rest/*` (`subsonic_proxy.py` handles this automatically by forcing `accept-encoding: identity` upstream).
- **Audio will not seek on iOS or Windows:** Confirm your reverse proxy supports HTTP `Range` requests and passes `206 Partial Content` responses without buffering the entire file.
- **CarPlay shows Apple's generic Now Playing icon instead of Cadence:** Your build is either missing the `com.apple.developer.carplay-audio` entitlement (`enable_carplay_entitlement: false`) or missing opaque RGB `idiom: "car"` icons in `AppIcon.appiconset`. See **[docs/CARPLAY.md](docs/CARPLAY.md)**.
