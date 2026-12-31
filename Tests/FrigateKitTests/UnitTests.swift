import Foundation
import XCTest

@testable import FrigateKit

final class TimestampTests: XCTestCase {
    func ts(_ json: String) throws -> Timestamp {
        try JSONDecoder().decode(Timestamp.self, from: Data(json.utf8))
    }

    func testDecodeForms() throws {
        XCTAssertEqual(try ts("1734567890.123456").seconds, 1734567890.123456)
        XCTAssertEqual(try ts("1734567890").seconds, 1734567890)
        XCTAssertEqual(try ts(#""1.5""#).seconds, 1.5)
        XCTAssertEqual(try ts("null").seconds, 0)
        XCTAssertEqual(try ts(#""""#).seconds, 0)
        XCTAssertEqual(try ts(#""1970-01-02T00:00:00Z""#).seconds, 86400)
        XCTAssertEqual(try ts(#""2024-12-19T00:24:50.5Z""#).seconds, 1734567890.5)
        XCTAssertEqual(try ts(#""2024-12-19T01:24:50+01:00""#).seconds, 1734567890)
        XCTAssertEqual(try ts(#""2024-12-18T16:24:50-08:00""#).seconds, 1734567890)
        XCTAssertEqual(try ts(#""2024-12-19 00:24:50""#).seconds, 1734567890)
        XCTAssertEqual(try ts(#""2024-12-19t00:24:50z""#).seconds, 1734567890)
        XCTAssertEqual(try ts(#""1969-12-31T23:59:59Z""#).seconds, -1)
        XCTAssertEqual(try ts(#""2000-02-29T00:00:00Z""#).seconds, 951782400)
        for bad in [
            #""yesterday""#, #""2024-13-01T00:00:00Z""#, #""2024-12-19T00:24:50+0100""#, #""NaN""#, "true",
            #""inf""#, #""2024-12-19T00:24:50.Z""#, #""2024-02-31T00:00:00Z""#, #""2023-02-29T00:00:00Z""#, #""2024-12-19T00:24:50Zjunk""#,
        ] {
            XCTAssertThrowsError(try ts(bad), bad)
        }
    }

    func testOptionalNull() throws {
        XCTAssertNil(try JSONDecoder().decode(Timestamp?.self, from: Data("null".utf8)))
        XCTAssertEqual(try JSONDecoder().decode(Timestamp?.self, from: Data("2.5".utf8)), Timestamp(2.5))
    }

    func testDisplayAndDate() {
        XCTAssertEqual(Timestamp(1734567890.123456).description, "1734567890.123456")
        XCTAssertEqual(Timestamp(1734567890).description, "1734567890")
        XCTAssertEqual(Timestamp(1734567000.25).description, "1734567000.25")
        XCTAssertEqual(Timestamp(0).description, "0")
        XCTAssertEqual(Timestamp(-1.5).description, "-1.5")
        XCTAssertEqual(Timestamp(1e21).description, "1000000000000000000000")
        XCTAssertEqual(Timestamp(1.5e-7).description, "0.00000015")
        let back = Timestamp(Timestamp(1734567890.123456).date!)
        XCTAssertEqual(back.seconds, 1734567890.123456, accuracy: 1e-6)
        XCTAssertNil(Timestamp(.nan).date)
        XCTAssertTrue(Timestamp(0).isZero)
        XCTAssertEqual((Timestamp(100) - 40).seconds, 60)
        XCTAssertLessThan(Timestamp(1), Timestamp(2))
    }

    func testPathTimesMatch() throws {
        let cases: [(Double, Double, String, String)] = [
            (10, 20, "10", "20"),
            (10.5, 20.25, "10.5", "20.25"),
            (10, 20.5, "10.0", "20.5"),
            (10.5, 20, "10.5", "20.0"),
        ]
        for (s, e, ws, we) in cases {
            let (gs, ge) = try FrigateClient.pathTimes(Timestamp(s), Timestamp(e))
            XCTAssertEqual(gs, ws)
            XCTAssertEqual(ge, we)
        }
        XCTAssertThrowsError(try FrigateClient.pathTimes(Timestamp(.nan), Timestamp(1)))
    }

}

final class SeverityTests: XCTestCase {
    func testDecodeAndCompare() throws {
        XCTAssertEqual(try JSONDecoder().decode(Severity.self, from: Data(#""alert""#.utf8)), .alert)
        let new = try JSONDecoder().decode(Severity.self, from: Data(#""something_new""#.utf8))
        XCTAssertEqual(new.rawValue, "something_new")
        XCTAssertFalse(new.isKnown)
        XCTAssertTrue(Severity.alert.isKnown)
        XCTAssertEqual(try JSONDecoder().decode(Severity.self, from: Data("null".utf8)).rawValue, "")
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(new), as: UTF8.self), #""something_new""#)
        XCTAssertEqual(Severity.detection.rawValue, "detection")
        XCTAssertEqual(Severity(rawValue: "alert"), .alert)
        let s: Severity = "detection"
        switch s {
        case .alert: XCTFail("wrong case")
        case .detection: break
        default: XCTFail("not matched")
        }
    }

    func testMaxSeverityEmptyOrNull() throws {
        for raw in [#"{"max_severity":""}"#, #"{"max_severity":null}"#, "{}"] {
            XCTAssertNil(try JSONDecoder().decode(EventData.self, from: Data(raw.utf8)).maxSeverity, raw)
        }
        let d = try JSONDecoder().decode(EventData.self, from: Data(#"{"max_severity":"critical"}"#.utf8))
        XCTAssertEqual(d.maxSeverity?.rawValue, "critical")
    }

    func testMissingReviewSeverity() throws {
        let r = try JSONDecoder().decode(ReviewSegment.self, from: Data(#"{"id":"r1"}"#.utf8))
        XCTAssertEqual(r.severity.rawValue, "")
        XCTAssertFalse(r.severity.isKnown)
    }

    func testChangelogMatchesVersion() throws {
        #if os(Android)
            throw XCTSkip("the source tree is not on the device")
        #else
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
            let log = try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
            // An "Unreleased" section on top is fine; the newest released version must match.
            let heading = log.split(separator: "\n").first { $0.hasPrefix("## ") && $0 != "## Unreleased" }
            XCTAssertEqual(heading?.split(separator: " ").dropFirst().first.map(String.init), FrigateClient.libraryVersion)
        #endif
    }
}

final class QueryTests: XCTestCase {
    func render(_ items: [(String, String)]) -> String {
        items.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    func testEventsQueryOrder() {
        var q = EventsQuery(cameras: ["a", "b"], labels: ["person"], after: Timestamp(1.5), limit: 10)
        q.hasClip = false
        q.minScore = 0.7
        q.sort = "date_asc"
        XCTAssertEqual(
            render(q.queryItems),
            "cameras=a,b&labels=person&after=1.5&limit=10&has_clip=0&min_score=0.7&include_thumbnails=0&sort=date_asc")
        XCTAssertEqual(render(EventsQuery().queryItems), "include_thumbnails=0")
    }

    func testReviewsQuery() {
        XCTAssertEqual(
            render(ReviewsQuery(before: Timestamp(100000)).queryItems), "after=13600&before=100000")
        var q = ReviewsQuery(cameras: ["c"], severity: .alert, after: Timestamp(5), limit: 3)
        q.reviewed = false
        XCTAssertEqual(render(q.queryItems), "cameras=c&severity=alert&reviewed=0&after=5&limit=3")
        XCTAssertEqual(render(ReviewsQuery(severity: "").queryItems), "")
        XCTAssertEqual(render(ReviewsQuery(severity: " ").queryItems), "")
        XCTAssertEqual(render(ReviewsQuery(severity: "custom").queryItems), "severity=custom")
    }

    func testCreateEventBody() {
        XCTAssertEqual(ManualEventOptions().body, .object(["include_recording": .bool(true)]))
        XCTAssertEqual(
            ManualEventOptions(subLabel: "ring", score: 0.5, duration: 2.1, preCapture: 3.9, skipRecording: true).body,
            .object([
                "include_recording": .bool(false), "sub_label": .string("ring"), "score": .number(0.5),
                "duration": .number(3), "pre_capture": .number(3),
            ]))
        XCTAssertEqual(
            ManualEventOptions(duration: 9, open: true).body, .object(["include_recording": .bool(true), "duration": .null]))
        XCTAssertEqual(ManualEventOptions(duration: 0, preCapture: 0.5).body, .object(["include_recording": .bool(true)]))
    }

    func testSnapshotOptions() {
        let o = SnapshotOptions(boundingBox: true, timestamp: false, crop: true, height: 180, quality: 70)
        XCTAssertEqual(render(o.queryItems(crop: true)), "bbox=1&timestamp=0&crop=1&height=180&quality=70")
        XCTAssertEqual(render(o.queryItems(crop: false)), "bbox=1&timestamp=0&height=180&quality=70")
    }

    func testEscaping() throws {
        XCTAssertEqual(try Escape.segment("a/b c"), "a%2Fb%20c")
        XCTAssertEqual(try Escape.segment("x%y;[z]?#"), "x%25y%3B%5Bz%5D%3F%23")
        XCTAssertEqual(try Escape.segment("café"), "caf%C3%A9")
        for bad in ["", ".", ".."] {
            XCTAssertThrowsError(try Escape.segment(bad))
        }
        XCTAssertEqual(Escape.encode("/a[0]/b%zz/c%2F/d%", Escape.pathBytes), "/a%5B0%5D/b%25zz/c%2F/d%25")
        XCTAssertEqual(Escape.form("a b&c=d/é"), "a+b%26c%3Dd%2F%C3%A9")
    }
}

final class ErrorTests: XCTestCase {
    func testMessages() {
        func msg(_ status: Int, _ body: String) -> String {
            FrigateError.fromBody(status: status, body: Data(body.utf8)).description
        }
        XCTAssertEqual(msg(404, #"{"success":false,"message":"Event not found"}"#), "frigate: 404 Not Found: Event not found")
        XCTAssertEqual(msg(422, #"{"detail":"bad"}"#), "frigate: 422 Unprocessable Entity: bad")
        XCTAssertEqual(
            msg(422, #"{"detail":[{"loc":["body"]}]}"#), #"frigate: 422 Unprocessable Entity: [{"loc":["body"]}]"#)
        XCTAssertEqual(msg(400, #""plain json string""#), "frigate: 400 Bad Request: plain json string")
        XCTAssertEqual(msg(502, "  <html><body>proxy</body></html>"), "frigate: 502 Bad Gateway")
        XCTAssertEqual(msg(500, " oops \n"), "frigate: 500 Internal Server Error: oops")
        XCTAssertEqual(msg(599, ""), "frigate: HTTP 599")
        XCTAssertTrue(msg(500, String(repeating: "x", count: 500)).hasSuffix("x..."))
        XCTAssertTrue(FrigateError.api(status: 401, message: nil, body: Data()).isUnauthorized)
        XCTAssertFalse(FrigateError.noToken.isNotFound)
    }
}

final class ModelTests: XCTestCase {
    func testEventsFixture() throws {
        let events = try JSONDecoder().decode([Event].self, from: Data(try fixture("events").utf8))
        XCTAssertEqual(events.count, 2)
        let a = events[0]
        XCTAssertEqual(a.id, "1734567890.123456-abc123")
        XCTAssertEqual(a.camera, "cam_a")
        XCTAssertEqual(a.subLabel, "delivery")
        XCTAssertEqual(a.startTime, Timestamp(1734567890.123456))
        XCTAssertEqual(a.endTime, Timestamp(1734567912.5))
        XCTAssertFalse(a.falsePositive)
        XCTAssertEqual(a.zones, ["zone_1", "zone_2"])
        XCTAssertTrue(a.hasClip && a.hasSnapshot)
        XCTAssertEqual(a.data.type, "object")
        XCTAssertEqual(a.data.attributes.first?.label, "face")
        XCTAssertEqual(a.data.subLabelScore, 0.9)
        XCTAssertEqual(a.data.maxSeverity, .alert)
        XCTAssertNotNil(a.data.extra["snapshot_area"])
        XCTAssertNotNil(a.extra["thumbnail"])
        XCTAssertFalse(a.inProgress)
        XCTAssertEqual(a.duration!, 22.376544, accuracy: 1e-5)

        let b = events[1]
        XCTAssertTrue(b.inProgress)
        XCTAssertNil(b.subLabel)
        XCTAssertNil(b.duration)
        XCTAssertTrue(b.retainIndefinitely)
        XCTAssertEqual(b.data.recognizedLicensePlate, "ABC123")
        XCTAssertNil(b.modelHash)
    }

    func testSubLabelForms() throws {
        func sub(_ json: String) throws -> String? {
            try JSONDecoder().decode(Event.self, from: Data(#"{"id":"x","sub_label":\#(json)}"#.utf8)).subLabel
        }
        XCTAssertEqual(try sub(#"["Alice", 0.8]"#), "Alice")
        XCTAssertNil(try sub(#""""#))
        XCTAssertNil(try sub("null"))
        XCTAssertNil(try sub("[]"))
        XCTAssertThrowsError(try sub("5"))
    }

    func testNullsAndDefaults() throws {
        let e = try JSONDecoder().decode(
            Event.self, from: Data(#"{"id":"x","camera":null,"zones":null,"data":null,"end_time":0}"#.utf8))
        XCTAssertEqual(e.camera, "")
        XCTAssertEqual(e.zones, [])
        XCTAssertEqual(e.data, EventData())
        XCTAssertTrue(e.inProgress)
        XCTAssertThrowsError(try JSONDecoder().decode(Event.self, from: Data(#"{"id":"x","zones":5}"#.utf8)))
    }

    func testReviewFixture() throws {
        let items = try JSONDecoder().decode([ReviewSegment].self, from: Data(try fixture("review").utf8))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].severity, .alert)
        XCTAssertEqual(items[0].data.detections, ["1734567890.123456-abc123"])
        XCTAssertEqual(items[0].data.thumbTime, Timestamp(1734567895.2))
        XCTAssertNil(items[0].data.metadata)
        XCTAssertFalse(items[0].hasBeenReviewed)
        XCTAssertEqual(items[1].severity, .detection)
        XCTAssertNil(items[1].endTime)
        XCTAssertTrue(items[1].hasBeenReviewed)
    }

    func testStatsFixture() throws {
        let s = try JSONDecoder().decode(Stats.self, from: Data(try fixture("stats").utf8))
        XCTAssertEqual(s.service.version, "0.18.4-e078001")
        XCTAssertEqual(s.service.uptime, 86400)
        XCTAssertEqual(s.service.lastUpdated, Timestamp(1734567999))
        XCTAssertEqual(s.service.storage["/dev/shm"]?.mountType, "tmpfs")
        XCTAssertNotNil(s.service.storage["/dev/shm"]?.extra["min_shm"])
        XCTAssertEqual(s.cameras["cam_a"]?.pid, 412)
        XCTAssertEqual(s.cameras["cam_a"]?.cameraFPS, 5.01)
        XCTAssertTrue(s.cameras["cam_a"]?.detectionEnabled == true)
        XCTAssertNil(s.cameras["cam_b"]?.capturePID)
        XCTAssertEqual(s.detectors["onnx"]?.inferenceSpeed, 9.41)
        XCTAssertNotNil(s.extra["cpu_usages"])
    }

    func testJSONValue() throws {
        let v = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"a":[1,true,null,"s"],"b":{"c":2.5}}"#.utf8))
        XCTAssertEqual(v["a"]?[0]?.doubleValue, 1)
        XCTAssertEqual(v["a"]?[1]?.boolValue, true)
        XCTAssertEqual(v["a"]?[2]?.isNull, true)
        XCTAssertEqual(v["a"]?[3]?.stringValue, "s")
        XCTAssertNil(v["a"]?[9])
        struct C: Decodable { var c: Double }
        XCTAssertEqual(try v["b"]?.decode(C.self).c, 2.5)
    }
}
