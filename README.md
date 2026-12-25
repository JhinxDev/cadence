<p align="center">
  <img src="ios/Cadence/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="88" height="88" alt="Cadence" />
</p>

<h1 align="center">Cadence</h1>

<p align="center">
  <strong>A clean-room, open-source YouTube Music experience for your Navidrome &amp; OpenSubsonic library across iOS, Apple CarPlay, and Windows Desktop.</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-E11D48?style=flat-square" alt="License: MIT" /></a>
  <a href="https://github.com/JhinxDev/cadence/releases/latest"><img src="https://img.shields.io/github/v/release/JhinxDev/cadence?style=flat-square&color=A855F7" alt="Latest release" /></a>
  <img src="https://img.shields.io/badge/status-Early%20Public%20%2F%20Beta-7C5CFF?style=flat-square" alt="Status: Early Public / Beta" />
  <a href="ios/project.yml"><img src="https://img.shields.io/badge/iOS-17%2B%20SwiftUI-7C5CFF?style=flat-square" alt="iOS 17+" /></a>
  <a href="desktop/package.json"><img src="https://img.shields.io/badge/Windows-Tauri%202%20Desktop-FF3B5C?style=flat-square" alt="Windows" /></a>
  <a href="server/pyproject.toml"><img src="https://img.shields.io/badge/backend-Python%203.12%20%2F%20FastAPI-2BD984?style=flat-square" alt="Python 3.12+" /></a>
  <a href="https://github.com/JhinxDev/cadence/actions/workflows/ci.yml"><img src="https://github.com/JhinxDev/cadence/actions/workflows/ci.yml/badge.svg" alt="Backend CI" /></a>
  <a href="https://github.com/JhinxDev/cadence/actions/workflows/ios-simulator.yml"><img src="https://github.com/JhinxDev/cadence/actions/workflows/ios-simulator.yml/badge.svg" alt="iOS CI" /></a>
  <a href="https://github.com/JhinxDev/cadence/actions/workflows/desktop-windows.yml"><img src="https://github.com/JhinxDev/cadence/actions/workflows/desktop-windows.yml/badge.svg" alt="Windows CI" /></a>
</p>

<p align="center">
  <a href="#quick-start">Quick Start</a> ·
  <a href="#what-is-navidrome-vs-what-is-cadence">What Is Navidrome vs. Cadence?</a> ·
  <a href="docs/SETUP.md">Full Setup Guide</a> ·
  <a href="docs/CARPLAY.md">CarPlay Guide</a> ·
  <a href="DESIGN.md">Design System</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

