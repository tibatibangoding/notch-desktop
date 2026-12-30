# Tiba Tiba Notch — Windows (Native)

Placeholder scaffold for the future native **Windows** client of **Tiba Tiba Notch**.

> Status: **Planned** — framework and language are intentionally left undecided until Windows development begins.

## Feature Parity Goals

1. **Floating Top-Edge Pill / Notch Shell** — Borderless always-on-top, non-activating pill anchored at the top center of the primary or selected monitor (Windows 10/11 DPI & multi-monitor aware).
2. **AI Agents Hub** — Hosts the same loopback HTTP/WebSocket contract documented in [`../shared/protocol/local-bridge-v1.md`](../shared/protocol/local-bridge-v1.md) (`127.0.0.1:7842`).
3. **Media Controller** — System Media Transport Controls (SMTC) for Spotify, Apple Music, and browser playback, plus the YouTube Music companion browser extension bridge.
4. **Mini Discord** — Embedded WebView2 OLED Discord experience with optional local Discord RPC voice controls.
5. **Winged Tiba Mascot & Settings** — Live cursor-tracking mascot, color presets, global hotkey, and launch-at-login.

## Candidate Native Stacks (Undecided)

- **C# (.NET 8+) + WinUI 3 / Windows App SDK** — First-party Windows UI, native SMTC, and WebView2 integration.
- **Rust (`windows-rs` / WinRT) + WebView2** — Lightweight binary sharing core protocol logic with Linux.
- **C++ / WinRT** — Minimal runtime overhead with direct Win32/DWM window control.
