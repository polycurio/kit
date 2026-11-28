import SwiftUI

/// The one rule for how wide a page is: rows never stretch past `Tokens.pageWidth`, the column is centred so a
/// wider window adds even margins, and a `wide` page shows two columns once the window has room for two readable
/// ones (each at least `Tokens.columnWidth`).
struct PageScroll<Content: View>: View {
    var wide = false
    @ViewBuilder let content: () -> Content
    @State private var width: CGFloat = 0
    @Environment(\.tokens) private var tokens

    var body: some View {
        let two = wide && fitsTwoColumns(width - 2 * tokens.margin, column: tokens.columnWidth, gap: tokens.gap)
        ScrollView {
            content()
                .environment(\.twoColumns, two)
                .padding(tokens.margin)
                .frame(maxWidth: two ? tokens.wideWidth : tokens.pageWidth, alignment: .top)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } })
    }
}

/// True when two columns of at least `column` and the gap between them fit in `width`.
func fitsTwoColumns(_ width: CGFloat, column: CGFloat, gap: CGFloat) -> Bool { width >= 2 * column + gap }

private struct TwoColumnsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True when the page is wide enough for two readable columns (set by PageScroll, read by Columns).
    var twoColumns: Bool {
        get { self[TwoColumnsKey.self] }
        set { self[TwoColumnsKey.self] = newValue }
    }
}

extension View {
    /// For pages that bring their own scrolling (Forms): one readable column, centred.
    func pageFrame() -> some View { modifier(PageFrame()) }
}

private struct PageFrame: ViewModifier {
    @Environment(\.tokens) private var tokens
    func body(content: Content) -> some View {
        content.frame(maxWidth: tokens.pageWidth, alignment: .top).frame(maxWidth: .infinity, alignment: .top)
    }
}

/// Two columns of groups on a wide page, otherwise one column (left, then right).
struct Columns<L: View, R: View>: View {
    @Environment(\.twoColumns) private var two
    @Environment(\.tokens) private var tokens
    let left: L
    let right: R
    init(@ViewBuilder left: () -> L, @ViewBuilder right: () -> R) { self.left = left(); self.right = right() }

    var body: some View {
        if two {
            HStack(alignment: .top, spacing: tokens.gap) {
                VStack(alignment: .leading, spacing: tokens.gap) { left }.frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: tokens.gap) { right }.frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            VStack(alignment: .leading, spacing: tokens.gap) { left; right }
        }
    }
}

/// A titled group on a page: a short heading with a count and an optional link, then its rows in one glass panel.
/// `empty` is shown instead of the rows when `count` is 0.
struct Box<Content: View>: View {
    let title: String
    var count: Int? = nil
    var empty: String? = nil
    var action: (label: String, run: () -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let count, count > 0 { Text("\(count)").font(.system(size: 12)).foregroundStyle(.secondary) }
                Spacer()
                if let action { Button(action.label, action: action.run).buttonStyle(.link).font(.system(size: 12)) }
            }
            .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) {
                if let empty, count == 0 {
                    Text(empty).font(.system(size: 13)).foregroundStyle(.secondary).padding(14)
                } else {
                    content()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel()
        }
    }
}

/// One row inside a Box: a little padding and a hairline below. (`Row` is SQLite's.)
struct BoxRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content().padding(.horizontal, 14).padding(.vertical, 10)
            Divider().opacity(0.5).padding(.leading, 14)
        }
    }
}
