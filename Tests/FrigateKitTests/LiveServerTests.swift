import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import FrigateKit

/// Runs against scripts/test_server.py, which CI starts on 8091 and 8092. Skips without TEST_SERVER, and fails
/// instead when TEST_SERVER_REQUIRED is set.
final class LiveServerTests: XCTestCase {
    func server() throws -> String {
        guard let v = ProcessInfo.processInfo.environment["TEST_SERVER"], !v.isEmpty else {
            if ProcessInfo.processInfo.environment["TEST_SERVER_REQUIRED"] != nil {
                XCTFail("TEST_SERVER not set but TEST_SERVER_REQUIRED is")
            }
            throw XCTSkip("TEST_SERVER not set")
        }
        return v
    }

    func testSameOriginRedirectKeepsToken() async throws {
        let c = try FrigateClient(try server(), auth: .token("t.o.k"))
        let echo = try await c.getJSON("/same", as: JSONValue.self)
        XCTAssertEqual(echo["auth"]?.stringValue, "Bearer t.o.k")
    }

    func testRelativeRedirectBehindPathPrefix() async throws {
        // A relative Location resolves against the request URL, not the server root (Linux and Android used to
        // send this to /echo).
        let c = try FrigateClient(try server() + "/sub", auth: .token("t.o.k"))
        let echo = try await c.getJSON("/rel", as: JSONValue.self)
        XCTAssertEqual(echo["path"]?.stringValue, "/sub/api/echo")
        XCTAssertEqual(echo["auth"]?.stringValue, "Bearer t.o.k")
    }

    func testCrossOriginRedirectIsNotFollowed() async throws {
        let base = try server()
        let c = try FrigateClient(base, auth: .token("t.o.k"))
        await assertThrows(try await c.request("GET", "/cross")) { XCTAssertEqual($0.status, 307) }
        let other = try FrigateClient(base.replacingOccurrences(of: ":8091", with: ":8092"))
        let hits = try await other.getJSON("/hits", as: Int.self)
        XCTAssertEqual(hits, 0)
    }

    func testDownloadToFile() async throws {
        let c = try FrigateClient(try server(), auth: .token("t.o.k"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("clip.mp4")
        try Data("old".utf8).write(to: dest)
        try await c.download(c.url("/file/300000.bin"), to: dest)
        XCTAssertEqual(try Data(contentsOf: dest), Data((0..<300_000).map { UInt8($0 % 251) }))

        await assertThrows(try await c.download(c.url("/missing.bin"), to: dest)) {
            XCTAssertEqual($0.description, "frigate: 404 Not Found: Clip not found")
        }
        let anon = try FrigateClient(try server())
        await assertThrows(try await anon.download(anon.url("/file/10.bin"), to: dest)) {
            XCTAssertTrue($0.isUnauthorized)
        }
        await assertThrows(try await c.download(URL(string: "http://elsewhere.test/api/file/1.bin")!, to: dest))
        await assertThrows(try await c.download(URL(string: "\(try server())/apix/file/1.bin")!, to: dest))
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(left, ["clip.mp4"])
    }

    func testDownloadExport() async throws {
        let c = try FrigateClient(try server(), auth: .token("t.o.k"), maxResponseSize: 1000)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("export.mp4")
        let e = Export(id: "cam_x", videoPath: "/media/frigate/exports/200000.mp4")
        XCTAssertEqual(try c.exportVideoURL(e).absoluteString, "\(try server())/exports/200000.mp4")
        try await c.downloadExport(e, to: dest)
        XCTAssertEqual(try Data(contentsOf: dest), Data((0..<200_000).map { UInt8($0 % 251) }))
        let anon = try FrigateClient(try server())
        await assertThrows(try await anon.downloadExport(e, to: dest)) { XCTAssertTrue($0.isUnauthorized) }

        // A case's zip streams to disk too, past the response cap.
        let zip = dir.appendingPathComponent("case.zip")
        try await c.downloadExportCaseArchive("c1", to: zip)
        let bytes = try Data(contentsOf: zip)
        XCTAssertEqual(bytes.count, 5004)
        XCTAssertEqual(bytes.prefix(4), Data([0x50, 0x4b, 3, 4]))
        await assertThrows(try await anon.downloadExportCaseArchive("c1", to: zip)) { XCTAssertTrue($0.isUnauthorized) }
        // Frigate's own 404 stays a 404; a server without the route gets FrigateUnsupported.
        await assertThrows(try await c.downloadExportCaseArchive("empty", to: zip)) {
            XCTAssertTrue($0.isNotFound)
            XCTAssertTrue($0.description.contains("No exports available"), $0.description)
        }
        do {
            try await c.downloadExportCaseArchive("old", to: zip)
            XCTFail("no error")
        } catch let e as FrigateUnsupported {
            XCTAssertEqual(e.underlying?.status, 404)
        }
    }

    func testResponseCap() async throws {
        let base = try server()
        let c = try FrigateClient(base, maxResponseSize: 1000)
        func tooLarge(_ path: String, file: StaticString = #filePath, line: UInt = #line) async {
            do {
                let data = try await c.request("GET", path)
                XCTFail("\(path): got \(data.count) bytes", file: file, line: line)
            } catch let e as ResponseTooLarge {
                XCTAssertEqual(e, ResponseTooLarge(context: "GET \(path)", limit: 1000), file: file, line: line)
            } catch {
                XCTFail("\(path): \(error)", file: file, line: line)
            }
        }
        await tooLarge("/sized/2000")
        await tooLarge("/chunked/40000")
        let atCap = try await c.request("GET", "/chunked/1000")
        XCTAssertEqual(atCap.count, 1000)

        // Content-Length over the cap fails at once, without waiting for a body that never comes.
        // This is the test that proves the up-front check: /stall sends only 600 bytes, under the cap.
        let start = Date()
        await tooLarge("/stall")
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)

        // Error bodies keep their first 64 KiB, whatever the cap.
        await assertThrows(try await c.request("GET", "/bigerror")) {
            XCTAssertEqual($0.status, 500)
            if case .api(_, _, let body) = $0 { XCTAssertEqual(body.count, 64 << 10) }
        }

        // Clips aren't capped.
        let clip = try await c.send("GET", "/chunked/40000", capped: false).0
        XCTAssertEqual(clip.count, 40000)

        // The default cap and no cap let a bigger body through.
        let big = try await FrigateClient(base).request("GET", "/chunked/300000")
        XCTAssertEqual(big.count, 300_000)
        let uncapped = try await FrigateClient(base, maxResponseSize: nil).request("GET", "/sized/300000")
        XCTAssertEqual(uncapped.count, 300_000)

        // A session with another delegate reads the whole body, then checks it.
        let own = try FrigateClient(base, session: URLSession(configuration: .ephemeral), maxResponseSize: 1000)
        do {
            _ = try await own.request("GET", "/chunked/40000")
            XCTFail("own session: no error")
        } catch let e as ResponseTooLarge {
            XCTAssertEqual(e.limit, 1000)
        }
        let fine = try await own.request("GET", "/sized/1000")
        XCTAssertEqual(fine.count, 1000)

        // Cancelling mid-read still works on the collecting path.
        let roomy = try FrigateClient(base, maxResponseSize: 200_000_000)
        let cancelStart = Date()
        let slow = Task { try await roomy.request("GET", "/stall") }
        try await Task.sleep(nanoseconds: 300_000_000)
        slow.cancel()
        do {
            _ = try await slow.value
            XCTFail("cancelled: no error")
        } catch is CancellationError {
        }
        XCTAssertLessThan(Date().timeIntervalSince(cancelStart), 10)
    }
}
