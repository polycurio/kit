import AppKit
import SwiftUI

/// A task's graph on its page: the task, its subtasks, chats and notes, laid out as a tidy tree left to right, with the
/// places he dragged cards to kept. Drag the background to pan; pinch, ⌘-scroll or ⌘+ / ⌘− zoom around the pointer; ⌘0
/// fits the graph. A plain scroll pans the graph only when it fills its own pane, as ergon's map did; on a page that
/// scrolls (the task page) it scrolls the page. An open done list or note field makes room: the cards below move down. Drag a card to move it (saved once, on release);
/// let a chat go on a task card to move it into that task, a subtask to put it under that task. A card's menu colours
/// or removes it and holds the app's actions; the toolbar adds a note, a subtask or a chat. Every edit offers Undo.
public struct GraphView: View {
    @ObservedObject var store: TasksStore
    let page: TaskPage
    let actions: [TaskAction]
    let open: ((GraphNode) -> Void)?
    /// For the catalog: a card's done list or note field open from the start, and a toast already showing.
    let startPanel: GraphPanel?

    @State private var laid = MapLaidOut()
    @State private var byID: [String: GraphNode] = [:]
    @State private var version = 0
    /// Where cards he just let go of sit until core has saved them.
    @State private var local: [String: CGPoint] = [:]
    @State private var toast: String?
    /// The toast says an edit didn't go through: no Undo.
    @State private var toastFailed = false
    @State private var toastTimer: Task<Void, Never>?
    @State private var adding: GraphAdd?
    /// What he wrote in each Add form; kept until core takes it, so a refused add never loses his words.
    @State private var drafts: [GraphAdd: String] = [:]
    /// Why the open Add form's last send didn't go through.
    @State private var addFailed: String?
    @State private var sending = false
    @State private var choices: [ChatChoice]?
    @State private var choicesFailed: String?
    /// The open card's list or note field, by card id: its height on the graph, so the cards below move down.
    @State private var room: [String: CGFloat] = [:]
    /// Counts changes of the page or of cards he let go; only these fit the camera again, not a list opening.
    @State private var shape = 0
    @State private var width: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `open`: what a double-click on a chat card does (the app opens its chat); nil leaves chat cards still.
    public init(store: TasksStore, page: TaskPage, actions: [TaskAction], open: ((GraphNode) -> Void)? = nil) {
        self.init(store: store, page: page, actions: actions, open: open, startPanel: nil, toast: nil)
    }

    init(store: TasksStore, page: TaskPage, actions: [TaskAction], open: ((GraphNode) -> Void)? = nil, startPanel: GraphPanel?,
         toast: String?, toastFailed: Bool = false) {
        self.store = store
        self.page = page
        self.actions = actions
        self.open = open
        self.startPanel = startPanel
        _toast = State(initialValue: toast)
        _toastFailed = State(initialValue: toastFailed)
    }

    /// The store's page once it has this task's, so an edit shows without the app passing the page again.
    private var current: TaskPage {
        if let p = store.page, p.task.id == page.task.id { return p }
        return page
    }

