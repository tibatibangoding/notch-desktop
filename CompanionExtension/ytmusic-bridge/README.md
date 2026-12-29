# Tiba Tiba Notch — YouTube Music Bridge

Companion browser extensions that sync live YouTube Music metadata, playback progress, artwork, and transport controls (`play_pause`, `play`, `pause`, `next`, `previous`, `seek`) with **Tiba Tiba Notch** over `127.0.0.1`.

## Install (Chromium Browsers — `ytmusic-bridge/manifest.json`)

Works with Chrome, Arc, Brave, Edge, Vivaldi, Opera, Dia, Comet, Helium, Thorium, and other Chromium-based browsers (Manifest V3):

1. Open your browser's extensions page:
   - **Chrome**: `chrome://extensions`
   - **Arc**: `arc://extensions`
   - **Brave**: `brave://extensions`
   - **Edge**: `edge://extensions`
   - **Vivaldi**: `vivaldi://extensions`
   - **Opera**: `opera://extensions`
2. Toggle **Developer mode** on (top-right corner).
3. Click **Load unpacked**.
4. Select `CompanionExtension/ytmusic-bridge`.
5. Open [music.youtube.com](https://music.youtube.com) and start playing a track — Tiba Tiba Notch will display the **Live Bridge** badge once synced.

## Install (Zen Browser / Firefox / LibreWolf / Floorp — `ytmusic-bridge-firefox/manifest.json`)

Uses a dedicated **Manifest V2** bundle so localhost (`127.0.0.1`) permission is automatically granted on install (unlike Firefox/Zen MV3 `host_permissions`, which remain disabled until manually toggled).

1. Open `about:debugging#/runtime/this-firefox` in Zen Browser, Firefox, LibreWolf, or Floorp.
2. Click **Load Temporary Add-on…**.
3. Select `CompanionExtension/ytmusic-bridge-firefox/manifest.json`.
4. Open [music.youtube.com](https://music.youtube.com) and start playing a track — Tiba Tiba Notch will sync live progress, artwork, and seek controls.

## Custom Port & Bearer Token Configuration

By default, the extension posts to `http://127.0.0.1:7842/api/v1/media/ytmusic`.

If you change the Hook Server port or configure a **Bearer Token** in **Tiba Tiba Notch → Settings → AI Agents**, open the extension's background/service-worker DevTools console and run:

- **Chromium (`ytmusic-bridge`)**:
  ```js
  chrome.storage.sync.set({ port: 7842, token: "" });
  ```
- **Zen / Firefox (`ytmusic-bridge-firefox`)**:
  ```js
  browser.storage.local.set({ port: 7842, token: "" });
  ```
  (The extension reads `storage.sync` first and falls back to `storage.local` if sync storage is unavailable in a temporary add-on.)

Replace `7842` with your configured port and set `token` to your Bearer Token (or leave `""` if no token is set). When `token` is non-empty, requests include `Authorization: Bearer <token>`. Changes apply on the next 2-second sync cycle.
