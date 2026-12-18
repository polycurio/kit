import SwiftUI

/// Something an app adds to the task page ("Open in ergon", "Run chat"). `run` gets the task's own card on the graph,
/// or nil when the page has none.
public struct TaskAction {
    public let title: String
    public let run: (GraphNode?) -> Void

    public init(title: String, run: @escaping (GraphNode?) -> Void) {
        self.title = title
        self.run = run
    }
}

/// Where the description's last save stands.
enum DescriptionSave: Equatable {
    case saved, saving, failed
    var line: String {
        switch self {
        case .saved: "Saved"
        case .saving: "Saving…"
        case .failed: "Not saved"
        }
    }
}

/// A save that came back with an error did not store the text.
func afterSave(error: String?) -> DescriptionSave { error == nil ? .saved : .failed }

/// Done closes the editor only once the text is stored; otherwise it tries again and the draft stays.
func doneLeavesEditing(_ s: DescriptionSave) -> Bool { s == .saved }

/// The tag to send for what he typed: trimmed, or nil when it is what the task already has (empty clears it).
func tagToSave(_ draft: String, was: String?) -> String? {
    let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    return t == (was ?? "") ? nil : t
}

/// How the page uses its window: details beside a graph that fills the rest, or, in a narrow one, above a graph that
/// takes the height left under them.
enum TaskPageShape: Equatable {
    case beside(details: CGFloat)
    case stacked(graph: CGFloat)
}

func taskPageShape(_ size: CGSize, details: CGFloat) -> TaskPageShape {
    size.width >= 900 ? .beside(details: min(420, max(340, (size.width * 0.28).rounded()))) : .stacked(graph: max(420, size.height - details))
}

/// One task: its title and the app's actions, its fields in a row (priority, deadline, colour, tag), its description as
/// Markdown, edited in place and saved 600 ms after he stops typing, and the graph the app passes in.
public struct TaskPageView: View {
    @ObservedObject var store: TasksStore
    let graph: AnyView
    let extraActions: [TaskAction]

    @State private var draft = ""
    @State private var editing = false
    @State private var save = DescriptionSave.saved
    @State private var saveTask: Task<Void, Never>?
    @State private var deadlineOpen = false
    @State private var colourOpen = false
    /// The details' height, for the graph under them in a narrow window.
    @State private var detailsHeight: CGFloat = 0
    @State private var tag = ""
    /// The task the tag field was filled from, so a tag typed there is saved to it even after the page moves on.
    @State private var tagTask: BoardCard?
    /// The new title while he renames the task, and the task it is for; nil the rest of the time.
    @State private var renaming: (id: String, title: String)?
    @FocusState private var titleFocused: Bool
    @FocusState private var editorFocused: Bool
    @FocusState private var tagFocused: Bool
    @Environment(\.tokens) private var tokens

    /// How long after the last key the description is saved.
    static let saveDelay: UInt64 = 600_000_000

    public init(store: TasksStore, graph: AnyView, extraActions: [TaskAction] = []) {
        self.store = store
        self.graph = graph
        self.extraActions = extraActions
    }