    public var body: some View {
        let current = self.current
        let outline = RoundedRectangle(cornerRadius: 14, style: .continuous)
        GraphCanvas(laid: laid, version: version, fitKey: shape, nodes: byID, order: current.nodes, root: current.task.id,
                    edits: edits, startPanel: startPanel, room: { if $0 != room { room = $0 } })
            .background(outline.fill(Color.primary.opacity(0.03)))
            .clipShape(outline)
            .overlay(alignment: .top) { toolbar.padding(10) }
            .overlay(alignment: .bottomLeading) {
                if let toast {
                    UndoToast(line: toast, cap: graphToastWidth(width), alignment: .leading, undo: toastFailed ? nil : {
                        self.toast = nil
                        Task { if !(await store.undo()) { showFailed() } }
                    })
                    .padding(.leading, 14)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(.horizontal, 20).padding(.bottom, 20)
            .onChange(of: current, initial: true) { shape += 1; relayout(current) }
            .onChange(of: local) { shape += 1; relayout(current) }
            .onChange(of: room) { relayout(current) }
    }

    private func relayout(_ p: TaskPage) {
        var saved = [String: CGPoint](minimumCapacity: p.layout.count + local.count)
        for (id, at) in p.layout { saved[id] = CGPoint(x: at.x, y: at.y) }
        saved.merge(local) { _, mine in mine }
        laid = graphLayout(p.nodes, root: p.task.id, saved: saved, room: room)
        byID = Dictionary(p.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        version += 1
    }

    // MARK: Edits

    private var edits: GraphEdits {
        GraphEdits(
            drop: { node, drop, was in letGo(node, drop, was: was) },
            colour: { node, c in run(c == nil ? "Colour taken off" : "Colour changed") { await store.colour(node: node.id, c) } },
            remove: { node in run(removedLine(node)) { await store.remove(node) } },
            addNote: { node, text in await kept("Note added") { await store.addNote(text, on: node) } },
            editNote: { node, text in await kept("Note changed") { await store.editNote(node, text) } },
            actions: actions, open: open)
    }

    private func letGo(_ node: GraphNode, _ drop: GraphDrop, was: CGPoint) {
        switch drop {
        case .move(let p):
            local[node.id] = p
            Task {
                let ok = await store.move(node: node.id, x: p.x, y: p.y, was: GraphPoint(x: was.x, y: was.y))
                local[node.id] = nil
                if !ok { showFailed() } else if store.canUndo { show("Card moved") }
            }
        case .reattach(let session, let task):
            run("Chat moved to \(title(task))") { await store.reattach(chat: session, to: task) }
        case .reparent(let part, let task):
            run("Subtask moved under \(title(task))") { await store.reparent(part, to: task) }
        }
    }

    private func title(_ id: String) -> String { "“\(GraphNode.clamped(byID[id]?.title ?? "the task", limit: 40))”" }

    private func removedLine(_ node: GraphNode) -> String {
        switch node.kind {
        case .chat: "Chat removed from this task"
        case .note: "Note deleted"
        case .task: "Subtask deleted"
        }
    }

    /// Runs an edit, then offers Undo when core took it, or says on the graph why it didn't.
    private func run(_ line: String, _ op: @escaping () async -> Bool) {
        Task { _ = await kept(line, op) }
    }

    /// Runs an edit and gives the line saying why it didn't go through, or nil when core took it.
    private func kept(_ line: String, _ op: () async -> Bool) async -> String? {
        guard await op() else { return failedLine }
        if store.canUndo { show(line) }
        return nil
    }

    private var failedLine: String { store.error ?? TasksStore.offlineLine }

    private func showFailed() { show(failedLine, failed: true) }

    private func show(_ line: String, failed: Bool = false) {
        toastFailed = failed
        withAnimation(reduceMotion ? nil : .snappy) { toast = line }
        toastTimer?.cancel()
        toastTimer = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .snappy) { toast = nil }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            toolRow(labelled: true)
            toolRow(labelled: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toolRow(labelled: Bool) -> some View {
        HStack(spacing: 2) {
            tool(.note, "Add note", "note.text.badge.plus", labelled)
            tool(.subtask, "Add subtask", "checklist", labelled)
            tool(.chat, "Add chat", "bubble.left.and.bubble.right", labelled)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .glassCapsule()
        .fixedSize()
    }

    private func tool(_ kind: GraphAdd, _ title: String, _ symbol: String, _ labelled: Bool) -> some View {
        Button {
            addFailed = nil
            adding = kind
            if kind == .chat {
                choices = nil
                choicesFailed = nil
                Task {
                    let found = await store.chatChoices()
                    if found == nil { choicesFailed = store.error ?? TasksStore.offlineLine }
                    choices = found
                }
            }
        } label: {
            Group {
                if labelled { Label(title, systemImage: symbol) } else { Image(systemName: symbol) }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 7).frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .help(title)
        .popover(isPresented: Binding(get: { adding == kind }, set: { if !$0 { adding = nil } }), arrowEdge: .bottom) {
            addForm(kind).padding(14)
        }
    }

    @ViewBuilder private func addForm(_ kind: GraphAdd) -> some View {
        switch kind {
        case .note:
            VStack(alignment: .trailing, spacing: 10) {
                TextField("Write a note…", text: draft(.note), axis: .vertical)
                    .lineLimit(3...8).textFieldStyle(.roundedBorder).frame(width: 300)
                    .onSubmit(addNote)
                addFoot("Add note", .note, action: addNote)
            }
        case .subtask:
            VStack(alignment: .trailing, spacing: 10) {
                TextField("What needs doing?", text: draft(.subtask)).textFieldStyle(.roundedBorder).frame(width: 300)
                    .onSubmit(addSubtask)
                addFoot("Add subtask", .subtask, action: addSubtask)
            }
        case .chat:
            ChatPicker(choices: choices, failed: choicesFailed, find: store.findChats) { c in
                adding = nil
                run("Chat added") { await store.addChat(c) }
            }
        }
    }

    private func draft(_ kind: GraphAdd) -> Binding<String> {
        Binding(get: { drafts[kind] ?? "" }, set: { drafts[kind] = $0 })
    }

    private func trimmed(_ kind: GraphAdd) -> String { (drafts[kind] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why the last send didn't go through, then the button.
    private func addFoot(_ title: String, _ kind: GraphAdd, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            if let addFailed { FailedLine(line: addFailed) }
            Spacer(minLength: 0)
            Button(title, action: action).glassButton(prominent: true).disabled(trimmed(kind).isEmpty || sending)
        }
        .frame(width: 300)
    }

    private func addNote() { add(.note, "Note added") { await store.addNote($0) } }

    private func addSubtask() { add(.subtask, "Subtask added") { await store.addSubtask($0) } }

    /// Sends what he wrote; the form closes and forgets it only once core took it. Otherwise it stays open with his
    /// words and says why (on the graph, if he closed it meanwhile).
    private func add(_ kind: GraphAdd, _ line: String, _ op: @escaping (String) async -> Bool) {
        let text = trimmed(kind)
        guard !text.isEmpty, !sending else { return }
        sending = true
        addFailed = nil
        Task {
            let failed = await kept(line) { await op(text) }
            sending = false
            guard let failed else {
                drafts[kind] = nil
                if adding == kind { adding = nil }
                return
            }
            if adding == kind { addFailed = failed } else { show(failed, failed: true) }
        }
    }
}

/// Why an edit didn't go through, beside the field he wrote in.
struct FailedLine: View {
    let line: String
    var body: some View {
        Label(line, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2)
    }
}

enum GraphAdd { case note, subtask, chat }

/// The chats he can add, with a search over them and (`find`) every older chat: loose ones say so, others name the task
/// they are in. `failed` says why there is no list.
struct ChatPicker: View {
    let choices: [ChatChoice]?
    var failed: String?
    var find: (String) async -> [ChatChoice] = { _ in [] }
    let pick: (ChatChoice) -> Void
    @State private var query = ""
    @State private var found: [ChatChoice] = []
    @FocusState private var searching: Bool

    static let rowHeight: CGFloat = 42
    static let rowsShown = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add a chat to this task").font(.system(size: 12, weight: .semibold))
            if let failed {
                Label(failed, systemImage: "bolt.horizontal.circle").note()
            } else if let choices {
                let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
                let shown = ChatChoice.shown(words, listed: choices, found: words.isEmpty ? [] : found)
                TextField("Search chats", text: $query).textFieldStyle(.roundedBorder).focused($searching)
                    .onSubmit { if !words.isEmpty, let first = shown.first { pick(first) } }
                    .onAppear { searching = true }
                if shown.isEmpty {
                    Text(words.isEmpty ? "No chats from today to add. Search finds older ones." : "No chat has these words.").note()
                } else {
                    // Its height is said outright: in a popover a scroll view has none of its own and shrank to a sliver.
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(shown) { c in row(c) }
                        }
                    }
                    .frame(height: CGFloat(min(shown.count, Self.rowsShown)) * Self.rowHeight)
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Finding chats…").note()
                }
            }
        }
        .frame(width: 300, alignment: .leading)
        .task(id: query) {
            let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard words.count > 1, (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
            let chats = await find(words)
            if !Task.isCancelled { found = chats }
        }
    }

    private func row(_ c: ChatChoice) -> some View {
        Button { pick(c) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.name).font(.system(size: 12.5)).lineLimit(1)
                Text(c.task.map { "In \($0)" } ?? "Not in a task").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(GraphRowStyle())
    }
}

private struct GraphRowStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(configuration.isPressed ? 0.1 : hover ? 0.06 : 0)))
            .onHover { hover = $0 }
    }
}

