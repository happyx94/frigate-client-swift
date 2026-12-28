import Foundation
import XCTest

@testable import FrigateKit

/// Decodes websocket frames recorded from a real Frigate by integration/ws_capture.py. CI sets FRIGATE_WS_CAPTURE to
/// the file it wrote. Without it this test passes without doing anything, unless FRIGATE_REQUIRED is set.
final class WebSocketCaptureTests: XCTestCase {
    func testFramesFromRealFrigate() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["FRIGATE_WS_CAPTURE"], !path.isEmpty else {
            XCTAssertNil(env["FRIGATE_REQUIRED"], "FRIGATE_WS_CAPTURE not set but FRIGATE_REQUIRED is")
            return
        }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        var decoded = 0, unhandled = 0, newReview = false, endReview = false
        for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            let frame = try JSONDecoder().decode(String.self, from: Data(line.utf8))
            do {
                let f = try FrigateMessages.decodeWS(frame)
                decoded += 1
                if case .review(let r) = f.message, r.after.camera == "test_cam" {
                    XCTAssertFalse(r.after.id.isEmpty)
                    XCTAssertTrue(r.after.severity.isKnown, r.after.severity.rawValue)
                    XCTAssertGreaterThan(r.after.startTime.seconds, 1.6e9)
                    if r.type == .new { newReview = true }
                    if r.type == .end {
                        endReview = true
                        XCTAssertFalse(r.after.endTime.map(\.isZero) ?? true)
                    }
                }
            } catch let e as FrigateMessageError where e.isUnhandledTopic {
                unhandled += 1
            } catch {
                XCTFail("frame failed to decode: \(error)\n\(frame)")
            }
        }
        print("decoded \(decoded), unhandled \(unhandled), reviews new=\(newReview) end=\(endReview)")
        XCTAssertTrue(newReview, "no reviews new message for test_cam")
    }
}
