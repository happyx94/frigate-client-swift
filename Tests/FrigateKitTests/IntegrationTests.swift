import Foundation
import XCTest

@testable import FrigateKit

/// Runs against a real Frigate. CI starts one in Docker with integration/config.yml.
/// FRIGATE_URL is the unauthenticated port (5000), FRIGATE_AUTH_URL the authenticated one (8971).
/// Without FRIGATE_URL these tests skip, and fail instead when FRIGATE_REQUIRED is set.
final class IntegrationTests: XCTestCase {
    func env(_ name: String) throws -> String {
        guard let v = ProcessInfo.processInfo.environment[name], !v.isEmpty else {
            if ProcessInfo.processInfo.environment["FRIGATE_REQUIRED"] != nil {
                XCTFail("\(name) not set but FRIGATE_REQUIRED is")
            }
            throw XCTSkip("\(name) not set")
        }
        return v
    }

    func until<T>(_ what: String, _ seconds: TimeInterval, _ body: () async -> T?) async throws -> T {
        let end = Date().addingTimeInterval(seconds)
        while true {
            if let v = await body() { return v }
            guard Date() < end else { throw FrigateError.invalidArgument("timed out waiting for \(what)") }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    func testSystemEndpoints() async throws {
        let c = try FrigateClient(try env("FRIGATE_URL"))
        let v = try await c.version()
        XCTAssertTrue(v.first?.isNumber == true, v)
        let names = try await c.cameraNames()
        XCTAssertEqual(names, ["test_cam"])
        let cfg = try await c.config()
        XCTAssertNotNil(cfg["cameras"]?["test_cam"]?.objectValue)
        let stats = try await until("camera stats", 60) { () -> Stats? in
            guard let s = try? await c.stats(), s.cameras["test_cam"] != nil else { return nil }
            return s
        }
        XCTAssertGreaterThanOrEqual(stats.service.uptime, 0)
        XCTAssertFalse(stats.service.version.isEmpty)
        let jpg = try await until("latest frame", 60) {
            try? await c.latestFrame(camera: "test_cam", options: SnapshotOptions(height: 180))
        }
        XCTAssertEqual(jpg.prefix(2), Data([0xff, 0xd8]))
        print("passed: system endpoints, Frigate \(v)")
    }

    func testManualEventLifecycle() async throws {
        let c = try FrigateClient(try env("FRIGATE_URL"))
        let id = try await c.createEvent(
            camera: "test_cam", label: "doorbell", options: ManualEventOptions(subLabel: "ring", score: 0.9, open: true))
        XCTAssertFalse(id.isEmpty)
        let ev = try await until("event", 30) { try? await c.event(id) }
        XCTAssertEqual(ev.camera, "test_cam")
        XCTAssertEqual(ev.label, "doorbell")
        XCTAssertGreaterThan(ev.startTime.seconds, 1.6e9)
        XCTAssertTrue(ev.inProgress)

        try await c.endEvent(id)
        _ = try await until("event end", 30) { try? await c.event(id).inProgress == false ? true : nil }
        try await c.setSubLabel(id, to: "Alice", score: 0.8)
        try await c.setDescription(id, to: "integration test")
        try await (c as any RetainCalls).retainEvent(id)
        let done = try await until("sub label and retain", 30) { () -> Event? in
            guard let e = try? await c.event(id), e.subLabel == "Alice", e.retainIndefinitely else { return nil }
            return e
        }
        XCTAssertEqual(done.data.description, "integration test")
        XCTAssertNotNil(done.duration)

        let list = try await c.events(EventsQuery(cameras: ["test_cam"], labels: ["doorbell"], limit: 10))
        XCTAssertTrue(list.contains { $0.id == id })
        var favs = EventsQuery(after: done.startTime - 60)
        favs.setFavorites(true)
        let after = try await c.events(favs)
        XCTAssertTrue(after.contains { $0.id == id })

        // Review items come from the review maintainer; decode whatever is there.
        let reviews = try await c.reviews(ReviewsQuery(cameras: ["test_cam"], after: done.startTime - 60))
        for r in reviews { XCTAssertEqual(r.camera, "test_cam") }
        if let r = reviews.first {
            let again = try await c.review(r.id)
            XCTAssertEqual(again.id, r.id)
            // has_been_reviewed is per user and only filled in on the list endpoint.
            let window = ReviewsQuery(cameras: ["test_cam"], after: done.startTime - 60)
            func reviewed() async -> Bool? {
                try? await c.reviews(window).first { $0.id == r.id }?.hasBeenReviewed
            }
            try await c.markReviewed([r.id])
            _ = try await until("reviewed", 30) { await reviewed() == true ? true : nil }
            try await c.markUnreviewed([r.id])
            _ = try await until("unreviewed", 30) { await reviewed() == false ? true : nil }
        }

        try await (c as any RetainCalls).unretainEvent(id)
        try await c.deleteEvent(id)
        _ = try await until("delete", 30) { () -> Bool? in
            do {
                _ = try await c.event(id)
                return nil
            } catch let e as FrigateError where e.isNotFound {
                return true
            } catch {
                return nil
            }
        }
        print("passed: manual event lifecycle, \(reviews.count) review items")
    }

    func testLookupsTimelineAndReviewSummary() async throws {
        let c = try FrigateClient(try env("FRIGATE_URL"))
        let id = try await c.createEvent(
            camera: "test_cam", label: "package", options: ManualEventOptions(subLabel: "Carol, Dave", duration: 5))
        _ = try await until("label", 30) { try? await c.labels().contains("package") == true ? true : nil }
        let onCam = try await c.labels(camera: "test_cam")
        XCTAssertTrue(onCam.contains("package"))
        await assertThrows(try await c.labels(camera: "no_such_cam")) { XCTAssertEqual($0.status, 403) }
        _ = try await until("sub label", 30) { try? await c.subLabels().contains("Carol, Dave") == true ? true : nil }
        let split = try await c.subLabels(splitJoined: true)
        XCTAssertTrue(split.contains("Carol") && split.contains("Dave"), "\(split)")

        let entries = try await until("timeline", 30) { () -> [TimelineEntry]? in
            guard let t = try? await c.timeline(TimelineQuery(sourceIDs: [id])), !t.isEmpty else { return nil }
            return t
        }
        XCTAssertEqual(entries[0].sourceID, id)
        XCTAssertEqual(entries[0].camera, "test_cam")
        XCTAssertEqual(entries[0].source, "api")
        XCTAssertEqual(entries[0].classType, .external)
        XCTAssertEqual(entries[0].label, "package")
        XCTAssertGreaterThan(entries[0].timestamp.seconds, 1.6e9)
        let few = try await c.timeline(TimelineQuery(camera: "test_cam", limit: 5))
        XCTAssertLessThanOrEqual(few.count, 5)
        let other = try await c.timeline(TimelineQuery(camera: "no_such_cam"))
        XCTAssertTrue(other.isEmpty)

        // Frigate writes the plate into the stored event, ended or not, so both reads pick it up.
        func plateShows(_ want: Bool) async -> Bool? {
            guard let e = try? await c.event(id), let plates = try? await c.recognizedLicensePlates() else { return nil }
            let onEvent = e.data.recognizedLicensePlate == "ABC123"
            return onEvent == want && plates.contains("ABC123") == want ? true : nil
        }
        try await c.setRecognizedLicensePlate(id, to: "ABC123", score: 0.9)
        _ = try await until("plate set", 30) { await plateShows(true) }
        try await c.setRecognizedLicensePlate(id, to: "")
        _ = try await until("plate cleared", 30) { await plateShows(false) }
        await assertThrows(try await c.setRecognizedLicensePlate("1.0-nosuchevent", to: "ABC123")) {
            XCTAssertTrue($0.isNotFound)
        }

        // Once the event has a review item, the summary counts it. Review timing depends on the camera's frames
        // reaching Frigate, so a missing item is logged rather than failed.
        let query = ReviewSummaryQuery(cameras: ["test_cam"], timeZone: "America/Chicago")
        var summary = try await c.reviewSummary(query)
        if (try? await until("review item", 120) { try? await c.review(forEvent: id) }) != nil {
            summary = try await until("summary count", 30) { () -> ReviewSummary? in
                guard let s = try? await c.reviewSummary(query),
                    s.last24Hours.totalAlerts + s.last24Hours.totalDetections >= 1
                else { return nil }
                return s
            }
        } else {
            print("no review item for \(id) within 2 minutes; summary count not checked")
        }
        for d in summary.days { XCTAssertTrue(ReviewSummary.isDay(d.day), d.day) }

        // Unknown IDs are ignored, so this checks the route and the admin role without deleting anything.
        try await c.deleteReviews(["1.0-nosuchreview"])
        await assertThrows(try await c.deleteReviews([]))

        try? await c.endEvent(id)
        try await c.deleteEvent(id)
        print("passed: lookups, timeline and review summary, \(entries.count) timeline entries, \(summary.days.count) days")
    }

    func testRecordings() async throws {
        let c = try FrigateClient(try env("FRIGATE_URL"))
        // The test camera records 10 second segments; wait for a few to land.
        let recs = try await until("recordings", 180) { () -> [Recording]? in
            guard let r = try? await c.recordings(camera: "test_cam"), r.count >= 2 else { return nil }
            return r
        }
        for (i, r) in recs.enumerated() {
            XCTAssertGreaterThan(r.endTime, r.startTime)
            XCTAssertGreaterThan(r.duration, 0)
            if i > 0 { XCTAssertGreaterThanOrEqual(r.startTime, recs[i - 1].startTime) }
        }
        let first = recs[0]
        let last = recs[recs.count - 1]

        // Nothing was recorded in 1970.
        let none = try await c.recordings(camera: "test_cam", after: Timestamp(1000), before: Timestamp(4600))
        XCTAssertTrue(none.isEmpty)

        let days = try await c.recordingsSummary(camera: "test_cam")
        XCTAssertFalse(days.isEmpty)
        XCTAssertFalse(days[0].hours.isEmpty)
        XCTAssertEqual(days[0].day.count, 10)
        let all = try await c.recordingDays(cameras: ["test_cam"], timeZone: "utc")
        XCTAssertTrue(all.contains(days[0].day))
        let other = try await c.recordingDays(cameras: ["no_such_cam"])
        XCTAssertTrue(other.isEmpty)

        // The 1970 hour is one gap. Frigate counts a step as recorded when any segment overlaps it, so the recorded
        // span in one step, and the inside of a segment at 1 s steps, have no gaps.
        let gaps = try await c.recordingGaps(cameras: ["test_cam"], after: Timestamp(1000), before: Timestamp(4600))
        XCTAssertEqual(gaps, [RecordingGap(startTime: Timestamp(1000), endTime: Timestamp(4600))])
        let span = last.endTime.seconds - first.startTime.seconds + 2
        let covered = try await c.recordingGaps(
            cameras: ["test_cam"], after: first.startTime, before: last.endTime, scale: span)
        XCTAssertEqual(covered, [])
        for r in [first, last] where r.endTime.seconds - r.startTime.seconds > 2 {
            let inside = try await c.recordingGaps(
                cameras: ["test_cam"], after: Timestamp(r.startTime.seconds + 0.5),
                before: Timestamp(r.endTime.seconds - 0.5), scale: 1)
            XCTAssertEqual(inside, [], "\(r.startTime.seconds)-\(r.endTime.seconds)")
        }

        let clip = try await c.recordingClip(camera: "test_cam", start: recs[0].startTime, end: recs[0].endTime)
        XCTAssertGreaterThan(clip.count, 1000)
        XCTAssertEqual(String(decoding: clip.dropFirst(4).prefix(4), as: UTF8.self), "ftyp")

        // Nothing recorded gives a 400.
        do {
            _ = try await c.recordingClip(camera: "test_cam", start: Timestamp(1000), end: Timestamp(1010))
            XCTFail("clip of an empty range")
        } catch let e as FrigateError {
            XCTAssertEqual(e.status, 400)
        }

        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("fc-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: dest) }
        try await c.download(
            try c.recordingClipURL(camera: "test_cam", start: recs[0].startTime, end: recs[0].endTime), to: dest)
        let size = try FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(size, 1000)
        print("passed: recordings, \(recs.count) segments, clip \(clip.count) bytes")
    }

    func testExports() async throws {
        // The internal port acts as admin, which renaming and deleting need.
        let admin = try FrigateClient(try env("FRIGATE_URL"))
        let proxy = ProcessInfo.processInfo.environment["FRIGATE_PROXY_SECRET"].map { FrigateClient.ProxyAuth(secret: $0) }
        let viewer = try FrigateClient(
            try env("FRIGATE_AUTH_URL"), auth: .login(user: try env("FRIGATE_USER"), password: try env("FRIGATE_PASSWORD")),
            proxy: proxy)
        let recs = try await until("two recordings", 180) { () -> [Recording]? in
            guard let r = try? await admin.recordings(camera: "test_cam"), r.count >= 2 else { return nil }
            return r
        }
        let (start, end) = (recs[0].startTime, recs[1].endTime)
        var created: [String] = []
        do {
            // A viewer can export a camera it can see.
            let id = try await viewer.startExport(
                camera: "test_cam", start: start, end: end, options: ExportOptions(name: "ci export"))
            created.append(id)
            let e = try await viewer.waitForExport(id, interval: 0.5, timeout: 120)
            XCTAssertEqual(e.id, id)
            XCTAssertEqual(e.camera, "test_cam")
            XCTAssertEqual(e.name, "ci export")
            XCTAssertFalse(e.inProgress)
            let listed = try await viewer.exports()
            XCTAssertTrue(listed.contains { $0.id == id })

            // The file is served next to the API, behind the same auth, and streams to disk.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fc-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let dest = dir.appendingPathComponent("export.mp4")
            try await viewer.downloadExport(e, to: dest)
            let handle = try FileHandle(forReadingFrom: dest)
            defer { try? handle.close() }
            let head = handle.readData(ofLength: 1024)
            XCTAssertEqual(head.count, 1024)
            XCTAssertEqual(String(decoding: head[4..<8], as: UTF8.self), "ftyp")

            // Renaming needs an admin.
            await assertThrows(try await viewer.renameExport(id, to: "renamed")) { XCTAssertEqual($0.status, 403) }
            try await admin.renameExport(id, to: "renamed")
            let renamed = try await viewer.export(id)
            XCTAssertEqual(renamed.name, "renamed")

            // A timelapse goes through the custom endpoint on 0.18.
            let tl = try await admin.startExport(
                camera: "test_cam", start: start, end: end, options: ExportOptions(name: "ci timelapse", timelapse: true))
            created.append(tl)
            let t = try await admin.waitForExport(tl, interval: 0.5, timeout: 120)
            XCTAssertEqual(t.name, "ci timelapse")
            XCTAssertFalse(t.inProgress)

            // Nothing recorded in 1970.
            await assertThrows(try await viewer.startExport(camera: "test_cam", start: Timestamp(1000), end: Timestamp(1030))) {
                XCTAssertEqual($0.status, 400)
            }

            for x in [id, tl] {
                try await admin.deleteExport(x)
                await assertThrows(try await viewer.export(x)) { XCTAssertTrue($0.isNotFound) }
            }
            created = []
        } catch {
            for x in created { try? await admin.deleteExport(x) }
            throw error
        }
        print("passed: exports")
    }

    func testExportCases() async throws {
        let admin = try FrigateClient(try env("FRIGATE_URL"))
        let proxy = ProcessInfo.processInfo.environment["FRIGATE_PROXY_SECRET"].map { FrigateClient.ProxyAuth(secret: $0) }
        let viewer = try FrigateClient(
            try env("FRIGATE_AUTH_URL"), auth: .login(user: try env("FRIGATE_USER"), password: try env("FRIGATE_PASSWORD")),
            proxy: proxy)
        let recs = try await until("two recordings", 180) { () -> [Recording]? in
            guard let r = try? await viewer.recordings(camera: "test_cam"), r.count >= 2 else { return nil }
            return r
        }
        let (start, end) = (recs[0].startTime, recs[1].endTime)
        func forbidden<T>(_ body: @autoclosure () async throws -> T, line: UInt = #line) async {
            await assertThrows(try await body(), line: line) { XCTAssertEqual($0.status, 403, "\($0)", line: line) }
        }
        // A FrigateUnsupported (no such route) is a different type, so assertThrows fails on it here.
        func notFound<T>(_ body: @autoclosure () async throws -> T, line: UInt = #line) async {
            await assertThrows(try await body(), line: line) { XCTAssertTrue($0.isNotFound, "\($0)", line: line) }
        }
        func ids(_ q: ExportsQuery) async throws -> Set<String> { Set(try await viewer.exports(q).map(\.id)) }
        var cases: [String] = []
        defer {
            // Best effort cleanup if a step failed.
            let left = cases
            Task { for id in left { try? await admin.deleteExportCase(id, deleteExports: true) } }
        }

        // Making a case needs an admin; anyone can read them.
        await forbidden(try await viewer.createExportCase(name: "viewer case"))
        let kase = try await admin.createExportCase(name: "ci case", description: "made by CI")
        cases.append(kase.id)
        XCTAssertFalse(kase.id.isEmpty)
        XCTAssertEqual(kase.name, "ci case")
        XCTAssertEqual(kase.description, "made by CI")
        XCTAssertFalse(kase.createdAt.isZero)
        let got = try await viewer.exportCase(kase.id)
        XCTAssertEqual(got.name, "ci case")
        await notFound(try await viewer.exportCase("no_such_case"))
        try await admin.updateExportCase(kase.id, name: "ci case renamed")
        let all = try await viewer.exportCases()
        XCTAssertTrue(all.contains { $0.id == kase.id && $0.name == "ci case renamed" && $0.description == "made by CI" })

        // An export started straight into the case.
        let id = try await admin.startExport(
            camera: "test_cam", start: start, end: end, options: ExportOptions(name: "ci case export", caseID: kase.id))
        let e = try await viewer.waitForExport(id, interval: 0.5, timeout: 120)
        XCTAssertEqual(e.caseID, kase.id)
        do {
            _ = try await viewer.request("GET", "/exports/\(id)")
            print("GET /exports/{id} for an export in a case: 200")
        } catch {
            print("GET /exports/{id} for an export in a case: \(error)")
        }
        let byCase = try await ids(ExportsQuery(caseID: kase.id))
        XCTAssertEqual(byCase, [id])
        let unassigned = try await ids(ExportsQuery(caseID: ExportsQuery.unassigned))
        XCTAssertFalse(unassigned.contains(id))
        let otherCam = try await ids(ExportsQuery(cameras: ["not_a_cam"]))
        XCTAssertEqual(otherCam, [])
        let camAndDates = try await ids(ExportsQuery(cameras: ["test_cam"], after: start - 1, before: end))
        XCTAssertTrue(camAndDates.contains(id))

        // The thumbnail is served next to the API.
        if !e.thumbPath.isEmpty {
            let img = try await viewer.exportThumbnail(e)
            XCTAssertFalse(img.isEmpty)
        }

        // A viewer can batch exports into a new case, but not into an existing one.
        await forbidden(
            try await viewer.startExports(
                [BatchExportItem(camera: "test_cam", start: start, end: end)], options: BatchExportOptions(caseID: kase.id)))
        let res = try await viewer.startExports(
            [
                BatchExportItem(camera: "test_cam", start: start, end: end, name: "ci batch 1", clientItemID: "one"),
                BatchExportItem(camera: "test_cam", start: Timestamp(1000), end: Timestamp(1030), clientItemID: "empty"),
                BatchExportItem(camera: "test_cam", start: start, end: end, name: "ci batch 2", clientItemID: "two"),
            ], options: BatchExportOptions(newCaseName: "ci batch case"))
        let batchCase = try XCTUnwrap(res.caseID)
        cases.append(batchCase)
        XCTAssertEqual(res.exportIDs.count, 2)
        XCTAssertEqual(res.results.count, 3)
        guard res.exportIDs.count == 2, res.results.count == 3 else { return }
        XCTAssertTrue(res.results[0].success)
        XCTAssertEqual(res.results[0].clientItemID, "one")
        XCTAssertFalse(res.results[1].success)
        XCTAssertEqual(res.results[1].itemIndex, 1)
        XCTAssertFalse(res.results[1].error?.isEmpty ?? true)
        XCTAssertTrue(res.results[2].success)
        XCTAssertEqual(res.results[2].clientItemID, "two")
        _ = try await viewer.exportJobs()
        for x in res.exportIDs {
            let b = try await viewer.waitForExport(x, interval: 0.5, timeout: 120)
            XCTAssertEqual(b.caseID, batchCase)
        }
        let inBatch = try await ids(ExportsQuery(caseID: batchCase))
        XCTAssertEqual(inBatch.count, 2)

        // The case downloads as one zip.
        let zip = FileManager.default.temporaryDirectory.appendingPathComponent("fc-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: zip) }
        try await viewer.downloadExportCaseArchive(batchCase, to: zip)
        let handle = try FileHandle(forReadingFrom: zip)
        let head = handle.readData(ofLength: 4)
        try? handle.close()
        XCTAssertEqual(head, Data([0x50, 0x4b, 3, 4]))

        // Moving exports between cases needs an admin.
        let first = res.exportIDs[0]
        await forbidden(try await viewer.assignExports([first], to: kase.id))
        try await admin.assignExports([first], to: kase.id)
        let afterAssign = try await ids(ExportsQuery(caseID: kase.id))
        XCTAssertEqual(afterAssign, [id, first])
        try await admin.unassignExports([first])
        let afterUnassign = try await ids(ExportsQuery(caseID: ExportsQuery.unassigned))
        XCTAssertTrue(afterUnassign.contains(first))
        await notFound(try await admin.assignExports([first], to: "no_such_case"))

        // Deleting a case keeps its exports unless asked; they end up in no case.
        try await admin.deleteExportCase(batchCase)
        await notFound(try await viewer.exportCase(batchCase))
        let kept = try await viewer.export(res.exportIDs[1])
        XCTAssertNil(kept.caseID)
        let orphans = try await ids(ExportsQuery(caseID: ExportsQuery.unassigned))
        XCTAssertTrue(orphans.contains(res.exportIDs[1]))

        // Bulk delete is all or nothing.
        await forbidden(try await viewer.deleteExports(res.exportIDs))
        await notFound(try await admin.deleteExports([first, "no_such_export"]))
        _ = try await viewer.export(first)
        try await admin.deleteExports(res.exportIDs)
        for x in res.exportIDs { await notFound(try await viewer.export(x)) }

        // Deleting a case with deleteExports takes its exports too.
        try await admin.deleteExportCase(kase.id, deleteExports: true)
        cases = []
        await notFound(try await viewer.export(id))
        print("passed: export cases")
    }

    func testAuthPort() async throws {
        let url = try env("FRIGATE_AUTH_URL")
        let user = try env("FRIGATE_USER")
        let password = try env("FRIGATE_PASSWORD")

        let anon = try FrigateClient(url)
        await assertThrows(try await anon.stats()) { XCTAssertTrue($0.isUnauthorized, "\($0)") }

        // CI sets a proxy secret, so this 401 can come from the missing secret as well as the missing token.
        let proxy = ProcessInfo.processInfo.environment["FRIGATE_PROXY_SECRET"].map { FrigateClient.ProxyAuth(secret: $0) }
        let c = try FrigateClient(url, auth: .login(user: user, password: password), proxy: proxy)
        async let names = c.cameraNames()
        async let version = c.version()
        let (n, v) = try await (names, version)
        XCTAssertEqual(n, ["test_cam"])
        XCTAssertFalse(v.isEmpty)
        let token = try XCTUnwrap(c.token)

        let again = try FrigateClient(url, auth: .token(token), proxy: proxy)
        let names2 = try await again.cameraNames()
        XCTAssertEqual(names2, ["test_cam"])

        await assertThrows(try await anon.login(user: user, password: "wrong-password-123")) {
            XCTAssertTrue($0.isUnauthorized, "\($0)")
        }
        print("passed: auth port")
    }

    /// CI sets proxy.auth_secret, and auth.refresh_time equal to the session length so every cookie request refreshes.
    func testProxySecretAndCookieSession() async throws {
        let url = try env("FRIGATE_AUTH_URL")
        let user = try env("FRIGATE_USER")
        let password = try env("FRIGATE_PASSWORD")
        let proxy = FrigateClient.ProxyAuth(secret: try env("FRIGATE_PROXY_SECRET"))

        // Login itself doesn't check the proxy secret.
        let token = try await FrigateClient(url).login(user: user, password: password)

        // Without the secret, or with a wrong one, a valid token is turned away.
        await assertThrows(try await FrigateClient(url, auth: .token(token)).cameraNames()) {
            XCTAssertTrue($0.isUnauthorized, "\($0)")
        }
        let wrong = try FrigateClient(url, auth: .token(token), proxy: .init(secret: "not-the-secret"))
        await assertThrows(try await wrong.cameraNames()) { XCTAssertTrue($0.isUnauthorized, "\($0)") }

        // Same token as a cookie: Frigate refreshes it and the client keeps the new one.
        let cookie = try FrigateClient(url, auth: .token(token), tokenTransport: .cookie, proxy: proxy)
        try await Task.sleep(nanoseconds: 1_100_000_000)  // a new token needs a later iat
        let names = try await cookie.cameraNames()
        XCTAssertEqual(names, ["test_cam"])
        let fresh = try XCTUnwrap(cookie.token)
        XCTAssertNotEqual(fresh, token)
        let check = try FrigateClient(url, auth: .token(fresh), proxy: proxy)
        let names2 = try await check.cameraNames()
        XCTAssertEqual(names2, ["test_cam"])
        XCTAssertEqual(cookie.requestHeaders()["X-Proxy-Secret"], proxy.secret)
        print("passed: proxy secret and cookie session")
    }

    /// Deletes a real review item and the recordings under it, so it runs last and on its own event. Set
    /// FRIGATE_ALLOW_DESTRUCTIVE=1 to run it; CI does, on a throwaway server.
    func testZZDeleteReview() async throws {
        let c = try FrigateClient(try env("FRIGATE_URL"))
        guard ProcessInfo.processInfo.environment["FRIGATE_ALLOW_DESTRUCTIVE"] == "1" else {
            throw XCTSkip("FRIGATE_ALLOW_DESTRUCTIVE not set")
        }
        let id = try await c.createEvent(
            camera: "test_cam", label: "package", options: ManualEventOptions(duration: 5))
        try? await c.endEvent(id)
        // The item stays open until the alert cutoff passes. An open item would be deleted without its recordings
        // and written back on the next update, so wait for it to end.
        let ended = try? await until("ended review item", 180) { () -> ReviewSegment? in
            guard let r = try? await c.review(forEvent: id), let end = r.endTime, !end.isZero else { return nil }
            return r
        }
        guard let item = ended else {
            // Review timing depends on the camera's frames reaching Frigate; don't fail on that.
            print("no ended review item for \(id) within 3 minutes; review delete not checked")
            try? await c.deleteEvent(id)
            return
        }
        try await c.deleteReviews([item.id])
        // Frigate queues its database writes, so the delete can take a moment to show.
        _ = try await until("review deleted", 30) { () -> Bool? in
            do {
                _ = try await c.review(item.id)
                return nil
            } catch let e as FrigateError where e.isNotFound {
                return true
            } catch {
                return nil
            }
        }
        try? await c.deleteEvent(id)
        print("passed: deleted review item \(item.id)")
    }
}
