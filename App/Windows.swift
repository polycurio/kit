import AppKit

extension NSWindow {
    /// Lays the window out at its real size, then puts it in the middle of the screen under the pointer (the one he
    /// is working on). Call it every time the window is shown, after its content is set.
    func centreOnPointerScreen() {
        layoutIfNeeded()
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        setFrame(centred(frame.size, in: screen.visibleFrame), display: false)
    }
}

/// ⌘, for an accessory app: it has no menu bar of its own and its panels do not make it the active app, so a menu
/// key equivalent never fires. A local monitor sees the key in any of the app's windows. While Settings is the key
/// window the key passes on (a shortcut being recorded there).
@MainActor
enum SettingsKey {
    static func isSettingsKey(_ e: NSEvent) -> Bool {
        e.charactersIgnoringModifiers == ","
            && e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command
    }

    /// `open` runs on ⌘, unless `settingsIsKey` says Settings already has the keys.
    @discardableResult
    static func watch(settingsIsKey: @escaping () -> Bool, open: @escaping () -> Void) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard isSettingsKey(e), !settingsIsKey() else { return e }
            open()
            return nil
        }
    }
}
