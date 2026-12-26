import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A client for one Frigate server's HTTP API.
///
/// ```swift
/// let frigate = try FrigateClient("http://frigate.local:5000")
/// let events = try await frigate.events(EventsQuery(cameras: ["front_door"], limit: 10))
/// ```
///
/// On the authenticated port (8971), pass ``Auth/login(user:password:token:)`` and the client logs in on the first
/// 401, then retries once. Concurrent calls share that one login.
///
/// The client is safe to share between tasks.
public final class FrigateClient: Sendable {
    /// How the client authenticates.
    public enum Auth: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        /// No auth, such as the internal port 5000.
        case none
        /// A JWT from an earlier login, sent as a Bearer token. It isn't refreshed when it expires.
        case token(String)
        /// Logs in on the first 401 and again when the token expires. Start from `token` if you saved one.
        case login(user: String, password: String, token: String? = nil)
        /// HTTP basic auth, for a reverse proxy in front of Frigate.
        case basic(user: String, password: String?)

        public var description: String {
            switch self {
            case .none: return "none"
            case .token: return "token(<hidden>)"
            case .login(let user, _, let token):
                return "login(user: \(user.debugDescription), password: <hidden>\(token == nil ? "" : ", token: <hidden>"))"
            case .basic(let user, _): return "basic(user: \(user.debugDescription), password: <hidden>)"
            }
        }

        public var debugDescription: String { description }

