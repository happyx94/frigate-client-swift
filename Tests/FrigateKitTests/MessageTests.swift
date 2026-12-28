import Foundation
import XCTest

@testable import FrigateKit

final class MessageTests: XCTestCase {
    func data(_ name: String) throws -> Data { Data(try fixture(name).utf8) }

    func testMQTTEvent() throws {
        let m = try FrigateMessages.decodeMQTT(topic: "frigate/events", payload: try data("mqtt_events"))
        guard case .event(let ev) = m else { return XCTFail("got \(m)") }
        XCTAssertEqual(ev.type, .update)
        XCTAssertEqual(ev.after.id, "1607123955.475377-mxklsc")
        XCTAssertEqual(ev.after.camera, "front_door")
        XCTAssertNil(ev.before.subLabel)
        XCTAssertEqual(ev.after.subLabel, ScoredName(name: "John Smith", score: 0.79))
        XCTAssertNil(ev.after.endTime)
        XCTAssertEqual(ev.after.snapshot?.score, 0.77546)
        XCTAssertEqual(ev.after.snapshot?.box.count, 4)
        XCTAssertEqual(ev.after.attributes["face"], 0.86)
        XCTAssertEqual(ev.after.currentAttributes.map(\.label), ["face"])
        XCTAssertEqual(ev.after.recognizedLicensePlate?.name, "ABC12345")
        XCTAssertEqual(ev.after.plateScore, 0.933451)
        XCTAssertTrue(ev.after.active)
        XCTAssertFalse(ev.after.stationary)
        XCTAssertEqual(ev.after.positionChanges, 2)
        XCTAssertEqual(ev.after.averageEstimatedSpeed, 14.31)
        XCTAssertEqual(ev.after.startTime.seconds, 1607123955.475377, accuracy: 1e-6)
        XCTAssertEqual(ev.zonesEntered, [])
        XCTAssertNotNil(ev.after.extra["thumbnail"])
    }

    func testPlateAsPair() throws {
        let o = try JSONDecoder().decode(
            TrackedObject.self,
            from: Data(
                #"{"id":"x","recognized_license_plate":["7XYZ123",0.91],"sub_label":["delivery",null],"end_time":1607123999.5}"#
                    .utf8))
        XCTAssertEqual(o.recognizedLicensePlate, ScoredName(name: "7XYZ123", score: 0.91))
        XCTAssertEqual(o.plateScore, 0.91)
        XCTAssertEqual(o.subLabel, ScoredName(name: "delivery"))
        XCTAssertEqual(o.endTime?.seconds, 1607123999.5)
    }

    func testZonesEntered() throws {
        let m = try JSONDecoder().decode(
            EventMessage.self,
            from: Data(
                #"{"type":"update","before":{"entered_zones":["yard"]},"after":{"entered_zones":["yard","driveway","driveway","porch"]}}"#
                    .utf8))
        XCTAssertEqual(m.zonesEntered, ["driveway", "porch"])
    }

    func testMQTTReview() throws {
        let m = try FrigateMessages.decodeMQTT(prefix: "frigate/", topic: "frigate/reviews", payload: try data("mqtt_reviews"))
        guard case .review(let rv) = m else { return XCTFail("got \(m)") }
        XCTAssertEqual(rv.type, .update)
        XCTAssertEqual(rv.before.severity, .detection)
        XCTAssertEqual(rv.after.severity, .alert)
        XCTAssertTrue(rv.becameAlert)
        XCTAssertEqual(rv.after.data.detections.count, 3)
        XCTAssertEqual(rv.after.data.subLabels, ["Bob"])
        XCTAssertEqual(rv.after.data.zones, ["front_yard"])
        XCTAssertNil(rv.after.endTime)
        XCTAssertEqual(rv.after.startTime.seconds.rounded(.down), 1718987129)
    }

    func testBecameAlert() throws {
        func msg(_ t: String, _ before: String, _ after: String) throws -> ReviewMessage {
            try JSONDecoder().decode(
                ReviewMessage.self,
                from: Data(
                    #"{"type":"\#(t)","before":{"id":"r","severity":"\#(before)"},"after":{"id":"r","severity":"\#(after)"}}"#
                        .utf8))
        }
        XCTAssertTrue(try msg("new", "alert", "alert").becameAlert)
        XCTAssertFalse(try msg("new", "detection", "detection").becameAlert)
        XCTAssertFalse(try msg("update", "alert", "alert").becameAlert)
        XCTAssertTrue(try msg("update", "detection", "alert").becameAlert)
        XCTAssertFalse(try msg("end", "alert", "alert").becameAlert)
    }

