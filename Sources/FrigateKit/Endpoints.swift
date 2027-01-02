import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Android)
    import Android
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

// MARK: Events

extension FrigateClient {
    /// `GET /api/events`: tracked objects, newest first unless `sort` says otherwise.
    public func events(_ query: EventsQuery = EventsQuery()) async throws -> [Event] {
        try await getJSON("/events", query: query.queryItems, as: [Event]?.self) ?? []
    }

    /// One event. Throws a 404 error (``FrigateError/isNotFound``) for an unknown ID.
    public func event(_ id: String) async throws -> Event {
        try await getJSON("/events/\(Escape.segment(id))")
    }

    /// Deletes an event with its snapshot and clip.
    public func deleteEvent(_ id: String) async throws {
        try await action("DELETE", "/events/\(Escape.segment(id))")
    }

    /// Sets the sub label (a name such as a person or a plate owner). An empty name clears it.
    public func setSubLabel(_ id: String, to subLabel: String, score: Double? = nil) async throws {
        var body: [String: JSONValue] = ["subLabel": .string(subLabel)]
        if let score { body["subLabelScore"] = .number(score) }
        try await action("POST", "/events/\(Escape.segment(id))/sub_label", body: .object(body))
    }

    /// Sets the event's description, the field generative AI fills in.
    public func setDescription(_ id: String, to description: String) async throws {
        try await action(
            "POST", "/events/\(Escape.segment(id))/description", body: .object(["description": .string(description)]))
    }

    /// Keeps an event forever (shown as a favorite in the UI).
    @available(*, deprecated, message: "Removed in Frigate 0.19. 0.18 and older still have it. Export a clip to keep it.")
    public func retainEvent(_ id: String) async throws {
        try await action("POST", "/events/\(Escape.segment(id))/retain")
    }

    /// Lets retention delete the event again.
    @available(*, deprecated, message: "Removed in Frigate 0.19. 0.18 and older still have it.")
    public func unretainEvent(_ id: String) async throws {
        try await action("DELETE", "/events/\(Escape.segment(id))/retain")
    }

    /// Creates a manual event, such as a doorbell press, and returns its ID.
    public func createEvent(camera: String, label: String, options: ManualEventOptions = ManualEventOptions())
        async throws
        -> String
    {
        let path = "/events/\(try Escape.segment(camera))/\(try Escape.segment(label))/create"
        let reply = try await action("POST", path, body: options.body)
        guard let id = reply["event_id"]?.stringValue, !id.isEmpty else {
            throw FrigateError.rejected("create event: no event_id in the response")
        }
        return id
    }

    /// Sets the recognized license plate of a tracked object, with an optional score above 0 and up to 1. An empty
    /// plate clears both. Needs an admin. Frigate applies it in the background, so ``event(_:)`` can show the old
    /// plate for a moment. A plate is at most 100 characters. Throws ``FrigateUnsupported`` on servers older than
    /// Frigate 0.16.
    public func setRecognizedLicensePlate(_ id: String, to plate: String, score: Double? = nil) async throws {
        // Frigate counts characters as Python does, one per code point.
        guard plate.unicodeScalars.count <= 100 else {
            throw FrigateError.invalidArgument("license plate is longer than 100 characters")
        }
        var body: [String: JSONValue] = ["recognizedLicensePlate": .string(plate)]
        if let score, !plate.isEmpty {
            guard score.isFinite, score > 0, score <= 1 else {
                throw FrigateError.invalidArgument("license plate score must be above 0 and at most 1")
            }
            body["recognizedLicensePlateScore"] = .number(score)
        }
        let path = "/events/\(try Escape.segment(id))/recognized_license_plate"
        try await orUnsupported("recognized license plates", since: "0.16") {
            try await action("POST", path, body: .object(body))
        }
    }

