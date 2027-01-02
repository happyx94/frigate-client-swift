import Foundation

/// Filters for ``FrigateClient/events(_:)``. Leave a field nil (or empty) to not filter on it.
///
/// ```swift
/// var q = EventsQuery()
/// q.cameras = ["front_door"]
/// q.labels = ["person"]
/// q.after = .now - 3600
/// q.limit = 20
/// ```
public struct EventsQuery: Sendable, Equatable {
    public var cameras: [String] = []
    public var labels: [String] = []
    public var subLabels: [String] = []
    public var zones: [String] = []
    /// Events that started after this time.
    public var after: Timestamp?
    /// Events that started before this time.
    public var before: Timestamp?
    /// At most this many. Frigate's default is 100.
    public var limit: Int?
    public var offset: Int?
    public var hasClip: Bool?
    public var hasSnapshot: Bool?
    public var inProgress: Bool?
    /// Only events kept forever.
    @available(*, deprecated, message: "Removed in Frigate 0.19. Older servers still take it.")
    public var favorites: Bool? {
        get { favoritesFilter }
        set { favoritesFilter = newValue }
    }
    var favoritesFilter: Bool?
    public var minScore: Double?
    public var maxScore: Double?
    /// `date_asc`, `date_desc`, `score_asc`, `score_desc`, `speed_asc` or `speed_desc`.
    public var sort: String?

    public init(
        cameras: [String] = [], labels: [String] = [], after: Timestamp? = nil, before: Timestamp? = nil,
        limit: Int? = nil
    ) {
        self.cameras = cameras
        self.labels = labels
        self.after = after
        self.before = before
        self.limit = limit
    }

    var queryItems: [(String, String)] {
        var q: [(String, String)] = []
        q.list("cameras", cameras)
        q.list("labels", labels)
        q.list("sub_labels", subLabels)
        q.list("zones", zones)
        q.add("after", after?.description)
        q.add("before", before?.description)
        q.add("limit", limit.map(String.init))
        q.add("offset", offset.map(String.init))
        q.flag("has_clip", hasClip)
        q.flag("has_snapshot", hasSnapshot)
        q.flag("in_progress", inProgress)
        q.flag("favorites", favoritesFilter)
        q.add("min_score", minScore.map(Timestamp.plain))
        q.add("max_score", maxScore.map(Timestamp.plain))
        // Older versions inline base64 thumbnails unless told not to; 0.18 ignores it.
        q.append(("include_thumbnails", "0"))
        q.add("sort", sort)
        return q
    }
}

/// Filters for ``FrigateClient/reviews(_:)``.
public struct ReviewsQuery: Sendable, Equatable {
    public var cameras: [String] = []
    public var labels: [String] = []
    public var zones: [String] = []
    /// Only alerts or only detections. Nil or an empty value means no filter. Any other value is sent as is, so a
    /// typo isn't caught here.
    public var severity: Severity?
    /// Only reviewed (true) or unreviewed (false) items.
    public var reviewed: Bool?
    public var after: Timestamp?
    /// When only `before` is set, `after` is sent as 24 hours earlier, because Frigate ignores a lone `before`.
    public var before: Timestamp?
    public var limit: Int?

    public init(
        cameras: [String] = [], severity: Severity? = nil, after: Timestamp? = nil, before: Timestamp? = nil,
        limit: Int? = nil
    ) {
        self.cameras = cameras
        self.severity = severity
        self.after = after
        self.before = before
        self.limit = limit
    }

    var queryItems: [(String, String)] {
        var q: [(String, String)] = []
        q.list("cameras", cameras)
        q.list("labels", labels)
        q.list("zones", zones)
        if let s = severity, !s.rawValue.trimmingCharacters(in: .whitespaces).isEmpty { q.append(("severity", s.rawValue)) }
        q.flag("reviewed", reviewed)
        let after = self.after ?? before.map { $0 - 86400 }
        q.add("after", after?.description)
        q.add("before", before?.description)
        q.add("limit", limit.map(String.init))
        return q
    }
}

/// Filters for ``FrigateClient/reviewSummary(_:)``. Empty lists mean no filter.
public struct ReviewSummaryQuery: Sendable, Equatable {
    public var cameras: [String] = []
    /// Audio labels count only in ``ReviewSummary/last24Hours``.
    public var labels: [String] = []
    /// Frigate applies zones to ``ReviewSummary/last24Hours`` only, not to the days.
    public var zones: [String] = []
    /// IANA name such as `America/Chicago` for where days begin. Nil means UTC, and Frigate treats a name it doesn't
    /// know as UTC too, without an error.
    public var timeZone: String?

    public init(cameras: [String] = [], labels: [String] = [], zones: [String] = [], timeZone: String? = nil) {
        self.cameras = cameras
        self.labels = labels
        self.zones = zones
        self.timeZone = timeZone
    }

