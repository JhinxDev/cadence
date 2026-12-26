# Cadence Setup & Self-Hosting Guide

Cadence supports two ways to connect to your music: **Direct Navidrome Mode** (zero extra server setup) and **Discovery Companion Mode** (a lightweight Docker sidecar adding mixes, infinite radio, live search suggestions, LRCLIB synced lyrics, and stream-then-save discovery).

---

## 1. Choose Your Setup Path

| Path | What You Run | Best For |
| --- | --- | --- |
| **Path A: Direct Navidrome** | Just your existing Navidrome / OpenSubsonic server + Cadence app | Listening to your personal library on iPhone, CarPlay, and Windows in 30 seconds |
| **Path B: Discovery Companion** | Navidrome + `server/` Docker container + Cadence app | Full YouTube Music experience (vibe mixes, multi-mode radio, synced lyrics, discovery) |

---

## 2. Path A: Direct Navidrome Quick Start

1. Confirm your Navidrome (or OpenSubsonic 1.16.1+ server) is reachable over HTTPS (recommended for mobile/remote use) or local HTTP.
2. Open **Cadence** on Windows or iOS.
3. Type your Navidrome URL (for example `https://music.example.com`), username, and password.
4. Cadence probes `/api/v1/capabilities` first, falls back cleanly to OpenSubsonic `ping.view`, and connects directly to your library.

Without the companion container, you still get full access to Playlists, Albums, Artists, Liked Songs, Listen Again, Recently Added, offline audio caching, equal-power crossfade, Windows SMTC / Mini-Player, and Library-first Apple CarPlay.

---

## 3. Windows Desktop Setup (`desktop/`)

### Install from Release

Download the latest `Cadence_x.y.z_x64-setup.exe` NSIS installer (and verify against `SHA256SUMS.txt`) from GitHub Releases. The installer targets the current user (`WebView2` runtime is built into Windows 10/11).

### Build Locally from Source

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

Key desktop features:
- **Floating Mini-Player (`376x126`):** Pop out from the player dock or Windows System Tray menu, with always-on-top pinning, scrub bar, Like, Save (`+`), and mute/volume controls.
- **Windows Offline Cache:** Downloads tracks locally and serves them through the `cadence-cache` HTTP `206` byte-range custom protocol for instant seeking.
- **Media Keys & System Tray:** Integrates with Windows System Media Transport Controls (SMTC) and optional close-to-tray persistence.

---

## 4. Path B: Deploy the Discovery Companion (`server/`)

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
| `CADENCE_SECRET_KEY` | Yes | (change me) | Secret used to sign bearer JWT sessions and seal Navidrome credentials |
| `CADENCE_PROVIDER` | No | `preview` | `preview` serves legal 30s catalog previews; `command` calls `CADENCE_PROVIDER_SCRIPT` |
| `CADENCE_PROVIDER_SCRIPT` | If `command` | empty | Executable path inside container implementing the JSON stdin/stdout provider contract |
| `CADENCE_DATA_DIR` | No | `/data` | SQLite cache database (`cadence.db`) and stream cache directory |
| `CADENCE_MUSIC_DIR` | No | `/music` | Music library mount target used when saving or deleting tracks in Navidrome |
| `CADENCE_CACHE_MAX_MB` | No | `2048` | LRU disk cap in MB for cached discovery streams |
| `CADENCE_ARTWORK_CACHE_MB` | No | `512` | Disk space in MB for covers |
| `CADENCE_LOUDNESS` | No | `true` | Measures how loud songs are, so the apps can play them at one volume. Does nothing without ffmpeg |
| `CADENCE_SYNC_PLAYLISTS` | No | `true` | Enables syncing mix subsets back to Navidrome playlists |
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

### Tip: Organize Playlists for Vibe Chips

Navidrome libraries without ID3 `genre` or `bpm` tags still get full vibe filtering in Cadence when playlists include mood keywords in their names:

- **Chill / Late Night:** playlists whose names include `Chill`, `Late Night`, `Soft`, `Jazz`, or `Acoustic`
- **Energize / Workout:** playlists whose names include `Energize`, `Club`, `Pop`, `Heavy`, `Fast`, or `Workout`
- **Focus:** playlists whose names include `Focus`, `Cinematic`, `LoFi`, `Ambient`, or `Study`
- **Rap & Street:** playlists whose names include `Rap`, `Street`, `Hip Hop`, or `Trap`

Users can toggle which vibe chips appear on Home and Mixes under **Settings -> Home Vibes**.

---

## 5. Expose Over HTTPS

iOS requires HTTPS for remote playback outside local HTTP development. Point your reverse proxy or tunnel to port `4545` on the host running the companion (or port `4533` for Direct Navidrome).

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
  "output_stem": "/data/stream_cache/ext_deezer_2001"
}
```

The script must exit `0` and print one JSON object to stdout pointing to an existing readable audio file:

```json
{
  "file_path": "/data/stream_cache/ext_deezer_2001.m4a",
  "mime_type": "audio/mp4",
  "is_preview": false,
  "source_label": "custom-command"
}
```

---

## 7. Build & Install the iOS App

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
| `CADENCE_DEFAULT_SERVER_URL` | Optional `https://cadence.example.com` pre-filled on the iOS sign-in screen |

4. Run **Actions -> TestFlight iOS Build** (`mode: upload`). To enable Apple CarPlay on physical vehicles, see **[docs/CARPLAY.md](docs/CARPLAY.md)** before toggling `enable_carplay_entitlement: true`.

---

## 8. Troubleshooting

- **`navidrome_reachable: false` in `/health`:** Check `NAVIDROME_URL` in `.env` and ensure both containers share a Docker network or the host firewall allows port `4533`.
- **Direct Navidrome mode vs. Companion mode confusion:** Check `GET https://your-host/api/v1/capabilities`. If it returns `404`, you are hitting Navidrome directly (Direct Mode works automatically, without companion mixes/radio). If it returns JSON with `"service": "cadence"`, Companion Mode is active.
- **Library tabs empty behind a reverse proxy:** Ensure your proxy does not mismatch gzip `Content-Encoding` headers on `/rest/*` (`subsonic_proxy.py` handles this automatically by forcing `accept-encoding: identity` upstream).
- **Audio will not seek on iOS or Windows:** Confirm your reverse proxy supports HTTP `Range` requests and passes `206 Partial Content` responses without buffering the entire file.
- **CarPlay shows Apple's generic Now Playing icon instead of Cadence:** Your build is either missing the `com.apple.developer.carplay-audio` entitlement (`enable_carplay_entitlement: false`) or missing opaque RGB `idiom: "car"` icons in `AppIcon.appiconset`. See **[docs/CARPLAY.md](docs/CARPLAY.md)**.
