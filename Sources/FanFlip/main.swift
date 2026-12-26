import AppKit

let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    MainActor.assumeIsolated { Snapshot.run(outputDirectory: arguments[i + 1]) }
    exit(0)
}

if arguments.contains("--check-screen-recording") {
    exit(CGPreflightScreenCaptureAccess() ? 0 : 1)
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
