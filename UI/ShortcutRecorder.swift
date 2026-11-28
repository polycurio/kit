import AppKit
import SwiftUI

/// What one key press does while a shortcut is being recorded.
enum RecorderKey: Equatable {
    case cancel, clear, refused
    case set(KeyCombo)
}

/// Esc alone cancels; ⌫ alone clears when `deleteClears`; any other press becomes the shortcut if `allows` takes it.
/// With a modifier, Esc and ⌫ are shortcuts like any other.
func recorderKey(keyCode: UInt16, flags: NSEvent.ModifierFlags, deleteClears: Bool, allows: (KeyCombo) -> Bool) -> RecorderKey {
    let bare = flags.intersection([.command, .control, .option, .shift]).isEmpty
    if keyCode == 53 && bare { return .cancel }
    if keyCode == 51 && bare && deleteClears { return .clear }
    let c = KeyCombo(keyCode: UInt32(keyCode), modifiers: carbonModifiers(flags))
    return allows(c) ? .set(c) : .refused
}

/// Click, then press the keys. A combo `allows` turns down (by default one that is easy to hit by accident or hard
/// to remember: no ⌘, ⌃ or ⌥, or three modifiers) is refused with `refusal` beside the button.
/// `withButtons` adds "back to the default" and "no shortcut" buttons after it. `onRecording` hears when recording
/// starts and stops (an app pauses its own shortcuts there, so pressing one records it instead of running it).
struct ShortcutRecorder: View {
    let combo: KeyCombo?
    var defaultCombo: KeyCombo?
    var withButtons: Bool
    var deleteClears: Bool
    var refusal: String
    var allows: (KeyCombo) -> Bool
    var onRecording: (Bool) -> Void
    var id: String?
    let set: (KeyCombo?) -> Void
    @State private var recording = false
    @State private var refused = false
    @State private var monitor: Any?
    @Environment(\.tokens) private var tokens

    init(combo: KeyCombo?, defaultCombo: KeyCombo? = nil, withButtons: Bool = false, deleteClears: Bool = true,
         refusal: String = "Use ⌘, ⌃ or ⌥, two keys at most", allows: @escaping (KeyCombo) -> Bool = { $0.isAllowed },
         onRecording: @escaping (Bool) -> Void = { _ in }, id: String? = nil, set: @escaping (KeyCombo?) -> Void) {
        self.combo = combo
        self.defaultCombo = defaultCombo
        self.withButtons = withButtons
        self.deleteClears = deleteClears
        self.refusal = refusal
        self.allows = allows
        self.onRecording = onRecording
        self.id = id
        self.set = set
    }

    var body: some View {
        HStack(spacing: 6) {
            if refused { Text(refusal).font(tokens.caption).foregroundStyle(tokens.warning) }
            Button { recording ? stop() : start() } label: {
                Text(recording ? "Press keys…" : (combo?.display ?? "None")).frame(minWidth: 90)
            }
            .tint(recording ? .accentColor : nil)
            .accessibilityIdentifier(id ?? "")
            if withButtons {
                Button { set(defaultCombo) } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.borderless).help("Back to \(defaultCombo?.display ?? "none")")
                    .disabled(combo == defaultCombo)
                Button { set(nil) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless).help("No shortcut")
                    .disabled(combo == nil)
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        refused = false
        onRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            switch recorderKey(keyCode: e.keyCode, flags: e.modifierFlags, deleteClears: deleteClears, allows: allows) {
            case .cancel: stop()
            case .clear: set(nil); stop()
            case .set(let c): set(c); stop()
            case .refused: refused = true
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { onRecording(false) }
        recording = false
    }
}
