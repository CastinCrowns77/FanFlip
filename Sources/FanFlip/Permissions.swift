import AppKit
import SwiftUI

@MainActor
enum Permissions {
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var accessibility: Bool { AXIsProcessTrusted() }

    static func requestScreenRecording() {
        // Adds FanFlip to the list in System Settings, then opens that list.
        CGRequestScreenCaptureAccess()
        openSettings("Privacy_ScreenCapture")
    }

    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    private static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }

    /// macOS caches the screen recording answer for the life of a process, so
    /// a short-lived copy of FanFlip is asked instead.
    static func freshScreenRecordingCheck() async -> Bool {
        guard let executable = Bundle.main.executableURL else { return false }
        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = ["--check-screen-recording"]
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }

    /// Screen recording access only takes effect in a new process.
    static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.7; exec /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        do { try process.run() } catch { return NSLog("FanFlip: could not reopen: \(error.localizedDescription)") }
        NSApp.terminate(nil)
    }
}

/// The window shown at launch while a permission is missing.
@MainActor
final class PermissionWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var watcher: Task<Void, Never>?
    private let model = PermissionModel()

    func show() {
        model.refresh()
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: PermissionView(model: model) { [weak self] in
                self?.window?.close()
            }))
            window.title = "FanFlip"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        watch()
    }

    private func watch() {
        watcher?.cancel()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                model.refresh()
                if !model.screenRecording, model.askedScreenRecording, await Permissions.freshScreenRecordingCheck() {
                    if !Task.isCancelled { Permissions.relaunch() }
                    return
                }
                if model.screenRecording, model.accessibility { return window?.close() ?? () }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        watcher?.cancel()
        watcher = nil
    }
}

@MainActor
final class PermissionModel: ObservableObject {
    @Published var screenRecording = false
    @Published var accessibility = false
    @Published var askedScreenRecording = false

    func refresh() {
        if screenRecording != Permissions.screenRecording { screenRecording.toggle() }
        if accessibility != Permissions.accessibility { accessibility.toggle() }
    }
}

private struct PermissionView: View {
    @ObservedObject var model: PermissionModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: "square.stack.3d.down.right.fill").font(.system(size: 34)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.screenRecording ? "One more permission" : "FanFlip needs Screen Recording")
                        .font(.title2.bold())
                    Text("Previews stay on this Mac. Nothing is saved or sent.").foregroundStyle(.secondary)
                }
            }
            row("Screen Recording", "Shows what’s in each window as you flip through.", granted: model.screenRecording) {
                model.askedScreenRecording = true
                Permissions.requestScreenRecording()
            }
            row("Accessibility", "Brings the exact window you pick to the front. Without it, FanFlip can only switch to the app.",
                granted: model.accessibility) { Permissions.requestAccessibility() }
            HStack {
                if model.askedScreenRecording, !model.screenRecording {
                    Text("Turn on FanFlip in System Settings. It reopens by itself.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if model.askedScreenRecording, !model.screenRecording { Button("Reopen Now") { Permissions.relaunch() } }
                Button(model.screenRecording ? "Done" : "Not Now", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ title: String, _ detail: String, granted: Bool, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if granted {
                Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Turn On…", action: action)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
