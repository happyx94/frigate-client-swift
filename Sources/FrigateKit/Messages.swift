import Foundation

// Decoders for the JSON Frigate publishes on MQTT and on its /ws websocket. They work with any MQTT or websocket
// client: pass the topic and payload you received.

/// Decodes what Frigate publishes on MQTT and on its `/ws` websocket.
///
/// ```swift
/// // From any MQTT client:
/// let message = try FrigateMessages.decodeMQTT(topic: topic, payload: payload)
/// if case .review(let r) = message, r.becameAlert {
///     print("alert on \(r.after.camera)")
/// }
///
/// // From URLSessionWebSocketTask on ws://frigate.local:5000/ws:
/// if case .string(let text) = try await task.receive() {
///     let frame = try FrigateMessages.decodeWS(text)
///     print(frame.topic, frame.message)
/// }
/// ```
public enum FrigateMessages {
    /// Frigate's default `mqtt.topic_prefix`.
    public static let defaultTopicPrefix = "frigate"

    /// `frigate/events`: a tracked object changed.
    public static let topicEvents = "events"
    /// `frigate/reviews`: a review item started, changed or ended.
    public static let topicReviews = "reviews"
    /// `frigate/tracked_object_update`: GenAI description, face, plate or classification result.
    public static let topicTrackedObjectUpdate = "tracked_object_update"
    /// `frigate/triggers`: a semantic search trigger fired.
    public static let topicTriggers = "triggers"
    /// `frigate/available`: `online`, `stopped` or `offline`.
    public static let topicAvailable = "available"

    /// Topics with a decoder, without the prefix. The websocket uses the same names.
    public static let topics: [String] = [
        topicEvents, topicReviews, topicTrackedObjectUpdate, topicTriggers, topicAvailable,
    ]

    /// Decodes a message from Frigate's MQTT broker. `prefix` is the configured `mqtt.topic_prefix`; a trailing slash
    /// is fine. Throws ``FrigateMessageError/unhandledTopic(topic:payload:)`` for topics with no decoder here, such as
    /// per-camera counts and ON/OFF states.
    public static func decodeMQTT(prefix: String = defaultTopicPrefix, topic: String, payload: Data) throws
        -> FrigateMessage
    {
        var p = prefix
        while p.hasSuffix("/") { p.removeLast() }
        p += "/"
        guard topic.hasPrefix(p) else { throw FrigateMessageError.unhandledTopic(topic: topic, payload: payload) }
        let name = String(topic.dropFirst(p.count))
        guard topics.contains(name) else {
            throw FrigateMessageError.unhandledTopic(topic: topic, payload: payload)
        }
        return try decode(name, payload)
    }

