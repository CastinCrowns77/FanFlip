import AppKit
import Carbon.HIToolbox

enum Shortcut: String, CaseIterable {
    case option, control

    var label: String { self == .option ? "⌥ Tab" : "⌃ Tab" }
    var carbonModifier: Int { self == .option ? optionKey : controlKey }
    var eventFlag: CGEventFlags { self == .option ? .maskAlternate : .maskControl }

    /// Reads the live keyboard state, which needs no privacy permission.
    var isHeld: Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(eventFlag)
    }

    static var current: Shortcut {
        get { Shortcut(rawValue: UserDefaults.standard.string(forKey: "shortcut") ?? "") ?? .option }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "shortcut") }
    }
}

/// Global modifier+Tab and modifier+shift+Tab, via Carbon hot keys.
@MainActor
final class HotKey {
    var onPress: ((_ backwards: Bool) -> Void)?
    var onRelease: (() -> Void)?

    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    init() {
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return noErr }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let backwards = id.id == 2
            let me = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                if pressed { me.onPress?(backwards) } else { me.onRelease?() }
            }
            return noErr
        }, specs.count, &specs, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    /// Returns false if another app already owns the combination.
    @discardableResult
    func register(_ shortcut: Shortcut) -> Bool {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        for (id, modifiers) in [(1, shortcut.carbonModifier), (2, shortcut.carbonModifier | shiftKey)] {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(kVK_Tab), UInt32(modifiers),
                                             EventHotKeyID(signature: 0x464C_4950, id: UInt32(id)),
                                             GetApplicationEventTarget(), 0, &ref)
            guard status == noErr, let ref else { return false }
            refs.append(ref)
        }
        return true
    }
}