// MARK: Canvas

/// What a card on the canvas asks of the graph.
struct GraphEdits {
    /// A card let go: what to do, and where it was drawn before (for undo).
    var drop: (GraphNode, GraphDrop, CGPoint) -> Void
    var colour: (GraphNode, String?) -> Void
    var remove: (GraphNode) -> Void
    /// A note on a card (nil: the task). Each gives why core didn't take it, or nil when it did.
    var addNote: (GraphNode?, String) async -> String?
    var editNote: (GraphNode, String) async -> String?
    var actions: [TaskAction]
    /// A chat card's double-click: the app opens its chat.
    var open: ((GraphNode) -> Void)? = nil
}

/// What opens under a card: a chat's list of everything done, or the field to add a note to a card or edit one.
enum GraphPanel: Hashable {
    case done(String)
    case addNote(String)
    case editNote(String)

    var card: String {
        switch self {
        case .done(let id), .addNote(let id), .editNote(let id): id
        }
    }

    /// The chat whose done list is open.
    var doneCard: String? {
        if case .done(let id) = self { return id }
        return nil
    }

    var editsNote: Bool {
        if case .editNote = self { return true }
        return false
    }
}

/// A card being dragged: how far it has moved (in graph points), the cards under it and the task it would go into.
struct GraphLift: Equatable {
    let id: String
    let kids: [String]
    var delta: CGSize
    var target: String?
}

