import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// A group of exports, for example all the clips about one incident. Frigate 0.18 added cases; on older servers the
/// case calls throw ``FrigateUnsupported``.
public struct ExportCase: Sendable, Equatable, Identifiable, Decodable {
    /// Frigate's ID for the case.
    public var id: String
    /// The case name, up to 100 characters.
    public var name: String
    /// The case description, or nil when it has none.
    public var description: String?
    /// When the case was made.
    public var createdAt: Timestamp
    /// When the case last changed.
    public var updatedAt: Timestamp
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    /// Makes a case value, for tests and previews.
    public init(
        id: String, name: String = "", description: String? = nil, createdAt: Timestamp = Timestamp(0),
        updatedAt: Timestamp = Timestamp(0), extra: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.extra = extra
    }

    /// Decodes Frigate's JSON.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = try c.decode(String.self, forKey: AnyKey("id"))
        name = try c.value("name", or: "")
        description = try c.optional("description")
        createdAt = try c.value("created_at", or: Timestamp(0))
        updatedAt = try c.value("updated_at", or: Timestamp(0))
        extra = try c.extras(["id", "name", "description", "created_at", "updated_at"])
    }
}

/// Narrows ``FrigateClient/exports(_:)``. Fields left at their defaults match everything.
public struct ExportsQuery: Sendable, Hashable {
    /// The ``caseID`` that matches exports in no case.
    public static let unassigned = "unassigned"

    /// Keeps the exports in one case, or in none with ``unassigned``.
    public var caseID: String?
    /// Keeps the exports of these cameras. Empty means all cameras.
    public var cameras: [String]
    /// Keeps exports whose range starts at or after this time.
    public var after: Timestamp?
    /// Keeps exports whose range starts at or before this time.
    public var before: Timestamp?

    /// Makes a query. With no arguments it matches every export.
    public init(caseID: String? = nil, cameras: [String] = [], after: Timestamp? = nil, before: Timestamp? = nil) {
        self.caseID = caseID
        self.cameras = cameras
        self.after = after
        self.before = before
    }

    var queryItems: [(String, String)] {
        var q: [(String, String)] = []
        if let caseID, !caseID.isEmpty { q.append(("export_case_id", caseID)) }
        q.list("cameras", cameras)
        q.add("start_date", after?.description)
        q.add("end_date", before?.description)
        return q
    }

    func matches(_ e: Export) -> Bool {
        if let caseID, !caseID.isEmpty {
            if caseID == Self.unassigned ? e.caseID != nil : e.caseID != caseID { return false }
        }
        if let after, e.date < after { return false }
        if let before, before < e.date { return false }
        return cameras.isEmpty || cameras.contains(e.camera)
    }
}

/// One export in a ``FrigateClient/startExports(_:options:)`` batch.
public struct BatchExportItem: Sendable, Hashable {
    /// The camera to export.
    public var camera: String
    /// Start of the range.
    public var start: Timestamp
    /// End of the range, after ``start``.
    public var end: Timestamp
    /// The friendly name. Frigate picks one when it's nil.
    public var name: String?
    /// Any string of yours, up to 128 characters, sent back in the item's result.
    public var clientItemID: String?

    /// Makes a batch item.
    public init(camera: String, start: Timestamp, end: Timestamp, name: String? = nil, clientItemID: String? = nil) {
        self.camera = camera
        self.start = start
        self.end = end
        self.name = name
        self.clientItemID = clientItemID
    }
}

/// Which case a ``FrigateClient/startExports(_:options:)`` batch goes into. With neither field set the exports belong
/// to no case.
public struct BatchExportOptions: Sendable, Hashable {
    /// Adds the exports to an existing case. Needs an admin; Frigate answers 403 to anyone else.
    public var caseID: String?
    /// Makes a new case for the batch when ``caseID`` is nil. Any user who can see the cameras can do this. Frigate
    /// drops the new case again if no export could be queued.
    public var newCaseName: String?
    /// The new case's description. Used only with ``newCaseName``.
    public var newCaseDescription: String?
    /// The recorded stream for every item in the batch. Left out of the request when nil. Needs Frigate 0.19; 0.18
    /// ignores it and exports the main recordings.
    public var stream: ExportStream?

    /// Makes batch options. With no arguments the exports belong to no case.
    public init(
        caseID: String? = nil, newCaseName: String? = nil, newCaseDescription: String? = nil,
        stream: ExportStream? = nil
    ) {
        self.caseID = caseID
        self.newCaseName = newCaseName
        self.newCaseDescription = newCaseDescription
        self.stream = stream
    }
}

