import Foundation
import FrigateKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Where notifications go.
public struct Ntfy: Sendable {
    /// Topic URL, such as https://ntfy.sh/my-cameras.
    public var url: URL
    public var token: String?
    public var session: URLSession

    /// The default session times out a request after 60 seconds with no data, so a stalled upload can't hang the
    /// notifier.
    public init(url: URL, token: String? = nil, session: URLSession? = nil) {
        self.url = url
        self.token = token
        self.session = session ?? URLSession(configuration: Self.defaultConfiguration)
    }

    static var defaultConfiguration: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        return config
    }
}

/// An ntfy server answered with an error.
public struct NtfyError: Error, CustomStringConvertible {
    public var status: Int
    public var body: String
    public var description: String { "ntfy: \(status) \(body)" }
}

/// What one ``AlertWatcher/poll(now:)`` did.
public struct PollResult: Sendable {
    /// Alerts notified, oldest first.
    public var sent: [String] = []
    /// Set when a call failed. Alerts in ``sent`` won't be sent again.
    public var error: (any Error)?
}

/// Sends one ntfy notification per new Frigate alert.
public struct AlertWatcher: Sendable {
    public var client: FrigateClient
    public var ntfy: Ntfy
    public var cameras: [String]
    /// Frigate address for the click link, such as https://nvr.example.com. Nil means no link.
    public var publicURL: String?
    /// How far back to look, one hour by default.
    public var window: TimeInterval
    /// Alerts already handled, with their start times. Nil until ``prime(now:)`` succeeds.
    public internal(set) var seen: [String: Timestamp]?
    /// Called for a snapshot error other than "no snapshot". The alert still goes out, as text.
    public var logSnapshotError: @Sendable (String, any Error) -> Void = { _, _ in }

    static let pageLimit = 100

    public init(
        client: FrigateClient, ntfy: Ntfy, cameras: [String] = [], publicURL: String? = nil,
        window: TimeInterval = 3600
    ) {
        self.client = client
        self.ntfy = ntfy
        self.cameras = cameras
        self.publicURL = publicURL.flatMap { $0.isEmpty ? nil : $0 }
        self.window = window
    }

    func recent(now: Date) async throws -> [ReviewSegment] {
        try await client.reviews(
            ReviewsQuery(
                cameras: cameras, severity: .alert, after: Timestamp(now.addingTimeInterval(-window)),
                limit: Self.pageLimit))
    }

    /// Remembers the alerts there now without sending anything, and returns how many there were.
    public mutating func prime(now: Date = Date()) async throws -> Int {
        let alerts = try await recent(now: now)
        seen = Dictionary(alerts.map { ($0.id, $0.startTime) }, uniquingKeysWith: { a, _ in a })
        return seen?.count ?? 0
    }

    /// Sends a notification for each alert not seen yet. Primes first when ``prime(now:)`` hasn't succeeded, and
    /// sends nothing on that call.
    public mutating func poll(now: Date = Date()) async -> PollResult {
        var result = PollResult()
        guard var seen else {
            do { _ = try await prime(now: now) } catch { result.error = error }
            return result
        }
        defer { self.seen = seen }
        let cut = Timestamp(now.addingTimeInterval(-window))
        seen = seen.filter { $0.value >= cut }
        let alerts: [ReviewSegment]
        do {
            alerts = try await recent(now: now)
        } catch {
            result.error = error
            return result
        }
        // Frigate returns newest first; go oldest first so notifications arrive in order.
        for r in alerts.reversed() where seen[r.id] == nil && r.startTime >= cut {
            do {
                try await send(r)
            } catch {
                result.error = error
                return result
            }
            seen[r.id] = r.startTime
            result.sent.append(r.id)
        }
        return result
    }

    func send(_ r: ReviewSegment) async throws {
        // Sub labels are recognized faces or plates, when Frigate has them.
        var what: [String] = []
        for s in r.data.subLabels + r.data.objects + r.data.audio where !s.isEmpty && !what.contains(s) {
            what.append(s)
        }
        let title = (what.isEmpty ? "Alert" : what.joined(separator: ", ")) + " on " + r.camera
        let message = r.data.zones.isEmpty ? "Detected on \(r.camera)" : "Zones: " + r.data.zones.joined(separator: ", ")
        var headers = ["Title": headerValue(title)]
        if let token = ntfy.token, !token.isEmpty { headers["Authorization"] = "Bearer \(token)" }
        if let publicURL {
            // Frigate's own notifications open this page.
            var base = publicURL
            while base.hasSuffix("/") { base.removeLast() }
            headers["Click"] = base + "/review?id=" + queryEscape(r.id)
        }

        var jpg: Data?
        if let first = r.data.detections.first {
            do {
                jpg = try await client.eventSnapshot(first, options: SnapshotOptions(height: 480))
            } catch let error as FrigateError where error.isNotFound {
                // This object has no snapshot.
            } catch {
                if Task.isCancelled { throw error }
                // Send the text rather than hold up the alert.
                logSnapshotError(r.id, error)
            }
        }

        if let jpg, !jpg.isEmpty {
            var withPicture = headers
            withPicture["Filename"] = "snapshot.jpg"
            withPicture["Message"] = headerValue(message)
            let (status, body) = try await post("PUT", withPicture, jpg)
            if (200..<300).contains(status) { return }
            // 4xx: attachments are off or the picture is too big. Send the text alone.
            guard (400..<500).contains(status) else { throw NtfyError(status: status, body: body) }
        }
        let (status, body) = try await post("POST", headers, Data(message.utf8))
        guard (200..<300).contains(status) else { throw NtfyError(status: status, body: body) }
    }

    func post(_ method: String, _ headers: [String: String], _ body: Data) async throws -> (Int, String) {
        var req = URLRequest(url: ntfy.url)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = body
        let (data, response) = try await ntfy.session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let text = String(decoding: data.prefix(1024), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (http.statusCode, text)
    }
}

/// Makes `v` safe for an HTTP header. Header values have to be ASCII; ntfy decodes RFC 2047, so non-ASCII text such
/// as face names still works.
func headerValue(_ v: String) -> String {
    if v.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }) { return v }
    return "=?UTF-8?B?" + Data(v.utf8).base64EncodedString() + "?="
}

func queryEscape(_ s: String) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
}
