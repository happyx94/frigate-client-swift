import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Follows redirects only within the same scheme, host and port, so a token, password or login body never goes
/// anywhere else. A redirect to another origin is not followed: the call fails with the 3xx status instead.
///
/// ``FrigateClient`` uses this delegate for the session it creates. If you pass your own `URLSession`, give it this
/// delegate (or one that does the same), otherwise redirects follow your session's policy. With this delegate the
/// client also stops reading a body once it passes ``FrigateClient/maxResponseSize``; with another one the body is
/// read whole and checked after, and the same goes for a delegate queue that runs more than one operation at a time.
///
/// ```swift
/// let config = URLSessionConfiguration.default
/// config.httpCookieStorage = nil
/// let session = URLSession(configuration: config, delegate: SameOriginRedirects(), delegateQueue: nil)
/// ```
public final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate, Sendable {
    /// Headers not copied to the next request on a same-origin redirect. Every other header the previous request had
    /// is carried over when the new one lacks it, since Apple's `URLSession` drops `Authorization` on every redirect.
    static let notCarried: Set<String> = ["content-type", "content-length", "host", "transfer-encoding"]

    /// Bodies the client is reading through this delegate, by task.
    let collectors = Locked<[ObjectIdentifier: BodyCollector]>([:])

    public override init() {}

    public func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let collector = collectors.withLock { $0[ObjectIdentifier(dataTask)] }
        if collector?.received(response) == false {
            completionHandler(.cancel)
            // swift-corelibs-foundation ignores the disposition, so cancel the task too.
            dataTask.cancel()
        } else {
            completionHandler(.allow)
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let collector = collectors.withLock { $0[ObjectIdentifier(dataTask)] }
        if collector?.received(data) == false { dataTask.cancel() }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let collector = collectors.withLock { $0.removeValue(forKey: ObjectIdentifier(task)) }
        collector?.finish(error)
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        #if canImport(FoundationNetworking)
            var request = request
            // Apple platforms already resolve it this way, so leave their request alone.
            if let fixed = Self.resolvedRedirectURL(response), fixed != request.url { request.url = fixed }
        #endif
        completionHandler(follow(request, original: task.originalRequest?.url ?? response.url, previous: task.currentRequest))
    }

    /// The target of a relative `Location`, resolved against the URL that sent the redirect as RFC 3986 says.
    /// swift-corelibs-foundation (Linux, Android) resolves it against the server root instead, which breaks a
    /// server behind a path prefix. Nil for a missing or absolute `Location`, which every platform gets right.
    static func resolvedRedirectURL(_ response: HTTPURLResponse) -> URL? {
        guard let location = response.value(forHTTPHeaderField: "Location"), !location.isEmpty, let base = response.url,
            let reference = URL(string: location), reference.scheme == nil
        else { return nil }
        return URL(string: location, relativeTo: base)?.absoluteURL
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

/// Collects one response body for ``SameOriginRedirects``. A 2xx body over `limit` stops the task and fails with
/// ``ResponseTooLarge``. Other statuses keep only the first 64 KiB, which is all the error needs.
final class BodyCollector: Sendable {
    static let errorBodyLimit = 64 << 10

    enum Outcome { case reading, tooLarge, truncated }

    struct State {
        var data = Data()
        var response: HTTPURLResponse?
        var outcome = Outcome.reading
        var continuation: CheckedContinuation<(Data, HTTPURLResponse), any Error>?
    }

    let limit: Int
    let context: String
    private let state: Locked<State>

    init(limit: Int, context: String, continuation: CheckedContinuation<(Data, HTTPURLResponse), any Error>) {
        self.limit = limit
        self.context = context
        state = Locked(State(continuation: continuation))
    }

    private func cap(_ status: Int) -> Int { (200..<300).contains(status) ? limit : Self.errorBodyLimit }

    /// False when the task should stop: a 2xx response whose `Content-Length` is over the cap.
    func received(_ response: URLResponse) -> Bool {
        state.withLock { s in
            guard s.outcome == .reading else { return false }
            s.response = response as? HTTPURLResponse
            if response.expectedContentLength > 0 {
                s.data.reserveCapacity(Int(min(response.expectedContentLength, Int64(min(limit, 1 << 20)))))
            }
            guard let http = s.response, (200..<300).contains(http.statusCode),
                response.expectedContentLength > Int64(limit)
            else { return true }
            s.outcome = .tooLarge
            return false
        }
    }

    /// False when the task should stop because the body passed its cap.
    func received(_ chunk: Data) -> Bool {
        state.withLock { s in
            guard s.outcome == .reading else { return false }
            let max = cap(s.response?.statusCode ?? 200)
            if chunk.count > max - s.data.count {
                if let status = s.response?.statusCode, !(200..<300).contains(status) {
                    s.data.append(chunk.prefix(max - s.data.count))
                    s.outcome = .truncated
                } else {
                    s.outcome = .tooLarge
                    s.data = Data()
                }
                return false
            }
            s.data.append(chunk)
            return true
        }
    }

    func finish(_ error: (any Error)?) {
        let (c, result) = state.withLock { s -> (CheckedContinuation<(Data, HTTPURLResponse), any Error>?, Result<(Data, HTTPURLResponse), any Error>) in
            let c = s.continuation
            s.continuation = nil
            let result: Result<(Data, HTTPURLResponse), any Error>
            switch s.outcome {
            case .tooLarge: result = .failure(ResponseTooLarge(context: context, limit: limit))
            case .truncated:
                if let http = s.response { result = .success((s.data, http)) } else { result = .failure(FrigateError.invalidResponse) }
            case .reading:
                if let error { result = .failure(error) }
                else if let http = s.response { result = .success((s.data, http)) }
                else { result = .failure(FrigateError.invalidResponse) }
            }
            s.data = Data()
            return (c, result)
        }
        c?.resume(with: result)
    }
}

extension URLSession {
    /// `data(for:)` built on the completion-handler API, which every Foundation has. Cancelling the Swift task
    /// cancels the request. With a `limit`, a 2xx body over it throws ``ResponseTooLarge``: when the session's
    /// delegate is ``SameOriginRedirects`` the read stops there, otherwise the body is read whole and checked after.
    func fetch(_ request: URLRequest, limit: Int? = nil, context: String = "") async throws -> (Data, HTTPURLResponse) {
        let result: (Data, HTTPURLResponse)
        // Chunks have to arrive in order, so collecting needs a serial delegate queue (the default).
        if let limit, let collectors = delegate as? SameOriginRedirects, delegateQueue.maxConcurrentOperationCount == 1 {
            result = try await Self.cancellable { handle in try await self.rawCollect(request, limit, context, collectors, handle) }
        } else {
            result = try await Self.cancellable { handle in try await self.rawFetch(request, handle) }
            if let limit, (200..<300).contains(result.1.statusCode), result.0.count > limit {
                throw ResponseTooLarge(context: context, limit: limit)
            }
        }
        try Task.checkCancellation()
        return result
    }

    private func rawCollect(
        _ request: URLRequest, _ limit: Int, _ context: String, _ owner: SameOriginRedirects, _ handle: TaskHandle
    ) async throws -> (Data, HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<(Data, HTTPURLResponse), any Error>) in
                let task = dataTask(with: request)
                let collector = BodyCollector(limit: limit, context: context, continuation: c)
                owner.collectors.withLock { $0[ObjectIdentifier(task)] = collector }
                handle.set(task)
                task.resume()
            }
        } onCancel: {
            handle.cancel()
        }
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
