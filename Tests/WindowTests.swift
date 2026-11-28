import AppKit

private func key(_ chars: String, _ flags: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                     characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: 43)!
}

let windowTests: [TestCase] = [
    test("should put a window in the middle of the screen's usable area") {
        let area = CGRect(x: 0, y: 70, width: 1440, height: 800)
        expectEqual(centred(CGSize(width: 540, height: 400), in: area), CGRect(x: 450, y: 270, width: 540, height: 400))
    },
    test("should centre on a second screen beside the first") {
        let area = CGRect(x: 1440, y: -200, width: 2560, height: 1415)
        let r = centred(CGSize(width: 540, height: 401), in: area)
        expectEqual(r.midX, area.midX)
        expect(abs(r.midY - area.midY) <= 0.5)
    },
    test("should keep the top of a window taller than the screen on screen") {
        let area = CGRect(x: 0, y: 0, width: 1440, height: 800)
        expectEqual(centred(CGSize(width: 500, height: 1000), in: area).maxY, 800)
    },
    test("should take ⌘, as the Settings key, with or without caps lock") {
        MainActor.assumeIsolated {
            expect(SettingsKey.isSettingsKey(key(",", .command)))
            expect(SettingsKey.isSettingsKey(key(",", [.command, .capsLock])))
        }
    },
    test("should not take , alone or with other modifiers as the Settings key") {
        MainActor.assumeIsolated {
            expect(!SettingsKey.isSettingsKey(key(",", [])))
            expect(!SettingsKey.isSettingsKey(key(",", [.command, .shift])))
            expect(!SettingsKey.isSettingsKey(key(".", .command)))
        }
    },
]
