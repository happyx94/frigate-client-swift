import Foundation
import FrigateKit
import XCTest

@testable import AlertExamples

final class AlertsToNtfyTests: XCTestCase {
    func watcher(publicURL: String? = nil) throws -> AlertWatcher {
        AlertWatcher(
            client: try client(), ntfy: Ntfy(url: ntfyURL, token: "tk", session: Fake.session()), publicURL: publicURL)
    }

    func testPrimeSkipsExistingThenSendsNewWithPicture() async throws {
        let t = now.timeIntervalSince1970
        let old = review("old", start: t - 100, end: t - 50)
        let list = Locked(json([old]))
        Fake.reset { req in
            switch (req.method, req.path) {
            case ("GET", "/api/review"): return (200, list.value)
            case ("GET", "/api/events/ev1/snapshot.jpg"): return (200, Data([0xff, 0xd8, 0xff]))
            case ("PUT", "/cams"): return (200, Data("{}".utf8))
            default: return (500, Data())
            }
        }
        var w = try watcher(publicURL: "https://nvr.example.com/")
        let first = await w.poll(now: now)
        XCTAssertNil(first.error)
        XCTAssertEqual(first.sent, [])
        XCTAssertEqual(w.seen?.keys.sorted(), ["old"])

        list.value = json([review("new", start: t - 5, end: nil, subLabels: ["Bob"], zones: ["porch"]), old])
        let second = await w.poll(now: now)
        XCTAssertNil(second.error)
        XCTAssertEqual(second.sent, ["new"])
        let put = try XCTUnwrap(Fake.requests.last { $0.method == "PUT" })
        XCTAssertEqual(put.header("Title"), "Bob, person on front_door")
        XCTAssertEqual(put.header("Message"), "Zones: porch")
        XCTAssertEqual(put.header("Filename"), "snapshot.jpg")
        XCTAssertEqual(put.header("Click"), "https://nvr.example.com/review?id=new")
        XCTAssertEqual(put.header("Authorization"), "Bearer tk")
        XCTAssertEqual(put.body, Data([0xff, 0xd8, 0xff]))
        let snap = try XCTUnwrap(Fake.requests.first { $0.path.hasSuffix("snapshot.jpg") })
        XCTAssertTrue(snap.url.query?.contains("height=480") ?? false)

        // Not sent twice.
        let third = await w.poll(now: now)
        XCTAssertEqual(third.sent, [])
    }

    func testNoClickLinkWithoutPublicURL() async throws {
        let t = now.timeIntervalSince1970
        Fake.reset { req in
            switch (req.method, req.path) {
            case ("GET", "/api/review"): return (200, json([review("a", start: t - 5, end: nil, detections: [])]))
            case ("POST", "/cams"): return (200, Data("{}".utf8))
            default: return (500, Data())
            }
        }
        var w = try watcher()
        w.seen = [:]
        let r = await w.poll(now: now)
        XCTAssertNil(r.error)
        XCTAssertEqual(r.sent, ["a"])
        let post = try XCTUnwrap(Fake.requests.last { $0.method == "POST" })
        XCTAssertNil(post.header("Click"))
        XCTAssertEqual(String(decoding: post.body, as: UTF8.self), "Detected on front_door")
    }

    func testPictureRefusedFallsBackToText() async throws {
        let t = now.timeIntervalSince1970
        Fake.reset { req in
            switch (req.method, req.path) {
            case ("GET", "/api/review"): return (200, json([review("a", start: t - 5, end: nil)]))
            case ("GET", "/api/events/ev1/snapshot.jpg"): return (200, Data([1, 2, 3]))
            case ("PUT", "/cams"): return (413, Data("too large".utf8))
            case ("POST", "/cams"): return (200, Data("{}".utf8))
            default: return (500, Data())
            }
        }
        var w = try watcher()
        w.seen = [:]
        let r = await w.poll(now: now)
        XCTAssertNil(r.error)
        XCTAssertEqual(r.sent, ["a"])
        XCTAssertEqual(Fake.requests.filter { $0.path == "/cams" }.map(\.method), ["PUT", "POST"])
    }

