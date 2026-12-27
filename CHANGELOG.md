# Changelog

## Unreleased

- DocC catalog with a getting started article and grouped API pages, for the hosted docs on Swift Package Index.

## 0.2.0 (2026-12-26)

Breaking:

- `Severity` is now a struct with `alert` and `detection` constants instead of an enum. Values this version doesn't
  know keep their raw string (check `isKnown`) instead of all becoming `.unknown`, which is gone. Switches need a
  `default` case.
- `Severity` is no longer `CaseIterable`; use `Severity.known`. `Severity(rawValue:)` no longer returns an optional.
- A missing or null `ReviewSegment.severity` decodes as an empty value instead of `.unknown`.
- `EventData.maxSeverity` is a `Severity?`, the same type as `ReviewSegment.severity`. An empty string decodes as nil.

Added:

- `Severity.known`, `isKnown`, and string literals (`"alert"`).
- `requestWithResponse` returns the response along with the body, for headers.
- `FrigateClient.libraryVersion`. The default User-Agent uses it.

CI pins the Frigate 0.18.4 image by digest.

## 0.1.0 (2026-12-26)

First release. Until 1.0, minor versions may change the API, including adding enum cases.

- `FrigateClient` with no auth, token, login (with a shared re-login on 401) or basic auth.
- Events: list with filters, get, create and end manual events, sub label, description, retain, delete.
- Review items: list, get, by event, mark reviewed or unreviewed.
- Recordings: segments, per-day and per-hour summaries, days with recordings, clip URLs.
- Media: snapshots, thumbnails, clips, latest frame, and `download(_:to:)` for large files.
- System: version, stats, raw config, camera names.
- Tested on Linux and macOS, plus a CI job against Frigate 0.18.4 in Docker.