/// The camera over the laid-out graph: zoom and pan, the drawn area, a card being dragged and the panel under a card.
private struct GraphCanvas: View {
    static let space = "graph"

    let laid: MapLaidOut
    let version: Int
    let fitKey: Int
    let nodes: [String: GraphNode]
    let order: [GraphNode]
    let root: String
    let edits: GraphEdits
    let startPanel: GraphPanel?
    /// Asks for room under the open card (its panel's height), or none.
    let room: ([String: CGFloat]) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var size: CGSize = .zero
    @State private var cull: CGRect = .null
    /// He moved the camera (or a card) since the last fit: a graph that grows then leaves it where he put it.
    @State private var moved = false
    @State private var dragFrom: CGSize?
    @State private var lift: GraphLift?
    @State private var panel: GraphPanel?
    @State private var noteDraft = ""
    /// Notes he wrote that core didn't take, by the field they were written in; shown again when it opens.
    @State private var unsent: [GraphPanel: String] = [:]
    @State private var noteFailed: String?
    @State private var noteSending = false
    @State private var started = false
    @State private var fitted = 0
    @State private var events = GraphEventBox()

    var body: some View {
        ZStack(alignment: .topLeading) {
            GraphEvents(box: events, pan: pan, zoom: zoom)
            // An overlay on nothing: the graph's own size never asks the page to grow.
            Color.clear.overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    GraphLayer(laid: laid, version: version, cull: cull, nodes: nodes, root: root, lifted: lift?.id,
                               open: panel?.doneCard, cards: cardActions, edits: edits)
                        .equatable()
                    panelView
                    liftedCard
                }
                .scaleEffect(scale, anchor: .topLeading)
                .offset(offset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(drag)
        .onTapGesture { panel = nil }
        .coordinateSpace(name: Self.space)
        .clipped()
        .overlay(alignment: .bottomTrailing) { controls.padding(12) }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
            let first = size == .zero
            size = new
            if first || !moved { fit(animated: false) } else { recull() }
            openStart()
        }
        .onChange(of: version) { was, _ in
            if fitKey != fitted && !moved { fit(animated: was > 1 && !reduceMotion) } else { recull() }
            fitted = fitKey
            if let p = panel, nodes[p.card] == nil { panel = nil }
            openStart()
        }
        .onChange(of: panel) { _, p in if p == nil { room([:]) } }
    }

    // MARK: Camera

    private func pan(_ d: CGSize) {
        offset = CGSize(width: offset.width + d.width, height: offset.height + d.height)
        moved = true
        recull()
    }

    private func zoom(_ factor: CGFloat, at p: CGPoint?) {
        let z = mapZoomed(scale: scale, offset: offset, by: factor, at: p ?? CGPoint(x: size.width / 2, y: size.height / 2))
        scale = z.scale
        offset = z.offset
        moved = true
        recull()
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { v in
                let from = dragFrom ?? offset
                dragFrom = from
                offset = CGSize(width: from.width + v.translation.width, height: from.height + v.translation.height)
                moved = true
                recull()
            }
            .onEnded { _ in dragFrom = nil }
    }

    private func recull() {
        let c = mapRecull(cull, scale: scale, offset: offset, view: size)
        if c != cull { cull = c }
    }

