# Local Bridge Protocol v1 (`127.0.0.1:7842`)

Shared loopback HTTP + WebSocket contract used by **Tiba Tiba Notch** desktop clients (macOS, Windows, Linux), AI coding agent hooks, and the companion browser extensions ([`notch-extension-firefox`](https://github.com/tibatibangoding/notch-extension-firefox), [`notch-extension-chrome`](https://github.com/tibatibangoding/notch-extension-chrome)).

## Binding & Security Rules

- Bind strictly to loopback: `127.0.0.1:<port>` (default `7842`, configurable `1...65535`).
- Validate `Host` header against `127.0.0.1`, `localhost`, or `[::1]` (optional port).
- Reject browser `Origin` headers on `/ws` and `/api/v1/hooks/*` (`403 Forbidden`).
- Allow CORS only on `/api/v1/media/ytmusic` and `/api/v1/media/ytmusic/commands` for extension origins (`chrome-extension://`, `moz-extension://`).
- Optional Bearer token auth: when non-empty, require `Authorization: Bearer <token>` on all endpoints except `GET /health` and CORS `OPTIONS` preflight (query `?token=` allowed strictly on `/ws`).

## Endpoints

| Method | Path | Auth | Purpose |
| --- | --- | --- | --- |
| `GET` | `/health` | No | Health check returning `{ status, service, port, version }` |
| `GET` | `/ws` | Optional Bearer / `?token=` | Live WebSocket stream (`request_added`, `request_resolved`) |
| `POST` | `/api/v1/hooks/request` | Optional Bearer | Submit a blocking or non-blocking AI agent request |
| `GET` | `/api/v1/hooks/pending` | Optional Bearer | List queued pending AI agent requests |
| `POST` | `/api/v1/hooks/respond` | Optional Bearer | Resolve a pending request by ID |
| `POST` | `/api/v1/media/ytmusic` | Optional Bearer | Push YouTube Music playback state; returns `{ commands: string[] }` |
| `GET` | `/api/v1/media/ytmusic/commands` | Optional Bearer | Long-poll waiting for queued playback commands (`play_pause`, `play`, `pause`, `next`, `previous`, `seek:<seconds>`) |

## YouTube Music State Payload (`POST /api/v1/media/ytmusic`)

```json
{
  "title": "Song Title",
  "artist": "Artist Name",
  "album": "Album Name",
  "artworkURL": "https://...",
  "duration": 210.5,
  "position": 42.1,
  "isPlaying": true,
  "tabURL": "https://music.youtube.com/watch?v=...",
  "timestamp": 1735531200.0
}
```

## Reference Implementation

- macOS host server: [`../../macos/Sources/TibaTibaNotch/Features/Agents/LocalHookServer.swift`](../../macos/Sources/TibaTibaNotch/Features/Agents/LocalHookServer.swift)
