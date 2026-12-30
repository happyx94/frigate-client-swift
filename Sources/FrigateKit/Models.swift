import Foundation

/// How serious a review item is: ``alert`` or ``detection``.
///
/// Values this version doesn't know are kept as they came, so `rawValue` always holds what Frigate sent.
/// A missing value decodes as an empty string. Check ``isKnown`` before relying on it.
public struct Severity: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral,
    CustomStringConvertible
{
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public init(stringLiteral value: String) { rawValue = value }

    public static let alert = Severity(rawValue: "alert")
    public static let detection = Severity(rawValue: "detection")

    /// The values this version knows about.
    public static let known: Set<Severity> = [.alert, .detection]

    /// True for ``alert`` and ``detection``.
    public var isKnown: Bool { Self.known.contains(self) }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        rawValue = c.decodeNil() ? "" : try c.decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// A sub-object Frigate saw on a tracked object, such as a face or a license plate.
public struct Attribute: Sendable, Equatable, Decodable {
    /// What it is, such as `face`.
    public var label: String
    /// `[x, y, width, height]`, relative to the frame.
    public var box: [Double]
    /// Detection score, 0 to 1.
    public var score: Double
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        label = try c.value("label", or: "")
        box = try c.value("box", or: [])
        score = try c.value("score", or: 0)
        extra = try c.extras(["label", "box", "score"])
    }
}

/// A tracked object: a person, car or other label seen on a camera, or a manual event.
public struct Event: Sendable, Equatable, Identifiable, Decodable {
    /// Frigate's ID, such as `1734567890.123456-abc123`.
    public var id: String
    public var camera: String
    /// What was detected, such as `person`.
    public var label: String
    /// A name set by face recognition, a plate match or ``FrigateClient/setSubLabel(_:to:score:)``.
    public var subLabel: String?
    public var startTime: Timestamp
    /// When the object left. Nil (or zero) while it's still tracked.
    public var endTime: Timestamp?
    public var falsePositive: Bool
    /// Zones the object entered.
    public var zones: [String]
    public var hasClip: Bool
    public var hasSnapshot: Bool
    /// True when the event is kept forever (shown as a favorite in the UI).
    public var retainIndefinitely: Bool
    /// Frigate+ ID, when the snapshot was submitted.
    public var plusID: String?
    public var modelHash: String?
    public var modelType: String?
    public var detectorType: String?
    public var data: EventData
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    static let known: Set<String> = [
        "id", "camera", "label", "sub_label", "start_time", "end_time", "false_positive", "zones", "has_clip",
        "has_snapshot", "retain_indefinitely", "plus_id", "model_hash", "model_type", "detector_type", "data",
    ]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: AnyKey("id"))
        camera = try c.value("camera", or: "")
        label = try c.value("label", or: "")
        subLabel = try c.subLabel("sub_label")
        startTime = try c.value("start_time", or: Timestamp(0))
        endTime = try c.optional("end_time")
        falsePositive = try c.value("false_positive", or: false)
        zones = try c.value("zones", or: [])
        hasClip = try c.value("has_clip", or: false)
        hasSnapshot = try c.value("has_snapshot", or: false)
        retainIndefinitely = try c.value("retain_indefinitely", or: false)
        plusID = try c.optional("plus_id")
        modelHash = try c.optional("model_hash")
        modelType = try c.optional("model_type")
        detectorType = try c.optional("detector_type")
        data = try c.value("data", or: EventData())
        extra = try c.extras(Self.known)
    }

    /// True while the object is still tracked.
    public var inProgress: Bool { endTime.map(\.isZero) ?? true }

    /// How long the object was tracked, once it has ended.
    public var duration: TimeInterval? {
        guard let end = endTime, !end.isZero else { return nil }
        return max(0, end.seconds - startTime.seconds)
    }
}