    /// Decodes one frame from Frigate's websocket at `/ws`. Frames look like `{"topic": "...", "payload": ...}`, and
    /// the payload is usually JSON inside a string; both that and a plain JSON payload work.
    ///
    /// Throws ``FrigateMessageError/unhandledTopic(topic:payload:)`` for topics with no decoder, with the frame's topic
    /// and its payload: the inner text when Frigate sent a JSON string, otherwise the payload as JSON. A known topic
    /// with no payload or a null one throws it too, with an empty payload.
    public static func decodeWS(_ frame: Data) throws -> FrigateWebSocketFrame {
        guard let env = try? JSONSerialization.jsonObject(with: frame, options: [.fragmentsAllowed]) as? [String: Any],
            let topic = env["topic"] as? String
        else { throw FrigateMessageError.badFrame("not a {\"topic\": ..., \"payload\": ...} object") }
        guard let raw = env["payload"], !(raw is NSNull) else {
            throw FrigateMessageError.unhandledTopic(topic: topic, payload: Data())
        }
        let payload: Data
        if let s = raw as? String {
            payload = Data(s.utf8)
        } else {
            do {
                payload = try JSONSerialization.data(
                    withJSONObject: raw, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            } catch {
                throw FrigateMessageError.badFrame("payload is not JSON: \(error)")
            }
        }
        guard topics.contains(topic) else { throw FrigateMessageError.unhandledTopic(topic: topic, payload: payload) }
        return FrigateWebSocketFrame(topic: topic, message: try decode(topic, payload))
    }

    /// Decodes one text frame from Frigate's websocket at `/ws`. Same as the `Data` version.
    public static func decodeWS(_ frame: String) throws -> FrigateWebSocketFrame {
        try decodeWS(Data(frame.utf8))
    }

    static func decode(_ name: String, _ payload: Data) throws -> FrigateMessage {
        func json<T: Decodable>(_ type: T.Type) throws -> T {
            do {
                return try JSONDecoder().decode(T.self, from: payload)
            } catch {
                throw FrigateMessageError.decode(topic: name, message: String(describing: error))
            }
        }
        switch name {
        case topicEvents: return .event(try json(EventMessage.self))
        case topicReviews: return .review(try json(ReviewMessage.self))
        case topicTrackedObjectUpdate: return .trackedObjectUpdate(try json(TrackedObjectUpdate.self))
        case topicTriggers: return .trigger(try json(TriggerMessage.self))
        case topicAvailable:
            guard let s = String(data: payload, encoding: .utf8) else {
                throw FrigateMessageError.decode(topic: name, message: "payload is not UTF-8")
            }
            return .available(FrigateAvailability(rawValue: s.trimmingCharacters(in: .whitespacesAndNewlines)))
        default:
            throw FrigateMessageError.unhandledTopic(topic: name, payload: payload)
        }
    }
}

/// A decoded Frigate message.
public enum FrigateMessage: Sendable, Equatable {
    /// `events`
    case event(EventMessage)
    /// `reviews`
    case review(ReviewMessage)
    /// `tracked_object_update`
    case trackedObjectUpdate(TrackedObjectUpdate)
    /// `triggers`
    case trigger(TriggerMessage)
    /// `available`
    case available(FrigateAvailability)
}

/// A websocket frame decoded by `FrigateMessages.decodeWS`.
public struct FrigateWebSocketFrame: Sendable, Equatable {
    /// The frame's topic, such as `reviews`.
    public var topic: String
    /// The decoded payload.
    public var message: FrigateMessage

    public init(topic: String, message: FrigateMessage) {
        self.topic = topic
        self.message = message
    }
}

/// Why a message could not be decoded.
public enum FrigateMessageError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    /// No decoder for this topic, or an MQTT topic outside the prefix. `topic` is as it came; `payload` is the MQTT
    /// payload, or for the websocket the inner text when Frigate sent a JSON string, otherwise the payload as JSON.
    case unhandledTopic(topic: String, payload: Data)
    /// The payload wasn't the JSON this topic carries. `topic` is without the MQTT prefix.
    case decode(topic: String, message: String)
    /// The websocket frame wasn't `{"topic": ..., "payload": ...}`.
    case badFrame(String)

    /// True for ``unhandledTopic(topic:payload:)``.
    public var isUnhandledTopic: Bool {
        if case .unhandledTopic = self { return true }
        return false
    }

    public var description: String {
        switch self {
        case .unhandledTopic(let topic, _): return "frigate: no decoder for topic \(topic.debugDescription)"
        case .decode(let topic, let m): return "frigate: decode \(topic): \(m)"
        case .badFrame(let m): return "frigate: bad websocket frame: \(m)"
        }
    }

    public var errorDescription: String? { description }
}

