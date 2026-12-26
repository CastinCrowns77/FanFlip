import AppKit
import ApplicationServices

struct WindowInfo {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    /// Global coordinates with a top-left origin, as CoreGraphics reports them.
    let frame: CGRect
    var icon: NSImage?
}

enum Windows {
    /// Ordinary on-screen windows, front to back.
    static func list() -> [WindowInfo] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return raw.compactMap { entry in
            guard entry[kCGWindowLayer as String] as? Int == 0,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != getpid(),
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width >= 100, frame.height >= 80,
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy != .prohibited
            else { return nil }
            return WindowInfo(id: id, pid: pid,
                              appName: app.localizedName ?? entry[kCGWindowOwnerName as String] as? String ?? "",
                              title: entry[kCGWindowName as String] as? String ?? "",
                              frame: frame, icon: app.icon)
        }
    }

    /// Brings one specific window forward. Without Accessibility access only
    /// the whole app can be activated.
    static func activate(_ window: WindowInfo) {
        guard AXIsProcessTrusted() else {
            if let url = NSRunningApplication(processIdentifier: window.pid)?.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: config)
            }
            return
        }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        if let element = axWindow(for: window, in: app) {
            AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        }
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// Presses the window's own close button, so the app can still ask about
    /// unsaved work. Returns false if there was no button to press. May block briefly.
    static func close(_ window: WindowInfo) -> Bool {
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 1)
        var button: CFTypeRef?
        guard let element = axWindow(for: window, in: app),
              AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &button) == .success,
              let button, CFGetTypeID(button) == AXUIElementGetTypeID() else { return false }
        // An app showing a save dialog can be slow to answer; that still counts as asked.
        let result = AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
        return result == .success || result == .cannotComplete
    }

    static func onScreenIDs() -> Set<CGWindowID> {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(raw.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    private typealias GetWindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    /// Undocumented but long-stable; the only exact AX element -> window ID mapping.
    /// Looked up at run time so its absence just means the frame fallback is used.
    private static let getWindowID: GetWindowID? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: GetWindowID.self)
    }()

    private static func axWindow(for window: WindowInfo, in app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let elements = value as? [AXUIElement] else { return nil }
        if let getWindowID {
            for element in elements {
                var id: CGWindowID = 0
                if getWindowID(element, &id) == .success, id == window.id { return element }
            }
        }
        return elements.first { element in
            var position: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
                  let position, CFGetTypeID(position) == AXValueGetTypeID() else { return false }
            var point = CGPoint.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &point)
            return abs(point.x - window.frame.minX) < 2 && abs(point.y - window.frame.minY) < 2
        }
    }
}
