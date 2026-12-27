# Getting started

Connect to a Frigate server, list events and fetch their media.

## Overview

### Add the package

```swift
.package(url: "https://github.com/happyx94/frigate-client-swift.git", from: "0.3.0"),
```

Then add `.product(name: "FrigateKit", package: "frigate-client-swift")` to your target.

### Connect

Port 5000 has no auth and acts as an admin, so only use it on a network you trust:

```swift
let frigate = try FrigateClient("http://frigate.local:5000")
```

On the authenticated port (8971), log in with a Frigate user. The client logs in on the first 401 and again when the
token expires. Calls that hit a 401 at the same time share one login, since Frigate rate limits `/api/login`.

```swift
let frigate = try FrigateClient(
    "https://nvr.example.com:8971",
    auth: .login(user: "viewer", password: password)
)
let stats = try await frigate.stats()

// Save the token and pass it back next time to skip a login.
let saved = frigate.token
```

Behind a reverse proxy with basic auth, use ``FrigateClient/Auth/basic(user:password:)``. A token you already have
goes in ``FrigateClient/Auth/token(_:)``. For Frigate's proxy auth, extra proxy headers and sessions that refresh
themselves, see <doc:ProxiesAndSessions>.

### List events

```swift
let people = EventsQuery(cameras: ["front_door"], labels: ["person"], limit: 20)
for event in try await frigate.events(people) {
    print(event.id, event.label, event.subLabel ?? "-", event.startTime.date ?? .distantPast)
}
```

Review items work the same way with ``ReviewsQuery`` and ``FrigateClient/reviews(_:)``:

```swift
var query = ReviewsQuery(severity: .alert)
query.reviewed = false
let alerts = try await frigate.reviews(query)
try await frigate.markReviewed(alerts.map(\.id))
```

``Severity`` keeps values this version doesn't know. Check ``Severity/isKnown`` before you switch on it.

### Fetch media

```swift
let jpeg = try await frigate.eventSnapshot(eventID, options: SnapshotOptions(boundingBox: true, height: 480))
let thumb = try await frigate.eventThumbnail(eventID, format: .jpg)
```

Clips can be large. ``FrigateClient/download(_:to:)`` streams one to a file with the client's auth:

```swift
try await frigate.download(try frigate.clipURL(eventID), to: URL(fileURLWithPath: "clip.mp4"))
```

### Handle errors

Non-2xx answers throw ``FrigateError/api(status:message:body:)`` with Frigate's message when it sent one.
``FrigateError/isNotFound`` and ``FrigateError/isUnauthorized`` cover the common checks:

```swift
do {
    _ = try await frigate.event(id)
} catch let error as FrigateError where error.isNotFound {
    // gone or never existed
}
```

### Call other endpoints

For anything this library doesn't wrap, ``FrigateClient/request(_:_:query:json:)`` sends a request with the client's
auth and returns the body. ``FrigateClient/getJSON(_:query:as:)`` decodes it for you. Paths are relative to `/api`.

```swift
let faces: JSONValue = try await frigate.getJSON("faces")
```
