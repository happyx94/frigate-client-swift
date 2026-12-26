import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import FrigateKit

final class ClientTests: XCTestCase {
    func testBaseURL() throws {
        XCTAssertEqual(try stubClient(base: "http://h:5000").baseURL.absoluteString, "http://h:5000/api")
        XCTAssertEqual(try stubClient(base: " https://h/nvr/ ").baseURL.absoluteString, "https://h/nvr/api")
        XCTAssertEqual(try stubClient(base: "http://h/api/?x=1#f").baseURL.absoluteString, "http://h/api")
        XCTAssertEqual(try stubClient(base: "HTTP://h").baseURL.absoluteString, "http://h/api")
        for bad in ["ftp://h", "h:5000", "http://", "http://u:p@h", "not a url", ""] {
            XCTAssertThrowsError(try stubClient(base: bad), bad)
        }
        for secret in ["ftp://u:hunter22@h", "http://u:hunter22@", "gopher://h/?token=hunter22", "http:// hunter22"] {
            XCTAssertThrowsError(try stubClient(base: secret)) { XCTAssertFalse("\($0)".contains("hunter22"), "\($0)") }
        }
        XCTAssertNoThrow(try FrigateClient("http://h", auth: .basic(user: "u", password: "pässword")))
        XCTAssertThrowsError(try FrigateClient("http://h", cookieName: ""))
        XCTAssertThrowsError(try FrigateClient("http://h", userAgent: "a\r\nX: y"))
        XCTAssertThrowsError(try FrigateClient("http://h", auth: .token("")))
        XCTAssertThrowsError(try FrigateClient("http://h", auth: .token("a\nb")))
        XCTAssertThrowsError(try FrigateClient("http://h", auth: .basic(user: "a:b", password: nil)))
    }

    func testURLHelper() throws {
        let c = try stubClient()
        XCTAssertEqual(
            try c.url("/events/a b?#", query: [("x", "1 2"), ("y", "a&b")]).absoluteString,
            "http://frigate.test:5000/api/events/a%20b%3F%23?x=1+2&y=a%26b")
        XCTAssertEqual(try c.url("version").absoluteString, "http://frigate.test:5000/api/version")
        XCTAssertEqual(try c.clipURL("a/b").absoluteString, "http://frigate.test:5000/api/events/a%2Fb/clip.mp4")
        XCTAssertEqual(
            try c.recordingClipURL(camera: "cam", start: Timestamp(1.5), end: Timestamp(20)).absoluteString,
            "http://frigate.test:5000/api/cam/start/1.5/end/20/clip.mp4")
        XCTAssertEqual(
            try c.snapshotURL("e", options: SnapshotOptions(crop: true, height: 100)).absoluteString,
            "http://frigate.test:5000/api/events/e/snapshot.jpg?crop=1&height=100")
    }

    func testOddPathsAndMethods() async throws {
        StubProtocol.reset { _ in .init(200, "{}") }
        let c = try stubClient()
        XCTAssertEqual(try c.url("/a[0]/x%zz").absoluteString, "http://frigate.test:5000/api/a%5B0%5D/x%25zz")
        _ = try await c.request("GET", "/x%zz")
        XCTAssertEqual(StubProtocol.requests.last?.path, "/api/x%25zz")
        for bad in ["GET\r\nX: y", "", "GE T"] {
            await assertThrows(try await c.request(bad, "/version"))
        }
        await assertThrows(try await c.recordingClip(camera: "cam", start: Timestamp(.nan), end: Timestamp(1)))
        XCTAssertThrowsError(try c.recordingClipURL(camera: "cam", start: Timestamp(1), end: Timestamp(.infinity)))
        XCTAssertEqual(StubProtocol.requests.count, 1)
    }

    func testCancellation() async throws {
        StubProtocol.reset { _ in
            Thread.sleep(forTimeInterval: 1)
            return .init(200, "1")
        }
        let c = try stubClient()
        let task = Task { try await c.version() }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("not cancelled")
        } catch is CancellationError {
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
    }

