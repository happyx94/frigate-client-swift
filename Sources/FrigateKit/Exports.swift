import Foundation

/// A saved export: an mp4 that Frigate cut from a camera's recordings and keeps until it is deleted.
public struct Export: Sendable, Equatable, Identifiable, Decodable {
    /// Frigate's ID, such as `front_door_a1b2c3`.
    public var id: String
    public var camera: String
    /// The friendly name shown in Frigate's UI.
    public var name: String
    /// Start of the exported range.
    public var date: Timestamp
    /// Path of the mp4 on the Frigate host. See ``FrigateClient/exportVideoURL(_:)``.
    public var videoPath: String
    /// Path of the thumbnail on the Frigate host.
    public var thumbPath: String
    /// True while Frigate is still writing the file.
    public var inProgress: Bool
    /// Fields not listed above. Frigate 0.18's `export_case` stays here as sent; ``caseID`` reads it for you.
    public var extra: [String: JSONValue]
    /// The export case the export belongs to, or nil. Cases need Frigate 0.18. See ``ExportCase``.
    public var caseID: String?

    /// Makes an export value, for tests and previews.
    public init(
        id: String, camera: String = "", name: String = "", date: Timestamp = Timestamp(0), videoPath: String = "",
        thumbPath: String = "", inProgress: Bool = false, extra: [String: JSONValue] = [:], caseID: String? = nil
    ) {
        self.id = id
        self.camera = camera
        self.name = name
        self.date = date
        self.videoPath = videoPath
        self.thumbPath = thumbPath
        self.inProgress = inProgress
        self.extra = extra
        self.caseID = caseID
    }

    /// Decodes Frigate's JSON. The case comes from `export_case_id`, or from `export_case`, which Frigate sends as
    /// an ID in the list and as the whole case object for a single export.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: AnyKey("id"))
        camera = try c.value("camera", or: "")
        name = try c.value("name", or: "")
        date = try c.value("date", or: Timestamp(0))
        videoPath = try c.value("video_path", or: "")
        thumbPath = try c.value("thumb_path", or: "")
        inProgress = try c.value("in_progress", or: false)
        extra = try c.extras(["id", "camera", "name", "date", "video_path", "thumb_path", "in_progress"])
        caseID = Self.caseRef(extra["export_case_id"]) ?? Self.caseRef(extra["export_case"])
    }

    static func caseRef(_ v: JSONValue?) -> String? {
        let id = v?.stringValue ?? v?["id"]?.stringValue
        return id?.isEmpty == false ? id : nil
    }
}

/// A queued or recent export job, from ``FrigateClient/exportJob(_:)``. Frigate 0.18 added export jobs and keeps
/// finished ones for a short while only.
public struct ExportJob: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    /// `queued`, `running`, `success`, `failed` or `cancelled`.
    public var status: String
    public var camera: String
    public var name: String
    /// When the job started running.
    public var startTime: Timestamp
    /// When the job finished.
    public var endTime: Timestamp
    /// Why the job failed, often empty.
    public var errorMessage: String
    /// What the job is doing now.
    public var currentStep: String
    /// 0 to 100.
    public var progressPercent: Double
    /// `export` for now; Frigate 0.18 sends it so other job types can follow.
    public var jobType: String
    /// The export case the export goes into, or nil.
    public var caseID: String?
    /// Start of the range that was asked for.
    public var requestStart: Timestamp
    /// End of the range that was asked for.
    public var requestEnd: Timestamp
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    /// Decodes Frigate's JSON.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: AnyKey("id"))
        status = try c.value("status", or: "")
        camera = try c.value("camera", or: "")
        name = try c.value("name", or: "")
        startTime = try c.value("start_time", or: Timestamp(0))
        endTime = try c.value("end_time", or: Timestamp(0))
        errorMessage = try c.value("error_message", or: "")
        currentStep = try c.value("current_step", or: "")
        progressPercent = try c.value("progress_percent", or: 0)
        jobType = try c.value("job_type", or: "")
        caseID = try c.optional("export_case_id")
        if caseID?.isEmpty == true { caseID = nil }
        requestStart = try c.value("request_start_time", or: Timestamp(0))
        requestEnd = try c.value("request_end_time", or: Timestamp(0))
        extra = try c.extras([
            "id", "status", "camera", "name", "start_time", "end_time", "error_message", "current_step",
            "progress_percent", "job_type", "export_case_id", "request_start_time", "request_end_time",
        ])
    }
}

