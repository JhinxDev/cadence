<p align="center">
  <img src="desktop/app-icon.png" width="88" height="88" alt="Cadence" />
</p>

<h1 align="center">Cadence</h1>

<p align="center">
  <strong>Your own music library with mixes, radio and new music, on iPhone and Windows.</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-E11D48?style=flat-square" alt="License: MIT" /></a>
  <a href="https://github.com/JhinxDev/cadence/releases/latest"><img src="https://img.shields.io/github/v/release/JhinxDev/cadence?style=flat-square&color=A855F7" alt="Latest release" /></a>
  <a href="https://apps.apple.com/app/id6840114108"><img src="https://img.shields.io/badge/App%20Store-iPhone%2C%20iOS%2017%2B-7C5CFF?style=flat-square" alt="On the App Store, for iPhone with iOS 17 or later" /></a>
  <a href="desktop/package.json"><img src="https://img.shields.io/badge/Windows-Tauri%202%20Desktop-FF3B5C?style=flat-square" alt="Windows" /></a>
  <a href="server/pyproject.toml"><img src="https://img.shields.io/badge/backend-Python%203.12%20%2F%20FastAPI-2BD984?style=flat-square" alt="Python 3.12+" /></a>
  <a href="https://github.com/JhinxDev/cadence/actions/workflows/ci.yml"><img src="https://github.com/JhinxDev/cadence/actions/workflows/ci.yml/badge.svg" alt="Backend CI" /></a>
  <a href="https://github.com/JhinxDev/cadence/actions/workflows/ios-simulator.yml"><img src="https://github.com/JhinxDev/cadence/actions/workflows/ios-simulator.yml/badge.svg" alt="iOS CI" /></a>
  <a href="https://github.com/JhinxDev/cadence/actions/workflows/desktop-windows.yml"><img src="https://github.com/JhinxDev/cadence/actions/workflows/desktop-windows.yml/badge.svg" alt="Windows CI" /></a>
</p>

<p align="center">
  <a href="#get-cadence">Get Cadence</a> ·
  <a href="#quick-start">Quick Start</a> ·
  <a href="#highlights">Highlights</a> ·
  <a href="docs/SETUP.md">Full Setup Guide</a> ·
  <a href="docs/CARPLAY.md">CarPlay Guide</a> ·
  <a href="docs/API.md">API</a> ·
  <a href="DESIGN.md">Design</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

