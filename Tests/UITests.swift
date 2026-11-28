import AppKit
import SwiftUI

let uiTests: [TestCase] = [
    test("should cancel on Esc alone and record Esc with a modifier") {
        expectEqual(recorderKey(keyCode: 53, flags: [], deleteClears: true, allows: { $0.isAllowed }), .cancel)
        expectEqual(recorderKey(keyCode: 53, flags: [.capsLock], deleteClears: true, allows: { $0.isAllowed }), .cancel)
        expectEqual(recorderKey(keyCode: 53, flags: [.command], deleteClears: true, allows: { $0.isAllowed }),
                    .set(KeyCombo(keyCode: 53, modifiers: 256)))
    },
    test("should clear on ⌫ alone only when delete clears") {
        expectEqual(recorderKey(keyCode: 51, flags: [], deleteClears: true, allows: { $0.isAllowed }), .clear)
        expectEqual(recorderKey(keyCode: 51, flags: [], deleteClears: false, allows: { _ in true }), .set(KeyCombo(keyCode: 51, modifiers: 0)))
    },
    test("should refuse a combo the app does not allow and record one it does") {
        expectEqual(recorderKey(keyCode: 0, flags: [.shift], deleteClears: true, allows: { $0.isAllowed }), .refused)
        expectEqual(recorderKey(keyCode: 0, flags: [.shift], deleteClears: true, allows: { _ in true }), .set(KeyCombo(keyCode: 0, modifiers: 512)))
        expectEqual(recorderKey(keyCode: 7, flags: [.command, .shift], deleteClears: true, allows: { $0.isAllowed }),
                    .set(KeyCombo(keyCode: 7, modifiers: 768)))
    },
    test("should keep only ⌘ ⇧ ⌥ ⌃ when turning AppKit flags into Carbon ones") {
        expectEqual(carbonModifiers([.command, .shift]), 768)
        expectEqual(carbonModifiers([.control, .option, .capsLock, .function]), 4096 | 2048)
    },
    test("should round to the step and stay inside the range when stepping a number") {
        expectEqual(stepped(1.18, step: 0.1, in: 1...10), 1.2)
        expectEqual(stepped(0.2, step: 0.1, in: 1...10), 1.0)
        expectEqual(stepped(42, step: 0.1, in: 1...10), 10.0)
        expectEqual(stepped(1.6, step: 0.1, in: 0...2), 1.6)
        expectEqual(nudge(5, by: 10, step: 1, in: 0...9), 9)
        expectEqual(nudge(0.5, by: -1, step: 0.25, in: 0...1), 0.25)
    },
    test("should start every window from the app's tokens when nothing overrides them") {
        let saved = Tokens.app
        defer { Tokens.app = saved }
        expectEqual(EnvironmentValues().tokens.panelRadius, 14)
        expectEqual(Tokens().pageWidth, 720)
        Tokens.app.panelRadius = 18
        expectEqual(EnvironmentValues().tokens.panelRadius, 18)
        var e = EnvironmentValues()
        e.tokens.panelRadius = 9
        expectEqual(e.tokens.panelRadius, 9)
        expectEqual(Tokens.app.panelRadius, 18)
    },
    test("should say the granted detail once granted and the plain one before") {
        let before = StatusRow("Accessibility", detail: "Needed to paste.", grantedDetail: "Can paste.", granted: false) {}
        let after = StatusRow("Accessibility", detail: "Needed to paste.", grantedDetail: "Can paste.", granted: true) {}
        let plain = StatusRow("Screen", detail: "To capture.", granted: true) {}
        expectEqual(before.row.detail, "Needed to paste.")
        expectEqual(after.row.detail, "Can paste.")
        expectEqual(plain.row.detail, "To capture.")
        expectEqual(before.row.actionTitle, "Allow…")
    },
    test("should fit two columns only when both reach the column width with the gap between") {
        expect(fitsTwoColumns(982, column: 480, gap: 22))
        expect(!fitsTwoColumns(981, column: 480, gap: 22))
        expect(!fitsTwoColumns(0, column: 480, gap: 22))
    },
]