    /// What happened to tracked objects and manual events, oldest first: first seen, entered a zone, stopped, moved
    /// again, got an attribute, gone. Pass ``TimelineQuery/sourceIDs`` for the story of specific objects. An entry
    /// with a field of the wrong type is left out rather than failing the whole list.
    public func timeline(_ query: TimelineQuery = TimelineQuery()) async throws -> [TimelineEntry] {
        let list = try await getJSON("/timeline", query: query.queryItems, as: [JSONValue]?.self) ?? []
        return list.compactMap { try? $0.decode(TimelineEntry.self) }
    }

    /// Ends a manual event, now or at `time`.
    public func endEvent(_ id: String, at time: Timestamp? = nil) async throws {
        let end: JSONValue = time.map { .number($0.seconds) } ?? .null
        try await action("PUT", "/events/\(Escape.segment(id))/end", body: .object(["end_time": end]))
    }
}

// MARK: Review

extension FrigateClient {
    /// `GET /api/review`: alerts and detections on the review timeline.
    public func reviews(_ query: ReviewsQuery = ReviewsQuery()) async throws -> [ReviewSegment] {
        try await getJSON("/review", query: query.queryItems, as: [ReviewSegment]?.self) ?? []
    }

    /// One review item.
    public func review(_ id: String) async throws -> ReviewSegment {
        try await getJSON("/review/\(Escape.segment(id))")
    }

    /// The review item that contains an event.
    public func review(forEvent eventID: String) async throws -> ReviewSegment {
        try await getJSON("/review/event/\(Escape.segment(eventID))")
    }

    /// Marks review items as reviewed for the current user. Marks are per user. Frigate queues its database writes, so
    /// a mark can take a few seconds to show up in ``reviews(_:)``.
    public func markReviewed(_ ids: [String]) async throws {
        try await setReviewed(ids, true)
    }

    /// Marks review items as not reviewed.
    public func markUnreviewed(_ ids: [String]) async throws {
        try await setReviewed(ids, false)
    }

    /// Alert and detection counts for the last 24 hours and for each day that has review items, newest day first.
    /// The reviewed counts are for the current user.
    ///
    /// When none of ``ReviewSummaryQuery/cameras`` exist or are allowed, Frigate sends an empty answer and this
    /// returns zero counts and no days. An unknown ``ReviewSummaryQuery/timeZone`` is treated as UTC, with no error.
    public func reviewSummary(_ query: ReviewSummaryQuery = ReviewSummaryQuery()) async throws -> ReviewSummary {
        try await getJSON("/review/summary", query: query.queryItems)
    }

    /// Deletes review items for every user, and with them the recording segments that overlap each item, video files
    /// included. Needs an admin. The tracked objects inside stay, with their snapshots, but their clips stop playing
    /// because the recordings are gone. Unknown IDs are ignored and repeated IDs are sent once.
    ///
    /// An item still in progress (``ReviewSegment/endTime`` is nil) is deleted without touching any recordings, and
    /// Frigate writes it back on its next update.
    ///
    /// This can't be undone. To hide items from one user's list, use ``markReviewed(_:)`` instead.
    public func deleteReviews(_ ids: [String]) async throws {
        let ids = try Self.checkIDs("delete reviews", ids)
        try await action("POST", "/reviews/delete", body: .object(["ids": .array(ids.map(JSONValue.string))]))
    }

    private func setReviewed(_ ids: [String], _ reviewed: Bool) async throws {
        if ids.isEmpty || ids.contains(where: \.isEmpty) {
            throw FrigateError.invalidArgument("no review IDs given, or an empty one")
        }
        let body: JSONValue = .object(["ids": .array(ids.map(JSONValue.string)), "reviewed": .bool(reviewed)])
        try await action("POST", "/reviews/viewed", body: body)
    }
}

// MARK: Recordings

extension FrigateClient {
    /// Recorded segments for a camera. `before` defaults to now and `after` to an hour before `before`.
    public func recordings(camera: String, after: Timestamp? = nil, before: Timestamp? = nil) async throws
        -> [Recording]
    {
        let before = before ?? .now
        let after = after ?? before - 3600
        return try await getJSON(
            "/\(Escape.segment(camera))/recordings",
            query: [("after", after.description), ("before", before.description)], as: [Recording]?.self) ?? []
    }

