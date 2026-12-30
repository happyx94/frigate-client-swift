// Sends a push notification through ntfy (https://ntfy.sh) for each new Frigate alert, with the snapshot attached.
// It polls the REST API, so it needs no MQTT broker.
//
//   FRIGATE_URL=http://frigate.local:5000 NTFY_URL=https://ntfy.sh/my-cameras \
//     swift run --package-path Examples alerts-to-ntfy
//
// Optional:
//
//   FRIGATE_USER, FRIGATE_PASSWORD  for the authenticated port (8971). URLSession won't accept the self-signed
//                                   certificate Frigate makes, so give Frigate a real one, or use port 5000 on a
//                                   network you trust.
//   NTFY_TOKEN                      access token, if the ntfy topic needs one
//   FRIGATE_PUBLIC_URL              where tapping the notification goes, such as https://nvr.example.com
//   CAMERAS                         comma separated, default all
//   POLL_SECONDS                    how often to check Frigate, default 15
//
// The ntfy server needs attachments turned on (ntfy.sh has them). If it refuses the upload, the notification goes
// out without the picture. Alerts that were already there at start are skipped.
import AlertExamples
import Foundation
import FrigateKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

func log(_ s: String) {
    FileHandle.standardError.write(Data("\(ISO8601DateFormatter().string(from: Date())) \(s)\n".utf8))
}

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(Data((s + "\n").utf8))
    exit(2)
}

let env = ProcessInfo.processInfo.environment
guard let furl = env["FRIGATE_URL"], !furl.isEmpty, let nraw = env["NTFY_URL"], let nurl = URL(string: nraw),
    nurl.scheme != nil
else { fail("set FRIGATE_URL and NTFY_URL") }
var seconds = 15
if let s = env["POLL_SECONDS"] {
    guard let v = Int(s), v >= 1 else { fail("POLL_SECONDS must be a whole number, 1 or more") }
    seconds = v
}
var auth = FrigateClient.Auth.none
if let user = env["FRIGATE_USER"], !user.isEmpty {
    auth = .login(user: user, password: env["FRIGATE_PASSWORD"] ?? "")
}
let client: FrigateClient
do {
    // A request with no data for 30 seconds fails, so a stalled connection can't stop the notifier for good.
    client = try FrigateClient(furl, auth: auth, timeout: 30)
} catch { fail("\(error)") }
let cameras = (env["CAMERAS"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    .filter { !$0.isEmpty }
var watcher = AlertWatcher(
    client: client, ntfy: Ntfy(url: nurl, token: env["NTFY_TOKEN"]), cameras: cameras,
    publicURL: env["FRIGATE_PUBLIC_URL"])
watcher.logSnapshotError = { id, error in log("snapshot for \(id): \(error)") }

func run(_ start: AlertWatcher, seconds: Int) async -> Never {
    var watcher = start
    let cameras = watcher.cameras
    while true {
        let primed = watcher.seen != nil
        let result = await watcher.poll()
        for id in result.sent { log("sent \(id)") }
        if let error = result.error {
            log("\(error)")  // try again next round
        } else if !primed, let seen = watcher.seen {
            let where_ = cameras.isEmpty ? "all cameras" : cameras.joined(separator: ", ")
            log("watching \(where_), \(seen.count) recent alerts skipped")
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
    }
}

await run(watcher, seconds: seconds)
