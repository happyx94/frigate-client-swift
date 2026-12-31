// Saves the MP4 of every alert from the last day to a folder, one file per alert. Files already there are skipped,
// so it can run from cron to keep a copy of alerts off the Frigate box.
//
//   FRIGATE_URL=http://frigate.local:5000 swift run --package-path Examples save-alert-clips ./clips
//   FRIGATE_URL=... save-alert-clips --hours 6 --camera front_door --mark-reviewed ./clips
//
// --camera can be given more than once. FRIGATE_USER and FRIGATE_PASSWORD log in on the authenticated port (8971).
// URLSession won't accept the self-signed certificate Frigate makes, so give Frigate a real one, or use port 5000 on
// a network you trust. --mark-reviewed marks each saved alert as reviewed for the user the program logs in as.
// Alerts still going, or over for less than 2 minutes (Frigate may not have written the last seconds yet), are left
// for the next run. Times in file names are UTC. Don't run two copies on the same folder at once.
//
// It exits 1 if the alerts can't be listed (Frigate down, wrong login), the folder can't be made, a clip failed to
// download, or the marks failed, and 2 for bad arguments. Alerts with no recording are counted but don't fail the
// run. A run that is killed can leave a hidden .part or .download file in the folder; the next run ignores or
// replaces it.
//
// Clips are cut from the camera's recordings for the alert's time span, widened to whole seconds, which works on
// Frigate 0.14 and later (the review clip route only arrived in 0.18). When nothing was recorded, 0.17 and later
// answer 400, 0.14 answers 500 and 0.15 and 0.16 send an empty file; all three count as no recording, as do alerts
// that end when they start. Anything else, 404 included, is a failure.
import AlertExamples
import Foundation
import FrigateKit

func eprint(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

let usage = """
    usage: FRIGATE_URL=... save-alert-clips [--hours 24] [--camera NAME] [--mark-reviewed] DIR
    --hours can be at most 8784 (a year)
    """
func bad() -> Never {
    eprint(usage)
    exit(2)
}

var options = SaveOptions()
var dir: String?
var args = CommandLine.arguments.dropFirst()
while let a = args.popFirst() {
    switch a {
    case "-h", "--help":
        print(usage)
        exit(0)
    case "--hours":
        guard let v = args.popFirst().flatMap(Double.init), v > 0, v <= 8784 else { bad() }
        options.hours = v
    case "--camera":
        guard let v = args.popFirst(), !v.isEmpty else { bad() }
        options.cameras.append(v)
    case "--mark-reviewed":
        options.markReviewed = true
    default:
        guard dir == nil, !a.hasPrefix("-") else { bad() }
        dir = a
    }
}
let env = ProcessInfo.processInfo.environment
guard let furl = env["FRIGATE_URL"], !furl.isEmpty, let dir else { bad() }
var auth = FrigateClient.Auth.none
if let user = env["FRIGATE_USER"], !user.isEmpty {
    auth = .login(user: user, password: env["FRIGATE_PASSWORD"] ?? "")
}
let client: FrigateClient
do {
    // Fails a request that gets no data for 60 seconds, so a stalled clip can't hang a cron run.
    client = try FrigateClient(furl, auth: auth, timeout: 60)
} catch {
    eprint("\(error)")
    exit(2)
}
let res: SaveResult
do {
    res = try await saveAlertClips(client: client, to: URL(fileURLWithPath: dir, isDirectory: true), options: options)
} catch {
    eprint("\(error)")
    exit(1)
}
for id in res.noRecording { print("\(id): no recording") }
for f in res.failed { eprint("\(f.id): \(f.error)") }
if res.truncated { eprint("more than 1000 alerts, the oldest were not looked at; use a smaller --hours") }
if let e = res.markError { eprint("marking reviewed failed: \(e)") }
print(
    "saved \(res.saved.count), already there \(res.skipped.count), no recording \(res.noRecording.count), failed \(res.failed.count)"
)
exit(res.exitCode)