    /// Recordings per day and hour for a camera, days and hours newest first. `timeZone` is an IANA name such as
    /// `America/Chicago`; default UTC.
    ///
    /// Frigate builds the list one UTC offset at a time, so across a DST change it sends the older days first and
    /// splits the day of the change; this sorts them. The hour repeated when clocks go back shows up twice, the later
    /// one first.
    public func recordingsSummary(camera: String, timeZone: String? = nil) async throws -> [RecordingDay] {
        var days = try await getJSON(
            "/\(Escape.segment(camera))/recordings/summary", query: [("timezone", timeZone ?? "utc")],
            as: [RecordingDay]?.self) ?? []
        days = Self.newestFirst(days, by: \.day)
        for i in days.indices {
            // Reversed first so the repeated hour lists the later one first.
            days[i].hours = Self.newestFirst(days[i].hours.reversed(), by: \.hour)
        }
        return days
    }

    /// Sorts by `key` descending, keeping the order of equal keys.
    private static func newestFirst<T>(_ items: [T], by key: (T) -> String) -> [T] {
        items.enumerated().sorted { a, b in
            let (ka, kb) = (key(a.element), key(b.element))
            return ka != kb ? ka > kb : a.offset < b.offset
        }.map(\.element)
    }

    /// Days (`YYYY-MM-DD`) that have recordings on any of `cameras`, sorted. Empty means all cameras.
    public func recordingDays(cameras: [String] = [], timeZone: String? = nil) async throws -> [String] {
        let cams = cameras.isEmpty ? "all" : cameras.joined(separator: ",")
        let days = try await getJSON(
            "/recordings/summary", query: [("cameras", cams), ("timezone", timeZone ?? "utc")],
            as: [String: Bool]?.self)
        return (days ?? [:]).filter(\.value).keys.sorted()
    }

    /// Time ranges between `after` and `before` where none of `cameras` (any camera when empty) recorded. Bounds
    /// default as in ``recordings(camera:after:before:)``.
    ///
    /// Frigate checks the range in steps of `scale` seconds, rounded down to whole seconds with a minimum of one;
    /// `nil`, zero or less uses its default of 30. Gap edges fall on those steps and are cut to whole seconds, so the
    /// first gap can start just before `after` and the last can end just before `before`. A long range at a small
    /// scale is slow on the server, so both bounds must be after the Unix epoch and before the year 10000; anything
    /// else, NaN included, throws ``FrigateError/invalidArgument(_:)`` before sending. Needs Frigate 0.17 or newer.
    public func recordingGaps(
        cameras: [String] = [], after: Timestamp? = nil, before: Timestamp? = nil, scale: TimeInterval? = nil
    ) async throws -> [RecordingGap] {
        let before = before ?? .now
        let after = after ?? before - 3600
        // Frigate walks the range step by step, so a far-off bound would take forever.
        guard Self.inRange(after), Self.inRange(before) else {
            throw FrigateError.invalidArgument(
                "recording gaps need times after the Unix epoch and before the year 10000")
        }
        var query = [
            ("after", try Self.pathTime(after)), ("before", try Self.pathTime(before)),
            ("cameras", cameras.isEmpty ? "all" : cameras.joined(separator: ",")),
        ]
        if let scale, scale.isFinite, scale > 0 {
            query.append(("scale", String(max(1, Int(min(scale.rounded(.down), Double(Int32.max)))))))
        }
        return try await getJSON("/recordings/unavailable", query: query, as: [RecordingGap]?.self) ?? []
    }

    /// URL of an mp4 cut from a camera's recordings. `end` should be after `start`;
    /// ``recordingClip(camera:start:end:)`` checks that, this does not.
    public func recordingClipURL(camera: String, start: Timestamp, end: Timestamp) throws -> URL {
        let (s, e) = try Self.pathTimes(start, end)
        return try url("/\(try Escape.segment(camera))/start/\(s)/end/\(e)/clip.mp4")
    }
}

// MARK: Media

