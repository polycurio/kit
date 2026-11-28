import SwiftUI

/// A slider with its number beside it: every slider can be typed into and moved with the arrow keys.
struct NumberSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var unit = ""
    /// Shown and typed in this many times the stored value (100 for a percentage).
    var factor = 1.0
    var decimals = 1

    var body: some View {
        HStack(spacing: 10) {
            Slider(value: Binding(get: { value }, set: { value = stepped($0, step: step, in: range) }), in: range)
                .labelsHidden()
            NumberBox(value: $value, range: range, step: step, unit: unit, factor: factor, decimals: decimals)
        }
    }
}

/// A number that takes a typed value on Return; ↑ and ↓ move it by one step (⇧ for ten), and so do the small
/// stepper arrows beside it.
struct NumberBox: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var unit = ""
    var factor = 1.0
    var decimals = 1
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.tokens) private var tokens

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: tokens.controlRadius, style: .continuous)
        HStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                TextField("", text: $text)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .frame(width: 34)
                    .focused($focused)
                    .onSubmit(commit)
                    .onKeyPress(.upArrow, phases: .down) { press in move(press.modifiers.contains(.shift) ? 10 : 1); return .handled }
                    .onKeyPress(.downArrow, phases: .down) { press in move(press.modifiers.contains(.shift) ? -10 : -1); return .handled }
                if !unit.isEmpty { Text(unit).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Color.primary.opacity(0.07), in: shape)
            .overlay(shape.strokeBorder(focused ? Color.accentColor : Color.primary.opacity(0.12)))
            Stepper("", onIncrement: { move(1) }, onDecrement: { move(-1) })
                .labelsHidden()
                .controlSize(.small)
        }
        .fixedSize()
        .onAppear { text = format(value) }
        .onChange(of: value) { text = format(value) }
        .onChange(of: focused) { if !focused { commit() } }
        .help("Type a value, or use ↑ and ↓ (⇧ for ten steps)")
    }

    private func move(_ n: Int) {
        commitText()
        value = nudge(value, by: n, step: step, in: range)
        text = format(value)
    }

    private func commitText() {
        if let v = Double(text.replacingOccurrences(of: ",", with: ".")) { value = stepped(v / factor, step: step, in: range) }
    }

    private func commit() {
        commitText()
        text = format(value)
    }

    private func format(_ v: Double) -> String { String(format: "%.\(decimals)f", v * factor) }
}

/// A small round button that puts one setting back to its default; dimmed while it already is.
struct ResetButton: View {
    let isDefault: Bool
    let action: () -> Void

    var body: some View {
        Button(action: { withAnimation(.easeOut(duration: 0.2)) { action() } }) {
            Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(isDefault)
        .opacity(isDefault ? 0.3 : 1)
        .help(isDefault ? "Already the default" : "Back to the default")
    }
}