/// Options for ``FrigateClient/startExport(camera:start:end:options:)``.
public struct ExportOptions: Sendable, Hashable {
    /// The friendly name shown in Frigate's UI. Frigate picks one when it's nil.
    public var name: String?
    /// Export the low resolution preview footage instead of the recordings.
    public var preview: Bool
    /// Speed the export up 25 times. On Frigate 0.18 this uses the custom export endpoint with Frigate's default
    /// timelapse settings; older servers get the `timelapse_25x` playback option.
    public var timelapse: Bool
    /// Puts the export in an existing export case. Needs an admin and Frigate 0.18; on older servers
    /// ``FrigateClient/startExport(camera:start:end:options:)`` throws ``FrigateUnsupported`` instead of quietly
    /// dropping it.
    public var caseID: String?
    /// The recorded stream to export. Left out of the request when nil. Needs Frigate 0.19; older servers ignore it
    /// and export the main recordings. Timelapse exports on 0.18 and later go to the custom export endpoint, which
    /// has no stream choice, so it isn't sent there.
    public var stream: ExportStream?

    /// Makes export options. Every setting is off by default.
    public init(
        name: String? = nil, preview: Bool = false, timelapse: Bool = false, caseID: String? = nil,
        stream: ExportStream? = nil
    ) {
        self.name = name
        self.preview = preview
        self.timelapse = timelapse
        self.caseID = caseID
        self.stream = stream
    }
}

/// The recorded stream an export is cut from. Frigate 0.19 can record a camera's sub stream too, usually kept
/// longer, so a clip can still be exported after the main recordings expired.
public enum ExportStream: String, Sendable, Hashable, CaseIterable {
    /// Main where it still exists, sub where it doesn't. Frigate's default.
    case auto
    /// The main stream only.
    case main
    /// The sub stream only.
    case sub
}

/// Frigate 0.18 reported an export job as failed or cancelled, from
/// ``FrigateClient/waitForExport(_:interval:timeout:)``.
public struct ExportFailed: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    public let id: String
    /// `failed` or `cancelled`.
    public let status: String
    /// Frigate's error message, often empty.
    public let message: String

    public init(id: String, status: String, message: String) {
        self.id = id
        self.status = status
        self.message = message
    }

    public var description: String {
        message.isEmpty ? "frigate: export \(id) \(status)" : "frigate: export \(id) \(status): \(message)"
    }

    public var errorDescription: String? { description }
}

/// ``FrigateClient/waitForExport(_:interval:timeout:)`` ran out of time.
public struct ExportTimedOut: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    public let id: String
    /// The timeout, in seconds.
    public let timeout: TimeInterval

    public init(id: String, timeout: TimeInterval) {
        self.id = id
        self.timeout = timeout
    }

    public var description: String {
        let secs = timeout == timeout.rounded() && abs(timeout) < 1e15 ? String(Int64(timeout)) : String(timeout)
        return "frigate: export \(id) was not done after \(secs) s"
    }

    public var errorDescription: String? { description }
}

extension FrigateClient {
    /// Unix seconds of 10000-01-01T00:00:00Z.
    static let year10000 = 253_402_300_800.0

    /// A time after the Unix epoch and before the year 10000.
    static func inRange(_ t: Timestamp) -> Bool {
        t.seconds.isFinite && t.seconds > 0 && t.seconds < year10000
    }

    /// A 404 that Frigate sent with its own message, as opposed to the framework's bare one for a missing route.
    static func frigateNotFound(_ e: FrigateError) -> Bool {
        guard case .api(404, let message?, _) = e else { return false }
        return !message.isEmpty && message != "Not Found"
    }

    /// Whether a version such as `0.15.2-abc` is older than `major.minor`. False when it doesn't parse.
    static func versionBefore(_ v: String, _ major: Int, _ minor: Int) -> Bool {
        let parts = v.trimmingCharacters(in: .whitespaces).split(separator: ".", maxSplits: 2)
        guard parts.count >= 2 else { return false }
        let first = parts[0].hasPrefix("v") ? parts[0].dropFirst() : parts[0]
        guard let ma = Int(first), let mi = Int(parts[1].prefix(while: \.isNumber)) else { return false }
        return ma < major || (ma == major && mi < minor)
    }