    /// Moves the camera to show the whole graph: a spring, or a jump under Reduce Motion.
    private func fit(animated: Bool) {
        guard size != .zero else { return }
        moved = false
        let to = mapFit(laid.bounds, in: size)
        guard !mapSameCamera((scale, offset), to) else { return recull() }
        let end = mapRecull(.null, scale: to.scale, offset: to.offset, view: size)
        guard animated else {
            scale = to.scale
            offset = to.offset
            cull = end
            return
        }
        cull = cull.isNull ? end : cull.union(end)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
            scale = to.scale
            offset = to.offset
        } completion: {
            if !moved { cull = end } else { recull() }
        }
    }

    /// A point in the view as a point on the graph.
    private func graphPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - offset.width) / max(scale, 0.01), y: (p.y - offset.height) / max(scale, 0.01))
    }

    // MARK: Dragging a card

    private var cardActions: GraphCardActions {
        GraphCardActions(drag: dragCard, drop: dropCard, panel: open)
    }

    /// The catalog's panel, opened once its card is on the graph.
    private func openStart() {
        guard !started, let startPanel, nodes[startPanel.card] != nil else { return }
        started = true
        open(startPanel)
    }

    private func open(_ p: GraphPanel?) {
        noteFailed = nil
        if let p, let kept = unsent[p] {
            noteDraft = kept
        } else {
            noteDraft = p?.editsNote == true ? p.flatMap { nodes[$0.card] }.map { $0.text ?? $0.title } ?? "" : ""
        }
        panel = p
    }

    /// Sends the note; the field closes only once core took it. Otherwise it stays open with his words and the reason
    /// beside it, and his words come back if he opens it again. Cancel lets them go.
    private func sendNote(_ text: String?, _ p: GraphPanel, _ node: GraphNode) {
        guard let text else {
            unsent[p] = nil
            noteFailed = nil
            panel = nil
            return
        }
        guard !noteSending else { return }
        noteSending = true
        noteFailed = nil
        unsent[p] = text
        Task {
            let failed = p.editsNote ? await edits.editNote(node, text) : await edits.addNote(node, text)
            noteSending = false
            if let failed {
                if panel == p { noteFailed = failed }
            } else {
                unsent[p] = nil
                if panel == p { panel = nil }
            }
        }
    }

    private func dragCard(_ id: String, _ t: CGSize, _ at: CGPoint) {
        let delta = CGSize(width: t.width / max(scale, 0.01), height: t.height / max(scale, 0.01))
        let target = graphDropTarget(laid, nodes: order, dragging: id, at: graphPoint(at))
        if lift?.id == id {
            lift?.delta = delta
            lift?.target = target
        } else {
            panel = nil
            lift = GraphLift(id: id, kids: laid.cards.filter { $0.parent == id }.map(\.id), delta: delta, target: target)
        }
    }

    private func dropCard(_ id: String, _ t: CGSize, _ at: CGPoint) {
        defer { lift = nil }
        guard let node = nodes[id], let f = laid.frames[id] else { return }
        let origin = CGPoint(x: f.minX + t.width / max(scale, 0.01), y: f.minY + t.height / max(scale, 0.01))
        let target = graphDropTarget(laid, nodes: order, dragging: id, at: graphPoint(at))
        moved = true
        edits.drop(node, graphDrop(node, onto: target, at: origin), f.origin)
    }

    /// The card being dragged, its lines and the task card it would go into; drawn over the graph, so only this moves
    /// while he drags.
    @ViewBuilder private var liftedCard: some View {
        if let lift, let node = nodes[lift.id], let f = laid.frames[lift.id] {
            let moved = f.offsetBy(dx: lift.delta.width, dy: lift.delta.height)
            ZStack(alignment: .topLeading) {
                if let p = node.parent.isEmpty ? nil : laid.frames[laid.cards.first { $0.id == lift.id }?.parent ?? ""] {
                    GraphEdgeLine(from: CGPoint(x: p.maxX, y: p.midY), to: CGPoint(x: moved.minX, y: moved.midY)).stroke(edgeStyle, style: edgeStroke)
                }
                ForEach(lift.kids, id: \.self) { k in
                    if let c = laid.frames[k] {
                        GraphEdgeLine(from: CGPoint(x: moved.maxX, y: moved.midY), to: CGPoint(x: c.minX, y: c.midY)).stroke(edgeStyle, style: edgeStroke)
                    }
                }
                if let target = lift.target, let t = laid.frames[target] {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.accentColor.opacity(0.08)))
                        .frame(width: t.width + 8, height: t.height + 8)
                        .offset(x: t.minX - 4, y: t.minY - 4)
                }
                GraphCardView(node: node, isRoot: node.id == root, expanded: false, toggle: {})
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    .offset(x: moved.minX, y: moved.minY)
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: The panel under a card

    /// A chat's done list, or the note field, under its card on the graph, as wide as the card. It is measured first
    /// (unseen), then the layout makes room for it and it shows there, so it never covers a card.
    @ViewBuilder private var panelView: some View {
        if let panel, let node = nodes[panel.card], let f = laid.frames[panel.card] {
            let placed = laid.rooms[panel.card]
            Group {
                switch panel {
                case .done:
                    DoneList(items: node.done ?? [])
                case .addNote, .editNote:
                    NoteField(text: $noteDraft, editing: panel.editsNote, failed: noteFailed, sending: noteSending) { text in
                        sendNote(text, panel, node)
                    }
                }
            }
            .frame(width: f.width)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                let want = (h + Self.panelGap * 2).rounded(.up)
                if abs((placed?.height ?? 0) - want) > 0.5 { room([panel.card: want]) }
            }
            .offset(x: f.minX, y: f.maxY + Self.panelGap)
            .opacity(placed == nil ? 0 : 1)
            .allowsHitTesting(placed != nil)
            .transition(.opacity)
            .id(panel)
        }
    }

    static let panelGap: CGFloat = 6

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 2) {
            controlButton("minus", help: "Zoom out (⌘−)") { zoom(1 / 1.25, at: events.pointer) }
                .keyboardShortcut("-", modifiers: .command)
            Text("\(Int((scale * 100).rounded()))%").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 38)
            controlButton("plus", help: "Zoom in (⌘+)") { zoom(1.25, at: events.pointer) }
                .keyboardShortcut("=", modifiers: .command)
                .background { Button("") { zoom(1.25, at: events.pointer) }.keyboardShortcut("+", modifiers: .command).opacity(0).allowsHitTesting(false) }
            Divider().frame(height: 14).padding(.horizontal, 2)
            controlButton("arrow.down.right.and.arrow.up.left", help: "Fit the whole graph (⌘0)") { fit(animated: !reduceMotion) }
                .keyboardShortcut("0", modifiers: .command)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .glassCapsule()
    }

    private func controlButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(help)
    }
}