        public var customMirror: Mirror { Mirror(self, children: ["auth": description]) }
    }

    /// The default name of Frigate's session cookie.
    public static let defaultCookieName = "frigate_token"

    /// This library's version. Not to be confused with ``version()``, which asks the server for Frigate's.
    public static let libraryVersion = "0.2.0"

    /// The default User-Agent.
    public static let defaultUserAgent = "frigate-client-swift/\(libraryVersion)"

    /// The API root, ending in `/api`.
    public let baseURL: URL

    let session: URLSession
    let ownsSession: Bool
    let auth: Auth
    let cookieName: String
    let userAgent: String
    let state: Locked<LoginState>

    struct LoginState {
        var token: String?
        var generation = 0
        var inflight: Task<Void, any Error>?
        var lastError: (any Error)?
    }

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - baseURL: The Frigate URL, such as `http://frigate.local:5000`. `/api` is added if it's missing.
    ///   - auth: How to authenticate.
    ///   - session: Your own session, for custom TLS trust or proxies. Give it a ``SameOriginRedirects`` delegate.
    ///     When nil, the client makes one with no cookie store or cache.
    ///   - timeout: Request timeout for the session the client makes. Ignored when you pass a session.
    ///   - cookieName: Frigate's session cookie, if you renamed it in the config.
    ///   - userAgent: The User-Agent header.
    public init(
        _ baseURL: String, auth: Auth = .none, session: URLSession? = nil, timeout: TimeInterval = 60,
        cookieName: String = FrigateClient.defaultCookieName, userAgent: String = FrigateClient.defaultUserAgent
    ) throws {
        self.baseURL = try Self.parseBase(baseURL)
        if cookieName.isEmpty || !isHeaderSafe(cookieName) {
            throw FrigateError.invalidArgument("cookie name is empty or not a valid header value")
        }
        if !isHeaderSafe(userAgent) { throw FrigateError.invalidArgument("user agent is not a valid header value") }
        var token: String?
        switch auth {
        case .token(let t): token = t
        case .login(_, _, let t): token = t
        case .none, .basic: break
        }
        if let token { try Self.checkToken(token) }
        if case .basic(let user, _) = auth, user.contains(":") {
            throw FrigateError.invalidArgument("basic auth user can't contain a colon")
        }
        self.auth = auth
        self.cookieName = cookieName
        self.userAgent = userAgent
        state = Locked(LoginState(token: token))
        if let session {
            self.session = session
            ownsSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCache = nil
            config.timeoutIntervalForRequest = timeout
            self.session = URLSession(configuration: config, delegate: SameOriginRedirects(), delegateQueue: nil)
            ownsSession = true
        }
    }

    deinit {
        if ownsSession { session.finishTasksAndInvalidate() }
    }

    /// The current token, after a login or the one you passed. Save it to skip a login next time.
    public var token: String? { state.withLock { $0.token } }

    static func checkToken(_ t: String) throws {
        if t.isEmpty || !isHeaderSafe(t) {
            throw FrigateError.invalidArgument("token is empty or not a valid header value")
        }
    }

    static func parseBase(_ raw: String) throws -> URL {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Errors here never repeat the URL, since it may hold a password or token.
        guard var c = URLComponents(string: raw) else { throw FrigateError.invalidArgument("bad base URL") }
        if c.user != nil || c.password != nil {
            throw FrigateError.invalidArgument("put credentials in auth, not in the base URL")
        }
        let scheme = c.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" else {
            throw FrigateError.invalidArgument("base URL needs http or https")
        }
        guard let host = c.host, !host.isEmpty else { throw FrigateError.invalidArgument("base URL has no host") }
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/api") { path += "/api" }
        c.scheme = scheme
        c.percentEncodedPath = path
        c.query = nil
        c.fragment = nil
        guard let url = c.url else { throw FrigateError.invalidArgument("bad base URL") }
        return url
    }

    /// The full URL for an API path, such as `/events`. Use it for players and image views that load URLs
    /// themselves; they need to send auth on their own.
    ///
    /// The path is escaped as a whole (`/` and `%XX` escapes are kept), so escape IDs in it yourself.
    public func url(_ path: String, query: [(String, String)] = []) throws -> URL {
        var s = baseURL.absoluteString
        if !path.hasPrefix("/") { s += "/" }
        s += Escape.encode(path, Escape.pathBytes)
        if !query.isEmpty {
            s += "?" + query.map { Escape.form($0.0) + "=" + Escape.form($0.1) }.joined(separator: "&")
        }
        guard let url = URL(string: s) else { throw FrigateError.invalidArgument("bad path \(path.debugDescription)") }
        return url
    }

    // MARK: Login

    /// Logs in with a username and password and keeps the token for later calls.
    ///
    /// You only need this to check credentials up front: with ``Auth/login(user:password:token:)`` the client logs
    /// in by itself. Frigate rate limits this endpoint.
    @discardableResult
    public func login(user: String, password: String) async throws -> String {
        let target = try url("/login")
        var request = URLRequest(url: target)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["user": user, "password": password])
        let (data, response) = try await session.fetch(request)
        guard (200..<300).contains(response.statusCode) else {
            throw FrigateError.fromBody(status: response.statusCode, body: data.prefix(64 << 10))
        }
        guard let token = Self.tokenFromCookies(response, url: target, name: cookieName),
            (try? Self.checkToken(token)) != nil
        else { throw FrigateError.noToken }
        state.withLock { $0.token = token }
        return token
    }

    static func tokenFromCookies(_ response: HTTPURLResponse, url: URL, name: String) -> String? {
        var pairs: [(String, String)] = []
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { out, kv in
            if let k = kv.key as? String, let v = kv.value as? String { out[k] = v }
        }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) {
            pairs.append((cookie.name, cookie.value))
        }
        if pairs.isEmpty, let raw = response.value(forHTTPHeaderField: "Set-Cookie") {
            // Fallback for a single cookie the parser didn't take.
            let first = raw.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
            if let eq = first.firstIndex(of: "=") {
                pairs.append(
                    (first[..<eq].trimmingCharacters(in: .whitespaces), String(first[first.index(after: eq)...])))
            }
        }
        if let hit = pairs.first(where: { $0.0 == name }), !hit.1.isEmpty { return hit.1 }
        let jwts = pairs.filter { $0.1.filter { $0 == "." }.count == 2 }
        return jwts.count == 1 ? jwts[0].1 : nil
    }

    func relogin(seen generation: Int, rejected: String?, user: String, password: String) async throws {
        enum Step {
            case wait(Task<Void, any Error>)
            case done
            case fail(any Error)
        }
        let step = state.withLock { s -> Step in
            if let t = s.inflight { return .wait(t) }
            // Someone else already has a newer token: retry with it.
            if let t = s.token, t != rejected { return .done }
            // The login this call waited for failed: report that rather than logging in again right away.
            if s.generation == generation + 1, let e = s.lastError { return .fail(e) }
            if s.generation != generation && s.lastError == nil { return .done }
            let task = Task { [self] in
                do {
                    try await login(user: user, password: password)
                    finishLogin(nil)
                } catch {
                    finishLogin(error)
                    throw error
                }
            }
            s.inflight = task
            return .wait(task)
        }
        switch step {
        case .wait(let t): try await t.value
        case .done: return
        case .fail(let e): throw e
        }
    }

    private func finishLogin(_ error: (any Error)?) {
        state.withLock {
            $0.inflight = nil
            $0.generation += 1
            $0.lastError = error
        }
    }

    // MARK: Requests

    /// Sends a request and returns the body of a 2xx response. Anything else throws
    /// ``FrigateError/api(status:message:body:)``. A 401 with ``Auth/login(user:password:token:)`` logs in and
    /// retries once.
    ///
    /// For endpoints this library doesn't wrap. `path` is relative to `/api`.
    public func request(
        _ method: String, _ path: String, query: [(String, String)] = [], json body: JSONValue? = nil
    ) async throws -> Data {
        try await send(method, path, query: query, body: body).0
    }

    /// Like ``request(_:_:query:json:)``, but also returns the response, for its headers and exact status.
    ///
    /// Non-2xx answers still throw, so the status is always 2xx. After a same-origin redirect, the response is the
    /// final one.
    public func requestWithResponse(
        _ method: String, _ path: String, query: [(String, String)] = [], json body: JSONValue? = nil
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        try await send(method, path, query: query, body: body)
    }

    /// GETs a path and decodes the JSON response.
    public func getJSON<T: Decodable>(_ path: String, query: [(String, String)] = [], as type: T.Type = T.self)
        async throws -> T
    {
        try decode(T.self, await request("GET", path, query: query), context: "GET \(path)")
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data, context: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw FrigateError.decode(context: context, message: Self.describe(error))
        }
    }

    static func describe(_ error: any Error) -> String {
        guard let e = error as? DecodingError else { return "\(error)" }
        func path(_ c: DecodingError.Context) -> String {
            let p = c.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
            return p.isEmpty ? c.debugDescription : "\(p): \(c.debugDescription)"
        }
        switch e {
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): return path(c)
        case .keyNotFound(let k, let c): return path(c) + " (missing \(k.stringValue))"
        @unknown default: return "\(e)"
        }
    }

    func makeRequest(_ method: String, _ url: URL, token: String?, body: Data?) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if case .basic(let user, let password) = auth {
            let raw = Data("\(user):\(password ?? "")".utf8).base64EncodedString()
            r.setValue("Basic \(raw)", forHTTPHeaderField: "Authorization")
        } else if let token {
            r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body
        }
        return r
    }

    func send(_ method: String, _ path: String, query: [(String, String)] = [], body: JSONValue? = nil)
        async throws -> (Data, HTTPURLResponse)
    {
        guard Self.isToken(method) else { throw FrigateError.invalidArgument("bad HTTP method \(method.debugDescription)") }
        let raw = try body.map { try JSONEncoder().encode($0) }
        let target = try url(path, query: query)
        return try await withAuthRetry { token in
            try await self.session.fetch(self.makeRequest(method, target, token: token, body: raw))
        } response: { data, response in
            (response, data)
        }
    }

    /// Runs `attempt` with the current token; on a 401 with login auth, logs in once and runs it again. Non-2xx
    /// responses become ``FrigateError/api(status:message:body:)``.
    func withAuthRetry<T>(
        _ attempt: (String?) async throws -> T, response: (T) throws -> (HTTPURLResponse, Data)
    ) async throws -> T {
        var retried = false
        while true {
            let (sent, generation) = state.withLock { ($0.token, $0.generation) }
            let result = try await attempt(sent)
            let (http, data) = try response(result)
            if (200..<300).contains(http.statusCode) { return result }
            if http.statusCode == 401, !retried, case .login(let user, let password, _) = auth {
                try await relogin(seen: generation, rejected: sent, user: user, password: password)
                retried = true
                continue
            }
            throw FrigateError.fromBody(status: http.statusCode, body: data.prefix(64 << 10))
        }
    }

    static func isToken(_ s: String) -> Bool {
        let extra = Set("!#$%&'*+-.^_`|~".utf8)
        return !s.isEmpty && s.utf8.allSatisfy { b in
            (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) || extra.contains(b)
        }
    }

    /// For endpoints that answer `{"success": bool, "message": "..."}`.
    @discardableResult
    func action(_ method: String, _ path: String, body: JSONValue? = nil) async throws -> [String: JSONValue] {
        let (data, _) = try await send(method, path, body: body)
        if data.allSatisfy({ " \t\r\n".utf8.contains($0) }) { return [:] }
        let v = try decode(JSONValue.self, data, context: "\(method) \(path)")
        guard case .object(let o) = v else { return [:] }
        if o["success"] == .bool(false) {
            throw FrigateError.rejected(o["message"]?.stringValue ?? "request rejected")
        }
        return o
    }
}

extension FrigateClient: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "FrigateClient(\(baseURL.absoluteString), auth: \(auth), hasToken: \(token != nil))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror { Mirror(self, children: ["description": description]) }
}
