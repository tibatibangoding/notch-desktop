# Tiba Tiba Notch — Linux (Native)

Placeholder scaffold for the future native **Linux** client of **Tiba Tiba Notch**.

> Status: **Planned** — framework and language are intentionally left undecided until Linux development begins.

## Feature Parity Goals

1. **Top-Edge Overlay / Bar Shell** — Always-on-top, non-focus-stealing surface supporting **Wayland** (`wlr-layer-shell` on Hyprland/Sway/etc. plus compositor fallbacks) and **X11**.
2. **AI Agents Hub** — Hosts the same loopback HTTP/WebSocket contract documented in [`../shared/protocol/local-bridge-v1.md`](../shared/protocol/local-bridge-v1.md) (`127.0.0.1:7842`).
3. **Media Controller** — **MPRIS2** D-Bus integration for Spotify and media players, plus the YouTube Music companion browser extension bridge.
4. **Mini Discord** — Embedded WebKitGTK / Chromium view with optional local Discord IPC voice socket controls.
5. **Winged Tiba Mascot & Settings** — Live mascot rendering, customizable palettes, global shortcuts, and XDG autostart.

## Candidate Native Stacks (Undecided)

- **Rust + GTK4 (`gtk4-layer-shell` + WebKitGTK + `mpris`)** — Lightweight native Wayland/X11 option with strong safety.
- **C / C++ + Qt 6** — Mature cross-distro theming and compositor support.
- **Vala / GTK4** — Tight GNOME/GTK integration with small runtime footprint.