/// The `type` of an events or reviews message: ``new``, ``update`` or ``end``. Values this version doesn't know are
/// kept as they came.
public struct FrigateMessageType: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral,
    CustomStringConvertible
{
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    /// The first message for this object or review item.
    public static let new = FrigateMessageType(rawValue: "new")
    /// Something changed.
    public static let update = FrigateMessageType(rawValue: "update")
    /// The last message: the object is gone or the activity ended.
    public static let end = FrigateMessageType(rawValue: "end")

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// The `type` of a ``TrackedObjectUpdate``. Values this version doesn't know are kept as they came.
public struct TrackedObjectUpdateType: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral,
    CustomStringConvertible
{
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    /// A GenAI description.
    public static let description = TrackedObjectUpdateType(rawValue: "description")
    /// A face recognition attempt.
    public static let face = TrackedObjectUpdateType(rawValue: "face")
    /// A license plate read.
    public static let lpr = TrackedObjectUpdateType(rawValue: "lpr")
    /// An object classification result.
    public static let classification = TrackedObjectUpdateType(rawValue: "classification")

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// The `frigate/available` payload: ``online``, ``stopped`` or ``offline``.
public struct FrigateAvailability: RawRepresentable, Sendable, Hashable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    /// Frigate is running.
    public static let online = FrigateAvailability(rawValue: "online")
    /// Frigate shut down cleanly.
    public static let stopped = FrigateAvailability(rawValue: "stopped")
    /// The broker's last will: Frigate went away without saying so.
    public static let offline = FrigateAvailability(rawValue: "offline")

    public var description: String { rawValue }
}

/// A label with the score it was recognized with, such as a sub label or a license plate.
///
/// Frigate sends these as `["name", score]` and sometimes as a plain string (score 0). Fields of this type are nil
/// for `null`, an empty name or `[null, null]`.
public struct ScoredName: Sendable, Hashable, CustomStringConvertible {
    public var name: String
    /// 0 to 1. 0 when Frigate sent a plain string.
    public var score: Double

    public init(name: String, score: Double = 0) {
        self.name = name
        self.score = score
    }

    public var description: String { name }
}

extension KeyedDecodingContainer where Key == AnyKey {
    /// Accepts null, `"name"` or `["name", score]`. Nil when no name is set.
    func scoredName(_ key: String) throws -> ScoredName? {
        guard let raw = try decodeIfPresent(JSONValue.self, forKey: AnyKey(key)) else { return nil }
        var bad: DecodingError {
            .typeMismatch(
                ScoredName.self,
                .init(codingPath: codingPath + [AnyKey(key)], debugDescription: "expected a name, [name, score] or null"))
        }
        let out: ScoredName
        switch raw {
        case .null: return nil
        case .string(let s): out = ScoredName(name: s)
        case .array(let a):
            let name: String
            switch a.first {
            case nil, .null?: name = ""
            case .string(let s)?: name = s
            default: throw bad
            }
            var score = 0.0
            if a.count > 1 {
                switch a[1] {
                case .null: break
                case .number(let n): score = n
                default: throw bad
                }
            }
            out = ScoredName(name: name, score: score)
        default: throw bad
        }
        return out.name.isEmpty ? nil : out
    }
}

/// A `frigate/events` message: one tracked object changed.
public struct EventMessage: Sendable, Equatable, Decodable {
    /// ``FrigateMessageType/new``, ``FrigateMessageType/update`` or ``FrigateMessageType/end``.
    public var type: FrigateMessageType
    /// The object as it was in the previous message.
    public var before: TrackedObject
    /// The object now.
    public var after: TrackedObject

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        type = try c.decode(FrigateMessageType.self, forKey: AnyKey("type"))
        before = try c.value("before", or: TrackedObject())
        after = try c.value("after", or: TrackedObject())
    }

    /// Zones in `after` that the object was not in `before`, which is what most "person entered the driveway" rules
    /// want.
    public var zonesEntered: [String] {
        var seen = Set(before.enteredZones)
        var out: [String] = []
        for z in after.enteredZones where seen.insert(z).inserted { out.append(z) }
        return out
    }
}

