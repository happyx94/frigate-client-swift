import Foundation
import FrigateKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// What ``saveAlertClips(client:to:options:)`` did with each alert it looked at.
public struct SaveResult: Sendable {
    public var saved: [String] = []
    /// The file was already there.
    public var skipped: [String] = []
    /// No recording covers the alert: recording is off for that camera, or it was already deleted.
    public var noRecording: [String] = []
    public var failed: [(id: String, error: any Error)] = []
    /// Frigate returned the limit, so older alerts in the window were not looked at.
    public var truncated = false
    /// Marking the saved alerts reviewed failed.
    public var markError: (any Error)?

    /// 0 when every clip was saved or skipped and the marks went through, else 1. Alerts with no recording don't
    /// count as failures.
    public var exitCode: Int32 { failed.isEmpty && markError == nil ? 0 : 1 }
}

public struct SaveOptions: Sendable {
    /// How far back to look.
    public var hours: Double = 24
    public var cameras: [String] = []
    public var markReviewed = false
    public var now = Date()

    public init(hours: Double = 24, cameras: [String] = [], markReviewed: Bool = false, now: Date = Date()) {
        self.hours = hours
        self.cameras = cameras
        self.markReviewed = markReviewed
        self.now = now
    }
}

let clipLimit = 1000
/// Frigate may not have written the last seconds of an alert yet, so wait this long after it ends.
let settle: TimeInterval = 120

/// Downloads the clip of each finished alert in the window into `dir`. Throws only when `dir` can't be made, the
/// alerts can't be listed, or the task is cancelled; problems with single alerts are in the result.
public func saveAlertClips(client: FrigateClient, to dir: URL, options: SaveOptions = SaveOptions()) async throws
    -> SaveResult
{
    try await saveAlertClips(client: client, to: dir, options: options) { try await client.download($0, to: $1) }
}

/// `download` fetches a URL on the client's server to a file. Tests swap it out.
func saveAlertClips(
    client: FrigateClient, to dir: URL, options: SaveOptions,
    download: @Sendable (URL, URL) async throws -> Void
) async throws -> SaveResult {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let alerts = try await client.reviews(
        ReviewsQuery(
            cameras: options.cameras, severity: .alert,
            after: Timestamp(options.now.addingTimeInterval(-options.hours * 3600)), limit: clipLimit))
    var out = SaveResult()
    out.truncated = alerts.count >= clipLimit
    let ready = Timestamp(options.now.addingTimeInterval(-settle))
    for r in alerts {
        guard let end = r.endTime, !end.isZero, end <= ready else { continue }  // still going, or just ended
        let file = dir.appendingPathComponent(clipFileName(r))
        if FileManager.default.fileExists(atPath: file.path) {
            out.skipped.append(r.id)
            continue
        }
        do {
            // download writes next to the file and renames it at the end, so a cut-off download never sits under
            // the final name.
            // The camera's recordings for the alert's time span. This route is in every Frigate version; the
            // review clip route only arrived in 0.18.
            let url = try client.recordingClipURL(camera: r.camera, start: r.startTime, end: end)
            try await download(url, file)
            out.saved.append(r.id)
        } catch let error as FrigateError where error.status == 400 || error.status == 404 {
            out.noRecording.append(r.id)
        } catch {
            if Task.isCancelled || error is CancellationError { throw error }
            out.failed.append((r.id, error))
        }
    }
    if options.markReviewed && !out.saved.isEmpty {
        do { try await client.markReviewed(out.saved) } catch { out.markError = error }
    }
    return out
}

/// Like front_door_2026-12-30T08-15-02Z_1798618502.123-abc123.mp4, so files sort by camera, then time. Times are UTC.
func clipFileName(_ r: ReviewSegment) -> String {
    let f = ISO8601DateFormatter()
    f.timeZone = TimeZone(identifier: "UTC")
    let when = (r.startTime.date.map { f.string(from: $0) } ?? "unknown").replacingOccurrences(of: ":", with: "-")
    return safe(r.camera) + "_" + when + "_" + safe(r.id) + ".mp4"
}

func safe(_ s: String) -> String {
    String(
        s.unicodeScalars.map { c in
            c.isASCII && (CharacterSet.alphanumerics.contains(c) || c == "_" || c == "." || c == "-") ? Character(c) : "_"
        })
}
