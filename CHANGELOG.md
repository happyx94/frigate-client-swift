# Changelog

## 0.9.0 (2027-01-02)

Added:

- `ExportOptions.stream` and `BatchExportOptions.stream` pick the recorded stream to export from (`ExportStream`:
  `.auto`, `.main` or `.sub`). Frigate 0.19 can record sub streams, often kept longer than the main one, so a clip can
  still be exported after the main recordings expired. Needs Frigate 0.19; older servers ignore it. It is only sent
  when set, so requests to older servers are unchanged. Timelapse exports don't send it.

Deprecated:

- `retainEvent`, `unretainEvent` and `EventsQuery.favorites`. Frigate 0.19 removed the retain endpoints and the
  favorites filter. They still work on 0.18 and older.

Examples:

- `save-alert-clips` counts a 404 as a failure instead of no recording. No Frigate version answers 404 for a
  range with nothing recorded, so a 404 means a wrong URL or a proxy problem.
- The `Examples/` package builds against 0.8.2.

## 0.8.2 (2026-12-30)

Fixed:

- `recordingClip` and `recordingClipURL` send a whole time as `1766900000.0` when the other one has a fraction.
  Frigate 0.14 only routes two whole times or two with a decimal point, so a mix got a 404 there. `startExport`
  formats its times the same way, though exports still need Frigate 0.15.

Docs:

- `reviewClip` needs Frigate 0.18. The 400 for a clip range with nothing recorded is 0.17 and later; 0.15 and 0.16
  send an empty 200 and 0.14 a 500.

Added:

- `Examples/`: two runnable programs, `alerts-to-ntfy` (an ntfy push with the snapshot for each new alert) and
  `save-alert-clips` (saves finished alert clips from cron). They are a separate package, so the library gets no
  new targets. `save-alert-clips` widens each alert to whole seconds, so it works on Frigate 0.14 and later
  whatever the library version. An empty clip (0.15, 0.16), the 0.14 "Could not create clip" 500 and alerts that
  end when they start all count as no recording.

## 0.8.1 (2026-12-29)

Fixed:

- `recognizedLicensePlates()` now throws `FrigateUnsupported` on Frigate 0.15. That path lands on the camera stream
  route there, which answers 404 `Camera not found`, so callers got a plain error before.
- `setRecognizedLicensePlate` throws `invalidArgument` for a plate over 100 characters instead of sending it and
  getting a 422.
- `timeline()` leaves out an entry with a field of the wrong type instead of failing the whole call.
- `deleteReviews` sends repeated IDs once, with the same error wording as `deleteExports`.

Docs:

- `deleteReviews`: clips of the objects in deleted items stop playing (snapshots stay), and an item still in progress
  is deleted without its recordings.
- An unknown time zone in `reviewSummary` counts as UTC. The 403 from `labels(camera:)` is Frigate 0.18 behaviour.

CI:

- The real-Frigate job reads the plate edit back, and deletes a real review item and checks it's gone.

## 0.8.0 (2026-12-29)

Added:

- `reviewSummary(_:)` returns alert and detection counts, reviewed and total, for the last 24 hours and for each day
  with review items, newest day first. Filters by cameras, labels and zones and takes a time zone. Frigate applies
  zones and audio labels to the 24 hour counts only. Null sums come back as 0, and `unreviewedAlerts` and
  `unreviewedDetections` do the subtraction.
- `timeline(_:)` lists what happened to tracked objects and manual events, oldest first, by camera or by object ID
  (`TimelineEntry`, `TimelineClass`, `TimelineQuery`). Frigate applies `limit` after sorting, so without IDs it
  returns the oldest entries.
- `labels(camera:)`, `subLabels(splitJoined:)` and `recognizedLicensePlates(splitJoined:)` list the values in use,
  for filter menus. `splitJoined` splits names Frigate stores joined, like `Alice, Bob`.
- `setRecognizedLicensePlate(_:to:score:)` sets or clears an object's plate, like `setSubLabel` does for names. A
  score outside 0 to 1 throws before sending.
- `deleteReviews(_:)` deletes review items for every user and the recordings that overlap them. Needs an admin.
- The plate calls throw `FrigateUnsupported` with `minimumVersion` 0.16 on older servers.

CI:

- The real-Frigate job covers the new calls.

## 0.7.1 (2026-12-28)

- Redirects with a relative `Location` now resolve against the URL that sent them. On Linux and Android,
  Foundation resolved them against the server root, so a server behind a path prefix (say `/frigate`) that answered
  `Location: next` sent the client to `/next` instead of `/frigate/.../next`. Absolute locations are left to the system.
  Apple platforms already did this right.
- New live server test for a relative redirect behind a prefix.

## 0.7.0 (2026-12-28)

Added (Frigate 0.18):

- Export cases: `exportCases`, `exportCase`, `createExportCase`, `updateExportCase`, `deleteExportCase` (optionally
  with its exports), `assignExports(_:to:)` and `unassignExports`, plus `exportCaseArchiveURL` and
  `downloadExportCaseArchive(_:to:)` for a zip of every finished export in a case. `Export.caseID` and
  `ExportOptions.caseID` start an export straight into a case.
- `startExports(_:options:)` queues up to 50 exports in one call, each with its own camera and range, optionally into
  a new or existing case, and returns a result per item (`BatchExportItem`, `BatchExportOptions`,
  `BatchExportResult`).
- `exports(_:)` takes an `ExportsQuery` to filter by case (or no case), cameras and date. Older servers ignore the
  filters, so it also filters on the client.
- `deleteExports` deletes several exports at once; on 0.18 it is all or nothing. Older servers get one DELETE per
  export. `deleteExport` now goes through it.