extension FrigateClient {
    /// A time for a URL path. NaN or infinity would make a path Frigate can't parse.
    static func pathTime(_ t: Timestamp) throws -> String {
        guard t.seconds.isFinite else { throw FrigateError.invalidArgument("time is not a finite number") }
        return t.description
    }

    /// A start and end for a `/start/{start}/end/{end}` path. Frigate 0.14 routes those only when both are whole or
    /// both have a decimal point; a whole start with a fractional end matched neither and got a 404. So when they
    /// differ, the whole one gets a ".0".
    static func pathTimes(_ start: Timestamp, _ end: Timestamp) throws -> (String, String) {
        let s = try pathTime(start), e = try pathTime(end)
        switch (s.contains("."), e.contains(".")) {
        case (true, false): return (s, e + ".0")
        case (false, true): return (s + ".0", e)
        default: return (s, e)
        }
    }
}

extension FrigateClient {
    /// An event's snapshot as JPEG bytes. Throws a 404 error when the event has none.
    public func eventSnapshot(_ id: String, options: SnapshotOptions = SnapshotOptions()) async throws -> Data {
        try await request("GET", "/events/\(Escape.segment(id))/snapshot.jpg", query: options.queryItems(crop: true))
    }

    /// URL of an event's snapshot.
    public func snapshotURL(_ id: String, options: SnapshotOptions = SnapshotOptions()) throws -> URL {
        try url("/events/\(try Escape.segment(id))/snapshot.jpg", query: options.queryItems(crop: true))
    }

    /// An event's thumbnail.
    public func eventThumbnail(_ id: String, format: ThumbnailFormat = .webp) async throws -> Data {
        try await request("GET", "/events/\(Escape.segment(id))/thumbnail.\(format.rawValue)")
    }

    /// An event's clip as mp4 bytes. For long clips, ``download(_:to:)`` with ``clipURL(_:)`` writes to a file
    /// instead. ``maxResponseSize`` doesn't apply to clips.
    public func eventClip(_ id: String) async throws -> Data {
        try await send("GET", "/events/\(Escape.segment(id))/clip.mp4", capped: false).0
    }

    /// URL of an event's clip.
    public func clipURL(_ id: String) throws -> URL {
        try url("/events/\(try Escape.segment(id))/clip.mp4")
    }

    /// A review item's clip as mp4 bytes. Needs Frigate 0.18; older servers answer 404. For those, cut the item's time
    /// span with ``recordingClip(camera:start:end:)``.
    public func reviewClip(_ id: String) async throws -> Data {
        try await send("GET", "/review/\(Escape.segment(id))/clip.mp4", capped: false).0
    }

    /// An mp4 cut from a camera's recordings. ``maxResponseSize`` doesn't apply; for long ranges,
    /// ``download(_:to:)`` with ``recordingClipURL(camera:start:end:)`` writes to a file instead. Throws
    /// ``FrigateError/invalidArgument(_:)`` before sending when `end` isn't after `start`. When nothing was recorded in
    /// the range, Frigate 0.17 and later answer 400, 0.15 and 0.16 send an empty 200, and 0.14 answers 500. The stream
    /// is copied without re-encoding, so the clip starts at the keyframe at or before `start` and can run a little
    /// long.
    public func recordingClip(camera: String, start: Timestamp, end: Timestamp) async throws -> Data {
        guard end.seconds > start.seconds else {
            throw FrigateError.invalidArgument("recording clip needs an end after the start")
        }
        let (s, e) = try Self.pathTimes(start, end)
        return try await send("GET", "/\(Escape.segment(camera))/start/\(s)/end/\(e)/clip.mp4", capped: false).0
    }

    /// The camera's latest frame as JPEG bytes. `crop` doesn't apply here.
    public func latestFrame(camera: String, options: SnapshotOptions = SnapshotOptions()) async throws -> Data {
        try await request("GET", "/\(Escape.segment(camera))/latest.jpg", query: options.queryItems(crop: false))
    }