private let edgeStyle = Color.primary.opacity(0.22)
private let edgeStroke = StrokeStyle(lineWidth: 1.2, lineCap: .round)

/// What a card's gestures ask of the canvas.
struct GraphCardActions {
    var drag: (String, CGSize, CGPoint) -> Void
    var drop: (String, CGSize, CGPoint) -> Void
    var panel: (GraphPanel?) -> Void
}

/// Everything a chat did, newest first, in a scrolling panel under its card.
private struct DoneList: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Done in this chat").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(items.indices, id: \.self) { i in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.green)
                            Text(items[i]).font(.system(size: 11.5)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .glassPanel(cornerRadius: 12)
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }
}

/// The field to write a note on a card or change one: Return or Save keeps it, Esc or Cancel leaves it.
private struct NoteField: View {
    @Binding var text: String
    let editing: Bool
    var failed: String?
    var sending = false
    let done: (String?) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextField(editing ? "The note" : "Add a note…", text: $text, axis: .vertical)
                .lineLimit(2...8).textFieldStyle(.plain).font(.system(size: 12.5))
                .focused($focused)
                .onSubmit(save)
                .onExitCommand { done(nil) }
            if let failed { FailedLine(line: failed).frame(maxWidth: .infinity, alignment: .leading) }
            HStack(spacing: 8) {
                Button("Cancel") { done(nil) }.buttonStyle(.link).font(.system(size: 12))
                Button(editing ? "Save" : "Add note", action: save).glassButton(prominent: true).controlSize(.small)
                    .disabled(trimmed.isEmpty || sending)
            }
        }
        .padding(12)
        .glassPanel(cornerRadius: 12)
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .onAppear { focused = true }
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func save() { if !trimmed.isEmpty { done(trimmed) } }
}

// MARK: Cards

/// The tiles of cards and lines near the view. Its body runs again only when the graph, the drawn area, the card being
/// dragged or the open done list changes, never as the camera moves.
private struct GraphLayer: View, Equatable {
    let laid: MapLaidOut
    let version: Int
    let cull: CGRect
    let nodes: [String: GraphNode]
    let root: String
    let lifted: String?
    let open: String?
    let cards: GraphCardActions
    let edits: GraphEdits

    static func == (a: GraphLayer, b: GraphLayer) -> Bool {
        a.version == b.version && a.cull == b.cull && a.lifted == b.lifted && a.open == b.open && a.root == b.root
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(laid.tiles(in: cull)) { t in
                GraphTileView(tile: t, version: version, frames: laid.frames, nodes: nodes, root: root, lifted: lifted, open: open,
                              cards: cards, edits: edits)
                    .equatable()
            }
        }
        .frame(width: laid.bounds.isNull ? 1 : max(laid.bounds.maxX, 1), height: laid.bounds.isNull ? 1 : max(laid.bounds.maxY, 1), alignment: .topLeading)
    }
}

/// One tile's cards and lines, at their laid-out places. A card being dragged, and its lines, are left to the canvas.
private struct GraphTileView: View, Equatable {
    let tile: MapTile
    let version: Int
    let frames: [String: CGRect]
    let nodes: [String: GraphNode]
    let root: String
    let lifted: String?
    let open: String?
    let cards: GraphCardActions
    let edits: GraphEdits

