import SwiftUI

/// A row for something that is either done (a permission given, open at login on) or needs one click. What it says
/// is the row's; how it looks is its style, so every app's rows can share one look and an app can bring its own:
///
///     StatusRow("Accessibility", detail: "Needed to paste for you.", granted: ok) { ask() }
///     Section { … }.statusRowStyle(.iconLeading)
///     extension StatusRowStyle { static let mine = StatusRowStyle { row in MyRow(row: row) } }
struct StatusRow: View {
    struct Configuration {
        let title: String
        /// The detail for the state the row is in.
        let detail: String
        let granted: Bool
        let actionTitle: String
        let action: () -> Void
    }

    let row: Configuration
    @Environment(\.statusRowStyle) private var style

    /// `grantedDetail` replaces `detail` once granted.
    init(_ title: String, detail: String, grantedDetail: String? = nil, granted: Bool, actionTitle: String = "Allow…",
         action: @escaping () -> Void) {
        row = Configuration(title: title, detail: granted ? grantedDetail ?? detail : detail, granted: granted,
                            actionTitle: actionTitle, action: action)
    }

    var body: some View { style.body(row) }
}

/// How a StatusRow looks: a function from what the row says to a view, like a render prop.
struct StatusRowStyle {
    let body: (StatusRow.Configuration) -> AnyView

    init<V: View>(@ViewBuilder _ body: @escaping (StatusRow.Configuration) -> V) {
        self.body = { AnyView(body($0)) }
    }

    /// Title and detail, then "Allowed" or the button at the right edge (a Settings form row).
    static let standard = StatusRowStyle { StandardStatusRow(row: $0) }
    /// A ✓ or ! before the title; the button at the right while not granted.
    static let iconLeading = StatusRowStyle { IconLeadingStatusRow(row: $0) }
    /// A setup checklist line: a large ✓ or ○, a headline and its reason.
    static let checklist = StatusRowStyle { ChecklistStatusRow(row: $0) }
}

private struct StatusRowStyleKey: EnvironmentKey {
    static var defaultValue: StatusRowStyle { .standard }
}

extension EnvironmentValues {
    var statusRowStyle: StatusRowStyle {
        get { self[StatusRowStyleKey.self] }
        set { self[StatusRowStyleKey.self] = newValue }
    }
}

extension View {
    /// The look of every StatusRow inside this view.
    func statusRowStyle(_ style: StatusRowStyle) -> some View { environment(\.statusRowStyle, style) }
}

private struct StandardStatusRow: View {
    let row: StatusRow.Configuration
    @Environment(\.tokens) private var tokens

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                Text(row.detail).font(tokens.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if row.granted { Label("Allowed", systemImage: "checkmark.circle.fill").labelStyle(.titleAndIcon).foregroundStyle(tokens.ok).font(.callout) }
            else { Button(row.actionTitle, action: row.action) }
        }
    }
}

private struct IconLeadingStatusRow: View {
    let row: StatusRow.Configuration
    @Environment(\.tokens) private var tokens

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: row.granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(row.granted ? tokens.ok : tokens.warning).font(.system(size: 15))
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.system(size: 13, weight: .medium))
                Text(row.detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !row.granted { Button(row.actionTitle, action: row.action) }
        }
    }
}

private struct ChecklistStatusRow: View {
    let row: StatusRow.Configuration
    @Environment(\.tokens) private var tokens

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: row.granted ? "checkmark.circle.fill" : "circle").foregroundStyle(row.granted ? tokens.ok : .secondary).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).font(.headline)
                Text(row.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !row.granted { Button(row.actionTitle, action: row.action) }
        }
    }
}
