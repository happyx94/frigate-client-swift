import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import FrigateKit

final class ExportTests: XCTestCase {
    static func exportJSON(_ id: String, inProgress: Bool = false) -> String {
        """
        {"id":"\(id)","camera":"front door","name":"Porch","date":1700000000,\
        "video_path":"/media/frigate/exports/\(id).mp4","thumb_path":"/media/frigate/clips/export/\(id).webp",\
        "in_progress":\(inProgress),"export_case":null}
        """
    }

    static let missing = StubProtocol.Reply(404, #"{"success":false,"message":"Export not found"}"#)

    func testListAndGetSkipTheCache() async throws {
        StubProtocol.reset { r in
            switch r.path {
            case "/api/exports": return .init(200, "[\(Self.exportJSON("a_1"))]")
            case "/api/exports/a_1": return .init(200, Self.exportJSON("a_1", inProgress: true))
            default: return Self.missing
            }
        }
        let c = try stubClient()
        let list = try await c.exports()
        XCTAssertEqual(list.map(\.id), ["a_1"])
        XCTAssertEqual(list[0].camera, "front door")
        XCTAssertEqual(list[0].date, Timestamp(1_700_000_000))
        XCTAssertEqual(list[0].videoPath, "/media/frigate/exports/a_1.mp4")
        XCTAssertEqual(list[0].extra["export_case"], .null)
        let one = try await c.export("a_1")
        XCTAssertTrue(one.inProgress)
        await assertThrows(try await c.export("nope")) { XCTAssertTrue($0.isNotFound) }
        // Frigate's nginx caches JSON GETs for 5 s; export reads skip it.
        for r in StubProtocol.requests { XCTAssertEqual(r.header("X-Cache-Bypass"), "1", r.path) }
    }

    func testStartExport() async throws {
        StubProtocol.reset { _ in
            .init(202, #"{"success":true,"message":"Export queued.","export_id":"front_door_abc123","status":"queued"}"#)
        }
        let c = try stubClient()
        let id = try await c.startExport(
            camera: "front door", start: Timestamp(1_700_000_000), end: Timestamp(1_700_000_030.5),
            options: ExportOptions(name: "Porch", preview: true))
        XCTAssertEqual(id, "front_door_abc123")
        let r = StubProtocol.requests[0]
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/api/export/front%20door/start/1700000000.0/end/1700000030.5")
        XCTAssertEqual(r.json["source"] as? String, "preview")
        XCTAssertEqual(r.json["name"] as? String, "Porch")
        XCTAssertNil(r.json["playback"])
    }

    func testStartExportSendsStreamOnlyWhenSet() async throws {
        StubProtocol.reset { _ in
            .init(202, #"{"success":true,"message":"Export queued.","export_id":"cam_s","status":"queued"}"#)
        }
        let c = try stubClient()
        let (s, e) = (Timestamp(100), Timestamp(200))
        _ = try await c.startExport(camera: "cam", start: s, end: e, options: ExportOptions(stream: .sub))
        XCTAssertEqual(StubProtocol.requests[0].json as NSDictionary, ["source": "recordings", "stream": "sub"])
        // Left out when not set, so older servers get the same body as before.
        _ = try await c.startExport(camera: "cam", start: s, end: e, options: ExportOptions(name: "x"))
        XCTAssertNil(StubProtocol.requests[1].json["stream"])
        // The custom endpoint used for timelapses takes no stream.
        _ = try await c.startExport(
            camera: "cam", start: s, end: e, options: ExportOptions(timelapse: true, stream: .main))
        XCTAssertTrue(StubProtocol.requests[2].path.hasPrefix("/api/export/custom/"))
        XCTAssertNil(StubProtocol.requests[2].json["stream"])
    }

    func testStartExportChecksRange() async throws {
        StubProtocol.reset { _ in .init(200, #"{"success":true,"export_id":"x"}"#) }
        let c = try stubClient()
        let s = Timestamp(1_700_000_000)
        let bad: [(Timestamp, Timestamp)] = [
            (s, s), (s + 5, s), (Timestamp(0), s), (Timestamp(-1), s), (s, Timestamp(253_402_300_800)),
            (Timestamp(.nan), s), (s, Timestamp(.infinity)),
        ]
        for (a, b) in bad {
            await assertThrows(try await c.startExport(camera: "cam", start: a, end: b)) {
                guard case .invalidArgument = $0 else { return XCTFail("\($0)") }
            }
        }
        XCTAssertEqual(StubProtocol.requests.count, 0)
    }

    func testStartExportErrors() async throws {
        StubProtocol.reset { r in
            r.path.hasPrefix("/api/export/cam/")
                ? .init(400, #"{"success":false,"message":"No recordings found for time range"}"#)
                : .init(200, #"{"success":true}"#)
        }
        let c = try stubClient()
        let (s, e) = (Timestamp(1_700_000_000), Timestamp(1_700_000_030))
        await assertThrows(try await c.startExport(camera: "cam", start: s, end: e)) {
            XCTAssertEqual($0.status, 400)
            XCTAssertTrue($0.description.contains("No recordings"))
        }
        await assertThrows(try await c.startExport(camera: "odd", start: s, end: e)) {
            guard case .rejected = $0 else { return XCTFail("\($0)") }
        }
    }

    func testTimelapseCustomAndFallback() async throws {
        StubProtocol.reset { r in
            switch r.path {
            case "/api/export/custom/new/start/1700000000/end/1700000030":
                return .init(202, #"{"success":true,"export_id":"new_x"}"#)
            case "/api/export/old/start/1700000000/end/1700000030":
                return .init(200, #"{"success":true,"export_id":"old_y"}"#)
            case "/api/export/custom/nocam/start/1700000000/end/1700000030":
                return .init(404, #"{"success":false,"message":"nocam is not a valid camera."}"#)
            default:
                return .init(404, #"{"detail":"Not Found"}"#)
            }
        }
        let c = try stubClient()
        let (s, e) = (Timestamp(1_700_000_000), Timestamp(1_700_000_030))
        let tl = ExportOptions(timelapse: true)
        let a = try await c.startExport(camera: "new", start: s, end: e, options: tl)
        XCTAssertEqual(a, "new_x")
        XCTAssertNil(StubProtocol.requests[0].json["playback"])
        let b = try await c.startExport(camera: "old", start: s, end: e, options: tl)
        XCTAssertEqual(b, "old_y")
        XCTAssertEqual(StubProtocol.requests[2].json["playback"] as? String, "timelapse_25x")
        // Frigate's own 404 is an answer, not a missing route.
        await assertThrows(try await c.startExport(camera: "nocam", start: s, end: e, options: tl)) {
            XCTAssertTrue($0.isNotFound)
        }
        XCTAssertEqual(StubProtocol.requests.count, 4)
    }

    func testWaitThroughQueuedAndRunning() async throws {
        let calls = Locked(0)
        StubProtocol.reset { r in
            if r.path == "/api/jobs/export/cam_q" { return .init(200, #"{"id":"cam_q","status":"queued"}"#) }
            let n = calls.withLock { n -> Int in
                n += 1
                return n
            }
            switch n {
            case 1: return Self.missing
            case 2: return .init(200, Self.exportJSON("cam_q", inProgress: true))
            default: return .init(200, Self.exportJSON("cam_q"))
            }
        }
        let e = try await stubClient().waitForExport("cam_q", interval: 0.01, timeout: 10)
        XCTAssertFalse(e.inProgress)
        XCTAssertEqual(calls.withLock { $0 }, 3)
    }

    func testWaitReportsFailedJob() async throws {
        StubProtocol.reset { r in
            r.path.hasPrefix("/api/jobs/")
                ? .init(200, #"{"id":"cam_f","status":"failed","error_message":"ffmpeg exited"}"#) : Self.missing
        }
        do {
            _ = try await stubClient().waitForExport("cam_f", interval: 0.01)
            XCTFail("no error")
        } catch let e as ExportFailed {
            XCTAssertEqual(e, ExportFailed(id: "cam_f", status: "failed", message: "ffmpeg exited"))
            XCTAssertEqual(e.description, "frigate: export cam_f failed: ffmpeg exited")
        }
    }

    func testWaitAfterSuccessfulJobRethrowsNotFound() async throws {
        StubProtocol.reset { r in
            r.path.hasPrefix("/api/jobs/") ? .init(200, #"{"id":"cam_d","status":"success"}"#) : Self.missing
        }
        await assertThrows(try await stubClient().waitForExport("cam_d", interval: 0.01, timeout: 5)) {
            XCTAssertTrue($0.isNotFound)
        }
    }

    func testWaitEndsWhenNeitherExportNorJobExists() async throws {
        StubProtocol.reset { r in
            r.path.hasPrefix("/api/jobs/") ? .init(404, #"{"success":false,"message":"Job not found"}"#) : Self.missing
        }
        await assertThrows(try await stubClient().waitForExport("cam_gone", interval: 0.01)) {
            XCTAssertTrue($0.isNotFound)
            XCTAssertTrue($0.description.contains("Export not found"), $0.description)
        }
        XCTAssertEqual(ExportTimedOut(id: "x", timeout: 5).description, "frigate: export x was not done after 5 s")
        XCTAssertEqual(ExportTimedOut(id: "x", timeout: 0.5).description, "frigate: export x was not done after 0.5 s")
    }

    func testWaitTimesOutAndCancels() async throws {
        StubProtocol.reset { r in
            // Older servers have no jobs API: a missing export keeps the wait going.
            r.path == "/api/exports/cam_old" ? Self.missing : .init(200, Self.exportJSON("cam_s", inProgress: true))
        }
        let c = try stubClient()
        for id in ["cam_s", "cam_old"] {
            do {
                _ = try await c.waitForExport(id, interval: 0.01, timeout: 0.2)
                XCTFail("no error")
            } catch let e as ExportTimedOut {
                XCTAssertEqual(e.id, id)
            }
        }
        let task = Task { try await c.waitForExport("cam_s", interval: 60) }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let started = Date()
        do {
            _ = try await task.value
            XCTFail("no error")
        } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testRenameByVersion() async throws {
        let version = Locked("0.18.4-1a2b3c")
        StubProtocol.reset { r in
            r.path == "/api/version" ? .init(200, version.withLock { $0 }) : .init(200, #"{"success":true}"#)
        }
        let c = try stubClient()
        try await c.renameExport("cam_1", to: "New name")
        XCTAssertEqual(StubProtocol.requests[1].method, "PATCH")
        XCTAssertEqual(StubProtocol.requests[1].path, "/api/export/cam_1/rename")
        XCTAssertEqual(StubProtocol.requests[1].json["name"] as? String, "New name")
        version.withLock { $0 = "0.15.2-abc" }
        try await c.renameExport("cam_1", to: "New name")
        XCTAssertEqual(StubProtocol.requests[3].path, "/api/export/cam_1/New%20name")
        await assertThrows(try await c.renameExport("cam_1", to: "a/b"))
        XCTAssertEqual(StubProtocol.requests.count, 5)
        await assertThrows(try await c.renameExport("cam_1", to: ""))
        XCTAssertTrue(FrigateClient.versionBefore("v0.15.0", 0, 16))
        XCTAssertFalse(FrigateClient.versionBefore("1.0.0", 0, 16))
        XCTAssertFalse(FrigateClient.versionBefore("dev", 0, 16))
    }

    func testDeleteFallsBackOn405() async throws {
        StubProtocol.reset { r in
            if r.method == "DELETE" { return .init(200, #"{"success":true}"#) }
            switch (r.json["ids"] as? [String])?.first {
            case "old_1": return .init(405, #"{"detail":"Method Not Allowed"}"#)
            case "busy": return .init(400, #"{"success":false,"message":"Export busy is still in progress"}"#)
            default: return .init(200, #"{"success":true}"#)
            }
        }
        let c = try stubClient()
        try await c.deleteExport("new_1")
        XCTAssertEqual(StubProtocol.requests[0].path, "/api/exports/delete")
        try await c.deleteExport("old_1")
        XCTAssertEqual(StubProtocol.requests[2].method, "DELETE")
        XCTAssertEqual(StubProtocol.requests[2].path, "/api/export/old_1")
        await assertThrows(try await c.deleteExport("busy")) { XCTAssertEqual($0.status, 400) }
    }

    func testVideoURL() throws {
        let c = try stubClient(base: "https://h/nvr")
        let e = Export(id: "cam_v", videoPath: "/media/frigate/exports/cam_v.mp4")
        XCTAssertEqual(try c.exportVideoURL(e).absoluteString, "https://h/nvr/exports/cam_v.mp4")
        XCTAssertThrowsError(try c.exportVideoURL(Export(id: "n")))
        XCTAssertThrowsError(try c.exportVideoURL(Export(id: "n", videoPath: "/media/..")))
    }
}
