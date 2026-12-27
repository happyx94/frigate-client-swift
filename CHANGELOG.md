# Changelog

## 0.3.1 (2026-12-27)

Fixed:

- Builds for Android. `download(_:to:)` read `errno` without importing the Android module, so the package failed
  to compile with the Swift SDK for Android.

Added:

- CI builds the library and tests for Android (Swift 6.4.4 with the official SDK).
- README note: on Android, set `TMPDIR` to the app's cache directory before `download(_:to:)`.

## 0.3.0 (2026-12-26)

Added:

- `proxy:` takes a `ProxyAuth` with Frigate's proxy secret (`X-Proxy-Secret`, for `proxy.auth_secret`) and optional
  user and role headers.
- `headers:` adds extra headers to every request, the login included, for a proxy in front of Frigate.
- `tokenTransport: .cookie` sends the token in Frigate's session cookie. Frigate refreshes it near expiry and the
  client keeps the new one, so a `.token` session sent as a cookie keeps going while it's used. It also frees
  `Authorization` for a proxy's basic auth, and a proxy's own `Cookie` from `headers:` goes along with it.
- `requestHeaders()` returns the headers a player needs for URLs from `url`, `clipURL` and friends.
- DocC catalog with a getting started article, a proxies and sessions guide and grouped API pages, for the hosted
  docs on Swift Package Index.

Changed:

- Same-origin redirects now carry every header of the previous request except `Content-Type`, `Content-Length`,
  `Host` and `Transfer-Encoding`, not just `Authorization`, `Proxy-Authorization` and `Cookie`.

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
