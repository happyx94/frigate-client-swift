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
        /// A JWT from an earlier login, sent the way ``TokenTransport`` says. Frigate only refreshes it in cookie mode.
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

    /// How a token goes to Frigate.
    public enum TokenTransport: Sendable {
        /// `Authorization: Bearer <token>`. Frigate never refreshes a token sent this way.
        case bearer
        /// `Cookie: frigate_token=<token>`, the way the web UI sends it. Frigate hands back a fresh token when one is
        /// within `auth.refresh_time` of expiring, and the client picks it up, so a ``Auth/token(_:)`` session keeps
        /// going as long as it's used. It also leaves `Authorization` free for a proxy in front of Frigate.
        case cookie
    }

    /// Frigate's proxy auth headers (the `proxy:` section of the Frigate config), sent on every request.
    ///
    /// `secret` goes in `X-Proxy-Secret` and has to match `proxy.auth_secret`. Once that's set, Frigate turns away
    /// any request on the authenticated port without it, even one with a valid token.
    ///
    /// `user` and `role` are only read when Frigate's own auth is off. Their header names have to match
    /// `proxy.header_map`, and Frigate trusts them as-is, so only send them where nothing else can reach Frigate.
    ///
    /// ```swift
    /// let proxy = FrigateClient.ProxyAuth(
    ///     secret: secret, user: .init("Remote-User", "nvr-bot"), role: .init("Remote-Groups", "admin"))
    /// let frigate = try FrigateClient("https://nvr.internal:8971", proxy: proxy)
    /// ```
    public struct ProxyAuth: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible,
        CustomReflectable
    {
        /// One header name and value.
        public struct Header: Sendable, Hashable {
            public var name: String
            public var value: String

            public init(_ name: String, _ value: String) {
                self.name = name
                self.value = value
            }
        }

        /// Sent as `X-Proxy-Secret`.
        public var secret: String?
        /// The user header, named as in `proxy.header_map.user`.
        public var user: Header?
        /// The role header, named as in `proxy.header_map.role`. Several roles or groups go in one value, split by
        /// `proxy.separator`.
        public var role: Header?

        public init(secret: String? = nil, user: Header? = nil, role: Header? = nil) {
            self.secret = secret
            self.user = user
            self.role = role
        }

        /// The headers to send, in a stable order.
        public var headers: [(String, String)] {
            var out: [(String, String)] = []
            if let secret { out.append(("X-Proxy-Secret", secret)) }
            if let user { out.append((user.name, user.value)) }
            if let role { out.append((role.name, role.value)) }
            return out
        }

        public var description: String {
            var parts: [String] = []
            if secret != nil { parts.append("secret: <hidden>") }
            if let user { parts.append("user: \(user.name): \(user.value.debugDescription)") }
            if let role { parts.append("role: \(role.name): \(role.value.debugDescription)") }
            return "ProxyAuth(\(parts.joined(separator: ", ")))"
        }

        public var debugDescription: String { description }

        public var customMirror: Mirror { Mirror(self, children: ["proxy": description]) }
    }

    /// The default name of Frigate's session cookie.
    public static let defaultCookieName = "frigate_token"

    /// This library's version. Not to be confused with ``version()``, which asks the server for Frigate's.
    public static let libraryVersion = "0.7.0"

    /// How much a call reads into memory by default: 64 MiB. See ``maxResponseSize``.
    public static let defaultMaxResponseSize = 64 << 20

    /// The default User-Agent.
    public static let defaultUserAgent = "frigate-client-swift/\(libraryVersion)"

    /// The API root, ending in `/api`.
    public let baseURL: URL

    let session: URLSession
    let ownsSession: Bool
    let auth: Auth
    let cookieName: String
    let userAgent: String
    let tokenTransport: TokenTransport
    /// Extra and proxy headers, checked once in init.
    let extraHeaders: [(String, String)]
    /// In cookie mode, a `Cookie` from `headers`, sent ahead of Frigate's cookie.
    let extraCookie: String?
    let state: Locked<LoginState>

    /// The most a call reads into memory, in bytes, or nil for no cap. It covers JSON answers, snapshots, thumbnails,
    /// the latest frame, the version, ``request(_:_:query:json:)`` and ``requestWithResponse(_:_:query:json:)``. A bigger 2xx body throws ``ResponseTooLarge``
    /// instead of filling memory, for example when the base URL points at the wrong server. `Content-Length` is
    /// checked first, then the bytes as they arrive. The clip calls that return `Data` aren't capped; for long clips
    /// use ``download(_:to:)``, which writes to a file.
    public let maxResponseSize: Int?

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
    ///   - tokenTransport: How the token goes to Frigate. See ``TokenTransport``.
    ///   - proxy: Frigate's proxy auth headers. See ``ProxyAuth``.
    ///   - headers: Extra headers on every request, such as a service token for a proxy in front of Frigate. They
    ///     can't replace `Content-Type`, `Content-Length`, `Host`, `User-Agent`, or the `Authorization` header the
    ///     client's own auth uses. In cookie mode a `Cookie` here is sent ahead of Frigate's cookie.
    ///   - maxResponseSize: The most a call reads into memory, 64 MiB by default; nil turns the cap off. See
    ///     ``maxResponseSize``.
    public init(
        _ baseURL: String, auth: Auth = .none, session: URLSession? = nil, timeout: TimeInterval = 60,
        cookieName: String = FrigateClient.defaultCookieName, userAgent: String = FrigateClient.defaultUserAgent,
        tokenTransport: TokenTransport = .bearer, proxy: ProxyAuth? = nil, headers: [String: String] = [:],
        maxResponseSize: Int? = FrigateClient.defaultMaxResponseSize
    ) throws {
        self.baseURL = try Self.parseBase(baseURL)
        if let maxResponseSize, maxResponseSize <= 0 {
            throw FrigateError.invalidArgument("maxResponseSize must be positive, or nil for no cap")
        }
        self.maxResponseSize = maxResponseSize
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
        if tokenTransport == .cookie {
            if !Self.isToken(cookieName) { throw FrigateError.invalidArgument("cookie name has characters a Cookie header can't carry") }
            if let token, !Self.isCookieSafe(token) {
                throw FrigateError.invalidArgument("token has characters a Cookie header can't carry")
            }
        }
        var reserved: Set<String> = ["content-type", "content-length", "host", "user-agent", "transfer-encoding", "connection"]
        var cookieMode = false
        switch auth {
        case .basic: reserved.insert("authorization")
        case .token, .login:
            if tokenTransport == .bearer { reserved.insert("authorization") } else { cookieMode = true }
        case .none: break
        }
        if let secret = proxy?.secret, secret.isEmpty { throw FrigateError.invalidArgument("proxy secret is empty") }
        var cookie: String?
        var extra: [(String, String)] = []
        var seen: Set<String> = []
        // Proxy headers first, then the rest sorted, so requests come out the same every time.
        for (name, value) in (proxy?.headers ?? []) + headers.sorted(by: { $0.key < $1.key }).map({ ($0.key, $0.value) }) {
            let key = name.lowercased()
            // Errors name the header but never repeat its value, which may be a secret.
            guard Self.isToken(name) else { throw FrigateError.invalidArgument("bad header name \(name.debugDescription)") }
            guard isHeaderSafe(value) else { throw FrigateError.invalidArgument("header \(name) has a bad value") }
            guard !reserved.contains(key) else { throw FrigateError.invalidArgument("header \(name) is set by the client") }
            guard seen.insert(key).inserted else { throw FrigateError.invalidArgument("header \(name) is given twice") }
            if cookieMode && key == "cookie" {
                // A proxy's own cookie rides along with Frigate's, but can't bring its own copy of Frigate's.
                let names = value.split(separator: ";").map { $0.split(separator: "=", maxSplits: 1).first?
                    .trimmingCharacters(in: .whitespaces) ?? "" }
                guard !names.contains(cookieName) else {
                    throw FrigateError.invalidArgument("Cookie header already has \(cookieName)")
                }
                cookie = value
                continue
            }
            extra.append((name, value))
        }
        self.tokenTransport = tokenTransport
        extraHeaders = extra
        extraCookie = cookie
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

    /// The headers the client would send now: its auth, proxy and extra headers. For players and image views that
    /// load ``url(_:query:)`` themselves, such as `AVURLAsset` with `AVURLAssetHTTPHeaderFieldsKey`.
    ///
    /// The token in them is the current one. It isn't logged in again or refreshed for you, so ask again after a 401.
    /// Names keep the casing you gave them.
    public func requestHeaders() -> [String: String] {
        let r = makeRequest("GET", baseURL, token: token, body: nil)
        return r.allHTTPHeaderFields ?? [:]
    }

    static func isCookieSafe(_ s: String) -> Bool {
        // RFC 6265 cookie-octet.
        !s.isEmpty && s.utf8.allSatisfy { b in b == 0x21 || (0x23...0x2B).contains(b) || (0x2D...0x3A).contains(b)
            || (0x3C...0x5B).contains(b) || (0x5D...0x7E).contains(b) }
    }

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
        for (name, value) in extraHeaders { request.setValue(value, forHTTPHeaderField: name) }
        if tokenTransport == .cookie {
            // Keep a caller's session from adding stored cookies next to ours.
            request.httpShouldHandleCookies = false
            if let extraCookie { request.setValue(extraCookie, forHTTPHeaderField: "Cookie") }
        }
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["user": user, "password": password])
        let (data, response) = try await session.fetch(request, limit: maxResponseSize, context: "POST /login")
        guard (200..<300).contains(response.statusCode) else {
            throw FrigateError.fromBody(status: response.statusCode, body: data.prefix(64 << 10))
        }
        guard let token = Self.tokenFromCookies(response, url: target, name: cookieName),
            (try? Self.checkToken(token)) != nil, tokenTransport == .bearer || Self.isCookieSafe(token)
        else { throw FrigateError.noToken }
        state.withLock { $0.token = token }
        return token
    }

    static func tokenFromCookies(_ response: HTTPURLResponse, url: URL, name: String) -> String? {
        let pairs = cookiePairs(response, url: url)
        if let hit = pairs.first(where: { $0.0 == name }), !hit.1.isEmpty { return hit.1 }
        let jwts = pairs.filter { $0.1.filter { $0 == "." }.count == 2 }
        return jwts.count == 1 ? jwts[0].1 : nil
    }

    /// Takes the fresh token Frigate sends back for a cookie session near its end. Only the named cookie counts, and
    /// only when the token sent is still the current one, so a newer login is never replaced by an older refresh.
    func adoptRefreshedToken(_ response: HTTPURLResponse, sent: String?) {
        guard tokenTransport == .cookie, let sent, let url = response.url,
            let fresh = Self.cookiePairs(response, url: url).first(where: { $0.0 == cookieName })?.1,
            fresh != sent, Self.isCookieSafe(fresh), (try? Self.checkToken(fresh)) != nil
        else { return }
        state.withLock { if $0.token == sent { $0.token = fresh } }
    }

    static func cookiePairs(_ response: HTTPURLResponse, url: URL) -> [(String, String)] {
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
        return pairs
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
    /// For endpoints this library doesn't wrap. `path` is relative to `/api`. The body is read into memory, up to
    /// ``maxResponseSize``.
    public func request(
        _ method: String, _ path: String, query: [(String, String)] = [], json body: JSONValue? = nil
    ) async throws -> Data {
        try await send(method, path, query: query, body: body).0
    }

    /// Like ``request(_:_:query:json:)``, but also returns the response, for its headers and exact status.
    ///
    /// Non-2xx answers still throw, so the status is always 2xx. After a same-origin redirect, the response is the
    /// final one. The body is capped at ``maxResponseSize`` too.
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
        for (name, value) in extraHeaders { r.setValue(value, forHTTPHeaderField: name) }
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if case .basic(let user, let password) = auth {
            let raw = Data("\(user):\(password ?? "")".utf8).base64EncodedString()
            r.setValue("Basic \(raw)", forHTTPHeaderField: "Authorization")
        } else if let token {
            switch tokenTransport {
            case .bearer: r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            case .cookie:
                let own = "\(cookieName)=\(token)"
                r.setValue(extraCookie.map { "\($0); \(own)" } ?? own, forHTTPHeaderField: "Cookie")
            }
        }
        if tokenTransport == .cookie {
            // Keep a caller's session from adding a stored, older copy of Frigate's cookie.
            r.httpShouldHandleCookies = false
            if token == nil, let extraCookie { r.setValue(extraCookie, forHTTPHeaderField: "Cookie") }
        }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body
        }
        return r
    }

    func send(
        _ method: String, _ path: String, query: [(String, String)] = [], body: JSONValue? = nil, capped: Bool = true,
        headers: [String: String] = [:]
    ) async throws -> (Data, HTTPURLResponse) {
        guard Self.isToken(method) else { throw FrigateError.invalidArgument("bad HTTP method \(method.debugDescription)") }
        let raw = try body.map { try JSONEncoder().encode($0) }
        let target = try url(path, query: query)
        return try await withAuthRetry { token in
            var req = self.makeRequest(method, target, token: token, body: raw)
            for (name, value) in headers { req.setValue(value, forHTTPHeaderField: name) }
            return try await self.session.fetch(
                req, limit: capped ? self.maxResponseSize : nil, context: "\(method) \(path)")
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
            if (200..<300).contains(http.statusCode) {
                adoptRefreshedToken(http, sent: sent)
                return result
            }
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
    func action(_ method: String, _ path: String, query: [(String, String)] = [], body: JSONValue? = nil)
        async throws -> [String: JSONValue]
    {
        let (data, _) = try await send(method, path, query: query, body: body)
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