    static func == (a: GraphTileView, b: GraphTileView) -> Bool {
        guard a.tile.id == b.tile.id, a.version == b.version, a.root == b.root else { return false }
        let liftSame = a.lifted == b.lifted || (!a.touches(a.lifted) && !a.touches(b.lifted))
        let openSame = a.open == b.open || (!a.holds(a.open) && !a.holds(b.open))
        return liftSame && openSame
    }

    /// Whether a card of this tile, or a line into one, belongs to `id`.
    private func touches(_ id: String?) -> Bool {
        guard let id else { return false }
        return tile.cards.contains { $0.id == id || $0.parent == id }
    }

    private func holds(_ id: String?) -> Bool { id.map { id in tile.cards.contains { $0.id == id } } ?? false }

    var body: some View {
        let hidden = Set(tile.cards.lazy.filter { $0.id == lifted || ($0.parent != nil && $0.parent == lifted) }.map(\.id))
        ZStack(alignment: .topLeading) {
            ForEach(tile.edges) { e in
                if !hidden.contains(e.id) {
                    GraphEdgeLine(from: e.from, to: e.to).stroke(edgeStyle, style: edgeStroke)
                }
            }
            ForEach(tile.cards) { c in
                if c.id != lifted, let node = nodes[c.id] {
                    let f = frames[c.id] ?? .zero
                    GraphCardView(node: node, isRoot: c.id == root, expanded: open == c.id,
                                  toggle: { cards.panel(open == c.id ? nil : .done(c.id)) })
                        .equatable()
                        .modifier(GraphCardHandling(node: node, cards: cards, edits: edits))
                        .offset(x: f.minX, y: f.minY)
                }
            }
        }
    }
}

/// A card's drag, double-click (a note opens to edit, a chat opens in the app) and menu.
private struct GraphCardHandling: ViewModifier {
    let node: GraphNode
    let cards: GraphCardActions
    let edits: GraphEdits

    func body(content: Content) -> some View {
        content
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named(GraphCanvas.space))
                .onChanged { cards.drag(node.id, $0.translation, $0.location) }
                .onEnded { cards.drop(node.id, $0.translation, $0.location) })
            .onTapGesture(count: 2) {
                switch graphDoubleClick(node, canOpen: edits.open != nil) {
                case .editNote: cards.panel(.editNote(node.id))
                case .open: edits.open?(node)
                case .nothing: break
                }
            }
            .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Menu("Colour") {
            ForEach(graphColourNames, id: \.self) { name in
                Toggle(isOn: Binding(get: { node.colour == name }, set: { _ in edits.colour(node, name) })) {
                    Label { Text(name.capitalized) } icon: { Image(nsImage: swatch(name)) }
                }
            }
            Divider()
            Button("No colour") { edits.colour(node, nil) }.disabled(node.colour == nil)
        }
        if node.kind == .note {
            Button("Edit note") { cards.panel(.editNote(node.id)) }
        } else {
            Button("Add a note") { cards.panel(.addNote(node.id)) }
        }
        if let remove = graphRemoveTitle(node) {
            Divider()
            Button(remove, role: .destructive) { edits.remove(node) }
        }
        if !edits.actions.isEmpty {
            Divider()
            ForEach(edits.actions.indices, id: \.self) { i in Button(edits.actions[i].title) { edits.actions[i].run(node) } }
        }
    }
}

/// A colour's dot for a menu item (menus draw an image's own colours, not a view's).
@MainActor private func swatch(_ name: String) -> NSImage {
    if let made = swatches[name] { return made }
    let colour = NSColor(taskColour(name) ?? .gray)
    let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
        colour.setFill()
        NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
        return true
    }
    swatches[name] = image
    return image
}

@MainActor private var swatches: [String: NSImage] = [:]

/// One card: a task (its title), a chat (its title, what it did last and how many things it did, which open the list),
/// or a note (its words). A colour shows as a stripe on the leading edge, as on the board. Equal by what it shows, so the
/// cards already drawn are not built again when new ones come into view.
struct GraphCardView: View, Equatable {
    let node: GraphNode
    let isRoot: Bool
    let expanded: Bool
    let toggle: () -> Void

    static func == (a: GraphCardView, b: GraphCardView) -> Bool { a.node == b.node && a.isRoot == b.isRoot && a.expanded == b.expanded }

