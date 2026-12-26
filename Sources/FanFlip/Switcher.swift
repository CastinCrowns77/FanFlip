import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Runs one switching session at a time: capture, overlay, input, activation.
@MainActor
final class Switcher: NSObject {
    /// How the overlay was opened. `held` commits when the modifier is let go.
    private enum Mode { case held(Shortcut), sticky, demo }

    var onNeedsPermission: (() -> Void)?

    private var mode: Mode?
    private var session = 0
    private var windows: [WindowInfo] = []
    private var pending = 0            // Tabs pressed before the overlay appeared
    private var scene: StackScene?
    private var panel: OverlayPanel?
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var live: [CGWindowID: LiveWindow] = [:]
    private var captured: [CGWindowID: SCWindow] = [:]
    /// Windows asked to close. Their cards leave at once; any still open at the
    /// deadline gets its card back. After that they're only watched.
    private struct CloseRequest { let card: StackScene.Card; let deadline: Date; var restored = false }
    private var closeRequests: [CGWindowID: CloseRequest] = [:]
    private var checkingRequests = false
    private var frame = 0
    private var closePoll: Timer?
    private var monitor: Any?
    private var modifierPoll: Timer?
    private var repeatTimer: Timer?
    private var scrollAccumulator: CGFloat = 0
    private var closing = false

    // MARK: Entry points

    func hotKeyPressed(backwards: Bool) {
        let delta = backwards ? -1 : 1
        if closing { finish() }
        if mode == nil {
            begin(.held(.current), delta: delta)
        } else {
            move(delta)
        }
        guard mode != nil else { return }
        // Carbon hot keys don't auto-repeat, so holding Tab is handled here.
        repeatTimer?.invalidate()
        repeatTimer = schedule(after: 0.4, every: 0.13) { $0.move(delta) }
    }

    func hotKeyReleased() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    func openSticky() { if mode == nil { begin(.sticky, delta: 0) } }

    func openDemo() {
        guard mode == nil, let screen = currentScreen() else { return }
        mode = .demo
        session += 1
        let size = screen.frame.size
        present(on: screen, items: Demo.items(in: size, scale: screen.backingScaleFactor), backdrop: Demo.backdrop(size))
    }