    func testSnapshotErrorsStillSendText() async throws {
        let t = now.timeIntervalSince1970
        for status in [404, 500] {
            Fake.reset { req in
                switch (req.method, req.path) {
                case ("GET", "/api/review"): return (200, json([review("a", start: t - 5, end: nil)]))
                case ("GET", "/api/events/ev1/snapshot.jpg"): return (status, Data(#"{"detail":"x"}"#.utf8))
                case ("POST", "/cams"): return (200, Data("{}".utf8))
                default: return (500, Data())
                }
            }
            let logged = Locked<[String]>([])
            var w = try watcher()
            w.logSnapshotError = { id, _ in logged.value.append(id) }
            w.seen = [:]
            let r = await w.poll(now: now)
            XCTAssertNil(r.error, "status \(status)")
            XCTAssertEqual(r.sent, ["a"])
            XCTAssertEqual(logged.value, status == 404 ? [] : ["a"])
            XCTAssertEqual(Fake.requests.filter { $0.path == "/cams" }.map(\.method), ["POST"])
        }
    }

    func testNtfyServerErrorKeepsAlertForNextRound() async throws {
        let t = now.timeIntervalSince1970
        let ntfyStatus = Locked(503)
        Fake.reset { req in
            switch (req.method, req.path) {
            case ("GET", "/api/review"): return (200, json([review("a", start: t - 5, end: nil, detections: [])]))
            case ("POST", "/cams"): return (ntfyStatus.value, Data())
            default: return (500, Data())
            }
        }
        var w = try watcher()
        w.seen = [:]
        let r1 = await w.poll(now: now)
        XCTAssertEqual(r1.sent, [])
        XCTAssertEqual((r1.error as? NtfyError)?.status, 503)
        ntfyStatus.value = 200
        let r2 = await w.poll(now: now)
        XCTAssertEqual(r2.sent, ["a"])
    }

    func testPictureServerErrorIsRetriedNotDowngraded() async throws {
        let t = now.timeIntervalSince1970
        Fake.reset { req in
            switch (req.method, req.path) {
            case ("GET", "/api/review"): return (200, json([review("a", start: t - 5, end: nil)]))
            case ("GET", "/api/events/ev1/snapshot.jpg"): return (200, Data([1]))
            case ("PUT", "/cams"): return (502, Data())
            default: return (200, Data())
            }
        }
        var w = try watcher()
        w.seen = [:]
        let r = await w.poll(now: now)
        XCTAssertEqual(r.sent, [])
        XCTAssertEqual((r.error as? NtfyError)?.status, 502)
        XCTAssertEqual(Fake.requests.filter { $0.path == "/cams" }.map(\.method), ["PUT"])
        XCTAssertEqual(w.seen, [:])
    }

    func testFirstPollPrimesAfterFrigateWasDown() async throws {
        let t = now.timeIntervalSince1970
        let up = Locked(false)
        Fake.reset { req in
            guard req.path == "/api/review" else { return (500, Data()) }
            return up.value ? (200, json([review("a", start: t - 5, end: nil)])) : (503, Data())
        }
        var w = try watcher()
        let r1 = await w.poll(now: now)
        XCTAssertNotNil(r1.error)
        XCTAssertNil(w.seen)
        up.value = true
        let r2 = await w.poll(now: now)
        XCTAssertNil(r2.error)
        XCTAssertEqual(r2.sent, [])
        XCTAssertEqual(w.seen?.keys.sorted(), ["a"])
        XCTAssertFalse(Fake.requests.contains { $0.path == "/cams" })
    }

    func testOldAlertsAreSkippedAndForgotten() async throws {
        let t = now.timeIntervalSince1970
        Fake.reset { req in
            switch (req.method, req.path) {
            case ("GET", "/api/review"): return (200, json([review("stale", start: t - 4000, end: t - 3900, detections: [])]))
            default: return (200, Data())
            }
        }
        var w = try watcher()
        w.seen = ["gone": Timestamp(t - 5000), "kept": Timestamp(t - 10)]
        let r = await w.poll(now: now)
        XCTAssertNil(r.error)
        XCTAssertEqual(r.sent, [])
        XCTAssertEqual(w.seen?.keys.sorted(), ["kept"])
        XCTAssertFalse(Fake.requests.contains { $0.path == "/cams" })
    }

    func testHeaderValue() {
        XCTAssertEqual(headerValue("person on porch"), "person on porch")
        XCTAssertEqual(headerValue("José"), "=?UTF-8?B?" + Data("José".utf8).base64EncodedString() + "?=")
        XCTAssertEqual(queryEscape("1.5-a b&c"), "1.5-a%20b%26c")
    }
}

final class Locked<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}