    var body: some View {
        let size = graphCardSize(node)
        let shape = RoundedRectangle(cornerRadius: node.kind == .task ? 11 : 9, style: .continuous)
        content
            .padding(.leading, 12).padding(.trailing, 9)
            .frame(width: size.width, height: size.height, alignment: .leading)
            .background(fill, in: shape)
            .overlay(alignment: .leading) { if let c = taskColour(node.colour) { c.frame(width: 4) } }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(isRoot ? 0.16 : 0.09)))
            .contentShape(shape)
            .help(node.text ?? node.title)
    }

    private var fill: Color {
        switch node.kind {
        case .note: Color.yellow.opacity(0.09)
        default: Color(nsColor: .controlBackgroundColor)
        }
    }

    @ViewBuilder private var content: some View {
        switch node.kind {
        case .task:
            HStack(spacing: 8) {
                Image(systemName: isRoot ? "target" : "checklist").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 14)
                Text(node.title).font(.system(size: isRoot ? 13 : 12.5, weight: .semibold)).lineLimit(2)
            }
        case .chat:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left").font(.system(size: 10.5)).foregroundStyle(.secondary).frame(width: 14)
                    Text(node.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let done = node.done, !done.isEmpty {
                        Button(action: toggle) {
                            HStack(spacing: 3) {
                                Text("\(done.count) done").monospacedDigit()
                                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(expanded ? 180 : 0))
                            }
                            .font(.system(size: 10.5)).foregroundStyle(expanded ? Color.accentColor : .secondary)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(expanded ? 0.08 : 0.05)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(expanded ? "Hide what this chat did" : "Show everything this chat did")
                    }
                }
                Text(node.last ?? "Nothing done yet")
                    .font(.system(size: 11)).foregroundStyle(node.last == nil ? .tertiary : .secondary)
                    .lineLimit(2).padding(.leading, 20)
            }
        case .note:
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "note.text").font(.system(size: 10)).foregroundStyle(.tertiary).frame(width: 14).padding(.top, 1)
                Text(node.title).font(.system(size: 11.5).italic()).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

/// A line from a card's right edge to a child's left edge, eased out flat at both ends.
private struct GraphEdgeLine: Shape {
    var from: CGPoint
    var to: CGPoint

    func path(in rect: CGRect) -> Path {
        let dx = max((to.x - from.x) / 2, 12)
        var p = Path()
        p.move(to: from)
        p.addCurve(to: to, control1: CGPoint(x: from.x + dx, y: from.y), control2: CGPoint(x: to.x - dx, y: to.y))
        return p
    }
}

// MARK: Pointer events

/// Where the pointer is over the graph, for ⌘+ and ⌘− to zoom around it.
@MainActor
final class GraphEventBox {
    weak var view: NSView?

    var pointer: CGPoint? {
        guard let v = view, let w = v.window else { return nil }
        let p = v.convert(w.mouseLocationOutsideOfEventStream, from: nil)
        return v.bounds.contains(p) ? p : nil
    }
}

/// Scroll (pan), ⌘-scroll and pinch (zoom around the pointer) over the graph. SwiftUI gives no scroll wheel outside a
/// scroll view, so a monitor takes those events while the pointer is over the graph; clicks pass through.
private struct GraphEvents: NSViewRepresentable {
    let box: GraphEventBox
    let pan: (CGSize) -> Void
    let zoom: (CGFloat, CGPoint?) -> Void

    func makeNSView(context: Context) -> EventView {
        let v = EventView()
        box.view = v
        return v
    }

    func updateNSView(_ v: EventView, context: Context) {
        v.pan = pan
        v.zoom = zoom
    }

    static func dismantleNSView(_ v: EventView, coordinator: ()) { v.stop() }

    final class EventView: NSView {
        var pan: (CGSize) -> Void = { _ in }
        var zoom: (CGFloat, CGPoint?) -> Void = { _, _ in }
        private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] e in
                guard let self, e.window === self.window, self.take(e) else { return e }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Handles the event when `graphScroll` gives it to the graph; false leaves it to whatever is under the pointer
        /// (the page that scrolls, when the graph sits in one).
        func take(_ e: NSEvent) -> Bool {
            let p = convert(e.locationInWindow, from: nil)
            let magnify = e.type == .magnify
            switch graphScroll(at: p, visible: visibleRect, embedded: enclosingScrollView != nil, magnify: magnify,
                               command: !magnify && e.modifierFlags.contains(.command)) {
            case .pass:
                return false
            case .zoom where magnify:
                zoom(1 + e.magnification, p)
            case .zoom:
                let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 10
                zoom(exp(dy * 0.01), p)
            case .pan:
                let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
                pan(CGSize(width: e.scrollingDeltaX * k, height: e.scrollingDeltaY * k))
            }
            return true
        }
    }
}