/// Detail Frigate keeps on an event. Most fields depend on the Frigate version and which features are on.
public struct EventData: Sendable, Equatable, Decodable {
    /// `object`, `audio` or `manual`.
    public var type: String = ""
    /// Bounding box `[x, y, width, height]`, relative to the frame.
    public var box: [Double] = []
    public var region: [Double] = []
    public var score: Double = 0
    public var topScore: Double = 0
    public var attributes: [Attribute] = []
    public var subLabelScore: Double?
    public var recognizedLicensePlate: String?
    public var recognizedLicensePlateScore: Double?
    /// Text from generative AI, or set with ``FrigateClient/setDescription(_:to:)``.
    public var description: String?
    public var averageEstimatedSpeed: Double?
    public var velocityAngle: Double?
    /// The highest severity this event reached, the same type as ``ReviewSegment/severity``.
    public var maxSeverity: Severity?
    /// Path points as Frigate sends them.
    public var pathData: JSONValue?
    /// Fields not listed above.
    public var extra: [String: JSONValue] = [:]

    public init() {}

    static let known: Set<String> = [
        "type", "box", "region", "score", "top_score", "attributes", "sub_label_score", "recognized_license_plate",
        "recognized_license_plate_score", "description", "average_estimated_speed", "velocity_angle",
        "max_severity", "path_data",
    ]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        type = try c.value("type", or: "")
        box = try c.value("box", or: [])
        region = try c.value("region", or: [])
        score = try c.value("score", or: 0)
        topScore = try c.value("top_score", or: 0)
        attributes = try c.value("attributes", or: [])
        subLabelScore = try c.optional("sub_label_score")
        recognizedLicensePlate = try c.optional("recognized_license_plate")
        recognizedLicensePlateScore = try c.optional("recognized_license_plate_score")
        description = try c.optional("description")
        averageEstimatedSpeed = try c.optional("average_estimated_speed")
        velocityAngle = try c.optional("velocity_angle")
        maxSeverity = try c.optional("max_severity")
        if maxSeverity?.rawValue.isEmpty == true { maxSeverity = nil }
        pathData = try c.optional("path_data")
        if pathData == .null { pathData = nil }
        extra = try c.extras(Self.known)
    }
}

/// An item on the review timeline: one alert or detection, which may span several events.
public struct ReviewSegment: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    public var camera: String
    public var startTime: Timestamp
    /// Nil (or zero) while it's still going.
    public var endTime: Timestamp?
    public var severity: Severity
    /// Path of the thumbnail on the Frigate host.
    public var thumbPath: String
    public var data: ReviewData
    /// True when the current user marked it reviewed.
    public var hasBeenReviewed: Bool
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: AnyKey("id"))
        camera = try c.value("camera", or: "")
        startTime = try c.value("start_time", or: Timestamp(0))
        endTime = try c.optional("end_time")
        severity = try c.value("severity", or: Severity(rawValue: ""))
        thumbPath = try c.value("thumb_path", or: "")
        data = try c.value("data", or: ReviewData())
        hasBeenReviewed = try c.value("has_been_reviewed", or: false)
        extra = try c.extras([
            "id", "camera", "start_time", "end_time", "severity", "thumb_path", "data", "has_been_reviewed",
        ])
    }
}

/// What a review item contains.
public struct ReviewData: Sendable, Equatable, Decodable {
    /// Event IDs in this item.
    public var detections: [String] = []
    public var objects: [String] = []
    public var verifiedObjects: [String] = []
    public var subLabels: [String] = []
    public var zones: [String] = []
    public var audio: [String] = []
    public var thumbTime: Timestamp = Timestamp(0)
    /// Generative AI review metadata, when that feature is on.
    public var metadata: JSONValue?
    /// Fields not listed above.
    public var extra: [String: JSONValue] = [:]

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        detections = try c.value("detections", or: [])
        objects = try c.value("objects", or: [])
        verifiedObjects = try c.value("verified_objects", or: [])
        subLabels = try c.value("sub_labels", or: [])
        zones = try c.value("zones", or: [])
        audio = try c.value("audio", or: [])
        thumbTime = try c.value("thumb_time", or: Timestamp(0))
        metadata = try c.optional("metadata")
        if metadata == .null { metadata = nil }
        extra = try c.extras([
            "detections", "objects", "verified_objects", "sub_labels", "zones", "audio", "thumb_time", "metadata",
        ])
    }
}

