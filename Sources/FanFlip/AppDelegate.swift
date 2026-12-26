import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let switcher = Switcher()
    private let hotKey = HotKey()
    private let permissionWindow = PermissionWindow()
    private var hotKeyWorks = true
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "square.stack.3d.down.right", accessibilityDescription: "FanFlip")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        switcher.onNeedsPermission = { [weak self] in self?.permissionWindow.show() }
        hotKey.onPress = { [weak self] in self?.switcher.hotKeyPressed(backwards: $0) }
        hotKey.onRelease = { [weak self] in self?.switcher.hotKeyReleased() }
        hotKeyWorks = hotKey.register(.current)

        if let i = CommandLine.arguments.firstIndex(of: "--benchmark"), i + 1 < CommandLine.arguments.count {
            let output = CommandLine.arguments[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.switcher.runBenchmark(output: output) }
            return
        }
        if CommandLine.arguments.contains("--demo") {
            switcher.openDemo()
            return
        }
        // Screen Recording is essential, so ask at every launch until it's on.
        // Accessibility is optional: offer it once, then leave it to the menu.
        let offered = UserDefaults.standard.bool(forKey: "offeredAccessibility")
        if !Permissions.screenRecording {
            permissionWindow.show()
        } else if !Permissions.accessibility, !offered {
            UserDefaults.standard.set(true, forKey: "offeredAccessibility")
            permissionWindow.show()
        }
    }

    /// Opening the app again while it runs: there is no Dock icon, so respond visibly.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if Permissions.screenRecording { showWindows() } else { permissionWindow.show() }
        return false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        add(menu, "Show Windows", #selector(showWindows))
        add(menu, "Try with Sample Windows", #selector(showDemo))
        menu.addItem(.separator())

        if !hotKeyWorks {
            menu.addItem(withTitle: "\(Shortcut.current.label) is taken by another app", action: nil, keyEquivalent: "")
        }
        for shortcut in Shortcut.allCases {
            let item = add(menu, "Use \(shortcut.label)", #selector(chooseShortcut))
            item.representedObject = shortcut.rawValue
            item.state = shortcut == .current ? .on : .off
        }
        menu.addItem(.separator())

        if !Permissions.screenRecording || !Permissions.accessibility {
            add(menu, "Permissions…", #selector(showPermissions))
        }
        add(menu, "Open at Login", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit FanFlip", action: #selector(NSApplication.terminate), keyEquivalent: "q")
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func showWindows() {
        // Let the menu finish closing so it isn't in the captured backdrop.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.switcher.openSticky() }
    }

    @objc private func showDemo() { switcher.openDemo() }

    @objc private func chooseShortcut(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let shortcut = Shortcut(rawValue: raw) else { return }
        Shortcut.current = shortcut
        hotKeyWorks = hotKey.register(shortcut)
    }

    @objc private func showPermissions() { permissionWindow.show() }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
