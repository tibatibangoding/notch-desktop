# Tiba Tiba Notch

**Tiba Tiba Notch** (`TibaTibaNotch` / `ttn`) is a lightweight native macOS notch & menu-bar hub by **Tiba Tiba Ngoding** that unifies AI coding agent approvals, media playback control, Mini Discord, and drag-and-drop file conversion in one sleek macOS 12–compatible universal app.

## MVP Modules

1. **Notch Shell & Window Engine** — Adaptive black notch panel supporting both notched MacBooks and non-notched displays (idle indicators, compact pill alerts, expanded tabs, fullscreen modes, global hotkey `⌥⇧N`, and menu bar status item).
2. **AI Agents Hub** — Local HTTP/WebSocket hook server (`127.0.0.1:7842`) with blocking approval/deny/always-allow queues, plan review, and interactive Q&A cards for **Claude Code**, **Codex**, **Antigravity**, **Opencode**, and **Hermes**.
3. **Media Controller** — Unified now-playing card, scrubbing, and transport controls for **Apple Music**, **Spotify**, and **YouTube Music** (live companion browser extension with AppleScript/JS fallback).
4. **Mini Discord** — Hybrid OLED `WKWebView` Discord Desktop web client (servers, DMs, categories, threads, mentions, and attachments with zero per-server bot setup), optional native Local RPC voice controls (mute/deafen/disconnect), unread notifications, zoom controls, and automatic idle memory suspension.
5. **Drop-Zone File Converter** — Drag files directly onto the notch to stage and batch-convert images, video, audio, documents, and archives using native macOS frameworks plus optional Homebrew CLI tools.

## System Requirements

- **macOS 12.0 Monterey** or later
- **Universal Binary**: Apple Silicon (`arm64`) and Intel (`x86_64`)

## Build & Test

Requires **Xcode** and **XcodeGen** (`brew install xcodegen`).

```bash
# Build universal Release app (arm64 + x86_64, minos 12.0 verified)
./Scripts/build_universal.sh
```

The built app bundle is output to `build/Release/Tiba Tiba Notch.app`.

```bash
# Run unit tests
xcodegen generate --spec project.yml
xcodebuild -project TibaTibaNotch.xcodeproj -scheme TibaTibaNotch -destination 'platform=macOS' test
```

## Local Hook Server & AI Agent Setup

Tiba Tiba Notch runs a loopback-only HTTP + WebSocket server bound to `127.0.0.1:7842` (configurable in **Settings → AI Agents**, with optional bearer token auth):

| Endpoint                     | Description                                                 |
| ---------------------------- | ----------------------------------------------------------- |
| `GET /health`                | Server health check (no auth required)                      |
| `GET /ws`                    | Live WebSocket stream (`request_added`, `request_resolved`) |
| `POST /api/v1/hooks/request` | Submit a blocking or non-blocking agent prompt              |
| `GET /api/v1/hooks/pending`  | List queued pending agent requests                          |
| `POST /api/v1/hooks/respond` | Resolve a pending request by ID                             |
| `POST /api/v1/media/ytmusic` | YouTube Music companion extension sync endpoint             |

### Installing Hooks

Open **Settings → AI Agents** in Tiba Tiba Notch and click **Install Hooks** to copy the scripts and generated `env.sh` to `~/.tiba-notch/hooks/`:

- **Claude Code** — Add the snippet from `claude-code-hook.json` (or **Settings → AI Agents → Copy Config**) to your Claude Code `settings.json` (`PreToolUse` / `Notification` calling `ttn-hook.sh --agent claude_code`).
- **Codex** — Configure `notify` in `~/.codex/config.toml` to invoke `~/.tiba-notch/hooks/codex-hook.sh --type tool_permission`.
- **Antigravity** — Wire `onToolApproval`, `onPlanReview`, and `onQuestion` hooks to `~/.tiba-notch/hooks/antigravity-hook.sh`.
- **Opencode** — Wire `permission`, `plan`, and `question` hooks to `~/.tiba-notch/hooks/opencode-hook.sh`.
- **Hermes** — Source `TTN_PORT` (and optional `TTN_TOKEN`) and invoke `~/.tiba-notch/hooks/hermes-hook.sh --type tool_permission`.

## YouTube Music Companion Extension

Install the Manifest V3 extension in Chrome, Arc, or Brave for real-time track metadata, progress scrubbing, and instant controls:

1. Open `chrome://extensions` (or `arc://extensions` / `brave://extensions`).
2. Enable **Developer mode**.
3. Click **Load unpacked** and select `CompanionExtension/ytmusic-bridge`.
4. Open [music.youtube.com](https://music.youtube.com) — the **Live Bridge** badge appears in the Media tab once connected.

See [`CompanionExtension/ytmusic-bridge/README.md`](CompanionExtension/ytmusic-bridge/README.md) for custom port configuration.

## Optional CLI Tools (File Converter)

Native macOS frameworks handle common image and PDF conversions out of the box. Install these Homebrew tools to enable full video, audio, document, archive, and extended image format support:

```bash
brew install ffmpeg pandoc sevenzip imagemagick
```

Custom binary paths can be configured in **Settings → Converter**.
