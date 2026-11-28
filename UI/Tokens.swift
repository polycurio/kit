import SwiftUI

/// The design tokens every kit component reads: corners and the colours that carry a meaning. Like CSS variables on
/// `:root`: an app sets its own once at launch, before any window (`Tokens.app.panelRadius = 18`), and any part of a
/// window can change them for what it contains (`.tokens { $0.ok = .mint }`). An app adds tokens of its own with an
/// extension (`extension Tokens { var cardRadius: CGFloat { panelRadius - 4 } }`).
struct Tokens {
    /// Glass panels and grouped boxes.
    var panelRadius: CGFloat = 14
    /// Small controls: number boxes, fields.
    var controlRadius: CGFloat = 6
    /// Done, allowed, on.
    var ok: Color = .green
    /// Needs a look: a refused shortcut, a permission not given yet.
    var warning: Color = .orange
    /// Went wrong.
    var danger: Color = .red
    /// The small grey line under a row.
    var caption: Font = .caption

    /// What every window starts from. Set it in the app's launch code, before the first window is made.
    nonisolated(unsafe) static var app = Tokens()
}

private struct TokensKey: EnvironmentKey {
    static var defaultValue: Tokens { Tokens.app }
}

extension EnvironmentValues {
    var tokens: Tokens {
        get { self[TokensKey.self] }
        set { self[TokensKey.self] = newValue }
    }
}

extension View {
    /// Changes tokens for this view and everything inside it.
    func tokens(_ change: @escaping (inout Tokens) -> Void) -> some View {
        transformEnvironment(\.tokens, transform: change)
    }
}