/// Alert and detection counts from ``FrigateClient/reviewSummary(_:)``. The reviewed counts are for the current user.
public struct ReviewCounts: Sendable, Equatable, Decodable {
    public var reviewedAlerts: Int
    public var reviewedDetections: Int
    public var totalAlerts: Int
    public var totalDetections: Int
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    /// Alerts the current user hasn't reviewed yet.
    public var unreviewedAlerts: Int { max(0, totalAlerts - reviewedAlerts) }

    /// Detections the current user hasn't reviewed yet.
    public var unreviewedDetections: Int { max(0, totalDetections - reviewedDetections) }

    static let keys: Set<String> = ["reviewed_alert", "reviewed_detection", "total_alert", "total_detection"]

    /// Frigate sends null sums when nothing matched, so null, missing or odd values count as zero.
    init(_ o: [String: JSONValue], ignoring other: Set<String> = []) {
        func count(_ key: String) -> Int {
            switch o[key] {
            case .number(let n)? where n.isFinite && abs(n) < 1e15: return Int(n)
            case .string(let s)?: return Int(s.trimmingCharacters(in: .whitespaces)) ?? 0
            default: return 0
            }
        }
        reviewedAlerts = count("reviewed_alert")
        reviewedDetections = count("reviewed_detection")
        totalAlerts = count("total_alert")
        totalDetections = count("total_detection")
        extra = o.filter { !Self.keys.contains($0.key) && !other.contains($0.key) }
    }

    public init(from decoder: any Decoder) throws {
        self.init(try JSONValue(from: decoder).objectValue ?? [:])
    }
}

/// One day from ``FrigateClient/reviewSummary(_:)``.
public struct ReviewSummaryDay: Sendable, Equatable, Identifiable {
    /// `YYYY-MM-DD` in the requested time zone.
    public var day: String
    public var counts: ReviewCounts

    /// Same as ``day``.
    public var id: String { day }
}

/// What ``FrigateClient/reviewSummary(_:)`` returns.
public struct ReviewSummary: Sendable, Equatable, Decodable {
    /// The last 24 hours, counted from now.
    public var last24Hours: ReviewCounts
    /// Each day that has review items, newest first.
    public var days: [ReviewSummaryDay]

    public init(from decoder: any Decoder) throws {
        let o = try JSONValue(from: decoder).objectValue ?? [:]
        last24Hours = ReviewCounts(o["last24Hours"]?.objectValue ?? [:])
        days = o.compactMap { key, value in
            guard Self.isDay(key) else { return nil }
            return ReviewSummaryDay(day: key, counts: ReviewCounts(value.objectValue ?? [:], ignoring: ["day"]))
        }.sorted { $0.day > $1.day }
    }

    static func isDay(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard u.count == 10, u[4] == UInt8(ascii: "-"), u[7] == UInt8(ascii: "-") else { return false }
        return u.enumerated().allSatisfy { i, b in i == 4 || i == 7 || (48...57).contains(b) }
    }
}