**Cadence** is an open-source music client for your own Navidrome or OpenSubsonic library on iPhone, Apple CarPlay and Windows, currently an early public Beta. Point it straight at your server, or run the optional self-hosted Discovery Companion to add mixes, infinite radio, synced lyrics and stream-then-save discovery. Built by a solo developer; report edge cases or bugs on [GitHub Issues](https://github.com/JhinxDev/cadence/issues).

## Screenshots

<p align="center">
  <img src="docs/images/home.png" width="22%" alt="Cadence Home" />
  <img src="docs/images/mixes-home.png" width="22%" alt="Discover New Artists and Listen Again" />
  <img src="docs/images/mixes-radio.png" width="22%" alt="Mixes and Radio" />
  <img src="docs/images/library.png" width="22%" alt="Navidrome Library" />
</p>

## What Is Navidrome vs. What Is Cadence?

If you are new to self-hosted music streaming, it helps to separate the **music server** from the **player**:

- **Navidrome (your music library server):** Stores, scans, and indexes your personal MP3, FLAC, and M4A collection and exposes the OpenSubsonic `/rest/*` API. Navidrome hosts what you already own.
- **Cadence (your modern client & optional discovery layer):** Gives that library a fast, cohesive **YouTube Music x Apple Music** interface on **iPhone, Apple CarPlay, and Windows Desktop**, with two ways to connect:
  1. **Direct Navidrome Mode (Client Only):** Point Cadence straight at your Navidrome or OpenSubsonic URL. Zero extra backend containers required.
  2. **Discovery Companion Mode (Client + Docker Sidecar):** Run Cadence's lightweight FastAPI companion (`server/`) in front of Navidrome to unlock Vibe-Aware Home feeds, Personalized Mixes, Infinite Multi-Mode Radio, Live Search Suggestions, LRCLIB synced lyrics, and Stream-Then-Save discovery.

## Highlights

- **Dark Obsidian Craft:** Native SwiftUI with iOS 26 Liquid Glass (`#available(iOS 26, *)`) on iPhone, plus a widescreen Tauri 2 + React 19 + Rust Windows Desktop app with a movable floating Mini-Player and System Tray controls.
- **Vibe-Aware Home Feed:** Switch across **`All`**, **`Chill`**, **`Energize`**, **`Discover`**, and customizable vibes (`Focus`, `Late Night`, `Workout`, `Rap & Street`) shaped by your real playlists and listening history.
- **Personalized Mixes & Infinite Radio:** Play *My Supermix*, *Discover Mix*, *Replay Mix*, *New Release Mix*, and *Forgotten Favorites*, or steer infinite radio live between **Familiar**, **Balanced**, and **Discover**.
- **Crossfade & Offline Caching:** Equal-power `cos`/`sin` crossfade with lookahead standby pre-buffering, local offline audio caches on both iOS and Windows (`cadence-cache` byte-range protocol), AirPods/Lock Screen remote commands, and Windows SMTC media key sync.
- **Apple CarPlay Audio:** Native `CPTabBarTemplate` + `CPNowPlayingTemplate` driver with in-place tab updates, Album/Artist quick jump, dynamic Like and Save-to-Navidrome buttons, Up Next queue jumping, and cached row artwork.
- **Try Without a Server:** Launch with `--demo-mode` or click **Preview Offline Demo** on the sign-in screen to explore the entire interface immediately.

## Direct Navidrome vs. Discovery Companion

| Capability | Path A: Direct Navidrome / OpenSubsonic | Path B: With Discovery Companion (`server/`) |
| --- | --- | --- |
| Library (`Playlists`, `Albums`, `Artists`, `Liked`, `Offline`) | Full access | Transparent `/rest/*` proxy |
| Listen Again, Recently Added & Liked Rotation | Included | Included |
| Equal-Power Crossfade, Offline Cache & CarPlay | Included | Included |
| Playlist-Backed Home Vibes (`Chill`, `Energize`, `Discover`) | Library view | Personalized taste & playlist engine |
| Recommended Artists & External Mixes | Library only | Blended open catalog + library |
| Infinite Multi-Mode Radio & Live Search Suggest | Library fallback | Full radio & typeahead engine |
| Synced `.lrc` Lyrics | Navidrome tags | Navidrome + LRCLIB synced fallback |
| Stream-Then-Save Discovery & Library Cleanup | N/A | HTTP `206` Range stream + atomic save/delete |

## Architecture

```mermaid
flowchart LR
  IOS["Cadence iOS + CarPlay (SwiftUI / CadenceCore)"]
  DESK["Cadence Desktop for Windows (Tauri 2 / React 19 / Rust)"]
  API["Discovery Companion (Python 3.12 / FastAPI)"]
  ND["Navidrome / OpenSubsonic"]
  CAT["Deezer / iTunes / LRCLIB + SQLite TTL"]
  PROV["Pluggable Audio Provider (preview default or command)"]

  IOS -->|"Path A: Direct /rest/*"| ND
  DESK -->|"Path A: Direct /rest/*"| ND
  IOS -->|"Path B: /api/v1/* + /rest/*"| API
  DESK -->|"Path B: /api/v1/* + /rest/*"| API
  API -->|"Playlists, Stars, Scans, Stream"| ND
  API -->|"Metadata, Related Artists, Lyrics"| CAT
  API -->|"Discovery Audio Resolution"| PROV
```

## Quick Start

### Path A: Direct Navidrome (30 Seconds, No Extra Server)

1. Install **Cadence** on Windows (`.exe` installer from GitHub Releases) or build/install the iOS app from `ios/project.yml`.
2. Enter your existing Navidrome or OpenSubsonic URL (for example `https://music.example.com`), username, and password.
3. Cadence automatically probes `/api/v1/capabilities` vs. OpenSubsonic `ping.view`, switches into **Direct Navidrome Mode**, and loads your playlists, albums, artists, liked tracks, and CarPlay library immediately.

### Path B: Full Experience with Discovery Companion (Docker Compose)

Run the companion container alongside your existing Navidrome instance:

```bash
git clone https://github.com/JhinxDev/cadence.git
cd cadence
cp .env.example .env
```

Edit `.env` with your Navidrome URL and a strong random signing secret (`openssl rand -hex 32`):

```dotenv
NAVIDROME_URL=http://navidrome:4533
CADENCE_SECRET_KEY=replace-with-a-64-char-random-hex-secret
CADENCE_PROVIDER=preview
```

Launch the container and verify health and capabilities:

```bash
docker compose up -d --build
curl -fsS http://localhost:4545/health
```

Example health response:

```json
{"status":"ok","service":"cadence","version":"0.5.0","mode":"companion","provider":"preview","navidrome_reachable":true,"mcp_enabled":true}
```

## Agent Access (CLI & MCP)

Cadence Companion `v0.5.0` ships standardized agent interfaces alongside its REST API:

- **Streamable HTTP MCP:** `POST /mcp` with JSON-RPC 2.0 payloads (returns `202` on notifications, `405` on `GET`, `204` on `DELETE`). Health is available at both `/health` and `/api/health`.
- **Stdio MCP:** Run `cadence mcp` (local SQLite mode) or `cadence --url http://localhost:4545 --token <bearer> mcp` (remote proxy mode).
- **Scriptable CLI (`--json`):** Run `cadence health --json`, `cadence mixes --json`, `cadence mix supermix --json`, `cadence search "query" --json`, `cadence pulse --json`, `cadence worth-saving --json`, or `cadence history --limit 25 --json`.
- **Authentication:** Unauthenticated calls support `initialize`, `ping`, `tools/list`, `cadence_health`, `cadence_capabilities`, and `cadence_discovery_recent`. User-scoped library and discovery tools require either a Cadence Bearer session token (`Authorization: Bearer <token>` or `X-Cadence-Token`) from `POST /api/v1/auth/login`, or optional server defaults `CADENCE_MCP_USERNAME` and `CADENCE_MCP_PASSWORD`.

Then enter your HTTPS companion URL (`https://cadence.example.com`) and Navidrome credentials in Cadence on iOS or Windows. Cadence detects `/api/v1/capabilities` automatically and enables mixes, vibe chips, infinite radio, synced lyrics, and discovery.

For reverse proxy / Cloudflare Tunnel setup, Windows Desktop builds, GitHub Actions TestFlight deployment, and CarPlay entitlement setup, see **[docs/SETUP.md](docs/SETUP.md)** and **[docs/CARPLAY.md](docs/CARPLAY.md)**.

## Repository Layout

| Path | Description |
| --- | --- |
| `server/` | Python 3.12 / FastAPI Discovery Companion, taste engine, SQLite TTL cache, and `/rest/*` OpenSubsonic proxy |
| `desktop/` | Tauri 2 + React 19 + TypeScript + Rust Windows desktop app with crossfade, floating Mini-Player, offline cache, tray, and SMTC media keys |
| `ios/CadenceCore/` | SwiftPM networking, queue engine, offline cache manager, Keychain store, and `AudioPlaybackController` |
| `ios/Cadence/` | Native SwiftUI iOS 17+ views (`HomeView`, `ExploreRadioView`, `LibraryView`, `SearchView`, `NowPlayingView`), DesignSystem, and `CarPlaySceneDelegate` |
| `ios/CadenceUITests/` | Automated `XCUIApplication` smoke and screenshot verification suite (`--demo-mode`) |
| `scripts/` | App icon verifier, iOS Simulator qualification, and TestFlight archive/upload automation scripts |
| `docs/` | Detailed [Setup Guide](docs/SETUP.md) and [CarPlay Guide](docs/CARPLAY.md) |

## Development & Tests

**Backend (Python 3.12+ with `uv`):**

```bash
cd server
uv sync --dev
uv run ruff check src tests
uv run ruff format --check src tests
uv run pytest -v
```

**Windows Desktop App (Tauri 2 + Node 22+ + Rust):**

```bash
cd desktop
npm ci
npm test
npm run typecheck
npm run build
cd src-tauri && cargo check
```

**iOS Core, Icons & Simulator Qualification (macOS + Xcode 16+ + XcodeGen):**

```bash
python3 scripts/verify_app_icons.py ios/Cadence/Resources/Assets.xcassets/AppIcon.appiconset
swift test --package-path ios/CadenceCore
bash scripts/qualify-ios.sh ./cadence-ios-evidence
```

## License

MIT License. See [LICENSE](LICENSE) for full text. Built clean-room from scratch so self-hosters keep full freedom over their code and distribution.
