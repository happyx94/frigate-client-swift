import Foundation
import XCTest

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
}
