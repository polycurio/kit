import SwiftUI

/// Create works once there is a title and a date or Ongoing, and not again while one is being made.
func createAllowed(title: String, deadline: DeadlineChoice, saving: Bool) -> Bool { !saving && canCreate(title: title, deadline: deadline) }

/// A new task: its title, then a date or Ongoing (Create waits for one), then its priority (P2 unless he picks).
/// It goes to Next; core refuses it with its own line when it can't be made, and that line shows here.
public struct NewTaskSheet: View {
    @ObservedObject var store: TasksStore
    let close: () -> Void

    @State private var title = ""
    @State private var deadline: DeadlineChoice = .none
    @State private var priority = 2
    @State private var saving = false
    @State private var refused: String?
    @FocusState private var titleFocused: Bool

    public init(store: TasksStore, close: @escaping () -> Void) {
        self.store = store
        self.close = close
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New task").font(.system(size: 15, weight: .semibold))
            TextField("What needs doing?", text: $title)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 14))
                .focused($titleFocused)
                .onSubmit { if createAllowed(title: title, deadline: deadline, saving: saving) { create() } }
            section("Deadline") { DeadlinePicker(choice: $deadline, today: store.today) }
            section("Priority") {
                Picker("Priority", selection: $priority) {
                    ForEach(0..<4) { Text("P\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if let refused {
                Label(refused, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2)
            }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button(saving ? "Creating…" : "Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!createAllowed(title: title, deadline: deadline, saving: saving))
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { titleFocused = true }
    }

    private func section<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func create() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let day: Int? = if case .date(let d) = deadline { d } else { nil }
        saving = true
        refused = nil
        Task {
            let made = await store.create(title: name, deadline: day, ongoing: deadline == .ongoing, priority: priority)
            saving = false
            if made { close() } else { refused = store.error ?? "That didn't work" }
        }
    }
}
