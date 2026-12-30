# Tiba Tiba Notch — Desktop

Multi-platform desktop repository (`https://github.com/tibatibangoding/notch-desktop.git`) for **Tiba Tiba Notch** by **Tiba Tiba Ngoding** — unifying AI coding agent approvals, media playback control, Mini Discord, and the interactive Tiba mascot in one lightweight native notch/overlay app.

## Repository Structure

| Directory | Status | Description |
| --- | --- | --- |
| [`macos/`](macos/) | Active | Native SwiftUI + AppKit app (macOS 12.0+ Monterey, Universal `arm64` + `x86_64`) |
| [`windows/`](windows/) | Planned | Neutral scaffold for future native Windows client (stack undecided) |
| [`linux/`](linux/) | Planned | Neutral scaffold for future native Linux client (stack undecided) |
| [`shared/`](shared/) | Active | Cross-platform specifications (loopback bridge protocol v1) |

## Related Repositories

- **Browser Extension — Zen / Firefox (MV2):** [`tibatibangoding/notch-extension-firefox`](https://github.com/tibatibangoding/notch-extension-firefox)
- **Browser Extension — Chrome / Chromium (MV3):** [`tibatibangoding/notch-extension-chrome`](https://github.com/tibatibangoding/notch-extension-chrome)
- **Web Landing Page:** [`tibatibangoding/notch`](https://github.com/tibatibangoding/notch)

## macOS Build & Test

Requires **Xcode** and **XcodeGen** (`brew install xcodegen`).

```bash
# Build universal Release app (arm64 + x86_64, minos 12.0 verified)
./macos/Scripts/build_universal.sh
```

Output bundle: `macos/build/Release/Tiba Tiba Notch.app`

```bash
# Run unit tests
cd macos
xcodegen generate --spec project.yml
xcodebuild -project TibaTibaNotch.xcodeproj -scheme TibaTibaNotch -destination 'platform=macOS' test
```

> If sibling extension repos exist at `../extensions/chrome` and `../extensions/firefox`, `build_universal.sh` automatically copies their runtime files into the `.app` bundle.

## Shared Local Bridge Protocol

All desktop clients implement the loopback server documented in [`shared/protocol/local-bridge-v1.md`](shared/protocol/local-bridge-v1.md) (`127.0.0.1:7842` HTTP + WebSocket) for AI agent hooks and browser companion extensions.