/// Frigate's answer to ``FrigateClient/startExports(_:options:)``.
public struct BatchExportResult: Sendable, Equatable, Decodable {
    /// The case the batch went into, or nil.
    public var caseID: String?
    /// The exports that were queued.
    public var exportIDs: [String]
    /// One result per item, in request order.
    public var results: [BatchExportItemResult]
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    /// Decodes Frigate's JSON.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        caseID = try c.optional("export_case_id")
        exportIDs = try c.optional("export_ids") ?? []
        results = try c.optional("results") ?? []
        extra = try c.extras(["export_case_id", "export_ids", "results"])
    }
}

/// The result for one item of an export batch.
public struct BatchExportItemResult: Sendable, Equatable, Decodable {
    /// The item's camera.
    public var camera: String
    /// The new export's ID, or nil when the item failed.
    public var exportID: String?
    /// Whether the item was queued.
    public var success: Bool
    /// The job status, such as `queued`, when it was.
    public var status: String?
    /// Why the item failed, such as no recordings in the range.
    public var error: String?
    /// The item's position in the request.
    public var itemIndex: Int
    /// The ``BatchExportItem/clientItemID`` you sent, if any.
    public var clientItemID: String?
    /// Fields not listed above.
    public var extra: [String: JSONValue]

    /// Decodes Frigate's JSON.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        camera = try c.value("camera", or: "")
        exportID = try c.optional("export_id")
        success = try c.value("success", or: false)
        status = try c.optional("status")
        error = try c.optional("error")
        itemIndex = try c.value("item_index", or: 0)
        clientItemID = try c.optional("client_item_id")
        extra = try c.extras(["camera", "export_id", "success", "status", "error", "item_index", "client_item_id"])
    }
}

/// The server is too old to have a route for the call: export cases, batch exports, export jobs or moving exports
/// between cases (Frigate 0.18), or recognized license plates (Frigate 0.16).
///
/// Thrown instead of the bare 404 or 405 an older server answers. A 404 that Frigate sends with its own message, such
/// as an unknown case ID, stays a ``FrigateError``.
public struct FrigateUnsupported: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    /// What needs a newer server, such as `export cases`.
    public let feature: String
    /// The oldest Frigate version that has it, such as `0.18`.
    public let minimumVersion: String
    /// The server's answer, when there was one.
    public let underlying: FrigateError?

    /// Makes the error.
    public init(feature: String, minimumVersion: String = "0.18", underlying: FrigateError? = nil) {
        self.feature = feature
        self.minimumVersion = minimumVersion
        self.underlying = underlying
    }

    /// A one line message, such as `frigate: export cases need Frigate 0.18 or newer`.
    public var description: String {
        let line = "frigate: \(feature) need Frigate \(minimumVersion) or newer"
        return underlying.map { "\(line) (\($0))" } ?? line
    }

    /// Same as ``description``.
    public var errorDescription: String? { description }
}

extension FrigateClient {
    /// The most items Frigate takes in one ``startExports(_:options:)`` call.
    public static let maxBatchExports = 50

    /// The answer an older server gives for a route it doesn't have: FastAPI's 404 with the detail `Not Found`, or a
    /// 405 when the path collides with another route. Any other 404 stays a plain error.
    /// `also` is one more 404 message that means the same for a given call, for a path an older server routes
    /// somewhere else.
    static func missingRoute(_ e: FrigateError, also: String? = nil) -> Bool {
        if case .api(404, let message?, _) = e, message == "Not Found" || message == also { return true }
        return e.status == 405
    }

    @discardableResult
    func orUnsupported<T>(
        _ feature: String, since minimumVersion: String = "0.18", alsoMissing: String? = nil,
        _ body: () async throws -> T
    ) async throws -> T {
        do {
            return try await body()
        } catch let e as FrigateError where Self.missingRoute(e, also: alsoMissing) {
            throw FrigateUnsupported(feature: feature, minimumVersion: minimumVersion, underlying: e)
        }
    }

