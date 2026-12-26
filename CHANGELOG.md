# Changelog

## 0.1.0 (2026-12-26)

First release. Until 1.0, minor versions may change the API, including adding enum cases.

- `FrigateClient` with no auth, token, login (with a shared re-login on 401) or basic auth.
- Events: list with filters, get, create and end manual events, sub label, description, retain, delete.
- Review items: list, get, by event, mark reviewed or unreviewed.
- Recordings: segments, per-day and per-hour summaries, days with recordings, clip URLs.
- Media: snapshots, thumbnails, clips, latest frame, and `download(_:to:)` for large files.
- System: version, stats, raw config, camera names.
- Tested on Linux and macOS, plus a CI job against Frigate 0.18.4 in Docker.