    /// `--benchmark <file>`: opens the real stack, flips through it, cancels, and
    /// writes frame timings. Never switches or closes a window.
    func runBenchmark(output: String) {
        openSticky()
        waitForOverlay(until: Date(timeIntervalSinceNow: 5)) { opened in
            guard opened else {
                try? "stack did not open\n".write(toFile: output, atomically: true, encoding: .utf8)
                return NSApp.terminate(nil)
            }
            self.frameLog = []
            let start = CACurrentMediaTime()
            var marks: [(String, Double)] = [("opening", start)]
            func at(_ delay: Double, _ action: @escaping @MainActor () -> Void) {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(action) }
            }
            at(0.6) { marks.append(("single flips", CACurrentMediaTime())) }
            for i in 0..<4 { at(0.7 + Double(i) * 0.5) { self.move(1) } }
            at(2.8) { marks.append(("held Tab", CACurrentMediaTime())) }
            for i in 0..<12 { at(2.8 + Double(i) * 0.13) { self.move(1) } }
            at(4.9) { marks.append(("closing", CACurrentMediaTime())); self.choose(nil) }
            at(5.5) {
                marks.append(("end", CACurrentMediaTime()))
                var text = ""
                for (mark, next) in zip(marks, marks.dropFirst()) {
                    let frames = (self.frameLog ?? []).filter { $0.time >= mark.1 && $0.time < next.1 }
                    let gaps = zip(frames, frames.dropFirst()).map { ($1.time - $0.time) * 1000 }
                    let sorted = gaps.sorted()
                    guard !sorted.isEmpty else { continue }
                    text += String(format: "%@ frames %3d | late (>25 ms) %2d | median %.1f | worst %.1f ms | our work max %.2f ms\n",
                                   mark.0.padding(toLength: 13, withPad: " ", startingAt: 0), frames.count,
                                   gaps.filter { $0 > 25 }.count, sorted[sorted.count / 2], sorted.last!, (frames.map(\.work).max() ?? 0) * 1000)
                }
                try? text.write(toFile: output, atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
        }
    }

    private var frameLog: [(time: CFTimeInterval, work: CFTimeInterval)]?

    private func waitForOverlay(until deadline: Date, _ then: @escaping @MainActor (Bool) -> Void) {
        if scene != nil { return then(true) }
        if Date() > deadline { return then(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.002) { self.waitForOverlay(until: deadline, then) }
    }

    // MARK: Session

    private func begin(_ mode: Mode, delta: Int) {
        guard CGPreflightScreenCaptureAccess() else { onNeedsPermission?(); return }
        windows = Windows.list()
        guard !windows.isEmpty, let screen = currentScreen(), let display = screen.displayID else { return }
        self.mode = mode
        session += 1
        pending = delta
        if case .held(let shortcut) = mode {
            modifierPoll = schedule(after: 1 / 60, every: 1 / 60) { if !shortcut.isHeld { $0.commit() } }
        }

        let current = session
        let ids = windows.map(\.id)
        Task {
            do {
                let result = try await Capture.stills(of: ids, display: display, scale: screen.backingScaleFactor)
                guard session == current, self.mode != nil else { return }   // already switched
                show(result, on: screen, display: display)
            } catch {
                NSLog("FanFlip: capture failed: \(error.localizedDescription)")
                if session == current { finish() }
            }
        }
    }

    private func show(_ result: CaptureResult, on screen: NSScreen, display: CGDirectDisplayID) {
        let origin = CGDisplayBounds(display).origin
        let items = windows.compactMap { info -> (info: WindowInfo, rect: CGRect, image: CGImage)? in
            guard let image = result.windows[info.id]?.image else { return nil }
            let rect = CGRect(x: info.frame.minX - origin.x, y: screen.frame.height - (info.frame.maxY - origin.y),
                              width: info.frame.width, height: info.frame.height)
            return (info, rect, image)
        }
        guard !items.isEmpty else { return finish() }
        present(on: screen, items: items, backdrop: result.backdrop)
        scene?.advance(by: pending)
        captured = result.windows.mapValues(\.window)
        updateLiveOnceSettled()
    }

    /// Keeps the first eight cards live, topping up as windows are closed.
    private func updateLive() {
        guard let scene else { return }
        for card in scene.cards.prefix(8) where live[card.info.id] == nil {
            guard let window = captured[card.info.id] else { continue }
            live[card.info.id] = LiveWindow(window: window, layer: card.layer, scale: scene.scale)
        }
    }

    /// Starting captures costs a frame or two, so wait for moving cards to land.
    private func updateLiveOnceSettled() {
        let current = session
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, session == current, !closing else { return }
            updateLive()
        }
    }

    private func stopLive() {
        live.values.forEach { $0.stop() }
        live = [:]
        captured = [:]
    }

    private func present(on screen: NSScreen, items: [(info: WindowInfo, rect: CGRect, image: CGImage)], backdrop: CGImage?) {
        let scene = StackScene(size: screen.frame.size, scale: screen.backingScaleFactor, items: items, backdrop: backdrop,
                               reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let panel = OverlayPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.layer = scene.root
        view.wantsLayer = true
        panel.contentView = view
        panel.setFrame(screen.frame, display: true)
        panel.makeKeyAndOrderFront(nil)
        self.scene = scene
        self.panel = panel

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handle(event) } ? nil : event
        }
        lastFrame = 0
        link = view.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let dt = lastFrame == 0 ? 1 / 60 : link.timestamp - lastFrame
        lastFrame = link.timestamp
        let began = CACurrentMediaTime()
        scene?.step(dt)
        frameLog?.append((began, CACurrentMediaTime() - began))
        // Closing or quitting the active app can move keyboard focus away.
        frame += 1
        if !closing, frame % 10 == 0, let panel, !panel.isKeyWindow { panel.makeKey() }
        if scene?.isFinished == true { finish() }
    }

    private func move(_ delta: Int) {
        guard !closing else { return }
        if let scene { scene.advance(by: delta) } else { pending += delta }
    }

    private func commit() {
        guard mode != nil, !closing else { return }
        if let scene {
            choose(scene.cards.isEmpty ? nil : scene.selected)
        } else {
            // Quick tap: switch straight away without showing the stack.
            let n = windows.count
            let window = windows[((pending % n) + n) % n]
            finish()
            Windows.activate(window)
        }
    }

    private func choose(_ index: Int?) {
        guard let scene, !closing else { return }
        closing = true
        stopTimers()
        stopLive()
        scene.close(raising: index)
        if case .demo? = mode { return }
        if let index { Windows.activate(scene.cards[index].info) }
    }

    private func finish() {
        stopTimers()
        link?.invalidate()
        link = nil
        stopLive()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel?.orderOut(nil)
        panel = nil
        scene = nil
        mode = nil
        closing = false
        windows = []
        scrollAccumulator = 0
    }

    // MARK: Closing windows

    private func closeSelectedWindow() {
        guard let scene, !scene.cards.isEmpty else { return }
        requestClose([scene.cards[scene.selected].info])
    }

    private func quitSelectedApp() {
        guard let scene, !scene.cards.isEmpty else { return }
        let info = scene.cards[scene.selected].info
        let own = scene.cards.map(\.info).filter { $0.pid == info.pid && $0.appName == info.appName }
        if case .demo? = mode { return removeCards(Set(own.map(\.id))) }
        guard let app = NSRunningApplication(processIdentifier: info.pid) else { return }
        // Finder also draws the desktop, so only its windows are closed.
        if app.bundleIdentifier == "com.apple.finder" { return requestClose(own) }
        // Off the main thread, so a slow app can't stall the animation.
        Task.detached { app.terminate() }
        waitForClose(own, timeout: 4)
    }