    var queryItems: [(String, String)] {
        var q: [(String, String)] = []
        q.list("cameras", cameras)
        q.list("labels", labels)
        q.list("zones", zones)
        let tz = timeZone?.trimmingCharacters(in: .whitespaces) ?? ""
        q.append(("timezone", tz.isEmpty ? "utc" : tz))
        return q
    }
}

/// Filters for ``FrigateClient/timeline(_:)``.
public struct TimelineQuery: Sendable, Equatable {
    /// One camera. Nil or empty means all cameras. An unknown camera gives an empty list.
    public var camera: String?
    /// Tracked object or manual event IDs.
    public var sourceIDs: [String] = []
    /// At most this many. Frigate's default is 100. Frigate sorts oldest first before applying it, so without
    /// `sourceIDs` you get the oldest entries it has.
    public var limit: Int?

    public init(camera: String? = nil, sourceIDs: [String] = [], limit: Int? = nil) {
        self.camera = camera
        self.sourceIDs = sourceIDs
        self.limit = limit
    }

    var queryItems: [(String, String)] {
        var q: [(String, String)] = []
        if let camera, !camera.isEmpty { q.append(("camera", camera)) }
        q.list("source_id", sourceIDs.filter { !$0.isEmpty })
        if let limit, limit > 0 { q.append(("limit", String(limit))) }
        return q
    }
}

/// Options for snapshot and latest-frame images. Nil leaves Frigate's default.
public struct SnapshotOptions: Sendable, Equatable {
    /// Draw the bounding box.
    public var boundingBox: Bool?
    /// Draw the timestamp.
    public var timestamp: Bool?
    /// Crop to the object. Event snapshots only.
    public var crop: Bool?
    /// Scale to this height in pixels.
    public var height: Int?
    /// JPEG quality, 0 to 100.
    public var quality: Int?

    public init(
        boundingBox: Bool? = nil, timestamp: Bool? = nil, crop: Bool? = nil, height: Int? = nil, quality: Int? = nil
    ) {
        self.boundingBox = boundingBox
        self.timestamp = timestamp
        self.crop = crop
        self.height = height
        self.quality = quality
    }

    func queryItems(crop withCrop: Bool) -> [(String, String)] {
        var q: [(String, String)] = []
        q.flag("bbox", boundingBox)
        q.flag("timestamp", timestamp)
        if withCrop { q.flag("crop", crop) }
        q.add("height", height.map(String.init))
        q.add("quality", quality.map(String.init))
        return q
    }
}

/// Thumbnail image format.
public enum ThumbnailFormat: String, Sendable, CaseIterable {
    case webp, jpg, png
}

/// Options for ``FrigateClient/createEvent(camera:label:options:)``.
public struct ManualEventOptions: Sendable, Equatable {
    public var subLabel: String?
    /// Score shown in the UI, 0 to 1.
    public var score: Double?
    /// How long the event lasts. Frigate's default is 30 seconds. Rounded up to whole seconds.
    public var duration: TimeInterval?
    /// Keep the event open until ``FrigateClient/endEvent(_:at:)``. Overrides `duration`.
    public var open = false
    /// Seconds of recording to keep from before the event. Whole seconds; zero keeps Frigate's default.
    public var preCapture: TimeInterval?
    /// Don't keep a recording for the event.
    public var skipRecording = false

    public init(
        subLabel: String? = nil, score: Double? = nil, duration: TimeInterval? = nil, open: Bool = false,
        preCapture: TimeInterval? = nil, skipRecording: Bool = false
    ) {
        self.subLabel = subLabel
        self.score = score
        self.duration = duration
        self.open = open
        self.preCapture = preCapture
        self.skipRecording = skipRecording
    }

    var body: JSONValue {
        var b: [String: JSONValue] = ["include_recording": .bool(!skipRecording)]
        if let s = subLabel { b["sub_label"] = .string(s) }
        if let s = score { b["score"] = .number(s) }
        if open {
            b["duration"] = .null
        } else if let d = duration, d > 0, d.isFinite {
            b["duration"] = .number(d.rounded(.up))
        }
        if let p = preCapture, p.isFinite, p >= 1 {
            b["pre_capture"] = .number(p.rounded(.down))
        }
        return .object(b)
    }
}

extension Array where Element == (String, String) {
    mutating func list(_ name: String, _ values: [String]) {
        if !values.isEmpty { append((name, values.joined(separator: ","))) }
    }

    mutating func add(_ name: String, _ value: String?) {
        if let value { append((name, value)) }
    }

    mutating func flag(_ name: String, _ value: Bool?) {
        if let value { append((name, value ? "1" : "0")) }
    }
}
