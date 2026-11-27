import Carbon.HIToolbox
import Foundation

/// A system-wide shortcut through Carbon's RegisterEventHotKey, which needs no permission.
@MainActor
final class Hotkey {
    /// Carbon tags each registration with a four-letter signature; ids only need to be unique within one app.
    private static let signature = OSType(0x504C5943) // "PLYC"
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var installed = false

    private let id: UInt32
    private var ref: EventHotKeyRef?
    private(set) var combo: KeyCombo?

    /// `combo` nil = no shortcut for now (set one later with `update`). `combo` stays nil when another app already
    /// holds the keys, so the caller can say so.
    init(_ combo: KeyCombo?, action: @escaping () -> Void) {
        Hotkey.installHandler()
        id = Hotkey.nextID
        Hotkey.nextID += 1
        Hotkey.handlers[id] = action
        if let combo, register(combo) { self.combo = combo }
    }

    /// False when the combo is taken by another app (the old one stays registered). nil removes the shortcut.
    func update(_ new: KeyCombo?) -> Bool {
        let old = ref
        guard let new else {
            if let old { UnregisterEventHotKey(old) }
            ref = nil
            combo = nil
            return true
        }
        if register(new) {
            if let old { UnregisterEventHotKey(old) }
            combo = new
            return true
        }
        ref = old
        return false
    }

    private func register(_ c: KeyCombo) -> Bool {
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(c.keyCode, c.modifiers, EventHotKeyID(signature: Hotkey.signature, id: id),
                                         GetApplicationEventTarget(), 0, &newRef)
        guard status == noErr, let newRef else { return false }
        ref = newRef
        return true
    }

    private static func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { MainActor.assumeIsolated { Hotkey.handlers[id]?() } }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
