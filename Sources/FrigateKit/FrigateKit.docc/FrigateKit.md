# ``FrigateKit``

A Swift client for the Frigate NVR HTTP API.

## Overview

FrigateKit wraps the parts of the [Frigate](https://frigate.video) API that apps use most: events, review items,
recordings, snapshots, clips and stats. It also decodes what Frigate publishes on MQTT and its websocket. It has no
dependencies, builds in Swift 6 language mode and runs on Apple platforms and Linux. It also builds for Android.

```swift
import FrigateKit

let frigate = try FrigateClient("http://frigate.local:5000")
let people = try await frigate.events(EventsQuery(cameras: ["front_door"], labels: ["person"], limit: 20))
```

Unofficial. Not affiliated with Frigate or its authors.

## Topics

### Essentials

- <doc:GettingStarted>
- ``FrigateClient``
- ``FrigateClient/Auth``
- <doc:ProxiesAndSessions>

### Events

- ``Event``
- ``EventData``
- ``EventsQuery``
- ``ManualEventOptions``
- ``Attribute``
- ``TimelineEntry``
- ``TimelineClass``
- ``TimelineQuery``

### Review

- ``ReviewSegment``
- ``ReviewData``
- ``ReviewsQuery``
- ``Severity``
- ``ReviewSummary``
- ``ReviewSummaryDay``
- ``ReviewCounts``
- ``ReviewSummaryQuery``

### Recordings

- ``Recording``
- ``RecordingDay``
- ``RecordingHour``
- ``RecordingGap``

### Exports

- ``Export``
- ``ExportJob``
- ``ExportOptions``
- ``ExportFailed``
- ``ExportTimedOut``

### Export cases

- ``ExportCase``
- ``ExportsQuery``
- ``BatchExportItem``
- ``BatchExportOptions``
- ``BatchExportResult``
- ``BatchExportItemResult``
- ``FrigateUnsupported``

### Media

- ``SnapshotOptions``
- ``ThumbnailFormat``

### System

- ``Stats``
- ``CameraStats``
- ``DetectorStats``
- ``ServiceStats``
- ``StorageStats``

### MQTT and websocket

- ``FrigateMessages``
- ``FrigateMessage``
- ``FrigateWebSocketFrame``
- ``FrigateMessageError``
- ``EventMessage``
- ``TrackedObject``
- ``TrackedObjectSnapshot``
- ``ReviewMessage``
- ``TrackedObjectUpdate``
- ``TriggerMessage``
- ``FrigateMessageType``
- ``TrackedObjectUpdateType``
- ``FrigateAvailability``
- ``ScoredName``

### Values and errors

- ``Timestamp``
- ``JSONValue``
- ``FrigateError``
- ``SameOriginRedirects``
