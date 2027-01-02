import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import FrigateKit

final class ExportCaseTests: XCTestCase {
    func decodeExport(_ json: String) throws -> Export {
        try JSONDecoder().decode(Export.self, from: Data(json.utf8))
    }

    func assertUnsupported<T>(
        _ body: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            _ = try await body()
            XCTFail("no error", file: file, line: line)
        } catch let e as FrigateUnsupported {
            XCTAssertTrue(e.description.contains("Frigate 0.18"), e.description, file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }

    func testExportCaseField() throws {
        for raw in [
            #"{"id":"x","export_case":"case1"}"#,
            #"{"id":"x","export_case":{"id":"case1","name":"n","created_at":"2026-12-28 10:00:00"}}"#,
            #"{"id":"x","export_case_id":"case1"}"#,
        ] {
            let e = try decodeExport(raw)
            XCTAssertEqual(e.id, "x", raw)
            XCTAssertEqual(e.caseID, "case1", raw)
        }
        let plain = try decodeExport(ExportTests.exportJSON("a_1"))
        XCTAssertNil(plain.caseID)
        XCTAssertEqual(plain.name, "Porch")
        XCTAssertEqual(plain.extra["export_case"], .null)
        XCTAssertEqual(Export(id: "x", caseID: "c1").caseID, "c1")
    }

    func testExportFallsBackToListOn500() async throws {
        StubProtocol.reset { r in
            switch r.path {
            case "/api/exports/in_case", "/api/exports/gone": return .init(500, "Internal Server Error")
            case "/api/exports":
                return .init(200, #"[{"id":"in_case","camera":"cam","export_case":"c1","in_progress":false}]"#)
            default: return .init(404, #"{"success":false,"message":"Export not found"}"#)
            }
        }
        let c = try stubClient()
        let e = try await c.export("in_case")
        XCTAssertEqual(e.caseID, "c1")
        await assertThrows(try await c.export("gone")) { XCTAssertEqual($0.status, 500) }
        // waitForExport goes through the same read.
        let w = try await c.waitForExport("in_case", interval: 0.01, timeout: 5)
        XCTAssertEqual(w.caseID, "c1")
    }

    func testFilteredExports() async throws {
        let all = """
            [{"id":"a","camera":"cam1","date":100,"export_case":"c1"},
            {"id":"b","camera":"cam2","date":200,"export_case":null},
            {"id":"c","camera":"cam1","date":300,"export_case":"c2"}]
            """
        // Like a server before 0.18, which ignores the filters.
        StubProtocol.reset { _ in .init(200, all) }
        let c = try stubClient()
        func ids(_ q: ExportsQuery) async throws -> String {
            try await c.exports(q).map(\.id).joined(separator: ",")
        }
        func lastQuery() -> String { StubProtocol.requests.last?.rawQuery ?? "" }
        var got = try await ids(ExportsQuery())
        XCTAssertEqual(got, "a,b,c")
        XCTAssertEqual(lastQuery(), "")
        got = try await ids(ExportsQuery(caseID: "c1"))
        XCTAssertEqual(got, "a")
        XCTAssertEqual(lastQuery(), "export_case_id=c1")
        got = try await ids(ExportsQuery(caseID: ExportsQuery.unassigned))
        XCTAssertEqual(got, "b")
        got = try await ids(ExportsQuery(cameras: ["cam1", "x"]))
        XCTAssertEqual(got, "a,c")
        XCTAssertEqual(lastQuery(), "cameras=cam1%2Cx")
        got = try await ids(ExportsQuery(after: Timestamp(200), before: Timestamp(300)))
        XCTAssertEqual(got, "b,c")
        XCTAssertEqual(lastQuery(), "start_date=200&end_date=300")
        for r in StubProtocol.requests { XCTAssertEqual(r.header("X-Cache-Bypass"), "1") }
    }

    func testExportCases() async throws {
        let caseJSON = #"{"id":"c1","name":"Porch","description":null,"created_at":1766900000.5,"updated_at":1766900001}"#
        StubProtocol.reset { r in
            switch r.method + " " + r.path {
            case "GET /api/cases": return .init(200, "[\(caseJSON)]")
            case "GET /api/cases/c1", "POST /api/cases": return .init(200, caseJSON)
            case "GET /api/cases/nope": return .init(404, #"{"success":false,"message":"Export case not found"}"#)
            default: return ok
            }
        }
        let c = try stubClient()
        let list = try await c.exportCases()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].name, "Porch")
        XCTAssertEqual(list[0].createdAt, Timestamp(1_766_900_000.5))
        XCTAssertNil(list[0].description)
        let one = try await c.exportCase("c1")
        XCTAssertEqual(one.id, "c1")
        await assertThrows(try await c.exportCase("nope")) { XCTAssertTrue($0.isNotFound) }
        _ = try await c.createExportCase(name: "Porch", description: "boxes")
        try await c.updateExportCase("c1", name: "Porch 2", description: "")
        try await c.deleteExportCase("c1")
        try await c.deleteExportCase("c1", deleteExports: true)
        try await c.assignExports(["a", "b"], to: "c1")
        try await c.unassignExports(["a"])

        let r = StubProtocol.requests
        let want: [(String, String, String)] = [
            ("GET", "/api/cases", ""), ("GET", "/api/cases/c1", ""), ("GET", "/api/cases/nope", ""),
            ("POST", "/api/cases", ""), ("PATCH", "/api/cases/c1", ""), ("DELETE", "/api/cases/c1", ""),
            ("DELETE", "/api/cases/c1", "delete_exports=true"), ("POST", "/api/exports/reassign", ""),
            ("POST", "/api/exports/reassign", ""),
        ]
        XCTAssertEqual(r.count, want.count)
        for (i, w) in want.enumerated() where i < r.count {
            XCTAssertEqual(r[i].method, w.0, "\(i)")
            XCTAssertEqual(r[i].path, w.1, "\(i)")
            XCTAssertEqual(r[i].rawQuery, w.2, "\(i)")
        }
        XCTAssertEqual(r[3].json as NSDictionary, ["name": "Porch", "description": "boxes"])
        XCTAssertEqual(r[4].json as NSDictionary, ["name": "Porch 2", "description": ""])
        XCTAssertTrue(r[5].body.isEmpty)
        XCTAssertEqual(r[7].json as NSDictionary, ["ids": ["a", "b"], "export_case_id": "c1"])
        XCTAssertEqual(r[8].json as NSDictionary, ["ids": ["a"], "export_case_id": NSNull()])

        // Argument checks happen before anything is sent.
        let n = StubProtocol.requests.count
        await assertThrows(try await c.updateExportCase("c1"))
        await assertThrows(try await c.updateExportCase("c1", name: ""))
        await assertThrows(try await c.assignExports([], to: "c1"))
        await assertThrows(try await c.assignExports([""], to: "c1"))
        await assertThrows(try await c.deleteExports([]))
        await assertThrows(try await c.deleteExportCase(""))
        await assertThrows(try await c.createExportCase(name: ""))
        XCTAssertEqual(StubProtocol.requests.count, n)
    }

    func testUnsupportedOnOlderServers() async throws {
        // A 0.17 server: no /cases route at all, and the 0.18 POST routes collide with GET /exports/{id}.
        StubProtocol.reset { r in
            if r.method == "POST" && r.path.hasPrefix("/api/exports/") {
                return .init(405, #"{"detail":"Method Not Allowed"}"#)
            }
            if r.path == "/api/version" { return .init(200, "0.17.1-abc") }
            return .init(404, #"{"detail":"Not Found"}"#)
        }
        let c = try stubClient()
        let (s, e) = (Timestamp(100), Timestamp(200))
        await assertUnsupported(try await c.exportCases())
        await assertUnsupported(try await c.exportCase("c1"))
        await assertUnsupported(try await c.createExportCase(name: "x"))
        await assertUnsupported(try await c.exportJobs())
        await assertUnsupported(try await c.startExports([BatchExportItem(camera: "cam", start: s, end: e)]))
        await assertUnsupported(
            try await c.startExport(camera: "cam", start: s, end: e, options: ExportOptions(caseID: "c1")))
        await assertUnsupported(try await c.assignExports(["a"], to: "c1"))
        await assertUnsupported(try await c.deleteExportCase("c1"))
        await assertUnsupported(try await c.updateExportCase("c1", name: "x"))
        await assertUnsupported(try await c.unassignExports(["a"]))
        // downloadExportCaseArchive uses a download task, which this stub can't serve on Linux; LiveServerTests
        // checks it against a server without the route.
        // The version check stops the single export before it is sent.
        XCTAssertFalse(StubProtocol.requests.contains { $0.path.hasPrefix("/api/export/cam") })
        XCTAssertEqual(
            FrigateUnsupported(feature: "export cases").description, "frigate: export cases need Frigate 0.18 or newer")
    }

    func testOnlyABareNotFoundMeansMissingRoute() async throws {
        let empty = FrigateError.api(status: 404, message: nil, body: Data())
        let html = FrigateError.api(status: 404, message: nil, body: Data("<html>nope</html>".utf8))
        let own = FrigateError.api(status: 404, message: "Export case not found", body: Data())
        let bare = FrigateError.api(status: 404, message: "Not Found", body: Data())
        let collide = FrigateError.api(status: 405, message: "Method Not Allowed", body: Data())
        XCTAssertFalse(FrigateClient.missingRoute(empty))
        XCTAssertFalse(FrigateClient.missingRoute(html))
        XCTAssertFalse(FrigateClient.missingRoute(own))
        XCTAssertTrue(FrigateClient.missingRoute(bare))
        XCTAssertTrue(FrigateClient.missingRoute(collide))
        // A proxy's empty 404 comes through as a plain not-found.
        StubProtocol.reset { _ in .init(404) }
        await assertThrows(try await stubClient().exportCases()) { XCTAssertTrue($0.isNotFound) }
    }

    func testDeleteExportsFallback() async throws {
        StubProtocol.reset { r in
            if r.method == "POST" { return .init(405, #"{"detail":"Method Not Allowed"}"#) }
            if r.path == "/api/export/bad" { return .init(404, #"{"success":false,"message":"Export not found."}"#) }
            return ok
        }
        await assertThrows(try await stubClient().deleteExports(["a", "bad", "c"])) { XCTAssertTrue($0.isNotFound) }
        XCTAssertEqual(
            StubProtocol.requests.map { "\($0.method) \($0.path)" },
            ["POST /api/exports/delete", "DELETE /api/export/a", "DELETE /api/export/bad"])
    }

    func testBulkCallsDropRepeatedIDs() async throws {
        StubProtocol.reset { _ in ok }
        let c = try stubClient()
        try await c.deleteExports(["b", "a", "b", "a"])
        try await c.assignExports(["x", "x", "y"], to: "c1")
        XCTAssertEqual(StubProtocol.requests.count, 2)
        XCTAssertEqual(StubProtocol.requests[0].json["ids"] as? [String], ["b", "a"])
        XCTAssertEqual(StubProtocol.requests[1].json["ids"] as? [String], ["x", "y"])
    }

    func testExportJobs() async throws {
        StubProtocol.reset { r in
            guard r.path == "/api/jobs/export", r.header("X-Cache-Bypass") == "1" else { return .init(400) }
            return .init(
                200,
                """
                [{"id":"cam_x","job_type":"export","status":"running","camera":"cam","name":null,\
                "export_case_id":"c1","request_start_time":100,"request_end_time":200,"start_time":150.5,\
                "end_time":null,"error_message":null,"results":null,"current_step":"encoding","progress_percent":42.5}]
                """)
        }
        let jobs = try await stubClient().exportJobs()
        XCTAssertEqual(jobs.count, 1)
        let j = jobs[0]
        XCTAssertEqual(j.status, "running")
        XCTAssertEqual(j.caseID, "c1")
        XCTAssertEqual(j.requestStart, Timestamp(100))
        XCTAssertEqual(j.requestEnd, Timestamp(200))
        XCTAssertEqual(j.progressPercent, 42.5)
        XCTAssertEqual(j.jobType, "export")
        XCTAssertTrue(j.endTime.isZero)
        XCTAssertNil(j.extra["job_type"])
        XCTAssertEqual(j.extra["results"], .null)
    }

    func testStartExportsSendsStreamOnlyWhenSet() async throws {
        StubProtocol.reset { _ in
            .init(202, #"{"export_case_id":null,"export_ids":["cam_a"],"results":[{"camera":"cam","export_id":"cam_a","success":true,"status":"queued","error":null,"item_index":0,"client_item_id":null}]}"#)
        }
        let c = try stubClient()
        let items = [BatchExportItem(camera: "cam", start: Timestamp(100), end: Timestamp(200))]
        _ = try await c.startExports(items, options: BatchExportOptions(stream: .auto))
        XCTAssertEqual(StubProtocol.requests[0].json["stream"] as? String, "auto")
        _ = try await c.startExports(items)
        XCTAssertNil(StubProtocol.requests[1].json["stream"])
    }

    func testStartExports() async throws {
        StubProtocol.reset { r in
            guard r.method == "POST", r.path == "/api/exports/batch" else { return .init(400) }
            return .init(
                202,
                """
                {"export_case_id":"newcase","export_ids":["cam_a"],"results":[
                {"camera":"cam","export_id":"cam_a","success":true,"status":"queued","error":null,"item_index":0,"client_item_id":"one"},
                {"camera":"cam","export_id":null,"success":false,"status":null,"error":"No recordings found for time range","item_index":1,"client_item_id":null}]}
                """)
        }
        let c = try stubClient()
        let items = [
            BatchExportItem(camera: "cam", start: Timestamp(100), end: Timestamp(160.5), name: "first", clientItemID: "one"),
            BatchExportItem(camera: "cam", start: Timestamp(1000), end: Timestamp(1060)),
        ]
        let res = try await c.startExports(
            items, options: BatchExportOptions(newCaseName: "Porch", newCaseDescription: "boxes"))
        XCTAssertEqual(res.caseID, "newcase")
        XCTAssertEqual(res.exportIDs, ["cam_a"])
        XCTAssertEqual(res.results.count, 2)
        XCTAssertTrue(res.results[0].success)
        XCTAssertEqual(res.results[0].clientItemID, "one")
        XCTAssertFalse(res.results[1].success)
        XCTAssertEqual(res.results[1].itemIndex, 1)
        XCTAssertNil(res.results[1].exportID)
        XCTAssertNotNil(res.results[1].error)
        let want: NSDictionary = [
            "items": [
                ["camera": "cam", "client_item_id": "one", "end_time": 160.5, "friendly_name": "first", "start_time": 100],
                ["camera": "cam", "end_time": 1060, "start_time": 1000],
            ],
            "new_case_name": "Porch", "new_case_description": "boxes",
        ]
        XCTAssertEqual(StubProtocol.requests[0].json as NSDictionary, want)

        // An existing case wins over a new one.
        _ = try await c.startExports(
            Array(items.prefix(1)), options: BatchExportOptions(caseID: "c1", newCaseName: "ignored"))
        let body = StubProtocol.requests[1].json
        XCTAssertEqual(body["export_case_id"] as? String, "c1")
        XCTAssertNil(body["new_case_name"])

        // Exactly the most Frigate takes goes through.
        _ = try await c.startExports(Array(repeating: items[1], count: FrigateClient.maxBatchExports))
        XCTAssertEqual((StubProtocol.requests.last?.json["items"] as? [Any])?.count, 50)

        let n = StubProtocol.requests.count
        let bad: [[BatchExportItem]] = [
            [],
            Array(repeating: items[1], count: FrigateClient.maxBatchExports + 1),
            [BatchExportItem(camera: "", start: Timestamp(100), end: Timestamp(200))],
            [BatchExportItem(camera: "cam", start: Timestamp(200), end: Timestamp(100))],
            [BatchExportItem(camera: "cam", start: Timestamp(0), end: Timestamp(100))],
        ]
        for b in bad {
            await assertThrows(try await c.startExports(b)) {
                guard case .invalidArgument = $0 else { return XCTFail("\($0)") }
                if b.count == 1 { XCTAssertTrue($0.description.contains("startExports item 0"), $0.description) }
            }
        }
        XCTAssertEqual(StubProtocol.requests.count, n)
    }

    func testStartExportWithCase() async throws {
        StubProtocol.reset { r in
            if r.path == "/api/version" { return .init(200, "0.18.4-abc") }
            return .init(200, #"{"success":true,"message":"Export queued.","export_id":"cam_q","status":"queued"}"#)
        }
        let id = try await stubClient().startExport(
            camera: "cam", start: Timestamp(100), end: Timestamp(200), options: ExportOptions(caseID: "c1"))
        XCTAssertEqual(id, "cam_q")
        XCTAssertEqual(StubProtocol.requests.last?.json["export_case_id"] as? String, "c1")
    }

    func testThumbnailAndArchive() async throws {
        StubProtocol.reset { r in
            switch r.path {
            case "/clips/export/a_1.webp": return .init(200, "RIFF0000WEBP")
            case "/api/cases/c1/download": return .init(200, "PK\u{3}\u{4}zip")
            default: return .init(404)
            }
        }
        let c = try stubClient()
        let e = try decodeExport(ExportTests.exportJSON("a_1"))
        XCTAssertEqual(c.exportThumbnailURL(e)?.absoluteString, "http://frigate.test:5000/clips/export/a_1.webp")
        let img = try await c.exportThumbnail(e)
        XCTAssertEqual(String(decoding: img, as: UTF8.self), "RIFF0000WEBP")
        // A path outside the media root still maps to the export thumbnail folder.
        XCTAssertEqual(
            c.exportThumbnailURL(Export(id: "x", thumbPath: "/elsewhere/x.webp"))?.absoluteString,
            "http://frigate.test:5000/clips/export/x.webp")
        XCTAssertEqual(
            c.exportThumbnailURL(Export(id: "x", thumbPath: "/media/frigate/clips/../../etc/x.webp"))?.absoluteString,
            "http://frigate.test:5000/clips/export/x.webp")
        XCTAssertEqual(
            c.exportThumbnailURL(Export(id: "x", thumbPath: "/media/frigate/clips/tmp/../export//x.jpg"))?.absoluteString,
            "http://frigate.test:5000/clips/export/x.jpg")
        XCTAssertNil(c.exportThumbnailURL(Export(id: "x", thumbPath: "/media/frigate/clips/..")))
        XCTAssertNil(c.exportThumbnailURL(Export(id: "x")))
        XCTAssertNil(c.exportThumbnailURL(Export(id: "x", thumbPath: "/")))
        await assertThrows(try await c.exportThumbnail(Export(id: "x"))) {
            guard case .invalidArgument = $0 else { return XCTFail("\($0)") }
        }

        XCTAssertEqual(try c.exportCaseArchiveURL("c1").absoluteString, "http://frigate.test:5000/api/cases/c1/download")
        // The zip download itself runs against the local test server in LiveServerTests.testDownloadExport.
    }

    func testThumbnailIsCapped() async throws {
        StubProtocol.reset { _ in .init(200, String(repeating: "x", count: 2048)) }
        let c = try FrigateClient("http://frigate.test:5000", session: StubProtocol.session(), maxResponseSize: 1024)
        do {
            _ = try await c.exportThumbnail(Export(id: "x", thumbPath: "/media/frigate/clips/export/x.webp"))
            XCTFail("no error")
        } catch is ResponseTooLarge {}
    }
}
