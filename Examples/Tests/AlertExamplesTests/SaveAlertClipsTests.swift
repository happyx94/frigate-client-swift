import Foundation
import FrigateKit
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import AlertExamples

final class SaveAlertClipsTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("clips-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    /// URLProtocol can't serve download tasks on Linux, so clips come from the fake through a data request, the way
    /// the real download gets them.
    let fakeDownload: @Sendable (URL, URL) async throws -> Void = { url, file in
        let (data, response) = try await Fake.session().data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw FrigateError.api(status: status, message: nil, body: data) }
        try data.write(to: file)
    }

    func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    func testSavesFinishedSkipsRecentAndInProgress() async throws {
        let t = now.timeIntervalSince1970
        Fake.reset { req in
            switch (req.method, req.path) {
            case ("GET", "/api/review"):
                return (200, json([
                    review("going", start: t - 30, end: nil),
                    review("just-ended", start: t - 100, end: t - 60),
                    review("done", start: 1_799_999_000, end: t - 600),
                    review("gone", start: t - 2000, end: t - 1900, camera: "back yard"),
                    review("off", start: t - 2500, end: t - 2400, camera: "garage"),
                    review("lost", start: t - 2700, end: t - 2650, camera: "garage"),
                    review("broken", start: t - 3000, end: t - 2900),
                ]))
            case ("GET", let p) where p.hasPrefix("/api/front_door/start/1799999000"): return (200, Data("mp4".utf8))
            case ("GET", let p) where p.hasPrefix("/api/back yard/start/1799998000") || p.hasPrefix("/api/back%20yard/start/1799998000"):
                return (400, Data(#"{"message":"No recordings found for the specified time range"}"#.utf8))
            case ("GET", let p) where p.hasPrefix("/api/garage/start/1799997500"):
                return (400, Data(#"{"message":"No recordings found for the specified time range"}"#.utf8))
            case ("GET", let p) where p.hasPrefix("/api/garage/start/1799997300"):
                // No Frigate version answers 404 for an empty range: a wrong URL or proxy, so a failure.
                return (404, Data(#"{"detail":"Not Found"}"#.utf8))
            case ("GET", let p) where p.hasPrefix("/api/front_door/start/1799997000"):
                return (500, Data(#"{"detail":"oops"}"#.utf8))
            case ("POST", "/api/reviews/viewed"): return (200, Data(#"{"success":true}"#.utf8))
            default: return (418, Data())
            }
        }
        let res = try await saveAlertClips(
            client: try client(), to: dir, options: SaveOptions(markReviewed: true, now: now), download: fakeDownload)
        XCTAssertEqual(res.saved, ["done"], "\(res.failed)")
        XCTAssertEqual(res.noRecording, ["gone", "off"])
        XCTAssertEqual(res.failed.map(\.id), ["lost", "broken"])
        XCTAssertNil(res.markError)
        XCTAssertEqual(res.exitCode, 1)
        XCTAssertFalse(res.truncated)
        XCTAssertEqual(files(), ["front_door_2027-01-15T07-43-20Z_done.mp4"])
        if let f = files().first { XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(f)), Data("mp4".utf8)) }
        let paths = Fake.requests.map(\.path)
        XCTAssertFalse(paths.contains { $0.contains("/start/1799999970") || $0.contains("/start/1799999900") })
        let list = try XCTUnwrap(Fake.requests.first { $0.path == "/api/review" })
        XCTAssertEqual(list.url.query?.contains("severity=alert"), true)
        XCTAssertEqual(list.url.query?.contains("limit=1000"), true)
        let mark = try XCTUnwrap(Fake.requests.first { $0.method == "POST" })
        XCTAssertTrue(String(decoding: mark.body, as: UTF8.self).contains("done"))

        // Second run: already there, nothing downloaded or marked.
        let before = Fake.requests.count
        let again = try await saveAlertClips(
            client: try client(), to: dir, options: SaveOptions(markReviewed: true, now: now), download: fakeDownload)
        XCTAssertEqual(again.saved, [])
        XCTAssertEqual(again.skipped, ["done"])
        XCTAssertFalse(Fake.requests.dropFirst(before).contains { $0.path.hasPrefix("/api/front_door/start/1799999000") })
        XCTAssertFalse(Fake.requests.dropFirst(before).contains { $0.method == "POST" })
    }

    func testMarkFailureIsReported() async throws {
        let t = now.timeIntervalSince1970
        Fake.reset { req in
            switch (req.method, req.path) {
            case ("GET", "/api/review"): return (200, json([review("done", start: t - 900, end: t - 600)]))
            case ("GET", let p) where p.hasPrefix("/api/front_door/start/1799999100") && p.hasSuffix("/clip.mp4"): return (200, Data("mp4".utf8))
            default: return (500, Data(#"{"detail":"x"}"#.utf8))
            }
        }
        let res = try await saveAlertClips(
            client: try client(), to: dir, options: SaveOptions(markReviewed: true, now: now), download: fakeDownload)
        XCTAssertEqual(res.saved, ["done"])
        XCTAssertNotNil(res.markError)
        XCTAssertEqual(res.exitCode, 1)
    }

    func testCleanRunExitsZeroAndTruncationIsReported() async throws {
        let t = now.timeIntervalSince1970
        let many = (0..<1000).map { review("r\($0)", start: t - 100, end: nil) }
        let body = json(many)
        Fake.reset { req in req.path == "/api/review" ? (200, body) : (500, Data()) }
        let res = try await saveAlertClips(
            client: try client(), to: dir, options: SaveOptions(now: now), download: fakeDownload)
        XCTAssertTrue(res.truncated)
        XCTAssertEqual(res.saved, [])
        XCTAssertEqual(res.exitCode, 0)
    }

    /// The exact recordings clip path for an alert, widened to whole seconds as Frigate 0.14 needs. URL.path is
    /// decoded, so a camera with a space shows up as a space.
    func clipPath(_ camera: String, _ start: Double, _ end: Double) -> String {
        "/api/\(camera)/start/\(Int(start.rounded(.down)))/end/\(Int(end.rounded(.up)))/clip.mp4"
    }

    /// Frigate 0.15 and 0.16 send an empty 200 when nothing was recorded, 0.14 a 500 with "Could not create clip".
    /// Both are no recording; any other 500 still fails. The fake only answers the exact clip paths it expects, so a
    /// path or time format bug fails the run instead of passing as no recording.
    func testOlderFrigateEmptyRangeIsNoRecording() async throws {
        let t = now.timeIntervalSince1970
        let expected: [String: (Int, Data)] = [
            clipPath("front_door", t - 900, t - 890): (200, Data()),
            clipPath("front_door", t - 800, t - 790):
                (500, Data(#"{"success":false,"message":"Could not create clip from recordings"}"#.utf8)),
            clipPath("front_door", t - 700, t - 690): (500, Data(#"{"detail":"Internal Server Error"}"#.utf8)),
            clipPath("side yard", t - 600.123456, t - 590.25): (200, Data("mp4".utf8)),
        ]
        Fake.reset { req in
            if req.method == "GET" && req.path == "/api/review" {
                return (200, json([
                    review("v15", start: t - 900, end: t - 890),
                    review("v14", start: t - 800, end: t - 790),
                    review("broke", start: t - 700, end: t - 690),
                    review("side", start: t - 600.123456, end: t - 590.25, camera: "side yard"),
                    review("zero", start: t - 500, end: t - 500),
                ]))
            }
            return expected[req.path] ?? (418, Data("unexpected clip path".utf8))
        }
        let res = try await saveAlertClips(
            client: try client(), to: dir, options: SaveOptions(now: now), download: fakeDownload)
        XCTAssertEqual(res.saved, ["side"], "\(res.failed)")
        XCTAssertEqual(res.noRecording, ["v15", "v14", "zero"])
        XCTAssertEqual(res.failed.map(\.id), ["broke"])
        XCTAssertEqual(res.exitCode, 1)
        // Only the saved clip is left: no empty file under a final name, no staged leftovers.
        let left = files()
        XCTAssertEqual(left.count, 1, "\(left)")
        XCTAssertTrue(left.first.map { $0.hasPrefix("side_yard_") && $0.hasSuffix("_side.mp4") } ?? false, "\(left)")
        let clips = Fake.requests.map(\.path).filter { $0.hasSuffix("/clip.mp4") }
        XCTAssertEqual(Set(clips), Set(expected.keys))
        XCTAssertEqual(clips.count, 4, "the zero length alert must not be fetched")

        // Second run: the empty one is tried again rather than skipped, since no file was left behind.
        let again = try await saveAlertClips(
            client: try client(), to: dir, options: SaveOptions(now: now), download: fakeDownload)
        XCTAssertEqual(again.skipped, ["side"])
        XCTAssertEqual(again.noRecording, ["v15", "v14", "zero"])
        XCTAssertEqual(again.saved, [])
        XCTAssertEqual(again.failed.map(\.id), ["broke"])
        XCTAssertEqual(files(), left)
    }

    func testIsNoRecording() {
        XCTAssertTrue(isNoRecording(.api(status: 400, message: nil, body: Data())))
        XCTAssertTrue(isNoRecording(.api(status: 500, message: "Could not create clip from recordings", body: Data())))
        XCTAssertTrue(isNoRecording(.api(status: 500, message: nil, body: Data(#"{"message":"Could not create clip from recordings"}"#.utf8))))
        // Some versions put the text in the body under a key the library doesn't read as the message.
        XCTAssertTrue(isNoRecording(.api(status: 500, message: "Internal Server Error", body: Data(#"{"detail":"Could not create clip from recordings"}"#.utf8))))
        XCTAssertFalse(isNoRecording(.api(status: 404, message: nil, body: Data())))
        XCTAssertFalse(isNoRecording(.api(status: 404, message: nil, body: Data(#"{"detail":"Not Found"}"#.utf8))))
        XCTAssertFalse(isNoRecording(.api(status: 500, message: "oops", body: Data())))
        XCTAssertFalse(isNoRecording(.api(status: 502, message: nil, body: Data())))
        XCTAssertFalse(isNoRecording(.invalidArgument("x")))
    }

    func testFileNameIsSafe() throws {
        let data = json(review("1.5-a/b", start: 0, end: 1, camera: "back yard:2"))
        let r = try JSONDecoder().decode(ReviewSegment.self, from: data)
        XCTAssertEqual(clipFileName(r), "back_yard_2_1970-01-01T00-00-00Z_1.5-a_b.mp4")
    }
}