    private func requestClose(_ infos: [WindowInfo]) {
        if case .demo? = mode { return removeCards(Set(infos.map(\.id))) }
        guard Permissions.accessibility else {
            scene?.showNotice("Closing windows needs Accessibility access")
            return
        }
        waitForClose(infos, timeout: 1.5)
        let current = session
        for info in infos {
            // Off the main thread: an unresponsive app must not freeze the stack.
            Task.detached {
                if Windows.close(info) { return }
                await MainActor.run {
                    guard self.session == current, !self.closing else { return }
                    self.restore(info.id, notice: "\(info.appName) didn’t close its window")
                }
            }
        }
    }

    /// The cards go straight away. The app may still stop to ask about unsaved
    /// changes, in which case its window is there at the deadline and the card returns.
    private func waitForClose(_ infos: [WindowInfo], timeout: TimeInterval) {
        guard let scene else { return }
        let ids = Set(infos.map(\.id))
        for card in scene.cards where ids.contains(card.info.id) {
            closeRequests[card.info.id] = CloseRequest(card: card, deadline: Date(timeIntervalSinceNow: timeout))
        }
        removeCards(ids)
        guard !closing, closePoll == nil else { return }
        closePoll = schedule(after: 0.1, every: 0.1) { $0.checkCloseRequests() }
    }

    private func checkCloseRequests() {
        guard !checkingRequests else { return }
        checkingRequests = true
        let current = session
        Task.detached {
            let present = Windows.onScreenIDs()
            await MainActor.run {
                self.checkingRequests = false
                if self.session == current, !self.closing { self.settleRequests(present: present) }
            }
        }
    }

    private func settleRequests(present: Set<CGWindowID>) {
        for (id, request) in closeRequests {
            if !present.contains(id) {
                closeRequests[id] = nil
                if request.restored { removeCards([id]) }   // closed late, e.g. after a dialog
            } else if !request.restored, request.deadline < Date() {
                restore(id, notice: "\(request.card.info.appName) is still open. It may be asking to save.")
            }
        }
        if closeRequests.isEmpty { closePoll?.invalidate(); closePoll = nil }
    }

    private func restore(_ id: CGWindowID, notice: String) {
        guard let scene, let request = closeRequests[id], !request.restored else { return }
        closeRequests[id]?.restored = true
        scene.restore(request.card)
        scene.showNotice(notice)
        updateLive()
    }

    private func removeCards(_ ids: Set<CGWindowID>) {
        ids.forEach { live.removeValue(forKey: $0)?.stop() }
        scene?.remove(ids: ids)
        if scene?.cards.isEmpty == true { return choose(nil) }
        updateLiveOnceSettled()
    }

    // MARK: Input

    /// Returns true if the event was used.
    private func handle(_ event: NSEvent) -> Bool {
        guard let scene, !closing else { return event.type == .keyDown }
        // Letters go by the character, so they follow the keyboard layout.
        // Held-down repeats are ignored: one press closes one thing.
        if event.type == .keyDown, let letter = event.charactersIgnoringModifiers?.lowercased(), letter == "w" || letter == "q" {
            if !event.isARepeat { letter == "w" ? closeSelectedWindow() : quitSelectedApp() }
            return true
        }
        switch event.type {
        case .keyDown:
            switch Int(event.keyCode) {
            case kVK_Escape: choose(nil)
            case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space: choose(scene.selected)
            case kVK_Tab: move(event.modifierFlags.contains(.shift) ? -1 : 1)
            case kVK_RightArrow, kVK_DownArrow: move(1)
            case kVK_LeftArrow, kVK_UpArrow: move(-1)
            default: break
            }
        case .scrollWheel:
            let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 40 : 1
            scrollAccumulator += event.scrollingDeltaY
            while abs(scrollAccumulator) >= threshold {
                let direction: CGFloat = scrollAccumulator > 0 ? 1 : -1
                move(direction > 0 ? -1 : 1)
                scrollAccumulator -= direction * threshold
            }
        case .leftMouseDown:
            choose(scene.card(at: event.locationInWindow))
        default:
            return false
        }
        return true
    }

    // MARK: Helpers

    private func stopTimers() {
        modifierPoll?.invalidate()
        modifierPoll = nil
        closePoll?.invalidate()
        closePoll = nil
        closeRequests = [:]
        hotKeyReleased()
    }

    private func schedule(after delay: TimeInterval, every interval: TimeInterval, _ action: @escaping @MainActor (Switcher) -> Void) -> Timer {
        let timer = Timer(fire: Date(timeIntervalSinceNow: delay), interval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func currentScreen() -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