    func testDescriptionHidesSecrets() throws {
        let c = try FrigateClient("http://h", auth: .login(user: "viewer", password: "hunter22", token: "a.b.c"))
        for text in [c.description, String(reflecting: c), "\(FrigateClient.Auth.basic(user: "u", password: "hunter22"))"] {
            XCTAssertFalse(text.contains("hunter22"), text)
            XCTAssertFalse(text.contains("a.b.c"), text)
        }
        var dumped = ""
        dump(c, to: &dumped)
        dump(FrigateClient.Auth.token("a.b.c"), to: &dumped)
        XCTAssertFalse(dumped.contains("a.b.c") || dumped.contains("hunter22"), dumped)
        XCTAssertTrue(c.description.contains("viewer"))
    }

    func testEventsListAndFilters() async throws {
        let body = try fixture("events")
        StubProtocol.reset { _ in .init(200, body) }
        let c = try stubClient()
        var q = EventsQuery(cameras: ["cam_a", "cam_b"], labels: ["person"], after: Timestamp(1734567000.25), limit: 50)
        q.hasSnapshot = true
        let events = try await c.events(q)
        XCTAssertEqual(events.count, 2)
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.method, "GET")
        XCTAssertEqual(r.path, "/api/events")
        XCTAssertEqual(
            r.rawQuery,
            "cameras=cam_a%2Ccam_b&labels=person&after=1734567000.25&limit=50&has_snapshot=1&include_thumbnails=0")
        XCTAssertEqual(r.header("User-Agent"), "frigate-client-swift/\(FrigateClient.libraryVersion)")
        XCTAssertNil(r.header("Authorization"))
    }

    func testNullListAndNotFound() async throws {
        StubProtocol.reset { r in
            r.path == "/api/events" ? .init(200, "null") : .init(404, #"{"success":false,"message":"Event not found"}"#)
        }
        let c = try stubClient()
        let list = try await c.events()
        XCTAssertTrue(list.isEmpty)
        do {
            _ = try await c.event("nope")
            XCTFail("no error")
        } catch let e as FrigateError {
            XCTAssertTrue(e.isNotFound)
            XCTAssertEqual(e.description, "frigate: 404 Not Found: Event not found")
        }
    }

    func testIDsAreEscapedAndBadOnesRefused() async throws {
        StubProtocol.reset { _ in .init(200, #"{"id":"a/b c"}"#) }
        let c = try stubClient()
        let e = try await c.event("a/b c")
        XCTAssertEqual(e.id, "a/b c")
        XCTAssertEqual(StubProtocol.requests.first?.path, "/api/events/a%2Fb%20c")
        StubProtocol.reset { _ in ok }
        for bad in ["", ".", ".."] {
            await assertThrows(try await c.deleteEvent(bad)) { XCTAssertEqual($0, .invalidArgument("bad ID or name \(bad.debugDescription)")) }
            await assertThrows(try await c.latestFrame(camera: bad))
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testWrites() async throws {
        StubProtocol.reset { r in
            switch (r.method, r.path) {
            case ("POST", "/api/events/cam_a/doorbell/create"):
                return .init(200, #"{"success":true,"message":"created","event_id":"1.5-xyz"}"#)
            case ("DELETE", "/api/events/1.5-xyz"):
                return .init(200, #"{"success":false,"message":"Event is in progress"}"#)
            default:
                return ok
            }
        }
        let c = try stubClient()
        let id = try await c.createEvent(camera: "cam_a", label: "doorbell", options: ManualEventOptions(subLabel: "ring", open: true))
        XCTAssertEqual(id, "1.5-xyz")
        try await c.endEvent(id, at: Timestamp(3.25))
        try await c.setSubLabel(id, to: "Alice", score: 0.8)
        try await c.setDescription(id, to: "hi")
        try await c.unretainEvent(id)
        try await c.retainEvent(id)
        try await c.markReviewed(["r1", "r2"])
        await assertThrows(try await c.deleteEvent(id)) { XCTAssertEqual($0, .rejected("Event is in progress")) }
        await assertThrows(try await c.markUnreviewed([]))

        let rs = StubProtocol.requests
        XCTAssertEqual(rs.map(\.method), ["POST", "PUT", "POST", "POST", "DELETE", "POST", "POST", "DELETE"])
        XCTAssertEqual(rs[0].header("Content-Type"), "application/json")
        let create = rs[0].json
        XCTAssertEqual(create["include_recording"] as? Bool, true)
        XCTAssertEqual(create["sub_label"] as? String, "ring")
        XCTAssertTrue(create["duration"] is NSNull)
        XCTAssertEqual(rs[1].path, "/api/events/1.5-xyz/end")
        XCTAssertEqual(rs[1].json["end_time"] as? Double, 3.25)
        XCTAssertEqual(rs[2].json["subLabel"] as? String, "Alice")
        XCTAssertEqual(rs[2].json["subLabelScore"] as? Double, 0.8)
        XCTAssertEqual(rs[3].json["description"] as? String, "hi")
        XCTAssertEqual(rs[4].path, "/api/events/1.5-xyz/retain")
        XCTAssertEqual(rs[5].path, "/api/events/1.5-xyz/retain")
        XCTAssertEqual(rs[6].path, "/api/reviews/viewed")
        XCTAssertEqual(rs[6].json["ids"] as? [String], ["r1", "r2"])
        XCTAssertEqual(rs[6].json["reviewed"] as? Bool, true)

        StubProtocol.reset { _ in .init(200, #"{"success":true}"#) }
        await assertThrows(try await c.createEvent(camera: "c", label: "l")) {
            XCTAssertEqual($0, .rejected("create event: no event_id in the response"))
        }
        StubProtocol.reset { _ in .init(200, "") }
        try await c.retainEvent("x")
    }

    func testReviews() async throws {
        let body = try fixture("review")
        StubProtocol.reset { r in
            r.path == "/api/review" ? .init(200, body) : .init(200, #"{"id":"r9","camera":"c","severity":"alert"}"#)
        }
        let c = try stubClient()
        let items = try await c.reviews(ReviewsQuery(cameras: ["cam_a"], before: Timestamp(200000)))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(StubProtocol.requests[0].query["after"], "113600")
        let one = try await c.review("r9")
        XCTAssertEqual(one.severity, .alert)
        _ = try await c.review(forEvent: "e1")
        XCTAssertEqual(StubProtocol.requests.map(\.path), ["/api/review", "/api/review/r9", "/api/review/event/e1"])
    }

    func testRecordings() async throws {
        StubProtocol.reset { r in
            switch r.path {
            case "/api/cam/recordings":
                return .init(200, #"[{"id":"s1","start_time":10,"end_time":20,"duration":10,"segment_size":1.5,"motion":3,"objects":0}]"#)
            case "/api/cam/recordings/summary":
                return .init(200, #"[{"day":"2024-12-19","events":2,"hours":[{"hour":"00","events":2,"motion":5,"objects":1,"duration":3600}]}]"#)
            case "/api/recordings/summary":
                return .init(200, #"{"2024-12-20":true,"2024-12-18":true,"2024-12-19":false}"#)
            default:
                return .init(200, data: Data([0, 0, 0, 0x18]))
            }
        }
        let c = try stubClient()
        let recs = try await c.recordings(camera: "cam", before: Timestamp(10000))
        XCTAssertEqual(recs.first?.segmentSize, 1.5)
        XCTAssertEqual(StubProtocol.requests[0].rawQuery, "after=6400&before=10000")
        let start = Date().timeIntervalSince1970
        _ = try await c.recordings(camera: "cam")
        let q = StubProtocol.requests[1].query
        let before = try XCTUnwrap(Double(q["before"] ?? ""))
        XCTAssertEqual(before, start, accuracy: 5)
        XCTAssertEqual(try XCTUnwrap(Double(q["after"] ?? "")), before - 3600, accuracy: 0.001)

        let days = try await c.recordingsSummary(camera: "cam", timeZone: "America/Chicago")
        XCTAssertEqual(days.first?.hours.first?.duration, 3600)
        XCTAssertEqual(StubProtocol.requests[2].query["timezone"], "America/Chicago")
        let all = try await c.recordingDays()
        XCTAssertEqual(all, ["2024-12-18", "2024-12-20"])
        XCTAssertEqual(StubProtocol.requests[3].rawQuery, "cameras=all&timezone=utc")
        _ = try await c.recordingDays(cameras: ["a", "b"])
        XCTAssertEqual(StubProtocol.requests[4].query["cameras"], "a,b")
        let clip = try await c.recordingClip(camera: "cam", start: Timestamp(10), end: Timestamp(20.5))
        XCTAssertEqual(clip.count, 4)
        XCTAssertEqual(StubProtocol.requests[5].path, "/api/cam/start/10/end/20.5/clip.mp4")
    }

    func testMedia() async throws {
        StubProtocol.reset { _ in .init(200, data: Data([0xff, 0xd8, 0xff])) }
        let c = try stubClient()
        let opts = SnapshotOptions(boundingBox: false, timestamp: true, crop: true)
        let jpg = try await c.eventSnapshot("e", options: opts)
        XCTAssertEqual(jpg.prefix(2), Data([0xff, 0xd8]))
        _ = try await c.latestFrame(camera: "cam", options: opts)
        _ = try await c.eventThumbnail("e", format: .jpg)
        _ = try await c.eventClip("e")
        _ = try await c.reviewClip("r")
        let rs = StubProtocol.requests
        XCTAssertEqual(rs[0].path, "/api/events/e/snapshot.jpg")
        XCTAssertEqual(rs[0].rawQuery, "bbox=0&timestamp=1&crop=1")
        XCTAssertEqual(rs[1].path, "/api/cam/latest.jpg")
        XCTAssertEqual(rs[1].rawQuery, "bbox=0&timestamp=1")
        XCTAssertEqual(rs[2].path, "/api/events/e/thumbnail.jpg")
        XCTAssertEqual(rs[3].path, "/api/events/e/clip.mp4")
        XCTAssertEqual(rs[4].path, "/api/review/r/clip.mp4")
    }

    func testSystem() async throws {
        let stats = try fixture("stats")
        StubProtocol.reset { r in
            switch r.path {
            case "/api/version": return .init(200, #""0.18.4-e078001""#)
            case "/api/stats": return .init(200, stats)
            case "/api/config": return .init(200, #"{"cameras":{"z":{},"a":{"enabled":true}},"mqtt":{"enabled":false}}"#)
            default: return .init(404)
            }
        }
        let c = try stubClient()
        let v = try await c.version()
        XCTAssertEqual(v, "0.18.4-e078001")
        let s = try await c.stats()
        XCTAssertEqual(s.detectors.count, 1)
        let names = try await c.cameraNames()
        XCTAssertEqual(names, ["a", "z"])
        let cfg = try await c.config()
        XCTAssertEqual(cfg["mqtt"]?["enabled"]?.boolValue, false)
        StubProtocol.reset { _ in .init(200, "0.17.0\n") }
        let plain = try await c.version()
        XCTAssertEqual(plain, "0.17.0")
    }

    func testDecodeErrorNamesTheCall() async throws {
        StubProtocol.reset { _ in .init(200, #"{"service":{"uptime":"soon"}}"#) }
        let c = try stubClient()
        await assertThrows(try await c.stats()) { e in
            guard case .decode(let context, let message) = e else { return XCTFail("\(e)") }
            XCTAssertEqual(context, "GET /stats")
            XCTAssertTrue(message.contains("service.uptime"), message)
        }
    }

    func testErrorBodyIsCapped() async throws {
        let big = String(repeating: "x", count: 100_000)
        StubProtocol.reset { _ in .init(500, big) }
        let c = try stubClient()
        await assertThrows(try await c.stats()) { e in
            guard case .api(500, nil, let body) = e else { return XCTFail("\(e)") }
            XCTAssertEqual(body.count, 64 << 10)
        }
    }

    func testTokenAndBasicAuth() async throws {
        StubProtocol.reset { _ in .init(200, "1") }
        _ = try await stubClient(.token("t.o.k")).version()
        _ = try await stubClient(.basic(user: "user", password: "pass")).version()
        _ = try await stubClient(.basic(user: "user", password: nil)).version()
        XCTAssertEqual(
            StubProtocol.requests.map { $0.header("Authorization") ?? "" },
            ["Bearer t.o.k", "Basic dXNlcjpwYXNz", "Basic dXNlcjo="])
    }

    func testLoginOn401SharedBetweenTasks() async throws {
        StubProtocol.reset { r in
            if r.path == "/api/login" {
                Thread.sleep(forTimeInterval: 0.1)
                return .init(200, headers: ["Set-Cookie": "frigate_token=new.jwt.value; Path=/; HttpOnly; SameSite=lax"])
            }
            return r.header("Authorization") == "Bearer new.jwt.value"
                ? .init(200, "0.18.4") : .init(401, #"{"message":"unauthorized"}"#)
        }
        let c = try stubClient(.login(user: "viewer", password: "pw", token: "old.jwt.value"))
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 { group.addTask { try await c.version() } }
            for try await v in group { XCTAssertEqual(v, "0.18.4") }
        }
        XCTAssertEqual(c.token, "new.jwt.value")
        let logins = StubProtocol.requests.filter { $0.path == "/api/login" }
        XCTAssertEqual(logins.count, 1)
        XCTAssertEqual(logins.first?.json["user"] as? String, "viewer")
        XCTAssertEqual(logins.first?.json["password"] as? String, "pw")
        XCTAssertNil(logins.first?.header("Authorization"))
    }

    func testFailedLoginIsSharedAndReported() async throws {
        StubProtocol.reset { r in
            if r.path == "/api/login" {
                Thread.sleep(forTimeInterval: 0.1)
                return .init(401, #"{"message":"Login failed"}"#)
            }
            return .init(401)
        }
        let c = try stubClient(.login(user: "u", password: "bad"))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    await assertThrows(try await c.stats()) { e in
                        XCTAssertTrue(e.isUnauthorized)
                        XCTAssertEqual(e.description, "frigate: 401 Unauthorized: Login failed")
                    }
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(StubProtocol.requests.filter { $0.path == "/api/login" }.count, 1)
        // A later call tries again rather than reusing the old failure forever.
        await assertThrows(try await c.stats())
        XCTAssertEqual(StubProtocol.requests.filter { $0.path == "/api/login" }.count, 2)

        let plain = try stubClient()
        await assertThrows(try await plain.stats()) { XCTAssertTrue($0.isUnauthorized) }
    }

    func testLoginCookies() async throws {
        StubProtocol.reset { _ in .init(200, headers: ["Set-Cookie": "my_jwt=a.b.c; Path=/"]) }
        let c = try FrigateClient("http://frigate.test", session: StubProtocol.session(), cookieName: "my_jwt")
        let token = try await c.login(user: "u", password: "p")
        XCTAssertEqual(token, "a.b.c")
        XCTAssertEqual(c.token, "a.b.c")

        // Renamed cookie but default name configured: the only JWT-looking cookie wins.
        let d = try stubClient()
        let guessed = try await d.login(user: "u", password: "p")
        XCTAssertEqual(guessed, "a.b.c")

        StubProtocol.reset { _ in .init(200) }
        await assertThrows(try await d.login(user: "u", password: "p")) { XCTAssertEqual($0, .noToken) }
        StubProtocol.reset { _ in .init(200, headers: ["Set-Cookie": "other=plain; Path=/"]) }
        await assertThrows(try await d.login(user: "u", password: "p")) { XCTAssertEqual($0, .noToken) }
    }

    func testRequestWithResponse() async throws {
        StubProtocol.reset { _ in .init(201, #"{"ok":true}"#, headers: ["X-Test": "yes"]) }
        let (data, response) = try await stubClient().requestWithResponse("POST", "/things", json: .object([:]))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"ok":true}"#)
        XCTAssertEqual(response.statusCode, 201)
        XCTAssertEqual(response.value(forHTTPHeaderField: "X-Test"), "yes")
        XCTAssertEqual(StubProtocol.requests.first?.header("User-Agent"), "frigate-client-swift/\(FrigateClient.libraryVersion)")
    }

    func testBasePathPrefix() async throws {
        StubProtocol.reset { _ in .init(200, "0.18.4") }
        _ = try await stubClient(base: "http://frigate.test/nvr/").version()
        XCTAssertEqual(StubProtocol.requests.first?.path, "/nvr/api/version")
    }

    func testRedirectPolicy() throws {
        let d = SameOriginRedirects()
        let original = URL(string: "http://h:5000/api/stats")!
        var previous = URLRequest(url: original)
        previous.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        let same = d.follow(URLRequest(url: URL(string: "http://h:5000/api/v2")!), original: original, previous: previous)
        XCTAssertEqual(same?.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        for target in ["http://other:5000/api/stats", "http://h:5001/api/stats", "https://h:5000/api/stats"] {
            XCTAssertNil(d.follow(URLRequest(url: URL(string: target)!), original: original, previous: previous), target)
        }
        XCTAssertNotNil(
            d.follow(URLRequest(url: URL(string: "HTTP://H/x")!), original: URL(string: "http://h:80/")!, previous: nil))
    }
}

func assertThrows<T>(
    _ body: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line,
    _ check: (FrigateError) -> Void = { _ in }
) async {
    do {
        _ = try await body()
        XCTFail("no error", file: file, line: line)
    } catch let e as FrigateError {
        check(e)
    } catch {
        XCTFail("unexpected \(error)", file: file, line: line)
    }
}
