import AppKit
import Carbon.HIToolbox
import Foundation

/// A key plus Carbon modifier flags (cmdKey, shiftKey, optionKey, controlKey).
public struct KeyCombo: Codable, Equatable, Hashable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    private func has(_ m: Int) -> Bool { modifiers & UInt32(m) != 0 }

    /// A shortcut someone can remember and that no plain typing triggers: ⌘, ⌃ or ⌥ in it, two modifiers at most.
    public var isAllowed: Bool {
        let count = [cmdKey, shiftKey, optionKey, controlKey].filter(has).count
        return (has(cmdKey) || has(controlKey) || has(optionKey)) && count <= 2
    }

    /// ⌃⌥⇧⌘ order, then the key: "⇧⌘X".
    public var display: String {
        var s = ""
        if has(controlKey) { s += "⌃" }
        if has(optionKey) { s += "⌥" }
        if has(shiftKey) { s += "⇧" }
        if has(cmdKey) { s += "⌘" }
        return s + keyName
    }

    public var keyName: String {
        let special: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "⎋", kVK_Delete: "⌫",
                                      kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        if let s = special[Int(keyCode)] { return s }
        let keys: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
            kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
            kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        ]
        return keys[Int(keyCode)] ?? "Key \(keyCode)"
    }
}

/// AppKit's modifier flags as the Carbon flags a KeyCombo keeps (Caps Lock, fn and the rest are dropped).
public func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
    var m = 0
    if flags.contains(.command) { m |= cmdKey }
    if flags.contains(.shift) { m |= shiftKey }
    if flags.contains(.option) { m |= optionKey }
    if flags.contains(.control) { m |= controlKey }
    return UInt32(m)
}

extension KeyCombo {
    public init(event: NSEvent) {
        self.init(keyCode: UInt32(event.keyCode), modifiers: carbonModifiers(event.modifierFlags))
    }
}
