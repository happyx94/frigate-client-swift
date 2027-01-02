# frigate-client-swift

[![CI](https://github.com/happyx94/frigate-client-swift/actions/workflows/ci.yml/badge.svg)](https://github.com/happyx94/frigate-client-swift/actions/workflows/ci.yml)
[![Swift versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fhappyx94%2Ffrigate-client-swift%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/happyx94/frigate-client-swift)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fhappyx94%2Ffrigate-client-swift%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/happyx94/frigate-client-swift)

Swift client for the [Frigate](https://frigate.video) NVR HTTP API: events, review items, recordings, snapshots and
stats. No dependencies, Swift 6 language mode, works on Apple platforms, Linux and Android. CI runs the
tests against a real Frigate 0.18 container.

Unofficial. Not affiliated with Frigate or its authors.

Also in Go, TypeScript and Rust, see [Other languages](#other-languages).

## Install

```swift
.package(url: "https://github.com/happyx94/frigate-client-swift.git", from: "0.9.0"),
```

and add `.product(name: "FrigateKit", package: "frigate-client-swift")` to your target. macOS 13, iOS 16, tvOS 16,
watchOS 9, visionOS 1 or Linux with Swift 6.0 or newer, or Android with the Swift SDK for Android
(CI runs the tests on an Android emulator with Swift 6.4 for each release). On Android, set `TMPDIR` to your app's cache directory
before calling `download(_:to:)`, since Foundation's default temporary directory isn't writable by apps.

## Use

```swift
import FrigateKit

let frigate = try FrigateClient("http://frigate.local:5000")

let people = try await frigate.events(EventsQuery(cameras: ["front_door"], labels: ["person"], limit: 20))
for e in people {
    print(e.id, e.label, e.subLabel ?? "-", e.duration ?? 0)
}

if let first = people.first {
    let jpg = try await frigate.eventSnapshot(first.id, options: SnapshotOptions(boundingBox: true, height: 480))
}
```

Port 5000 has no auth and acts as an admin, so keep it off your network. On the authenticated port (8971), log in
with a Frigate user. The client logs in on the first 401 and once more when the token expires. Calls that hit a 401 at
the same time share one login, since Frigate rate limits `/api/login`.

```swift
let frigate = try FrigateClient("https://nvr.example.com:8971", auth: .login(user: "viewer", password: password))
let stats = try await frigate.stats()
let saved = frigate.token  // pass it back as .login(user:password:token:) next time to skip a login
```

Behind a reverse proxy with basic auth, use `.basic(user:password:)`. A token from somewhere else goes in
`.token(_:)`.

If the Frigate config sets `proxy.auth_secret`, pass it as `proxy: .init(secret:)`. Other headers a proxy wants, like
an access service token, go in `headers:`. With `tokenTransport: .cookie` the token goes in Frigate's session cookie,
which Frigate refreshes before it expires, so a saved token keeps working. `requestHeaders()` gives players the same
headers. More in the [proxies and sessions guide](https://swiftpackageindex.com/happyx94/frigate-client-swift/documentation/frigatekit/proxiesandsessions).

## MQTT and websocket

`FrigateMessages.decodeMQTT` turns a Frigate MQTT message into a typed value. It works with any MQTT client:

```swift
switch try FrigateMessages.decodeMQTT(prefix: "frigate", topic: topic, payload: payload) {
case .review(let r) where r.becameAlert:
    notify(r.after.camera, r.after.data.objects)
case .event(let e):
    for zone in e.zonesEntered { print("\(e.after.label) entered \(zone)") }
default:
    break
}
```

Topics without a decoder, like counts and ON/OFF states, throw `FrigateMessageError.unhandledTopic` with the raw
payload. Handled topics: `events`, `reviews`, `tracked_object_update`, `triggers` and `available`. For Frigate's
websocket at `/ws`, pass each text frame to `FrigateMessages.decodeWS`, for example from `URLSessionWebSocketTask`.

## What's covered

| Area | Calls |
| --- | --- |
| Events | `events`, `event`, `createEvent`, `endEvent`, `setSubLabel`, `setRecognizedLicensePlate` (Frigate 0.16+), `setDescription`, `retainEvent` and `unretainEvent` (removed in Frigate 0.19), `deleteEvent`, `timeline` |
| Review | `reviews`, `review`, `review(forEvent:)`, `markReviewed`, `markUnreviewed`, `reviewSummary`, `deleteReviews` (admin; deletes the recordings in them too) |
| Filter values | `labels`, `subLabels`, `recognizedLicensePlates` (Frigate 0.16+) |
| Recordings | `recordings`, `recordingsSummary`, `recordingDays`, `recordingGaps` (Frigate 0.17+), `recordingClipURL` |
| Exports | `exports`, `export`, `exportJob` (Frigate 0.18+), `startExport`, `waitForExport`, `renameExport`, `deleteExport`, `deleteExports`, `exportVideoURL`, `downloadExport`, `exportThumbnail`, `exportThumbnailURL` |
| Export cases (Frigate 0.18+) | `exportCases`, `exportCase`, `createExportCase`, `updateExportCase`, `deleteExportCase`, `assignExports`, `unassignExports`, `exports(_:)`, `startExports`, `exportJobs`, `exportCaseArchiveURL`, `downloadExportCaseArchive` |
| Media | `eventSnapshot`, `snapshotURL`, `eventThumbnail`, `eventClip`, `clipURL`, `reviewClip` (Frigate 0.18+), `recordingClip`, `latestFrame`, `download(_:to:)` |
| System | `version`, `stats`, `config`, `cameraNames` |
| Anything else | `request`, `requestWithResponse`, `getJSON`, `url` |

Fields this version doesn't model are kept in each type's `extra` dictionary, so a newer Frigate doesn't break
decoding. `Severity` works the same way: a value this version doesn't know keeps its raw string and has
`isKnown == false`. Times are `Timestamp` values (Unix seconds, the way Frigate sends them) and convert to `Date`.

Review marks are per user. Frigate queues its database writes, so a mark can take a few seconds to show up in
`reviews`.

Unreviewed alerts in the last 24 hours, and the story of one object:

```swift
let summary = try await frigate.reviewSummary(ReviewSummaryQuery(cameras: ["front_door"]))
print(summary.last24Hours.unreviewedAlerts)

if let first = people.first {
    for t in try await frigate.timeline(TimelineQuery(sourceIDs: [first.id])) {
        print(t.timestamp.date ?? .distantPast, t.classType, t.zones)
    }
}
```

`deleteReviews` deletes the review items for every user and also the recording segments that overlap them, video
files included. Snapshots stay, but clips of the objects in those items stop playing. An item still in progress
(`endTime` is nil) is deleted without its recordings and comes back on Frigate's next update. It can't be undone.
`markReviewed` is the per-user way to clear the list.

Clips can be large. `download(_:to:)` streams one to a file with the client's auth:

```swift
try await frigate.download(try frigate.clipURL(eventID), to: URL(fileURLWithPath: "clip.mp4"))
```

Exports are saved mp4s that Frigate cuts in the background. Start one, wait for it, then stream it to a file:

```swift
let id = try await frigate.startExport(
    camera: "front_door", start: Timestamp(start), end: Timestamp(end), options: ExportOptions(name: "Porch"))
let export = try await frigate.waitForExport(id, timeout: 300)
try await frigate.downloadExport(export, to: URL(fileURLWithPath: "porch.mp4"))
try await frigate.deleteExport(id)  // renaming and deleting need an admin
```

`waitForExport` stops when its task is cancelled. Export reads skip the 5 second cache Frigate's nginx keeps for
API reads, so a rename shows up right away.
On Frigate 0.19, `ExportOptions(stream: .sub)` (or `.main`, `.auto`) picks the recorded stream; `BatchExportOptions`
takes the same option for the whole batch. Older servers ignore it.

### Export cases

Frigate 0.18 can group exports into cases, start many exports in one call and delete or move them in bulk.

```swift
let res = try await frigate.startExports([
    BatchExportItem(camera: "front_door", start: t1, end: t2, name: "Arrives"),
    BatchExportItem(camera: "driveway", start: t3, end: t4, name: "Leaves"),
], options: BatchExportOptions(newCaseName: "Package drop"))
for id in res.exportIDs { _ = try await frigate.waitForExport(id, timeout: 300) }
if let caseID = res.caseID {
    try await frigate.downloadExportCaseArchive(caseID, to: URL(fileURLWithPath: "package-drop.zip"))
    let inCase = try await frigate.exports(ExportsQuery(caseID: caseID))
}
```

`exportCases`, `exportCase`, `createExportCase`, `updateExportCase` and `deleteExportCase` manage cases,
`assignExports` moves exports in or out of one, `deleteExports` deletes several at once, `exportJobs` lists queued
and running exports and `exportThumbnail` fetches an export's preview image. Changing cases and deleting need an
admin, and so does filing into an existing case; any user can start a batch into a new case. On older servers the
case, batch and job calls throw `FrigateUnsupported`. `deleteExports` deletes one export at a time there,
`exports(_:)` filters on the client and `exportThumbnail` works on any version.

Frigate 0.18.4 answers 500 to `GET /exports/{id}` for an export that is in a case, because it can't encode the
case's dates. `export` and `waitForExport` then find the export in the list instead.

## Examples

Two small programs in [Examples](Examples), a separate package that uses the released library:

- [alerts-to-ntfy](Examples/Sources/alerts-to-ntfy/main.swift) sends an [ntfy](https://ntfy.sh) push for each new
  alert, with the snapshot attached. Set `FRIGATE_PUBLIC_URL` and tapping it opens the alert in Frigate. If ntfy
  refuses the picture, the text goes out alone. It polls (every 15 seconds by default), so it needs no MQTT broker.
- [save-alert-clips](Examples/Sources/save-alert-clips/main.swift) saves the MP4 of each finished alert to a folder
  and skips files already there, so it can run from cron. It waits until an alert has been over for 2 minutes, so
  clips aren't cut short. Clips are cut from the camera's recordings, so this works on Frigate 0.14 and later, not
  just 0.18 with its review clip route. Alerts with nothing recorded are counted, not failed, whichever way the
  version reports it. `--mark-reviewed` marks each saved alert as reviewed.

```sh
FRIGATE_URL=http://frigate.local:5000 NTFY_URL=https://ntfy.sh/my-cameras swift run --package-path Examples alerts-to-ntfy
FRIGATE_URL=http://frigate.local:5000 swift run --package-path Examples save-alert-clips ./clips
```

For the authenticated port (8971) set `FRIGATE_USER` and `FRIGATE_PASSWORD`. URLSession won't accept the
self-signed certificate Frigate makes, so give Frigate a real one, or use port 5000 on a network you trust.

## Errors

Non-2xx answers throw `FrigateError.api(status:message:body:)` with Frigate's message when it sent one, so
`error.isNotFound` and `error.isUnauthorized` cover the common checks. `{"success": false}` on a 2xx throws
`.rejected`. Network failures come through as `URLError`.

A 2xx body over 64 MiB throws `ResponseTooLarge` instead of filling memory. Change the cap with
`maxResponseSize:` (nil turns it off). The clip calls that return `Data` and `download(_:to:)` aren't capped.
With your own `URLSession`, the read stops at the cap only if its delegate is `SameOriginRedirects`; otherwise the
body is read whole and then checked.

## Redirects

The client follows redirects only to the same scheme, host and port, so a token or password never goes to another
host. If you pass your own `URLSession`, give it a `SameOriginRedirects` delegate to keep that.

## Other languages

The same client exists in four languages. All four cover the same REST calls: events, review items, recordings,
exports, media, system info and login or proxy auth. They differ in what else they ship.

| Language | Repo | Package | MQTT and websocket decoders | Runtime |
| --- | --- | --- | --- | --- |
| Go | [frigate-client-go](https://github.com/happyx94/frigate-client-go) | [pkg.go.dev](https://pkg.go.dev/github.com/happyx94/frigate-client-go) | Yes | Standard library only, Go 1.22+ |
| TypeScript / JavaScript | [frigate-client-js](https://github.com/happyx94/frigate-client-js) | [npm: `frigate-client`](https://www.npmjs.com/package/frigate-client) | Yes | No dependencies, Node 20+, Deno, Bun, browsers |
| Rust | [frigate-client-rs](https://github.com/happyx94/frigate-client-rs) | [crates.io: `frigate-client`](https://crates.io/crates/frigate-client) | Yes | tokio and reqwest, MSRV 1.85 |

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