/// What a ``TimelineEntry`` records.
///
/// Values this version doesn't know are kept as they came, like ``Severity``.
public struct TimelineClass: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral,
    CustomStringConvertible
{
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public init(stringLiteral value: String) { rawValue = value }

    /// The object was first seen.
    public static let visible = TimelineClass(rawValue: "visible")
    /// The object entered one or more zones; `data["zones"]` lists them.
    public static let enteredZone = TimelineClass(rawValue: "entered_zone")
    /// The object started moving again.
    public static let active = TimelineClass(rawValue: "active")
    /// The object stopped moving.
    public static let stationary = TimelineClass(rawValue: "stationary")
    /// An attribute such as a face or a plate was seen; `data["attribute"]` names it.
    public static let attribute = TimelineClass(rawValue: "attribute")
    /// The object left.
    public static let gone = TimelineClass(rawValue: "gone")
    /// An audio event.
    public static let heard = TimelineClass(rawValue: "heard")
    /// A manual event made through the API.
    public static let external = TimelineClass(rawValue: "external")

    /// The values this version knows about.
    public static let known: Set<TimelineClass> = [
        .visible, .enteredZone, .active, .stationary, .attribute, .gone, .heard, .external,
    ]

    /// True for the values listed above.
    public var isKnown: Bool { Self.known.contains(self) }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        rawValue = c.decodeNil() ? "" : try c.decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// One entry from ``FrigateClient/timeline(_:)``: something that happened to a tracked object or manual event.
public struct TimelineEntry: Sendable, Equatable, Decodable {
    public var timestamp: Timestamp
    public var camera: String
    /// `tracked_object`, `audio` or `api` (manual events).
    public var source: String
    /// The tracked object or event ID.
    public var sourceID: String
    public var classType: TimelineClass
    /// What Frigate stored with the entry, depending on ``classType``: `label`, `sub_label`, `box` and `region`
    /// (relative to the frame), `score`, `zones`, `attribute`.
    public var data: [String: JSONValue]
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    /// `data["label"]`, such as `person`.
    public var label: String? { data["label"]?.stringValue }

    /// `data["zones"]`, set on ``TimelineClass/enteredZone`` entries.
    public var zones: [String] { data["zones"]?.arrayValue?.compactMap(\.stringValue) ?? [] }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        timestamp = try c.value("timestamp", or: Timestamp(0))
        camera = try c.value("camera", or: "")
        source = try c.value("source", or: "")
        sourceID = try c.value("source_id", or: "")
        classType = try c.value("class_type", or: TimelineClass(rawValue: ""))
        data = (try c.optional("data") as JSONValue?)?.objectValue ?? [:]
        extra = try c.extras(["timestamp", "camera", "source", "source_id", "class_type", "data"])
    }
}

/// One recorded segment, usually about ten seconds long.
public struct Recording: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    public var startTime: Timestamp
    public var endTime: Timestamp
    /// Seconds.
    public var duration: Double
    /// Megabytes on disk.
    public var segmentSize: Double
    /// Motion score for the segment.
    public var motion: Double
    /// Count of tracked objects.
    public var objects: Double
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: AnyKey("id"))
        startTime = try c.value("start_time", or: Timestamp(0))
        endTime = try c.value("end_time", or: Timestamp(0))
        duration = try c.value("duration", or: 0)
        segmentSize = try c.value("segment_size", or: 0)
        motion = try c.value("motion", or: 0)
        objects = try c.value("objects", or: 0)
        extra = try c.extras(["id", "start_time", "end_time", "duration", "segment_size", "motion", "objects"])
        // A null heatmap means none.
        if extra["motion_heatmap"] == .null { extra["motion_heatmap"] = nil }
    }
}

/// A time range with no recordings, from ``FrigateClient/recordingGaps(cameras:after:before:scale:)``.
public struct RecordingGap: Sendable, Equatable, Decodable {
    /// Start of the gap, whole seconds.
    public var startTime: Timestamp
    /// End of the gap, whole seconds.
    public var endTime: Timestamp

    public init(startTime: Timestamp, endTime: Timestamp) {
        self.startTime = startTime
        self.endTime = endTime
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        startTime = try c.value("start_time", or: Timestamp(0))
        endTime = try c.value("end_time", or: Timestamp(0))
    }
}

/// One day of recordings for a camera.
public struct RecordingDay: Sendable, Equatable, Decodable {
    /// `YYYY-MM-DD` in the requested time zone.
    public var day: String
    public var events: Int
    public var hours: [RecordingHour]
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        day = try c.value("day", or: "")
        events = try c.value("events", or: 0)
        hours = try c.value("hours", or: [])
        extra = try c.extras(["day", "events", "hours"])
    }
}

/// One hour of recordings.
public struct RecordingHour: Sendable, Equatable, Decodable {
    /// The hour, `00` to `23`.
    public var hour: String
    public var events: Int
    public var motion: Double
    public var objects: Double
    /// Seconds recorded.
    public var duration: Double
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        hour = try c.value("hour", or: "")
        events = try c.value("events", or: 0)
        motion = try c.value("motion", or: 0)
        objects = try c.value("objects", or: 0)
        duration = try c.value("duration", or: 0)
        extra = try c.extras(["hour", "events", "motion", "objects", "duration"])
    }
}

