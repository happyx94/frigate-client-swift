import Foundation

/// Everything a call can fail with, apart from transport errors (`URLError`) and `CancellationError`, which are
/// thrown as they are.
public enum FrigateError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    /// Frigate answered with a non-2xx status. `body` holds the first 64 KiB.
    case api(status: Int, message: String?, body: Data)
    /// Frigate answered 2xx but `{"success": false}`.
    case rejected(String)
    /// The response wasn't the JSON this library expected. `context` is the method and path.
    case decode(context: String, message: String)
    /// A bad base URL, ID, header value or other setting.
    case invalidArgument(String)
    /// Login answered 2xx but no token cookie came back.
    case noToken
    /// The response wasn't HTTP.
    case invalidResponse

    /// The HTTP status for ``api(status:message:body:)``.
    public var status: Int? {
        if case .api(let status, _, _) = self { return status }
        return nil
    }

    /// True for a 404, such as an unknown event ID or an event without a snapshot.
    public var isNotFound: Bool { status == 404 }

    /// True for a 401.
    public var isUnauthorized: Bool { status == 401 }

    public var description: String {
        switch self {
        case .api(let status, let message, let body):
            var msg = message ?? ""
            if msg.isEmpty && !Self.looksLikeHTML(body) {
                msg = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if msg.count > 200 { msg = String(msg.prefix(200)) + "..." }
            }
            let line = Self.statusLine(status)
            return msg.isEmpty ? "frigate: \(line)" : "frigate: \(line): \(msg)"
        case .rejected(let m): return "frigate: \(m)"
        case .decode(let context, let m): return "frigate: decode \(context): \(m)"
        case .invalidArgument(let m): return "frigate: \(m)"
        case .noToken: return "frigate: login succeeded but no token cookie came back"
        case .invalidResponse: return "frigate: not an HTTP response"
        }
    }

    public var errorDescription: String? { description }

    static func fromBody(status: Int, body: Data) -> FrigateError {
        .api(status: status, message: parseMessage(body), body: body)
    }

    static func looksLikeHTML(_ body: Data) -> Bool {
        body.first { !(" \t\r\n" as String).utf8.contains($0) } == UInt8(ascii: "<")
    }

    /// Frigate sends `"text"`, `{"message": "..."}` or FastAPI's `{"detail": ...}`.
    static func parseMessage(_ body: Data) -> String? {
        guard let v = try? JSONDecoder().decode(JSONValue.self, from: body) else { return nil }
        switch v {
        case .string(let s): return s
        case .object(let o):
            if case .string(let s)? = o["message"], !s.isEmpty { return s }
            switch o["detail"] {
            case nil, .null?: return nil
            case .string(let s)?: return s
            case let other?:
                return (try? JSONEncoder().encode(other)).map { String(decoding: $0, as: UTF8.self) }
            }
        default: return nil
        }
    }

    static func statusLine(_ code: Int) -> String {
        let reasons = [
            400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
            409: "Conflict", 413: "Payload Too Large", 422: "Unprocessable Entity", 429: "Too Many Requests",
            500: "Internal Server Error", 502: "Bad Gateway", 503: "Service Unavailable", 504: "Gateway Timeout",
            301: "Moved Permanently", 302: "Found", 303: "See Other", 307: "Temporary Redirect",
            308: "Permanent Redirect",
        ]
        return reasons[code].map { "\(code) \($0)" } ?? "HTTP \(code)"
    }
}