    public var body: some View {
        if let page = store.page {
            GeometryReader { geo in
                switch taskPageShape(geo.size, details: detailsHeight) {
                case .beside(let width):
                    HStack(spacing: 0) {
                        ScrollView { details(page, titleAbove: true).padding(.bottom, tokens.margin) }.frame(width: width)
                        graph.padding(.top, tokens.margin).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .stacked(let height):
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            details(page, titleAbove: false).padding(.bottom, tokens.gap)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
                            graph.frame(maxWidth: .infinity).frame(height: height)
                        }
                    }
                }
            }
            .onAppear { reset(page) }
            .onChange(of: page.task.id) {
                commitTitle()
                commitTag()
                reset(page)
            }
            .onChange(of: page.description) { if !editing { draft = page.description } }
            .onChange(of: page.task.tag) {
                guard tagTask?.id == page.task.id else { return }
                tagTask = page.task
                if !tagFocused { tag = page.task.tag ?? "" }
            }
            .onDisappear { commitTitle(); commitTag() }
        } else {
            VStack(spacing: 8) {
                if store.offline {
                    Text(TasksStore.offlineLine).font(.system(size: 13, weight: .medium))
                } else if let error = store.error {
                    Text(error).font(.system(size: 13, weight: .medium))
                } else {
                    ProgressView().controlSize(.small)
                    Text("Loading the task…").note()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func reset(_ page: TaskPage) {
        draft = page.description
        tag = page.task.tag ?? ""
        tagTask = page.task
        editing = false
        save = .saved
    }

    // MARK: Title and fields

    private func details(_ page: TaskPage, titleAbove: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            titleRow(page, above: titleAbove)
            fields(page.task)
            status
            description(page)
        }
        .padding(.horizontal, tokens.margin).padding(.top, tokens.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The title with the app's actions at the end of its row, or `above` them in the narrow column beside the graph.
    private func titleRow(_ page: TaskPage, above: Bool) -> some View {
        let row = above ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        return row {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if renaming?.id == page.task.id {
                    titleField
                } else {
                    Text(page.task.title).font(.system(size: 20, weight: .semibold)).lineLimit(3).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { renaming = (page.task.id, page.task.title); titleFocused = true } label: {
                        Image(systemName: "pencil").font(.system(size: 12)).foregroundStyle(.tertiary)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Rename the task")
                    .help("Rename the task")
                }
                if page.task.done {
                    Label("Finished", systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green).fixedSize()
                }
            }
            if !above { Spacer(minLength: 12) }
            HStack(spacing: 8) {
                let node = page.nodes.first { $0.id == page.task.id }
                ForEach(extraActions.indices, id: \.self) { i in
                    Button(extraActions[i].title) { extraActions[i].run(node) }.glassButton().fixedSize()
                }
            }
        }
    }

    /// Return or leaving the field saves the title; Esc keeps the old one.
    private var titleField: some View {
        TextField("Task name", text: Binding(get: { renaming?.title ?? "" }, set: { renaming?.title = $0 }))
            .textFieldStyle(.plain).font(.system(size: 20, weight: .semibold))
            .focused($titleFocused)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
            .padding(.horizontal, -6)
            .onAppear { titleFocused = true }
            .onSubmit { commitTitle() }
            .onExitCommand { renaming = nil }
            .onChange(of: titleFocused) { if !titleFocused { commitTitle() } }
    }

    private func commitTitle() {
        guard let r = renaming else { return }
        renaming = nil
        Task { await store.rename(r.id, r.title) }
    }

    /// The fields in one row when they fit; otherwise the tag and the made date go to a second row. The deadline is
    /// never cut.
    private func fields(_ task: BoardCard) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 26) {
                mainFields(task)
                tagField
                Spacer(minLength: 0)
                madeField(task)
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 26) {
                    mainFields(task)
                    Spacer(minLength: 0)
                }
                HStack(alignment: .top, spacing: 26) {
                    tagField
                    Spacer(minLength: 0)
                    madeField(task)
                }
            }
        }
    }