/// The live state of a tracked object in an ``EventMessage``. Boxes and regions are in pixels as `[x1, y1, x2, y2]`,
/// unlike the relative boxes in ``EventData``.
public struct TrackedObject: Sendable, Equatable, Decodable {
    /// Event ID.
    public var id = ""
    public var camera = ""
    /// Time of the frame this state comes from.
    public var frameTime = Timestamp(0)
    /// The best frame kept so far.
    public var snapshot: TrackedObjectSnapshot?
    public var label = ""
    /// Sub label, such as a recognized face, with its score.
    public var subLabel: ScoredName?
    public var topScore: Double = 0
    public var falsePositive = false
    public var startTime = Timestamp(0)
    /// Nil while it's still being tracked.
    public var endTime: Timestamp?
    /// Score in this frame.
    public var score: Double = 0
    public var box: [Double] = []
    public var area: Double = 0
    /// Box width over height.
    public var ratio: Double = 0
    public var region: [Double] = []
    /// True while the object is moving.
    public var active = false
    /// True once it has stopped moving for a while.
    public var stationary = false
    public var motionlessCount = 0
    /// How many times it went from stationary to moving.
    public var positionChanges = 0
    public var pendingLoitering = false
    /// Zones it's in now.
    public var currentZones: [String] = []
    /// Every zone it has been in.
    public var enteredZones: [String] = []
    public var hasClip = false
    public var hasSnapshot = false
    /// Top score per attribute label seen so far, like `face`.
    public var attributes: [String: Double] = [:]
    /// Attributes in this frame. Boxes are in pixels here.
    public var currentAttributes: [Attribute] = []
    /// The highest review severity it reached, when Frigate sends it.
    public var maxSeverity: Severity?
    /// Speed in a speed zone (mph or km/h).
    public var currentEstimatedSpeed: Double = 0
    public var averageEstimatedSpeed: Double = 0
    /// Direction of travel in degrees.
    public var velocityAngle: Double = 0
    /// A plate read on a car. Frigate sends either a plain string next to ``recognizedLicensePlateScore`` or a
    /// `[plate, score]` pair; both land here.
    public var recognizedLicensePlate: ScoredName?
    public var recognizedLicensePlateScore: Double = 0
    /// Fields not listed above.
    public var extra: [String: JSONValue] = [:]

    static let known: Set<String> = [
        "id", "camera", "frame_time", "snapshot", "label", "sub_label", "top_score", "false_positive", "start_time",
        "end_time", "score", "box", "area", "ratio", "region", "active", "stationary", "motionless_count",
        "position_changes", "pending_loitering", "current_zones", "entered_zones", "has_clip", "has_snapshot",
        "attributes", "current_attributes", "max_severity", "current_estimated_speed", "average_estimated_speed",
        "velocity_angle", "recognized_license_plate", "recognized_license_plate_score",
    ]

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.value("id", or: "")
        camera = try c.value("camera", or: "")
        frameTime = try c.value("frame_time", or: Timestamp(0))
        snapshot = try c.optional("snapshot")
        label = try c.value("label", or: "")
        subLabel = try c.scoredName("sub_label")
        topScore = try c.value("top_score", or: 0)
        falsePositive = try c.value("false_positive", or: false)
        startTime = try c.value("start_time", or: Timestamp(0))
        endTime = try c.optional("end_time")
        score = try c.value("score", or: 0)
        box = try c.value("box", or: [])
        area = try c.value("area", or: 0)
        ratio = try c.value("ratio", or: 0)
        region = try c.value("region", or: [])
        active = try c.value("active", or: false)
        stationary = try c.value("stationary", or: false)
        motionlessCount = try c.value("motionless_count", or: 0)
        positionChanges = try c.value("position_changes", or: 0)
        pendingLoitering = try c.value("pending_loitering", or: false)
        currentZones = try c.value("current_zones", or: [])
        enteredZones = try c.value("entered_zones", or: [])
        hasClip = try c.value("has_clip", or: false)
        hasSnapshot = try c.value("has_snapshot", or: false)
        attributes = try c.value("attributes", or: [:])
        currentAttributes = try c.value("current_attributes", or: [])
        maxSeverity = try c.optional("max_severity")
        currentEstimatedSpeed = try c.value("current_estimated_speed", or: 0)
        averageEstimatedSpeed = try c.value("average_estimated_speed", or: 0)
        velocityAngle = try c.value("velocity_angle", or: 0)
        recognizedLicensePlate = try c.scoredName("recognized_license_plate")
        recognizedLicensePlateScore = try c.value("recognized_license_plate_score", or: 0)
        extra = try c.extras(Self.known)
    }

    /// The license plate score from whichever field Frigate filled in.
    public var plateScore: Double {
        if let s = recognizedLicensePlate?.score, s > 0 { return s }
        return recognizedLicensePlateScore
    }
}

