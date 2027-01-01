import AppKit

let installed = URL(fileURLWithPath: "/Applications/Huehuecoyotl.app")
func instances() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.blub3.Huehuecoyotl")
        .filter { $0.bundleURL?.standardizedFileURL == installed && !$0.isTerminated }
}
let action = CommandLine.arguments.last
if action == "quit" {
    for app in instances() {
        guard app.terminate() else { exit(1) }
    }
}
let deadline = Date().addingTimeInterval(20)
while Date() < deadline {
    if action == "quit", instances().isEmpty { exit(0) }
    if action == "verify", instances().contains(where: {
        $0.isFinishedLaunching && $0.executableURL == installed.appendingPathComponent("Contents/MacOS/Huehuecoyotl")
    }) { exit(0) }
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
exit(1)
