import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Follows redirects only within the same scheme, host and port, so a token, password or login body never goes
/// anywhere else. A redirect to another origin is not followed: the call fails with the 3xx status instead.
///
/// ``FrigateClient`` uses this delegate for the session it creates. If you pass your own `URLSession`, give it this
/// delegate (or one that does the same), otherwise redirects follow your session's policy:
///
/// ```swift
/// let config = URLSessionConfiguration.default
/// config.httpCookieStorage = nil
/// let session = URLSession(configuration: config, delegate: SameOriginRedirects(), delegateQueue: nil)
/// ```
public final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    /// Headers not copied to the next request on a same-origin redirect. Every other header the previous request had
    /// is carried over when the new one lacks it, since Apple's `URLSession` drops `Authorization` on every redirect.
    static let notCarried: Set<String> = ["content-type", "content-length", "host", "transfer-encoding"]

    public override init() {}

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(follow(request, original: task.originalRequest?.url ?? response.url, previous: task.currentRequest))
    }

    /// The request to send next, or nil to stop at the redirect.
    func follow(_ request: URLRequest, original: URL?, previous: URLRequest?) -> URLRequest? {
        guard let original, let target = request.url, Origin(original) == Origin(target), Origin(original).isValid
        else { return nil }
        var next = request
        for (name, value) in previous?.allHTTPHeaderFields ?? [:]
        where !Self.notCarried.contains(name.lowercased()) && next.value(forHTTPHeaderField: name) == nil {
            next.setValue(value, forHTTPHeaderField: name)
        }
        return next
    }

    struct Origin: Equatable {
        var scheme: String?
        var host: String?
        var port: Int?

        init(_ url: URL) {
            let c = URLComponents(url: url, resolvingAgainstBaseURL: true)
            scheme = c?.scheme?.lowercased()
            host = c?.host.flatMap { $0.isEmpty ? nil : $0.lowercased() }
            port = c?.port ?? (scheme == "http" ? 80 : scheme == "https" ? 443 : nil)
        }

        var isValid: Bool { scheme != nil && host != nil }
    }
}

/// Small lock around a value; Foundation's NSLock works the same on every platform.
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

/// Holds a task so a cancellation handler can cancel it, even when cancellation comes before the task exists.
final class TaskHandle: Sendable {
    private let state = Locked<(task: URLSessionTask?, cancelled: Bool)>((nil, false))

    func set(_ task: URLSessionTask) {
        let cancelled = state.withLock { s -> Bool in
            s.task = task
            return s.cancelled
        }
        if cancelled { task.cancel() }
    }

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    func cancel() {
        state.withLock { s -> URLSessionTask? in
            s.cancelled = true
            return s.task
        }?.cancel()
    }
}

extension URLSession {
    /// `data(for:)` built on the completion-handler API, which every Foundation has. Cancelling the Swift task
    /// cancels the request.
    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let result = try await Self.cancellable { handle in try await self.rawFetch(request, handle) }
        try Task.checkCancellation()
        return result
    }

    private func rawFetch(_ request: URLRequest, _ handle: TaskHandle) async throws -> (Data, HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<(Data, HTTPURLResponse), any Error>) in
                let task = dataTask(with: request) { data, response, error in
                    if let error {
                        c.resume(throwing: error)
                    } else if let http = response as? HTTPURLResponse {
                        c.resume(returning: (data ?? Data(), http))
                    } else {
                        c.resume(throwing: FrigateError.invalidResponse)
                    }
                }
                handle.set(task)
                task.resume()
            }
        } onCancel: {
            handle.cancel()
        }
    }

    /// Downloads the body to a temporary file that the caller owns.
    func fetchFile(_ request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        let result = try await Self.cancellable { handle in try await self.rawFetchFile(request, handle) }
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: result.0)
            throw CancellationError()
        }
        return result
    }

    private func rawFetchFile(_ request: URLRequest, _ handle: TaskHandle) async throws -> (URL, HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<(URL, HTTPURLResponse), any Error>) in
                let task = downloadTask(with: request) { location, response, error in
                    if let error {
                        c.resume(throwing: error)
                        return
                    }
                    guard let http = response as? HTTPURLResponse, let location else {
                        c.resume(throwing: FrigateError.invalidResponse)
                        return
                    }
                    // The file is deleted when this handler returns, so move it first.
                    let kept = FileManager.default.temporaryDirectory
                        .appendingPathComponent("frigate-\(UUID().uuidString).part")
                    do {
                        try FileManager.default.moveItem(at: location, to: kept)
                        c.resume(returning: (kept, http))
                    } catch {
                        c.resume(throwing: error)
                    }
                }
                handle.set(task)
                task.resume()
            }
        } onCancel: {
            handle.cancel()
        }
    }

    /// Runs `body` and turns the `URLError.cancelled` that a cancelled task produces into `CancellationError`.
    private static func cancellable<T>(_ body: (TaskHandle) async throws -> T) async throws -> T {
        let handle = TaskHandle()
        do {
            return try await body(handle)
        } catch let e as URLError where e.code == .cancelled && (handle.isCancelled || Task.isCancelled) {
            throw CancellationError()
        }
    }
}

/// Percent-encoding with the same character sets as the Go, Rust and TypeScript clients.
enum Escape {
    /// Escaped in a whole path: controls, space, `"#<>?[]\`{}\|^` and non-ASCII. `/` is kept, and so is `%` when
    /// it starts an escape.
    static let pathBytes: Set<UInt8> = Set(Array(" \"#<>?[]`{}\\^|".utf8))
    /// Also escaped inside one segment.
    static let segmentBytes: Set<UInt8> = pathBytes.union(Array("/%;[]".utf8))

    static func encode(_ s: String, _ escaped: Set<UInt8>) -> String {
        var out = ""
        let bytes = Array(s.utf8)
        func hex(_ i: Int) -> Bool {
            i < bytes.count && (bytes[i] >= 48 && bytes[i] <= 57 || bytes[i] | 0x20 >= 97 && bytes[i] | 0x20 <= 102)
        }
        for (i, b) in bytes.enumerated() {
            if b < 0x20 || b >= 0x7F || escaped.contains(b) || (b == UInt8(ascii: "%") && !(hex(i + 1) && hex(i + 2))) {
                out += String(format: "%%%02X", b)
            } else {
                out.unicodeScalars.append(Unicode.Scalar(b))
            }
        }
        return out
    }

    /// application/x-www-form-urlencoded, like a browser form: space becomes `+`.
    static func form(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            switch b {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"),
                UInt8(ascii: "*"):
                out.unicodeScalars.append(Unicode.Scalar(b))
            case UInt8(ascii: " "): out += "+"
            default: out += String(format: "%%%02X", b)
            }
        }
        return out
    }

    /// One path segment, such as an event ID or a camera name. Empty, `.` and `..` are refused, since they would
    /// change which endpoint is called.
    static func segment(_ s: String) throws -> String {
        if s.isEmpty || s == "." || s == ".." { throw FrigateError.invalidArgument("bad ID or name \(s.debugDescription)") }
        return encode(s, segmentBytes)
    }
}

/// True when `s` is usable as an HTTP header value: visible ASCII, space and tab only. Line breaks would let a value
/// inject headers.
func isHeaderSafe(_ s: String) -> Bool {
    s.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) || $0 == "\t" }
}
