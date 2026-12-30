import Foundation
import FrigateKit
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import AlertExamples

/// Fake Frigate and ntfy in one: tests set a handler, every request is recorded. The state is shared, so don't run
/// these tests with --parallel.
final class Fake: URLProtocol, @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        var url: URL
        var headers: [String: String]
        var body: Data
        func header(_ name: String) -> String? { headers.first { $0.key.lowercased() == name.lowercased() }?.value }
        var path: String { url.path }
    }
    typealias Handler = @Sendable (Request) -> (Int, Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var log: [Request] = []

    static func reset(_ h: @escaping Handler) {
        lock.lock()
        defer { lock.unlock() }
        handler = h
        log = []
    }
    static var requests: [Request] {
        lock.lock()
        defer { lock.unlock() }
        return log
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fake.self]
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let req = Request(
            method: request.httpMethod ?? "GET", url: request.url!, headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody ?? Self.read(request.httpBodyStream))
        Self.lock.lock()
        Self.log.append(req)
        let h = Self.handler
        Self.lock.unlock()
        let (status, body) = h?(req) ?? (404, Data(#"{"detail":"Not Found"}"#.utf8))
        let response = HTTPURLResponse(url: req.url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }
}

let now = Date(timeIntervalSince1970: 1_800_000_000)

func review(_ id: String, start: Double, end: Double?, detections: [String] = ["ev1"], objects: [String] = ["person"],
            subLabels: [String] = [], zones: [String] = [], camera: String = "front_door") -> [String: Any] {
    var r: [String: Any] = [
        "id": id, "camera": camera, "start_time": start, "severity": "alert", "thumb_path": "",
        "has_been_reviewed": false,
        "data": ["detections": detections, "objects": objects, "sub_labels": subLabels, "zones": zones, "audio": []],
    ]
    r["end_time"] = end ?? NSNull()
    return r
}

func json(_ v: Any) -> Data { try! JSONSerialization.data(withJSONObject: v) }

func client() throws -> FrigateClient { try FrigateClient("http://frigate.test:5000", session: Fake.session()) }

let ntfyURL = URL(string: "https://ntfy.test/cams")!