/// `/api/stats`: what Frigate is doing right now.
public struct Stats: Sendable, Equatable, Decodable {
    public var service: ServiceStats
    public var cameras: [String: CameraStats]
    public var detectors: [String: DetectorStats]
    public var cameraFPS: Double
    public var processFPS: Double
    public var skippedFPS: Double
    public var detectionFPS: Double
    /// Fields not listed above, such as `cpu_usages` and `gpu_usages`.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        service = try c.value("service", or: ServiceStats())
        cameras = try c.value("cameras", or: [:])
        detectors = try c.value("detectors", or: [:])
        cameraFPS = try c.value("camera_fps", or: 0)
        processFPS = try c.value("process_fps", or: 0)
        skippedFPS = try c.value("skipped_fps", or: 0)
        detectionFPS = try c.value("detection_fps", or: 0)
        extra = try c.extras([
            "service", "cameras", "detectors", "camera_fps", "process_fps", "skipped_fps", "detection_fps",
        ])
    }
}

public struct ServiceStats: Sendable, Equatable, Decodable {
    /// Seconds since Frigate started.
    public var uptime: Double = 0
    public var version: String = ""
    public var latestVersion: String = ""
    public var lastUpdated: Timestamp = Timestamp(0)
    /// Keyed by mount path.
    public var storage: [String: StorageStats] = [:]
    /// Fields not listed above.
    public var extra: [String: JSONValue] = [:]

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        uptime = try c.value("uptime", or: 0)
        version = try c.value("version", or: "")
        latestVersion = try c.value("latest_version", or: "")
        lastUpdated = try c.value("last_updated", or: Timestamp(0))
        storage = try c.value("storage", or: [:])
        extra = try c.extras(["uptime", "version", "latest_version", "last_updated", "storage"])
    }
}

public struct StorageStats: Sendable, Equatable, Decodable {
    /// Megabytes.
    public var total: Double
    public var used: Double
    public var free: Double
    public var mountType: String
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        total = try c.value("total", or: 0)
        used = try c.value("used", or: 0)
        free = try c.value("free", or: 0)
        mountType = try c.value("mount_type", or: "")
        extra = try c.extras(["total", "used", "free", "mount_type"])
    }
}

public struct CameraStats: Sendable, Equatable, Decodable {
    public var cameraFPS: Double
    public var processFPS: Double
    public var skippedFPS: Double
    public var detectionFPS: Double
    public var detectionEnabled: Bool
    public var pid: Int?
    public var capturePID: Int?
    public var ffmpegPID: Int?
    public var audioRMS: Double
    /// Audio level in dBFS.
    public var audioDBFS: Double
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        cameraFPS = try c.value("camera_fps", or: 0)
        processFPS = try c.value("process_fps", or: 0)
        skippedFPS = try c.value("skipped_fps", or: 0)
        detectionFPS = try c.value("detection_fps", or: 0)
        detectionEnabled = try c.value("detection_enabled", or: false)
        pid = try c.optional("pid")
        capturePID = try c.optional("capture_pid")
        ffmpegPID = try c.optional("ffmpeg_pid")
        audioRMS = try c.value("audio_rms", or: 0)
        audioDBFS = try c.value("audio_dBFS", or: 0)
        extra = try c.extras([
            "camera_fps", "process_fps", "skipped_fps", "detection_fps", "detection_enabled", "pid", "capture_pid",
            "ffmpeg_pid", "audio_rms", "audio_dBFS",
        ])
    }
}

public struct DetectorStats: Sendable, Equatable, Decodable {
    /// Milliseconds per inference.
    public var inferenceSpeed: Double
    public var detectionStart: Timestamp
    public var pid: Int?
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        inferenceSpeed = try c.value("inference_speed", or: 0)
        detectionStart = try c.value("detection_start", or: Timestamp(0))
        pid = try c.optional("pid")
        extra = try c.extras(["inference_speed", "detection_start", "pid"])
    }
}
