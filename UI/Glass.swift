import SwiftUI

// Liquid Glass on macOS 26, the standard material before it.
extension View {
    /// A glass panel; its corners are `Tokens.panelRadius` unless given.
    func glassPanel(cornerRadius: CGFloat? = nil) -> some View {
        modifier(GlassPanel(radius: cornerRadius))
    }

    /// Glass in any shape.
    @ViewBuilder func glassSurface<S: Shape>(_ shape: S) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }

    /// A glass capsule that answers the pointer, optionally tinted.
    func glassCapsule(tint: Color? = nil) -> some View {
        glassShape(Capsule(), tint: tint)
    }

    /// Glass in any shape that answers the pointer, optionally tinted: a capsule that grew taller, a card. The tint is a
    /// wash over the glass: the glass's own tint can leave it plain grey.
    @ViewBuilder func glassShape<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            self.background(tint ?? .clear, in: shape).glassEffect(.regular.interactive(), in: shape)
        } else {
            self.background(tint.map { AnyShapeStyle($0.opacity(0.35)) } ?? AnyShapeStyle(.regularMaterial), in: shape)
        }
    }

    @ViewBuilder func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }
}

struct GlassPanel: ViewModifier {
    let radius: CGFloat?
    @Environment(\.tokens) private var tokens

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius ?? tokens.panelRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}