- `exportJobs` lists queued and running exports. `ExportJob` gains `jobType`, `caseID`, `requestStart` and
  `requestEnd`.
- `exportThumbnail` and `exportThumbnailURL` for an export's preview image.
- On older servers the 0.18 calls throw the new `FrigateUnsupported` instead of a bare 404 or 405. It is a separate
  type so existing `switch` statements over `FrigateError` keep compiling.

Fixed:

- `export` and `waitForExport` work around Frigate 0.18.4 answering 500 for an export in a case by finding it in the
  list.

CI:

- The real-Frigate job makes cases, starts a batch, moves, downloads and bulk deletes exports.

## 0.6.0 (2026-12-28)

Added:

- `FrigateMessages` decodes what Frigate publishes on MQTT and on its `/ws` websocket, matching the Go and TypeScript
  clients. `decodeMQTT(prefix:topic:payload:)` handles `events`, `reviews`, `tracked_object_update`, `triggers` and
  `available`. `decodeWS` takes a websocket frame as `Data` or `String`, with the payload as a JSON string or an
  object. Other topics throw `FrigateMessageError.unhandledTopic` with the raw payload.
- `EventMessage`, `TrackedObject`, `TrackedObjectSnapshot`, `ReviewMessage`, `TrackedObjectUpdate`,
  `TriggerMessage`, `FrigateMessageType`, `TrackedObjectUpdateType`, `FrigateAvailability` and `ScoredName`. Sub
  labels and plates decode from a plain string or a `[name, score]` pair.
- `EventMessage.zonesEntered`, `ReviewMessage.becameAlert` and `TrackedObject.plateScore`.

CI:

- The real-Frigate job records websocket frames while it creates and ends a manual event, then checks every frame
  decodes and a review came through.

## 0.5.0 (2026-12-28)

Added:

- Exports: `exports`, `export`, `exportJob` (Frigate 0.18+), `startExport(camera:start:end:options:)`,
  `renameExport`, `deleteExport`, `exportVideoURL` and `downloadExport(_:to:)`, which streams the mp4 to a file
  without the response cap. Export reads send `X-Cache-Bypass: 1` so Frigate's 5 second API cache doesn't hide a
  change made a moment ago.
- `waitForExport(_:interval:timeout:)` polls until an export is done. It throws `ExportTimedOut` after the timeout,
  `CancellationError` when its task is cancelled, and `ExportFailed` when Frigate 0.18 reports the job failed. On 0.18
  an ID with neither an export nor a job throws the 404.
- `ExportOptions` with a name, preview footage and timelapse. Timelapse uses the custom export endpoint on 0.18 and
  falls back to `timelapse_25x` on older servers. Rename and delete also handle the older routes.

Changed:

- `recordingGaps` throws `invalidArgument` before sending when a bound is at or before the Unix epoch or in the year
  10000 or later, matching the Go client. Frigate walks the range step by step, so a far-off bound kept it busy.

CI:

- The real-Frigate run exports a short range as a viewer, waits, downloads and checks the mp4, renames it as an admin,
  exports a timelapse, and deletes both.

## 0.4.1 (2026-12-27)

Fixed:

- `recordingsSummary` sorts days and hours newest first. Frigate builds the summary one UTC offset at a time, so
  across a DST change it sent the older days first and split the day of the change. The
  hour repeated when clocks go back lists the later one first.

CI:

- The real-Frigate test checks gaps exactly instead of allowing up to half the span missing.

## 0.4.0 (2026-12-27)

Added:

- `recordingGaps(cameras:after:before:scale:)` returns the time ranges where nothing was recorded, on some cameras
  or all of them. Needs Frigate 0.17 or newer. `scale` is rounded down to whole seconds with a minimum of 1.
- `RecordingGap`.

Changed:

- `recordingClip` throws `invalidArgument` before sending when `end` isn't after `start`.
- `Recording.extra` leaves out `motion_heatmap` when Frigate sends it as null.

CI:

- The real-Frigate run covers gaps, an empty 1970 window, a 400 for a clip of an empty range and the clip's
  MP4 header.
- CI runs the tests on an Android emulator (x86_64, API 28, Swift 6.4.4), including the local
  test server cases. Before, Android was build only.
- `testChangelogMatchesVersion` skips on Android, where the source tree isn't on the device.
- The Android test build treats warnings as errors too.
- The Android job boots a fresh emulator each run instead of restoring a cached snapshot, which
  had started to hang or fail before the tests ran.
- The Android emulator tests moved out of CI into their own workflow that runs on release tags and
  by hand, and the emulator boot is retried up to three times. CI still builds the library and the
  tests for Android on every push and PR.

## 0.3.2 (2026-12-27)

Added:

- `maxResponseSize:` caps how much a call reads into memory: JSON answers, snapshots, thumbnails, the latest
  frame, the version, `request` and `requestWithResponse`. The default is 64 MiB (`FrigateClient.defaultMaxResponseSize`), checked
  against `Content-Length` first and then while the body arrives. Going over throws the new `ResponseTooLarge`.
  `nil` turns the cap off. The clip calls that return `Data` and `download(_:to:)` are not capped.
- `SameOriginRedirects` also collects response bodies, which is how the read stops at the cap. With your own
  session and another delegate, the body is read whole and checked after.

Changed:

- Bodies used to be read with no limit. If you read something bigger than 64 MiB through `request` or `getJSON`,
  raise `maxResponseSize`.
- Error bodies are now read only up to their first 64 KiB, which is all `FrigateError.api` keeps.
- Docs: review marks are per user, and can take a few seconds to show up in `reviews` since Frigate queues its
  database writes.
- The Android CI messages say "need r27 or newer", and the Android module is checked before Glibc.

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