/// The best frame Frigate has kept for a tracked object so far.
public struct TrackedObjectSnapshot: Sendable, Equatable, Decodable {
    public var frameTime: Timestamp
    /// Object box in pixels.
    public var box: [Double]
    public var area: Double
    public var region: [Double]
    public var score: Double
    public var attributes: [Attribute]
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        frameTime = try c.value("frame_time", or: Timestamp(0))
        box = try c.value("box", or: [])
        area = try c.value("area", or: 0)
        region = try c.value("region", or: [])
        score = try c.value("score", or: 0)
        attributes = try c.value("attributes", or: [])
        extra = try c.extras(["frame_time", "box", "area", "region", "score", "attributes"])
    }
}

/// A `frigate/reviews` message: a review item started, changed or ended.
public struct ReviewMessage: Sendable, Equatable, Decodable {
    /// ``FrigateMessageType/new``, ``FrigateMessageType/update`` or ``FrigateMessageType/end``.
    public var type: FrigateMessageType
    /// The item as it was. Same as `after` on a new message.
    public var before: ReviewSegment
    /// The item now.
    public var after: ReviewSegment

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        type = try c.decode(FrigateMessageType.self, forKey: AnyKey("type"))
        before = try c.decode(ReviewSegment.self, forKey: AnyKey("before"))
        after = try c.decode(ReviewSegment.self, forKey: AnyKey("after"))
    }

    /// Whether this message raised the item to an alert: a new alert, or a detection that became one.
    public var becameAlert: Bool {
        after.severity == .alert && (type == .new || before.severity != .alert)
    }
}

/// A `frigate/tracked_object_update` message. Which fields are set depends on ``type``.
public struct TrackedObjectUpdate: Sendable, Equatable, Decodable {
    /// ``TrackedObjectUpdateType/description-type.property``, ``TrackedObjectUpdateType/face``, ``TrackedObjectUpdateType/lpr`` or ``TrackedObjectUpdateType/classification``.
    public var type: TrackedObjectUpdateType
    /// Event ID of the tracked object.
    public var id: String
    /// Not sent with descriptions.
    public var camera: String
    /// When the result came in. Zero when not sent.
    public var timestamp: Timestamp
    /// Description: the GenAI text.
    public var description: String?
    /// Face, lpr: the known person or plate name, nil when there is no match.
    public var name: String?
    /// Face, lpr, classification: the score.
    public var score: Double
    /// Lpr: the plate text.
    public var plate: String?
    /// Lpr: the plate box in pixels.
    public var plateBox: [Double]
    /// Classification: the model name.
    public var model: String?
    /// Classification with a sub label model: the result.
    public var subLabel: String?
    /// Classification with an attribute model: the result.
    public var attribute: String?
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        type = try c.decode(TrackedObjectUpdateType.self, forKey: AnyKey("type"))
        id = try c.value("id", or: "")
        camera = try c.value("camera", or: "")
        timestamp = try c.value("timestamp", or: Timestamp(0))
        description = try c.optional("description")
        name = try c.optional("name")
        score = try c.value("score", or: 0)
        plate = try c.optional("plate")
        plateBox = try c.value("plate_box", or: [])
        model = try c.optional("model")
        subLabel = try c.optional("sub_label")
        attribute = try c.optional("attribute")
        extra = try c.extras([
            "type", "id", "camera", "timestamp", "description", "name", "score", "plate", "plate_box", "model",
            "sub_label", "attribute",
        ])
    }
}

/// A `frigate/triggers` message from a semantic search trigger.
public struct TriggerMessage: Sendable, Equatable, Decodable {
    public var name: String
    public var camera: String
    /// Event ID of the tracked object that matched.
    public var eventID: String
    /// `thumbnail` or `description`.
    public var type: String
    /// Similarity score.
    public var score: Double
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        name = try c.value("name", or: "")
        camera = try c.value("camera", or: "")
        eventID = try c.value("event_id", or: "")
        type = try c.value("type", or: "")
        score = try c.value("score", or: 0)
        extra = try c.extras(["name", "camera", "event_id", "type", "score"])
    }
}
