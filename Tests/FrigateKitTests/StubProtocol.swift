import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import FrigateKit

/// In-process fake server. Tests set a handler; every request is recorded.
final class StubProtocol: URLProtocol {
    struct Recorded: Sendable {
        var method: String
        var url: URL
        var headers: [String: String]
        var body: Data

        func header(_ name: String) -> String? {
            headers.first { $0.key.lowercased() == name.lowercased() }?.value
        }

        var path: String { URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "" }

        var rawQuery: String { URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? "" }

        var query: [String: String] {
            var q: [String: String] = [:]
            for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
                q[item.name] = item.value
            }
            return q
        }

        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    }

    struct Reply: Sendable {
        var status: Int
        var body: Data
        var headers: [String: String]

        init(_ status: Int, _ body: String = "", headers: [String: String] = [:]) {
            self.status = status
            self.body = Data(body.utf8)
            self.headers = headers
        }

        init(_ status: Int, data: Data) {
            self.status = status
            body = data
            headers = [:]
        }
    }

    typealias Handler = @Sendable (Recorded) -> Reply

    static let state = Locked<(handler: Handler?, requests: [Recorded])>((nil, []))

    static func reset(_ handler: @escaping Handler) {
        state.withLock { $0 = (handler, []) }
    }

    static var requests: [Recorded] { state.withLock { $0.requests } }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let recorded = Recorded(
            method: request.httpMethod ?? "GET", url: url, headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody ?? Self.read(request.httpBodyStream))
        let handler = Self.state.withLock { s -> Handler? in
            s.requests.append(recorded)
            return s.handler
        }
        let reply = handler?(recorded) ?? Reply(404, #"{"detail":"Not Found"}"#)
        let response = HTTPURLResponse(
            url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

func fixture(_ name: String) throws -> String {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

let ok = StubProtocol.Reply(200, #"{"success":true,"message":"ok"}"#)

func stubClient(_ auth: FrigateClient.Auth = .none, base: String = "http://frigate.test:5000") throws -> FrigateClient {
    try FrigateClient(base, auth: auth, session: StubProtocol.session())
}

// URLProtocol is marked not Sendable on Android, so claiming it there only earns a warning.
#if !os(Android)
    extension StubProtocol: @unchecked Sendable {}
#endif
