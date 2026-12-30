import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import FrigateKit

final class LookupTests: XCTestCase {
    func testFilterValues() async throws {
        StubProtocol.reset { r in
            switch r.path {
            case "/api/labels": return .init(200, #"["car","person"]"#)
            case "/api/sub_labels":
                return r.query["split_joined"] == "1" ? .init(200, #"["Alice","Bob"]"#) : .init(200, #"["Alice, Bob",null,3]"#)
            case "/api/recognized_license_plates": return .init(200, #"["ABC123"]"#)
            default: return .init(404, #"{"detail":"Not Found"}"#)
            }
        }
        let c = try stubClient()
        let labels = try await c.labels()
        XCTAssertEqual(labels, ["car", "person"])
        _ = try await c.labels(camera: "front door")
        _ = try await c.labels(camera: "")
        let joined = try await c.subLabels()
        XCTAssertEqual(joined, ["Alice, Bob"])
        let split = try await c.subLabels(splitJoined: true)
        XCTAssertEqual(split, ["Alice", "Bob"])
        let plates = try await c.recognizedLicensePlates(splitJoined: true)
        XCTAssertEqual(plates, ["ABC123"])
        let rs = StubProtocol.requests
        XCTAssertEqual(rs.map(\.rawQuery), ["", "camera=front+door", "", "", "split_joined=1", "split_joined=1"])
        XCTAssertEqual(rs.map(\.method), Array(repeating: "GET", count: 6))
    }

    func testFilterValuesEdgeCases() async throws {
        StubProtocol.reset { r in
            r.path == "/api/labels"
                ? .init(403, #"{"success":false,"message":"Access denied to camera 'x'"}"#) : .init(200, "null")
        }
        let c = try stubClient()
        await assertThrows(try await c.labels(camera: "x")) {
            XCTAssertEqual($0.status, 403)
            XCTAssertEqual($0.description, "frigate: 403 Forbidden: Access denied to camera 'x'")
        }
        let none = try await c.subLabels()
        XCTAssertEqual(none, [])
        let timeline = try await c.timeline()
        XCTAssertEqual(timeline, [])
    }

    func testTimeline() async throws {
        StubProtocol.reset { _ in
            .init(
                200,
                #"""
                [{"timestamp":"1734567889.5","camera":"porch","source":"api","source_id":"e1","class_type":"external",
                  "data":{"label":"doorbell","sub_label":null}},
                 {"timestamp":1734567890,"camera":"porch","source":"tracked_object","source_id":"e2",
                  "class_type":"entered_zone","data":{"label":"person","zones":["yard",4]},"new_field":1},
                 {"timestamp":1734567891,"camera":"porch","source":"tracked_object","source_id":"e2",
                  "class_type":"lingered","data":null}]
                """#)
        }
        let c = try stubClient()
        let list = try await c.timeline(TimelineQuery(camera: "porch", sourceIDs: ["e1", "", "e2"], limit: 50))
        XCTAssertEqual(StubProtocol.requests[0].path, "/api/timeline")
        XCTAssertEqual(StubProtocol.requests[0].rawQuery, "camera=porch&source_id=e1%2Ce2&limit=50")
        XCTAssertEqual(list.count, 3)
        XCTAssertEqual(list[0].timestamp, Timestamp(1734567889.5))
        XCTAssertEqual(list[0].classType, .external)
        XCTAssertEqual(list[0].source, "api")
        XCTAssertEqual(list[0].sourceID, "e1")
        XCTAssertEqual(list[0].label, "doorbell")
        XCTAssertEqual(list[0].data["sub_label"], .null)
        XCTAssertEqual(list[1].classType, .enteredZone)
        XCTAssertEqual(list[1].zones, ["yard"])
        XCTAssertEqual(list[1].extra["new_field"], .number(1))
        XCTAssertFalse(list[2].classType.isKnown)
        XCTAssertEqual(list[2].classType.rawValue, "lingered")
        XCTAssertEqual(list[2].data, [:])
        XCTAssertNil(list[2].label)

        _ = try await c.timeline(TimelineQuery(camera: "", sourceIDs: [], limit: 0))
        XCTAssertEqual(StubProtocol.requests[1].rawQuery, "")
    }

    func testTimelineSkipsBadEntries() async throws {
        StubProtocol.reset { _ in
            .init(
                200,
                #"""
                [{"timestamp":1,"camera":"porch","source":"api","source_id":"e1","class_type":"external","data":{}},
                 {"timestamp":2,"camera":"porch","source":"api","source_id":7,"class_type":"external","data":{}},
                 {"timestamp":3,"camera":null,"source":"api","source_id":"e3","class_type":"external","data":{}},
                 "not an entry"]
                """#)
        }
        let c = try stubClient()
        let list = try await c.timeline()
        XCTAssertEqual(list.map(\.sourceID), ["e1", "e3"])
        XCTAssertEqual(list[1].camera, "")
    }

    func testReviewSummary() async throws {
        StubProtocol.reset { _ in
            .init(
                200,
                #"""
                {"last24Hours":{"reviewed_alert":1,"reviewed_detection":null,"total_alert":3,"total_detection":5},
                 "2026-12-27":{"day":"2026-12-27","reviewed_alert":0,"reviewed_detection":0,"total_alert":1,"total_detection":0},
                 "2026-12-29":{"day":"2026-12-29","reviewed_alert":1,"reviewed_detection":2,"total_alert":3,"total_detection":4},
                 "2026-12-28":{"day":"2026-12-28","reviewed_alert":"2","reviewed_detection":0,"total_alert":2,"total_detection":1},
                 "not-a-day":{"total_alert":9}}
                """#)
        }
        let c = try stubClient()
        let s = try await c.reviewSummary(
            ReviewSummaryQuery(cameras: ["porch", "yard"], labels: ["person"], zones: ["drive"], timeZone: "Europe/Berlin"))
        XCTAssertEqual(StubProtocol.requests[0].path, "/api/review/summary")
        XCTAssertEqual(
            StubProtocol.requests[0].rawQuery, "cameras=porch%2Cyard&labels=person&zones=drive&timezone=Europe%2FBerlin")
        XCTAssertEqual(s.last24Hours.reviewedAlerts, 1)
        XCTAssertEqual(s.last24Hours.reviewedDetections, 0)
        XCTAssertEqual(s.last24Hours.totalAlerts, 3)
        XCTAssertEqual(s.last24Hours.totalDetections, 5)
        XCTAssertEqual(s.last24Hours.unreviewedAlerts, 2)
        XCTAssertEqual(s.last24Hours.unreviewedDetections, 5)
        XCTAssertEqual(s.days.map(\.day), ["2026-12-29", "2026-12-28", "2026-12-27"])
        XCTAssertEqual(s.days[1].counts.reviewedAlerts, 2)
        XCTAssertEqual(s.days[0].counts.totalDetections, 4)
        XCTAssertEqual(s.days[0].counts.extra, [:])
        XCTAssertEqual(s.days[0].id, "2026-12-29")

        _ = try await c.reviewSummary()
        XCTAssertEqual(StubProtocol.requests[1].rawQuery, "timezone=utc")
    }

    func testReviewSummaryEmptyAnswers() async throws {
        for body in ["{}", "null", "[]", #"{"last24Hours":{"reviewed_alert":null,"total_alert":null}}"#] {
            StubProtocol.reset { _ in .init(200, body) }
            let s = try await stubClient().reviewSummary(ReviewSummaryQuery(cameras: ["nope"]))
            XCTAssertEqual(s.last24Hours.totalAlerts, 0, body)
            XCTAssertEqual(s.last24Hours.reviewedAlerts, 0, body)
            XCTAssertEqual(s.last24Hours.unreviewedAlerts, 0, body)
            XCTAssertTrue(s.days.isEmpty, body)
        }
        XCTAssertTrue(ReviewSummary.isDay("2026-01-31"))
        for bad in ["2026-1-31", "2026_01_31", "last24Hours", "２０２６-01-31", "2026-01-3a"] {
            XCTAssertFalse(ReviewSummary.isDay(bad), bad)
        }
    }

    func testSetRecognizedLicensePlate() async throws {
        StubProtocol.reset { r in
            r.path == "/api/events/gone/recognized_license_plate"
                ? .init(404, #"{"success":false,"message":"Event gone not found."}"#) : ok
        }
        let c = try stubClient()
        try await c.setRecognizedLicensePlate("1.5-abc", to: "ABC123", score: 0.92)
        try await c.setRecognizedLicensePlate("1.5-abc", to: "", score: 0.5)
        try await c.setRecognizedLicensePlate("1.5-abc", to: "XYZ")
        await assertThrows(try await c.setRecognizedLicensePlate("gone", to: "A")) {
            XCTAssertTrue($0.isNotFound)
            XCTAssertEqual($0.description, "frigate: 404 Not Found: Event gone not found.")
        }
        for bad in [0, -1, 1.5, .nan, .infinity] {
            await assertThrows(try await c.setRecognizedLicensePlate("1.5-abc", to: "A", score: bad)) {
                XCTAssertEqual($0, .invalidArgument("license plate score must be above 0 and at most 1"))
            }
        }
        await assertThrows(try await c.setRecognizedLicensePlate("..", to: "A"))
        await assertThrows(try await c.setRecognizedLicensePlate("1.5-abc", to: String(repeating: "A", count: 101))) {
            XCTAssertEqual($0, .invalidArgument("license plate is longer than 100 characters"))
        }
        // 100 code points is the limit, even when they take more bytes.
        await assertThrows(try await c.setRecognizedLicensePlate("1.5-abc", to: String(repeating: "\u{00C5}", count: 101)))
        let rs = StubProtocol.requests
        XCTAssertEqual(rs.count, 4)
        XCTAssertEqual(rs.map(\.method), ["POST", "POST", "POST", "POST"])
        XCTAssertEqual(rs[0].path, "/api/events/1.5-abc/recognized_license_plate")
        XCTAssertEqual(rs[0].header("Content-Type"), "application/json")
        XCTAssertEqual(rs[0].json["recognizedLicensePlate"] as? String, "ABC123")
        XCTAssertEqual(rs[0].json["recognizedLicensePlateScore"] as? Double, 0.92)
        XCTAssertEqual(rs[1].json["recognizedLicensePlate"] as? String, "")
        XCTAssertNil(rs[1].json["recognizedLicensePlateScore"])
        XCTAssertEqual(rs[2].json.count, 1)

        try await c.setRecognizedLicensePlate("1.5-abc", to: String(repeating: "\u{00C5}", count: 100))
        XCTAssertEqual(StubProtocol.requests.count, 5)
    }

    func testDeleteReviews() async throws {
        StubProtocol.reset { _ in .init(200, #"{"success":true,"message":"Deleted review items."}"#) }
        let c = try stubClient()
        try await c.deleteReviews(["r1", "r2"])
        await assertThrows(try await c.deleteReviews([])) {
            XCTAssertEqual($0, .invalidArgument("delete reviews: no IDs given, or an empty one"))
        }
        await assertThrows(try await c.deleteReviews(["r1", ""]))
        XCTAssertEqual(StubProtocol.requests.count, 1)
        try await c.deleteReviews(["r1", "r2", "r1"])
        XCTAssertEqual(StubProtocol.requests[1].json["ids"] as? [String], ["r1", "r2"])
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/api/reviews/delete")
        XCTAssertEqual(r.json["ids"] as? [String], ["r1", "r2"])
        XCTAssertEqual(r.json.count, 1)

        StubProtocol.reset { _ in .init(403, #"{"success":false,"message":"Insufficient permissions"}"#) }
        await assertThrows(try await c.deleteReviews(["r1"])) { XCTAssertEqual($0.status, 403) }
    }

    func testPlatesUnsupportedBefore016() async throws {
        // A 0.15 server has neither plate route. GET /api/recognized_license_plates falls through to the camera
        // stream route there, which answers "Camera not found"; the POST gets FastAPI's plain "Not Found".
        StubProtocol.reset { r in
            r.method == "GET"
                ? .init(404, #"{"success":false,"message":"Camera not found"}"#) : .init(404, #"{"detail":"Not Found"}"#)
        }
        try await checkPlatesUnsupported()
        StubProtocol.reset { _ in .init(404, #"{"detail":"Not Found"}"#) }
        try await checkPlatesUnsupported()
        let c = try stubClient()
        // "Camera not found" means a missing route only for the plate list.
        StubProtocol.reset { _ in .init(404, #"{"success":false,"message":"Camera not found"}"#) }
        await assertThrows(try await c.labels(camera: "porch")) { XCTAssertTrue($0.isNotFound) }
    }

    private func checkPlatesUnsupported() async throws {
        let c = try stubClient()
        for call in [
            { _ = try await c.recognizedLicensePlates() },
            { try await c.setRecognizedLicensePlate("e1", to: "ABC") },
        ] as [@Sendable () async throws -> Void] {
            do {
                try await call()
                XCTFail("no error")
            } catch let e as FrigateUnsupported {
                XCTAssertEqual(e.minimumVersion, "0.16")
                XCTAssertTrue(
                    e.description.hasPrefix("frigate: recognized license plates need Frigate 0.16 or newer"),
                    e.description)
            }
        }
    }

    func testOtherCallsKeepPlain404() async throws {
        // These calls have been around since before 0.15, so a bare 404 stays a plain error.
        StubProtocol.reset { _ in .init(404, #"{"detail":"Not Found"}"#) }
        let c = try stubClient()
        await assertThrows(try await c.timeline()) { XCTAssertTrue($0.isNotFound) }
        await assertThrows(try await c.reviewSummary()) { XCTAssertTrue($0.isNotFound) }
    }
}