    /// Checks the IDs and drops repeats, keeping the order. Frigate compares how many exports it found with how many
    /// IDs it got, so a repeated ID would read as a missing export.
    static func checkIDs(_ what: String, _ ids: [String]) throws -> [String] {
        if ids.isEmpty || ids.contains(where: \.isEmpty) {
            throw FrigateError.invalidArgument("\(what): no IDs given, or an empty one")
        }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    func casePath(_ id: String) throws -> String { "/cases/\(try Escape.segment(id))" }

    /// The exports that match `query`, newest first. Export reads skip Frigate's short API cache.
    ///
    /// Frigate 0.18 filters on the server; older servers send every export and the filter runs here, so the answer is
    /// the same either way.
    public func exports(_ query: ExportsQuery) async throws -> [Export] {
        let (data, _) = try await send("GET", "/exports", query: query.queryItems, headers: ["X-Cache-Bypass": "1"])
        let all = try decode([Export]?.self, data, context: "GET /exports") ?? []
        return all.filter(query.matches)
    }

    /// All export cases, newest first.
    public func exportCases() async throws -> [ExportCase] {
        try await orUnsupported("export cases") { try await getFresh("/cases", as: [ExportCase]?.self) ?? [] }
    }

    /// One export case. An unknown ID throws an error whose ``FrigateError/isNotFound`` is true.
    public func exportCase(_ id: String) async throws -> ExportCase {
        let path = try casePath(id)
        return try await orUnsupported("export cases") { try await getFresh(path, as: ExportCase.self) }
    }

    /// Makes a new export case and returns it. Needs an admin. Frigate caps the name at 100 characters.
    public func createExportCase(name: String, description: String? = nil) async throws -> ExportCase {
        guard !name.isEmpty else { throw FrigateError.invalidArgument("export case needs a name") }
        var body: [String: JSONValue] = ["name": .string(name)]
        if let description, !description.isEmpty { body["description"] = .string(description) }
        return try await orUnsupported("export cases") {
            let (data, _) = try await send("POST", "/cases", body: .object(body))
            return try decode(ExportCase.self, data, context: "POST /cases")
        }
    }

    /// Changes a case's name, description or both. Nil arguments stay as they are; an empty description clears it.
    /// Needs an admin.
    public func updateExportCase(_ id: String, name: String? = nil, description: String? = nil) async throws {
        guard name != nil || description != nil else {
            throw FrigateError.invalidArgument("update export case has nothing to change")
        }
        if name?.isEmpty == true { throw FrigateError.invalidArgument("export case name can't be empty") }
        var body: [String: JSONValue] = [:]
        if let name { body["name"] = .string(name) }
        if let description { body["description"] = .string(description) }
        let path = try casePath(id)
        try await orUnsupported("export cases") { try await action("PATCH", path, body: .object(body)) }
    }

    /// Deletes a case. Needs an admin. With `deleteExports` false its exports stay and belong to no case; with true
    /// they are deleted too, along with any of its exports still queued.
    public func deleteExportCase(_ id: String, deleteExports: Bool = false) async throws {
        let path = try casePath(id)
        let query = deleteExports ? [("delete_exports", "true")] : []
        try await orUnsupported("export cases") { try await action("DELETE", path, query: query) }
    }

    /// Moves exports into a case, or out of any case when `caseID` is nil. Needs an admin. All or nothing: an unknown
    /// export or case is a 404 and nothing changes. Repeated IDs are sent once.
    public func assignExports(_ ids: [String], to caseID: String?) async throws {
        let ids = try Self.checkIDs("assign exports", ids)
        let target: JSONValue = caseID.flatMap { $0.isEmpty ? nil : JSONValue.string($0) } ?? .null
        let body: JSONValue = .object(["ids": .array(ids.map(JSONValue.string)), "export_case_id": target])
        try await orUnsupported("export cases") { try await action("POST", "/exports/reassign", body: body) }
    }

    /// Takes exports out of whatever case they are in. Same as ``assignExports(_:to:)`` with nil.
    public func unassignExports(_ ids: [String]) async throws {
        try await assignExports(ids, to: nil)
    }

    /// The exports that are queued or running on cameras the user can see.
    public func exportJobs() async throws -> [ExportJob] {
        try await orUnsupported("export jobs") { try await getFresh("/jobs/export", as: [ExportJob]?.self) ?? [] }
    }

    /// Queues up to ``maxBatchExports`` exports in one call, each with its own camera and range, and can file them all
    /// in one case.
    ///
    /// Items Frigate can't export, such as a range with no recordings, fail on their own and the rest go ahead; see
    /// each item's result. Frigate answers 400 when no item could be queued and 503 when its export queue has no room
    /// for the whole batch. An existing ``BatchExportOptions/caseID`` wins over a new case and needs an admin; any user who
    /// can see the cameras can start a batch into a new case. Bad items throw
    /// ``FrigateError/invalidArgument(_:)`` before sending, with the same range rules as
    /// ``startExport(camera:start:end:options:)``. Use ``waitForExport(_:interval:timeout:)`` on each ID.
    public func startExports(_ items: [BatchExportItem], options: BatchExportOptions = BatchExportOptions())
        async throws -> BatchExportResult
    {
        guard (1...Self.maxBatchExports).contains(items.count) else {
            throw FrigateError.invalidArgument("a batch takes 1 to \(Self.maxBatchExports) exports, got \(items.count)")
        }
        var wire: [JSONValue] = []
        for (i, it) in items.enumerated() {
            guard !it.camera.isEmpty else { throw FrigateError.invalidArgument("startExports item \(i) has no camera") }
            guard Self.inRange(it.start), Self.inRange(it.end) else {
                throw FrigateError.invalidArgument(
                    "startExports item \(i): times must be after the Unix epoch and before the year 10000")
            }
            guard it.end.seconds > it.start.seconds else {
                throw FrigateError.invalidArgument("startExports item \(i) needs an end after the start")
            }
            var o: [String: JSONValue] = [
                "camera": .string(it.camera), "start_time": .number(it.start.seconds),
                "end_time": .number(it.end.seconds),
            ]
            if let n = it.name, !n.isEmpty { o["friendly_name"] = .string(n) }
            if let c = it.clientItemID, !c.isEmpty { o["client_item_id"] = .string(c) }
            wire.append(.object(o))
        }
        var body: [String: JSONValue] = ["items": .array(wire)]
        if let id = options.caseID, !id.isEmpty {
            body["export_case_id"] = .string(id)
        } else if let name = options.newCaseName, !name.isEmpty {
            body["new_case_name"] = .string(name)
            if let d = options.newCaseDescription, !d.isEmpty { body["new_case_description"] = .string(d) }
        }
        if let stream = options.stream { body["stream"] = .string(stream.rawValue) }
        return try await orUnsupported("batch exports") {
            let (data, _) = try await send("POST", "/exports/batch", body: .object(body))
            return try decode(BatchExportResult.self, data, context: "POST /exports/batch")
        }
    }

    /// Where nginx serves an export's thumbnail, or nil when it has none.
    static func exportThumbPath(_ e: Export) -> String? {
        let media = "/media/frigate/"
        if e.thumbPath.hasPrefix(media) {
            let rest = standardPath(String(e.thumbPath.dropFirst(media.count - 1)))
            if rest.hasPrefix("/clips/") { return rest }
        }
        guard let base = e.thumbPath.split(separator: "/").last, base != ".", base != ".." else { return nil }
        return "/clips/export/" + base
    }

    /// An absolute path with `.`, `..` and repeated slashes resolved, like Go's `path.Clean`.
    static func standardPath(_ p: String) -> String {
        var out: [Substring] = []
        for part in p.split(separator: "/") where part != "." {
            if part == ".." { _ = out.popLast() } else { out.append(part) }
        }
        return "/" + out.joined(separator: "/")
    }

    /// The server root: ``baseURL`` without `/api`.
    var rootURLString: String {
        var root = baseURL.absoluteString
        if root.hasSuffix("/api") { root.removeLast(4) }
        return root
    }

    /// URL of an export's thumbnail, a WebP or JPEG image served next to the API behind the same auth. Nil when the
    /// export has no thumbnail. Works on any Frigate version that has exports.
    public func exportThumbnailURL(_ export: Export) -> URL? {
        guard let path = Self.exportThumbPath(export) else { return nil }
        return URL(string: rootURLString + Escape.encode(path, Escape.pathBytes))
    }

    /// Downloads an export's thumbnail. Capped by ``maxResponseSize``. Throws
    /// ``FrigateError/invalidArgument(_:)`` when the export has no thumbnail.
    public func exportThumbnail(_ export: Export) async throws -> Data {
        guard let url = exportThumbnailURL(export) else {
            throw FrigateError.invalidArgument("export \(export.id) has no thumbnail")
        }
        let context = "GET \(url.path)"
        let (data, _) = try await withAuthRetry { token in
            try await self.session.fetch(
                self.makeRequest("GET", url, token: token, body: nil), limit: self.maxResponseSize, context: context)
        } response: { data, http in
            (http, data)
        }
        return data
    }

    /// URL of a zip holding every finished export in a case.
    public func exportCaseArchiveURL(_ id: String) throws -> URL {
        try url(try casePath(id) + "/download")
    }

    /// Downloads a zip of every finished export in a case that the user can see to `destination`, with the client's
    /// auth. It streams to disk, so ``maxResponseSize`` doesn't apply. Replaces a file already there. A case with no
    /// finished exports is a 404.
    public func downloadExportCaseArchive(_ id: String, to destination: URL) async throws {
        let source = try exportCaseArchiveURL(id)
        try await orUnsupported("export cases") { try await downloadFile(source, to: destination) }
    }
}