    /// Downloads one of this client's URLs (such as ``clipURL(_:)``) to `destination`, with the client's auth.
    /// Replaces a file already there. The URL must be on this server.
    public func download(_ source: URL, to destination: URL) async throws {
        let source = source.standardized
        guard SameOriginRedirects.Origin(source) == SameOriginRedirects.Origin(baseURL),
            source.absoluteString.hasPrefix(baseURL.absoluteString + "/")
        else { throw FrigateError.invalidArgument("download URL is not on this server's API") }
        try await downloadFile(source, to: destination)
    }

    /// Downloads `source`, which the caller has checked is on this server, to `destination`.
    func downloadFile(_ source: URL, to destination: URL) async throws {
        let file = try await withAuthRetry { token in
            try await self.session.fetchFile(self.makeRequest("GET", source, token: token, body: nil))
        } response: { file, http in
            guard !(200..<300).contains(http.statusCode) else { return (http, Data()) }
            defer { try? FileManager.default.removeItem(at: file) }
            let body = (try? FileHandle(forReadingFrom: file)).map { h in
                defer { try? h.close() }
                return h.readData(ofLength: 64 << 10)
            }
            return (http, body ?? Data())
        }
        // Move next to the destination first, then rename over it, so an old file stays if anything fails.
        let fm = FileManager.default
        let staged = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).part")
        do {
            try fm.moveItem(at: file.0, to: staged)
        } catch {
            try? fm.removeItem(at: file.0)
            throw error
        }
        if rename(staged.path, destination.path) != 0 {
            let code = errno
            try? fm.removeItem(at: staged)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path, "errno": code])
        }
    }
}

// MARK: Filter values

extension FrigateClient {
    /// Labels that have tracked objects, on one camera or on all of them, sorted. On Frigate 0.18 a camera that
    /// doesn't exist or isn't allowed for the user throws a 403 error.
    public func labels(camera: String? = nil) async throws -> [String] {
        var query: [(String, String)] = []
        if let camera, !camera.isEmpty { query.append(("camera", camera)) }
        return try await stringList("/labels", query: query)
    }

    /// Sub labels in use, sorted. Frigate stores several names on one object joined, as `Alice, Bob`;
    /// `splitJoined` lists each name on its own instead.
    public func subLabels(splitJoined: Bool = false) async throws -> [String] {
        try await stringList("/sub_labels", query: splitJoined ? [("split_joined", "1")] : [])
    }

    /// Recognized license plates in use, sorted. `splitJoined` works as in ``subLabels(splitJoined:)``. Throws
    /// ``FrigateUnsupported`` on servers older than Frigate 0.16.
    public func recognizedLicensePlates(splitJoined: Bool = false) async throws -> [String] {
        // Before 0.16 this path lands on the camera stream route, which answers 404 "Camera not found".
        try await orUnsupported("recognized license plates", since: "0.16", alsoMissing: "Camera not found") {
            try await stringList("/recognized_license_plates", query: splitJoined ? [("split_joined", "1")] : [])
        }
    }

    /// A JSON list of strings. Other entries, such as a null, are dropped.
    private func stringList(_ path: String, query: [(String, String)]) async throws -> [String] {
        let list = try await getJSON(path, query: query, as: [JSONValue]?.self)
        return (list ?? []).compactMap(\.stringValue)
    }
}

// MARK: System

extension FrigateClient {
    /// Frigate's version, such as `0.16.1-e664cb2`.
    public func version() async throws -> String {
        let body = try await request("GET", "/version")
        let s = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // Some versions answer with a JSON string.
        return (try? JSONDecoder().decode(String.self, from: Data(s.utf8))) ?? s
    }

    /// `/api/stats`.
    public func stats() async throws -> Stats {
        try await getJSON("/stats")
    }

    /// The running config as raw JSON. Use ``JSONValue/decode(_:)`` for the parts you need.
    public func config() async throws -> JSONValue {
        try await getJSON("/config")
    }

    /// Camera names from the config, sorted.
    public func cameraNames() async throws -> [String] {
        try await config()["cameras"]?.objectValue?.keys.sorted() ?? []
    }
}