    func testTrackedObjectUpdates() throws {
        let raws = try XCTUnwrap(JSONSerialization.jsonObject(with: try data("mqtt_tracked_object_update")) as? [Any])
        var got: [TrackedObjectUpdate] = []
        for r in raws {
            let payload = try JSONSerialization.data(withJSONObject: r)
            let m = try FrigateMessages.decodeMQTT(prefix: "frigate", topic: "frigate/tracked_object_update", payload: payload)
            guard case .trackedObjectUpdate(let u) = m else { return XCTFail("got \(m)") }
            got.append(u)
        }
        XCTAssertEqual(got.count, 5)
        XCTAssertEqual(got[0].type, .description)
        XCTAssertFalse(got[0].description?.isEmpty ?? true)
        XCTAssertTrue(got[0].timestamp.isZero)
        XCTAssertEqual(got[1].type, .face)
        XCTAssertEqual(got[1].name, "John")
        XCTAssertEqual(got[1].score, 0.95)
        XCTAssertFalse(got[1].timestamp.isZero)
        XCTAssertEqual(got[2].type, .lpr)
        XCTAssertEqual(got[2].plate, "123ABC")
        XCTAssertEqual(got[2].plateBox.count, 4)
        XCTAssertEqual(got[2].name, "John's Car")
        XCTAssertEqual(got[3].type, .classification)
        XCTAssertEqual(got[3].subLabel, "delivery_person")
        XCTAssertEqual(got[3].model, "person_classifier")
        XCTAssertEqual(got[4].attribute, "yes")

        // A face attempt with no match sends a null name.
        let noMatch = try JSONDecoder().decode(
            TrackedObjectUpdate.self,
            from: Data(#"{"type":"face","id":"x","name":null,"score":0.4,"camera":"c","timestamp":1.5}"#.utf8))
        XCTAssertNil(noMatch.name)
        // A type this version doesn't know still decodes.
        let other = try JSONDecoder().decode(TrackedObjectUpdate.self, from: Data(#"{"type":"pose","id":"x"}"#.utf8))
        XCTAssertEqual(other.type.rawValue, "pose")
    }

    func testOtherTopics() throws {
        let m = try FrigateMessages.decodeMQTT(topic: "frigate/triggers", payload: try data("mqtt_triggers"))
        guard case .trigger(let t) = m else { return XCTFail("got \(m)") }
        XCTAssertEqual(t.name, "car_trigger")
        XCTAssertFalse(t.eventID.isEmpty)
        XCTAssertEqual(t.score, 0.85)

        XCTAssertEqual(
            try FrigateMessages.decodeMQTT(topic: "frigate/available", payload: Data("online\n".utf8)), .available(.online))

        for topic in ["frigate/front_door/person", "frigate/front_door/detect/state", "other/events", "frigateevents"] {
            XCTAssertThrowsError(try FrigateMessages.decodeMQTT(topic: topic, payload: Data("1".utf8))) { err in
                XCTAssertEqual(err as? FrigateMessageError, .unhandledTopic(topic: topic, payload: Data("1".utf8)))
            }
        }
        XCTAssertThrowsError(try FrigateMessages.decodeMQTT(topic: "frigate/events", payload: Data("{".utf8))) { err in
            guard case .decode(let topic, _)? = err as? FrigateMessageError else { return XCTFail("\(err)") }
            XCTAssertEqual(topic, "events")
            XCTAssertFalse((err as? FrigateMessageError)?.isUnhandledTopic ?? true)
        }
    }

    func testWebSocketFrames() throws {
        let inner = try fixture("mqtt_reviews")
        let frame = try JSONSerialization.data(withJSONObject: ["topic": "reviews", "payload": inner])
        let f = try FrigateMessages.decodeWS(frame)
        XCTAssertEqual(f.topic, "reviews")
        guard case .review(let rv) = f.message else { return XCTFail("got \(f.message)") }
        XCTAssertEqual(rv.after.camera, "front_cam")

        // A payload sent as an object instead of a string also works.
        let obj = try FrigateMessages.decodeWS(
            #"{"topic":"triggers","payload":{"name":"n","camera":"c","event_id":"e","type":"thumbnail","score":0.5}}"#)
        guard case .trigger(let t) = obj.message else { return XCTFail("got \(obj.message)") }
        XCTAssertEqual(t.camera, "c")

        // Integers survive an object payload.
        let ev = try FrigateMessages.decodeWS(
            #"{"topic":"events","payload":{"type":"new","before":{},"after":{"id":"e","motionless_count":3,"position_changes":1}}}"#)
        guard case .event(let e) = ev.message else { return XCTFail("got \(ev.message)") }
        XCTAssertEqual(e.after.motionlessCount, 3)
        XCTAssertEqual(e.type, .new)

        XCTAssertThrowsError(try FrigateMessages.decodeWS(#"{"topic":"camera_activity","payload":"{\"front_door\":{}}"}"#)) {
            XCTAssertEqual(
                $0 as? FrigateMessageError,
                .unhandledTopic(topic: "camera_activity", payload: Data(#"{"front_door":{}}"#.utf8)))
        }
        XCTAssertThrowsError(try FrigateMessages.decodeWS(#"{"topic":"reviews"}"#)) {
            XCTAssertTrue(($0 as? FrigateMessageError)?.isUnhandledTopic ?? false)
        }
        XCTAssertThrowsError(try FrigateMessages.decodeWS("nope")) {
            guard case .badFrame? = $0 as? FrigateMessageError else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try FrigateMessages.decodeWS(#"{"topic":"reviews","payload":"{"}"#)) {
            guard case .decode? = $0 as? FrigateMessageError else { return XCTFail("\($0)") }
        }
    }

    func testScoredNameForms() throws {
        func sub(_ json: String) throws -> ScoredName? {
            try JSONDecoder().decode(TrackedObject.self, from: Data(#"{"sub_label":\#(json)}"#.utf8)).subLabel
        }
        XCTAssertNil(try sub("null"))
        XCTAssertNil(try sub(#""""#))
        XCTAssertEqual(try sub(#""Bob""#), ScoredName(name: "Bob"))
        XCTAssertEqual(try sub(#"["Bob", 0.8]"#), ScoredName(name: "Bob", score: 0.8))
        XCTAssertEqual(try sub(#"["Bob"]"#), ScoredName(name: "Bob"))
        XCTAssertNil(try sub("[null, null]"))
        for bad in ["5", "{}", "[1, 2]", #"["a", "b"]"#] {
            XCTAssertThrowsError(try sub(bad), bad)
        }
        XCTAssertEqual(ScoredName(name: "Bob", score: 0.5).description, "Bob")
    }
}