    @ViewBuilder private func mainFields(_ task: BoardCard) -> some View {
        field("Priority") {
            Menu {
                ForEach(0..<4) { p in Button("P\(p)") { set(task.id, ["priority": p]) } }
            } label: { PriorityChip(priority: task.priority) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Change the priority")
        }
        field("Deadline") {
            Button { deadlineOpen = true } label: { DeadlineLabel(card: task, today: store.today).fixedSize() }
                .buttonStyle(.plain)
                .popover(isPresented: $deadlineOpen, arrowEdge: .bottom) {
                    DeadlinePicker(choice: Binding(get: { DeadlineChoice(task) }, set: { pick($0, task) }), today: store.today)
                        .padding(14).frame(width: 350)
                }
                .help("Change the deadline")
        }
        field("Colour") {
            Button { colourOpen = true } label: { swatch(task.colour, size: 14) }
                .buttonStyle(.plain)
                .popover(isPresented: $colourOpen, arrowEdge: .bottom) { colours(task) }
                .help("Colour the task")
        }
    }

    private var tagField: some View {
        field("Tag") {
            TextField("Add a tag", text: $tag)
                .textFieldStyle(.plain).font(.system(size: 12))
                .frame(minWidth: 70, maxWidth: 140)
                .focused($tagFocused)
                .onSubmit { commitTag() }
                .onChange(of: tagFocused) { if !tagFocused { commitTag() } }
        }
    }

    private func madeField(_ task: BoardCard) -> some View {
        field("Made") { Text(dayLabel(localDay(Date(timeIntervalSince1970: task.created)))).font(.system(size: 12)).foregroundStyle(.secondary) }
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.tertiary)
            content().frame(height: 18, alignment: .leading)
        }
    }

    private func swatch(_ name: String?, size: CGFloat) -> some View {
        Group {
            if let c = taskColour(name) { Circle().fill(c) } else { Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 2])) }
        }
        .frame(width: size, height: size)
    }

    private func colours(_ task: BoardCard) -> some View {
        HStack(spacing: 8) {
            ForEach(taskColourNames, id: \.self) { name in
                Button { pickColour(name, task.id) } label: {
                    swatch(name, size: 18).overlay(Circle().strokeBorder(Color.primary.opacity(task.colour == name ? 0.7 : 0), lineWidth: 2).padding(-3))
                }
                .buttonStyle(.plain).help(name.capitalized)
            }
            Divider().frame(height: 18)
            Button { pickColour(nil, task.id) } label: { swatch(nil, size: 18) }.buttonStyle(.plain).help("No colour")
        }
        .padding(12)
    }

    @ViewBuilder private var status: some View {
        if store.offline {
            Label(TasksStore.offlineLine, systemImage: "bolt.horizontal.circle").note()
        } else if let error = store.error {
            Label(error, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2)
        }
    }

    // MARK: Description

    private func description(_ page: TaskPage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Description").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if editing {
                    if save == .failed {
                        Text(save.line).font(.system(size: 11)).foregroundStyle(.orange)
                    } else {
                        Text(save.line).note()
                    }
                    Button("Done") { finish(page.task.id) }.buttonStyle(.link).font(.system(size: 12, weight: .medium))
                } else if !draft.isEmpty {
                    Button("Edit") { startEditing() }.buttonStyle(.link).font(.system(size: 12))
                }
            }
            if editing {
                TextEditor(text: $draft)
                    .font(.system(size: 13.5))
                    .scrollContentBackground(.hidden)
                    .focused($editorFocused)
                    .frame(minHeight: 160)
                    .padding(8)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onChange(of: draft) { schedule(page.task.id) }
                Text("Markdown: # headings, - lists, [links](…), - [ ] checkboxes").note()
            } else if draft.isEmpty {
                Button { startEditing() } label: {
                    Text("Add a description").font(.system(size: 13.5)).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                MarkdownView(draft, style: .page)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { startEditing() }
            }
        }
    }

    private func startEditing() {
        editing = true
        editorFocused = true
    }

    private func schedule(_ id: String) {
        guard editing else { return }
        save = .saving
        saveTask?.cancel()
        let text = draft
        saveTask = Task {
            try? await Task.sleep(nanoseconds: Self.saveDelay)
            guard !Task.isCancelled else { return }
            await store.set(id, ["description": text])
            if draft == text { save = afterSave(error: store.error) }
        }
    }

    /// Done: closes at once when the text is stored; otherwise saves now and closes only if that worked.
    private func finish(_ id: String) {
        guard !doneLeavesEditing(save) else { return editing = false }
        saveTask?.cancel()
        let text = draft
        save = .saving
        saveTask = Task {
            await store.set(id, ["description": text])
            guard draft == text else { return }
            save = afterSave(error: store.error)
            if doneLeavesEditing(save) { editing = false }
        }
    }

    // MARK: Edits

    private func set(_ id: String, _ fields: [String: Any]) { Task { await store.set(id, fields) } }

    /// Sends a deadline only when he picked one that differs from the task's.
    private func pick(_ choice: DeadlineChoice, _ task: BoardCard) {
        guard let fields = deadlineFields(choice, was: task) else { return }
        set(task.id, fields)
        deadlineOpen = false
    }

    private func pickColour(_ name: String?, _ id: String) {
        set(id, ["colour": name ?? ""])
        colourOpen = false
    }

    /// Saves what he typed in the tag field to the task it was filled from: on Return, when the field loses focus, and
    /// when the page moves to another task or closes.
    private func commitTag() {
        guard let task = tagTask, let t = tagToSave(tag, was: task.tag) else { return }
        tagTask?.tag = t.isEmpty ? nil : t
        set(task.id, ["tag": t])
    }
}