**Cadence** is an open-source music client for your own Navidrome or OpenSubsonic library on iPhone and Windows. Point it straight at your server, or run the optional Cadence server next to it to add mixes, endless radio, new music and listening statistics. Built by a solo developer; report edge cases or bugs on [GitHub Issues](https://github.com/JhinxDev/cadence/issues).

## Get Cadence

<p>
  <a href="https://apps.apple.com/app/id6840114108"><img src="docs/images/app-store-badge.svg" height="48" alt="Download Cadence for Navidrome on the App Store" /></a>
</p>

| | Where | Good to know |
| --- | --- | --- |
| **iPhone** | [Cadence for Navidrome on the App Store](https://apps.apple.com/app/id6840114108) | Free, iOS 17 or later. Choose the demo on the first screen to try it without a server. |
| **Windows** | [Installer from the latest release](https://github.com/JhinxDev/cadence/releases/latest) | Windows 10 or 11. Not code signed, so Windows may ask you to confirm. |
| **CarPlay** | In your car, once Apple allows it | The screens are built, but Apple has to approve CarPlay for each app. Until then your car shows its own Now Playing screen. |

## Screenshots

<p align="center">
  <img src="docs/images/windows-home.png" width="92%" alt="Cadence for Windows, Home with new music, shortcuts and quick picks" />
</p>

<p align="center">
  <img src="docs/images/iphone-home.png" width="18%" alt="Cadence for iPhone, Home" />
  <img src="docs/images/iphone-now-playing.png" width="18%" alt="Cadence for iPhone, Now Playing" />
  <img src="docs/images/iphone-discover.png" width="18%" alt="Cadence for iPhone, Discover" />
  <img src="docs/images/iphone-artist.png" width="18%" alt="Cadence for iPhone, an artist with all their songs" />
  <img src="docs/images/iphone-library.png" width="18%" alt="Cadence for iPhone, Library" />
</p>

The pictures show the apps with well-known albums as an example. The built-in demo uses made-up music instead. Covers belong to their artists and labels.

## What Is Navidrome vs. What Is Cadence?

- **Navidrome** is the server that holds your music. It scans your MP3, FLAC and M4A files and hands them to players through the OpenSubsonic API.
- **Cadence** is the player for iPhone and Windows. It connects in one of two ways:
  1. **Straight to Navidrome:** enter the address of your Navidrome or OpenSubsonic server. Nothing else to install.
  2. **Through the Cadence server:** run the small container in `server/` in front of Navidrome. It adds the mixes, radio, new music and statistics below.

## Highlights

- **Playlists of new music, made from your taste:** Weekly Finds, lists around the artists you play, and Small Artists hold only songs you don't own and haven't heard. They start from the songs you love and look for songs that go with them.
- **Mixes that last all day:** My Supermix, Discover Mix, Replay Mix, New Release Mix, Forgotten Favorites, one for the time of day, and mixes for your artists and genres. They change every morning, or when you ask for a new version.
- **Radio without repeats:** start it from a song, an artist or a mood, choose Familiar, Balanced or New, and it follows what you skip and what you finish.
- **Every song by an artist:** open an artist to see all their songs, yours and the ones you don't own, then play all, shuffle or start a radio.
- **New releases:** recent albums and singles from the artists you play.
- **Worth saving:** new songs you finished twice or liked wait on one shelf until you save them. Nothing is added to your library on its own.
- **Your listening:** minutes, streaks, top songs, artists and albums for a week, a month, a year or all time.
- **Carry on from another device:** stop on the phone and continue on the PC at the same second.
- **Good playback:** crossfade, the same volume for every song, offline downloads, synced lyrics, a sleep timer, media keys and AirPlay.
- **Try it without a server:** choose the demo on the sign-in screen.

## Which Setup Do You Need?

| | Straight to Navidrome | With the Cadence server |
| --- | --- | --- |
| Playlists, albums, artists, songs, likes | Yes | Yes |
| Crossfade, downloads, media keys | Yes | Yes |
| Lyrics | From your files | Also from LRCLIB |
| Radio | From your own songs | Your songs and new ones |
| Home | Shelves from your library | Mood filter, shortcuts, mixes |
| Discover, new releases, worth saving | No | Yes |
| Statistics, carry on from another device, even volume | No | Yes |
| Command line and MCP | No | Yes |

## Architecture

```mermaid
flowchart LR
  IOS["Cadence for iPhone and CarPlay (SwiftUI)"]
  DESK["Cadence for Windows (Tauri 2 / React 19 / Rust)"]
  AGENT["Scripts and agents (cadence command, MCP)"]
  API["Cadence server (Python 3.12 / FastAPI / SQLite)"]
  ND["Navidrome / OpenSubsonic"]
  CAT["Deezer / LRCLIB"]
  PROV["Audio provider (30-second previews, or your own command)"]

  IOS -->|"straight: /rest/*"| ND
  DESK -->|"straight: /rest/*"| ND
  IOS -->|"/api/v1/* and /rest/*"| API
  DESK -->|"/api/v1/* and /rest/*"| API
  AGENT -->|"/mcp"| API
  API -->|"library, likes, playlists, audio"| ND
  API -->|"related artists, releases, lyrics"| CAT
  API -->|"songs you don't own"| PROV
```

## Quick Start

### Straight to Navidrome

1. [Get Cadence](#get-cadence) for iPhone or Windows.
2. Enter your existing Navidrome or OpenSubsonic URL (for example `https://music.example.com`), username, and password.
3. Cadence sees what kind of server it is talking to and opens your library.

### With the Cadence server (Docker Compose)

Run the container next to your Navidrome:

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

Start it and check that it reaches Navidrome:

```bash
docker compose up -d --build
curl -fsS http://localhost:4545/health
```

Example health response:

```json
{"status":"ok","service":"cadence","mode":"companion","provider":"preview","navidrome_reachable":true,"mcp_enabled":true}
```

Then sign in to Cadence with the address of that server (`https://cadence.example.com`) and your Navidrome username and password.

For HTTPS, building the apps yourself and CarPlay, see **[docs/SETUP.md](docs/SETUP.md)** and **[docs/CARPLAY.md](docs/CARPLAY.md)**.

## Agent Access (CLI & MCP)

Everything Cadence knows is also there for scripts and agents, through one list of tools:

- **Command line:** `cadence login`, then for example `cadence home`, `cadence mix supermix`, `cadence radio --artist "Daft Punk"`, `cadence stats --range month` or `cadence releases`. Add `--json` for the full data.
- **MCP:** let your agent start `cadence mcp`, or connect it to `POST /mcp` on your server.
- **Sign-in:** everything except the health check needs one, either a normal Cadence sign-in or a private key you set on the server.

See **[Agents and scripts](docs/SETUP.md#agents-and-scripts)** for the setup and **[docs/API.md](docs/API.md)** for the details.

## Repository Layout

| Path | Description |
| --- | --- |
| `server/` | The Cadence server (Python 3.12, FastAPI, SQLite), its command line and MCP tools |
| `desktop/` | The Windows app (Tauri 2, React 19, TypeScript, Rust) |
| `ios/CadenceCore/` | Swift package with everything below the screens: networking, playback, queue, downloads, sync |
| `ios/Cadence/` | The iPhone app (SwiftUI, iOS 17 or later) and CarPlay |
| `ios/CadenceUITests/` | Screen tests and screenshots, run in demo mode |
| `scripts/` | Version check, icon check, iOS Simulator run and TestFlight upload |
| `docs/` | [Setup](docs/SETUP.md), [CarPlay](docs/CARPLAY.md) and [API](docs/API.md) |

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
