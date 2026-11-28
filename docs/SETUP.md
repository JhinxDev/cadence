# Cadence Setup & Self-Hosting Guide

This guide walks through deploying the **Cadence Discovery Companion**, exposing it securely over HTTPS, and building/distributing the **Cadence iOS app** for personal TestFlight use or Xcode sideloading.

---

## 1. Prerequisites

- **Navidrome** (or any OpenSubsonic 1.16.1+ compatible server) running and reachable over HTTP/HTTPS.
- **Docker** and **Docker Compose** on the host running the companion service.
- **HTTPS domain or tunnel** (iOS App Transport Security requires HTTPS for remote playback outside local HTTP development).
- **Optional (iOS builds):** A Mac with Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen), or a GitHub fork with an Apple Developer membership for automated GitHub Actions TestFlight builds.

---

## 2. Deploy the Discovery Companion

Clone the repository and create your environment file:

```bash
git clone https://github.com/JhinxDev/cadence.git
cd cadence
cp .env.example .env
```

Generate a random signing key and edit `.env`:

```bash
openssl rand -hex 32
```

| Variable | Required | Default | Purpose |
| --- | --- | --- | --- |
| `NAVIDROME_URL` | Yes | `http://navidrome:4533` | URL Navidrome is reachable at from inside the `cadence` container |
| `CADENCE_SECRET_KEY` | Yes | (change me) | Secret used to sign short-lived bearer sessions and seal Navidrome credentials |
| `CADENCE_PROVIDER` | No | `preview` | `preview` serves clean 30s catalog previews; `command` calls `CADENCE_PROVIDER_SCRIPT` |
| `CADENCE_PROVIDER_SCRIPT` | If `command` | empty | Executable path inside container implementing the JSON stdin/stdout provider contract |
| `CADENCE_DATA_DIR` | No | `/data` | SQLite cache database (`cadence.db`) and stream cache location |
| `CADENCE_MUSIC_DIR` | No | `/music` | Music library mount target used when saving discovery tracks to Navidrome |
| `CADENCE_CACHE_MAX_MB` | No | `2048` | LRU disk cap in MB for cached resolved streams |
| `CADENCE_SYNC_PLAYLISTS` | No | `true` | Enables syncing mix subsets back to Navidrome playlists |

If Navidrome runs in another Docker Compose stack on the same host, attach `docker-compose.yml` to that external Docker network (or point `NAVIDROME_URL` at your LAN/container host address):

```bash
docker compose up -d --build
curl -fsS http://localhost:4545/health
```

Confirm `"navidrome_reachable": true` in the JSON output before continuing.

### Tip: Organize Playlists for Vibe Chips

Navidrome libraries without ID3 `genre` or `bpm` tags still get full vibe filtering in Cadence when playlists include clear mood words in their names:

- **Chill / Late Night:** playlists whose names include `Chill`, `Late Night`, `Soft`, `Jazz`, or `Acoustic`
- **Energize / Workout:** playlists whose names include `Energize`, `Club`, `Pop`, `Heavy`, `Fast`, or `Workout`
- **Focus:** playlists whose names include `Focus`, `Cinematic`, `LoFi`, `Ambient`, or `Study`
- **Rap & Street:** playlists whose names include `Rap`, `Street`, `Hip Hop`, or `Trap`

Users can toggle which vibe chips appear on Home and Mixes under **Settings -> Home Vibes**.

---

## 3. Expose Over HTTPS

iOS requires HTTPS for remote streaming. Point your reverse proxy or tunnel to port `4545` on the host running Cadence:

### Option A: Nginx Proxy Manager / Caddy / Nginx

Forward `https://cadence.example.com` to `http://<host-ip>:4545` with:
- SSL/TLS certificate (Let's Encrypt) with **Force SSL** and **HTTP/2** enabled
- **WebSockets Support** enabled (helpful for future live updates)
- Preserve HTTP `Range` headers (`Accept-Ranges: bytes` / `206 Partial Content` for `AVPlayer` scrubbing)

### Option B: Cloudflare Tunnel (Zero Open Router Ports)

Create a tunnel ingress hostname:
- **Hostname:** `cadence.example.com`
- **Service:** `http://<host-ip>:4545`

If you use local split-horizon DNS (such as AdGuard Home or Pi-hole resolving `cadence.example.com` locally to your reverse proxy while public DNS points to Cloudflare), your iPhone uses your fast LAN at home and the encrypted tunnel away from home seamlessly.

---

## 4. Custom `CADENCE_PROVIDER=command` Contract (Optional)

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

## 5. Build & Install the iOS App

### Local Xcode Build

1. Open `ios/project.yml` and set your `PRODUCT_BUNDLE_IDENTIFIER` (`dev.example.cadence`) and `DEVELOPMENT_TEAM`.
2. Generate the Xcode project and open it:

```bash
cd ios
xcodegen generate
open Cadence.xcodeproj
```

3. Select your connected iPhone (or iOS Simulator) and press **Run (`Cmd+R`)**.

### Automated GitHub Actions -> TestFlight

If you have an Apple Developer account and want zero-Mac updates on your iPhone via Apple TestFlight:

1. Register an explicit App ID in Apple Developer matching your bundle identifier (`dev.example.cadence`) and create the app record in **App Store Connect** with an Internal Testing group (`Enable automatic distribution`).
2. Generate an **App Store Connect API Key** (`Users and Access -> Integrations -> App Store Connect API`, `Admin` role) and download its `.p8` file once.
3. Add these **Repository Secrets** on GitHub (**Settings -> Secrets and variables -> Actions**):

| Secret | Value |
| --- | --- |
| `APPLE_TEAM_ID` | Your 10-character Apple Developer Team ID |
| `ASC_KEY_ID` | The 10-character Key ID of your App Store Connect API Key |
| `ASC_ISSUER_ID` | Issuer UUID shown at the top of the Team Keys page |
| `ASC_KEY_P8_BASE64` | Base64-encoded contents of `AuthKey_<KEY_ID>.p8` (`base64 -w0` on Linux, `[Convert]::ToBase64String([IO.File]::ReadAllBytes(...))` on PowerShell) |
| `CADENCE_DEFAULT_SERVER_URL` | Optional `https://cadence.example.com` pre-filled on the iOS sign-in screen |

4. Run **Actions -> TestFlight iOS Build** (`mode: upload`), wait 5 to 15 minutes for App Store Connect processing, and install **Cadence** from TestFlight on your iPhone.

---

## 6. Troubleshooting

- **`navidrome_reachable: false` in `/health`:** Check `NAVIDROME_URL` in `.env` and ensure both containers share a Docker network or the host firewall allows port `4533`.
- **Library tabs empty behind a reverse proxy:** Ensure your proxy does not mismatch gzip `Content-Encoding` headers on `/rest/*` (`subsonic_proxy.py` handles this automatically by forcing `accept-encoding: identity` upstream).
- **Audio won't seek on iOS:** Confirm your reverse proxy supports HTTP `Range` requests and passes `206 Partial Content` responses without buffering the entire file.
