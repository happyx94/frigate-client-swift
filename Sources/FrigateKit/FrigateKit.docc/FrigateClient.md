# ``FrigateKit/FrigateClient``

## Topics

### Creating a client

- ``init(_:auth:session:timeout:cookieName:userAgent:tokenTransport:proxy:headers:maxResponseSize:)``
- ``Auth``
- ``TokenTransport``
- ``ProxyAuth``
- ``baseURL``
- ``token``
- ``login(user:password:)``
- ``defaultCookieName``
- ``defaultUserAgent``
- ``libraryVersion``

### Events

- ``events(_:)``
- ``event(_:)``
- ``createEvent(camera:label:options:)``
- ``endEvent(_:at:)``
- ``setSubLabel(_:to:score:)``
- ``setRecognizedLicensePlate(_:to:score:)``
- ``setDescription(_:to:)``
- ``retainEvent(_:)``
- ``unretainEvent(_:)``
- ``deleteEvent(_:)``
- ``timeline(_:)``

### Review

- ``reviews(_:)``
- ``review(_:)``
- ``review(forEvent:)``
- ``markReviewed(_:)``
- ``markUnreviewed(_:)``
- ``reviewSummary(_:)``
- ``deleteReviews(_:)``

### Filter values

- ``labels(camera:)``
- ``subLabels(splitJoined:)``
- ``recognizedLicensePlates(splitJoined:)``

### Recordings

- ``recordings(camera:after:before:)``
- ``recordingsSummary(camera:timeZone:)``
- ``recordingDays(cameras:timeZone:)``
- ``recordingGaps(cameras:after:before:scale:)``
- ``recordingClipURL(camera:start:end:)``

### Exports

- ``exports()``
- ``export(_:)``
- ``exportJob(_:)``
- ``startExport(camera:start:end:options:)``
- ``waitForExport(_:interval:timeout:)``
- ``renameExport(_:to:)``
- ``deleteExport(_:)``
- ``exportVideoURL(_:)``
- ``downloadExport(_:to:)``

### Export cases

- ``exports(_:)``
- ``exportCases()``
- ``exportCase(_:)``
- ``createExportCase(name:description:)``
- ``updateExportCase(_:name:description:)``
- ``deleteExportCase(_:deleteExports:)``
- ``assignExports(_:to:)``
- ``unassignExports(_:)``
- ``startExports(_:options:)``
- ``maxBatchExports``
- ``deleteExports(_:)``
- ``exportJobs()``
- ``exportThumbnail(_:)``
- ``exportThumbnailURL(_:)``
- ``exportCaseArchiveURL(_:)``
- ``downloadExportCaseArchive(_:to:)``

### Media

- ``eventSnapshot(_:options:)``
- ``snapshotURL(_:options:)``
- ``eventThumbnail(_:format:)``
- ``eventClip(_:)``
- ``clipURL(_:)``
- ``reviewClip(_:)``
- ``recordingClip(camera:start:end:)``
- ``latestFrame(camera:options:)``
- ``download(_:to:)``

### System

- ``version()``
- ``stats()``
- ``config()``
- ``cameraNames()``

### Other endpoints

- ``request(_:_:query:json:)``
- ``requestWithResponse(_:_:query:json:)``
- ``getJSON(_:query:as:)``
- ``url(_:query:)``
- ``requestHeaders()``