    /// Reads that skip the 5 second cache Frigate's nginx keeps for JSON GETs, so a change made a moment ago
    /// shows up.
    func getFresh<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        let (data, _) = try await send("GET", path, headers: ["X-Cache-Bypass": "1"])
        return try decode(T.self, data, context: "GET \(path)")
    }

    /// All exports on cameras the user can see, newest first. Export reads skip Frigate's short API cache.
    public func exports() async throws -> [Export] {
        try await getFresh("/exports", as: [Export]?.self) ?? []
    }

    /// One export. A missing one throws an error whose ``FrigateError/isNotFound`` is true.
    ///
    /// Frigate 0.18.4 answers 500 for an export that is in a case, because it can't encode the case's dates. Then
    /// this finds the export in ``exports()`` instead, and throws the 500 only when it isn't there.
    public func export(_ id: String) async throws -> Export {
        do {
            return try await getFresh("/exports/\(Escape.segment(id))", as: Export.self)
        } catch let err as FrigateError where err.status == 500 {
            if let list = try? await exports(), let e = list.first(where: { $0.id == id }) { return e }
            throw err
        }
    }

    /// The job behind an export started recently. Needs Frigate 0.18 or newer; older servers answer 404.
    public func exportJob(_ id: String) async throws -> ExportJob {
        try await getFresh("/jobs/export/\(Escape.segment(id))", as: ExportJob.self)
    }

    /// Asks Frigate to export a camera's footage between `start` and `end` and returns the new export's ID.
    ///
    /// Frigate works in whole seconds and writes the file in the background; use
    /// ``waitForExport(_:interval:timeout:)``. It answers 400 when nothing was recorded in the range. Both bounds
    /// must be after the Unix epoch and before the year 10000, with `end` after `start`, or this throws
    /// ``FrigateError/invalidArgument(_:)`` before sending.
    public func startExport(
        camera: String, start: Timestamp, end: Timestamp, options: ExportOptions = ExportOptions()
    ) async throws -> String {
        guard Self.inRange(start), Self.inRange(end) else {
            throw FrigateError.invalidArgument("export times must be after the Unix epoch and before the year 10000")
        }
        guard end.seconds > start.seconds else {
            throw FrigateError.invalidArgument("export needs an end after the start")
        }
        var body: [String: JSONValue] = ["source": .string(options.preview ? "preview" : "recordings")]
        if let name = options.name, !name.isEmpty { body["name"] = .string(name) }
        if let caseID = options.caseID, !caseID.isEmpty {
            // Older servers ignore the field and would file the export under no case.
            if let v = try? await version(), Self.versionBefore(v, 0, 18) {
                throw FrigateUnsupported(feature: "export cases")
            }
            body["export_case_id"] = .string(caseID)
        }
        let (s, e) = try Self.pathTimes(start, end)
        let tail = "/\(try Escape.segment(camera))/start/\(s)/end/\(e)"
        if options.timelapse {
            do {
                return try await startExport(at: "/export/custom" + tail, body: body)
            } catch FrigateError.api(404, "Not Found", _) {
                // Before 0.18 there is no custom endpoint and the route itself is missing.
                body["playback"] = .string("timelapse_25x")
            }
        }
        if let stream = options.stream { body["stream"] = .string(stream.rawValue) }
        return try await startExport(at: "/export" + tail, body: body)
    }

    private func startExport(at path: String, body: [String: JSONValue]) async throws -> String {
        let r = try await action("POST", path, body: .object(body))
        guard let id = r["export_id"]?.stringValue, !id.isEmpty else {
            throw FrigateError.rejected("POST \(path): no export_id in the response")
        }
        return id
    }

    /// Polls every `interval` seconds until the export is done and returns it.
    ///
    /// Throws ``ExportTimedOut`` after `timeout` seconds when one is given, and `CancellationError` when the task is
    /// cancelled. On Frigate 0.18 a failed or cancelled job throws ``ExportFailed``, and an ID with neither an export
    /// nor a job throws the 404. Older servers drop a failed export, so the wait runs until the timeout or the task
    /// is cancelled. The timeout is checked between polls; each request has the client's own timeout.
    public func waitForExport(_ id: String, interval: TimeInterval = 1, timeout: TimeInterval? = nil) async throws
        -> Export
    {
        let step = interval.isFinite && interval > 0 ? interval : 1
        let deadline = timeout.map { Date().addingTimeInterval(max(0, $0)) }
        while true {
            try Task.checkCancellation()
            do {
                if let e = try await pollExport(id) { return e }
            } catch {
                // Cancelled mid-request, URLSession throws its own error; report the cancellation.
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
            var wait = step
            if let deadline {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 { throw ExportTimedOut(id: id, timeout: timeout ?? 0) }
                wait = min(step, left)
            }
            try await Task.sleep(nanoseconds: UInt64(wait * 1e9))
        }
    }

    /// One poll: the export once it's done, nil while it isn't.
    private func pollExport(_ id: String) async throws -> Export? {
        do {
            let e = try await export(id)
            return e.inProgress ? nil : e
        } catch let err as FrigateError where err.isNotFound {
            // A queued export has no row yet. Frigate 0.18 can say whether the job is still coming.
            let job: ExportJob
            do {
                job = try await exportJob(id)
            } catch let jerr as FrigateError where jerr.isNotFound {
                // 0.18 knows neither the export nor a job: a wrong ID, or a job that ended a while ago.
                if Self.frigateNotFound(jerr) { throw err }
                return nil
            }
            if job.status == "failed" || job.status == "cancelled" {
                throw ExportFailed(id: id, status: job.status, message: job.errorMessage)
            }
            if job.status == "success" { throw err }  // finished, then deleted
            return nil
        }
    }

    /// Changes an export's friendly name. Needs an admin. Frigate 0.15 and older take the name in the path, which
    /// this handles by checking the server version first.
    public func renameExport(_ id: String, to name: String) async throws {
        guard !name.isEmpty else { throw FrigateError.invalidArgument("rename export needs a name") }
        let path = "/export/\(try Escape.segment(id))"
        let old = (try? await version()).map { Self.versionBefore($0, 0, 16) } ?? false
        if old {
            guard !name.contains("/") else {
                throw FrigateError.invalidArgument("this Frigate version can't take a / in an export name")
            }
            try await action("PATCH", path + "/" + Escape.segment(name))
        } else {
            try await action("PATCH", path + "/rename", body: .object(["name": .string(name)]))
        }
    }

    /// Deletes an export and its file. Needs an admin, and Frigate refuses while the file is being written.
    public func deleteExport(_ id: String) async throws {
        try await deleteExports([id])
    }

    /// Deletes several exports and their files in one call. Needs an admin.
    ///
    /// On Frigate 0.18 it is all or nothing: if one ID is unknown (404) or one export is still being written (400),
    /// none are deleted. Older servers have no bulk delete, so each export is deleted in turn and the first failure
    /// stops the rest. Repeated IDs are sent once.
    public func deleteExports(_ ids: [String]) async throws {
        let ids = try Self.checkIDs("delete exports", ids)
        do {
            try await action("POST", "/exports/delete", body: .object(["ids": .array(ids.map(JSONValue.string))]))
        } catch FrigateError.api(405, _, _) {
            // Before 0.18 each export had its own DELETE.
            for id in ids { try await action("DELETE", "/export/\(try Escape.segment(id))") }
        }
    }

    /// URL of an export's mp4. Frigate serves exports next to the API, behind the same auth.
    public func exportVideoURL(_ export: Export) throws -> URL {
        let file = export.videoPath.split(separator: "/").last.map(String.init) ?? ""
        guard !file.isEmpty, file != ".", file != ".." else {
            throw FrigateError.invalidArgument("export \(export.id) has no video path")
        }
        var root = baseURL.absoluteString
        if root.hasSuffix("/api") { root.removeLast(4) }
        guard let url = URL(string: root + "/exports/" + (try Escape.segment(file))) else {
            throw FrigateError.invalidArgument("bad video path \(export.videoPath.debugDescription)")
        }
        return url
    }

    /// Downloads an export's mp4 to `destination`, with the client's auth. The file streams to disk, so
    /// ``maxResponseSize`` doesn't apply. Replaces a file already there. Wait until the export is done first, or the
    /// file may be cut short.
    public func downloadExport(_ export: Export, to destination: URL) async throws {
        try await downloadFile(exportVideoURL(export), to: destination)
    }
}
