import SwiftUI

// The task board (ADR 0077): Now / Next / Later / Done, ordered by core. Cards move by drag; the header carries the P0
// warning, tomorrow's archive notice and, on the 1st, the month's report.

/// The narrowest a column may be before the board folds; under it a card's deadline has no room.
let boardColumnMinWidth: CGFloat = 200

/// The columns fold into one list with a header per column when four columns, after the board's margins (16 each
/// side) and gaps (12 between), would each be narrower than `boardColumnMinWidth`.
func boardFolds(width: CGFloat) -> Bool {
    let columns = CGFloat(BoardColumn.allCases.count)
    return (width - 32 - 12 * (columns - 1)) / columns < boardColumnMinWidth
}

/// The board as shown: core's columns, with a card he just dropped already in its new column (at the top) until core's
/// fresh board arrives.
func columnsWith(_ board: Board, moved: [String: BoardColumn]) -> [BoardColumn: [BoardCard]] {
    var shown: [BoardColumn: [BoardCard]] = [:]
    var arriving: [BoardColumn: [BoardCard]] = [:]
    for col in BoardColumn.allCases {
        for c in board.cards(col) {
            if let to = moved[c.id], to != col { arriving[to, default: []].append(c) } else { shown[col, default: []].append(c) }
        }
    }
    for col in BoardColumn.allCases { shown[col] = (arriving[col] ?? []) + (shown[col] ?? []) }
    return shown
}

func p0Line(_ n: Int) -> String { "\(n) tasks are P0" }
func archiveLine(_ n: Int) -> String { "Going to the archive tomorrow: \(n) \(n == 1 ? "task" : "tasks")" }

/// A profile's name as the app knows it; Other for tasks under no profile; All for every profile (nil).
func boardProfileName(_ id: String?, names: [String: String]) -> String {
    guard let id else { return "All" }
    return names[id] ?? (id == "other" ? "Other" : id)
}

/// The colours a task, chat or note can be given, by the name core keeps; the page, the board and the graph offer the same.
public let taskColourNames = ["red", "orange", "yellow", "green", "teal", "blue", "purple", "pink", "gray"]

func taskColour(_ name: String?) -> Color? {
    switch name {
    case "red": .red
    case "orange": .orange
    case "yellow": .yellow
    case "green": .green
    case "teal": .teal
    case "blue": .blue
    case "purple": .purple
    case "pink": .pink
    case "gray", "grey": .gray
    default: nil
    }
}

extension BoardColumn {
    var title: String {
        switch self {
        case .now: "Now"
        case .next: "Next"
        case .later: "Later"
        case .done: "Done"
        }
    }
}

/// The board. `open` is called with a task's id when he clicks its card; the app shows `TaskPageView` and calls
/// `store.open`. `profileNames` names the profiles in the menu (id → name), when the app knows them.
public struct BoardView: View {
    @ObservedObject var store: TasksStore
    let open: (String) -> Void
    let profileNames: [String: String]

    @State private var moved: [String: BoardColumn] = [:]
    @State private var archive = false
    @State private var newTask = false
    @State private var allDone = false
    @State private var toast: String?
    @State private var toastTimer: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(store: TasksStore, open: @escaping (String) -> Void, profileNames: [String: String] = [:]) {
        self.store = store
        self.open = open
        self.profileNames = profileNames
    }

    /// The most finished tasks shown before "Show all".
    static let doneLimit = 20

    public var body: some View {
        GeometryReader { g in
            let folded = boardFolds(width: g.size.width)
            VStack(alignment: .leading, spacing: 0) {
                header(folded: folded)
                if archive {
                    ArchiveList(store: store)
                } else if let board = store.board {
                    let shown = columnsWith(board, moved: moved)
                    if folded { foldedList(shown) } else { columns(shown) }
                } else {
                    waiting
                }
            }
        }
        .overlay(alignment: .bottom) { toastView }
        .sheet(isPresented: $newTask) { NewTaskSheet(store: store) { newTask = false } }
        .onChange(of: store.board) { moved = [:] }
    }

    // MARK: Header

    @ViewBuilder private func header(folded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                profileMenu
                archiveButton
                Spacer(minLength: 8)
                if !archive, let link = store.board?.reportUrl.flatMap(URL.init(string:)) {
                    Link(destination: link) { Label(folded ? "Report" : "This month's report", systemImage: "chart.bar.doc.horizontal") }
                        .font(.system(size: 12))
                }
                Button { newTask = true } label: { Label("New task", systemImage: "plus") }
                    .glassButton()
                    .help("Add a task to Next")
            }
            statusLine
            if !archive, let board = store.board {
                if let p0 = board.p0 { P0Notice(count: p0.count) { Task { await store.demoteP0() } } }
                if !board.tomorrow.isEmpty { ArchiveNotice(tasks: board.tomorrow) { id in Task { await store.keep(id) } } }
            }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
    }

    private var profileMenu: some View {
        Menu {
            Picker("Profile", selection: Binding(get: { store.profile }, set: { p in Task { await store.load(profile: p); if archive { await store.loadArchived() } } })) {
                ForEach(store.profiles, id: \.self) { Text(boardProfileName($0, names: profileNames)).tag(Optional($0)) }
                Divider()
                Text("All").tag(String?.none)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(boardProfileName(store.profile, names: profileNames), systemImage: store.profile == nil ? "person.2" : "person.crop.circle")
                .font(.system(size: 12, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(store.profile == nil ? "Every profile's tasks" : "Only this profile's tasks")
    }

    private var archiveButton: some View {
        Button {
            archive.toggle()
            if archive { Task { await store.loadArchived() } }
        } label: {
            Label("Archive", systemImage: archive ? "archivebox.fill" : "archivebox")
                .font(.system(size: 12, weight: archive ? .semibold : .regular))
                .foregroundStyle(archive ? Color.accentColor : .secondary)
        }
        .buttonStyle(.plain)
        .help(archive ? "Back to the board" : "Tasks put away after a month without activity")
    }

    /// Quiet while the board is up; with no board at all, the middle of the page says it instead.
    @ViewBuilder private var statusLine: some View {
        if store.board == nil {
        } else if store.offline {
            Label(TasksStore.offlineLine, systemImage: "bolt.horizontal.circle").note()
        } else if let error = store.error {
            Label(error, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2)
        }
    }

    @ViewBuilder private var waiting: some View {
        VStack(spacing: 8) {
            if store.offline {
                Text(TasksStore.offlineLine).font(.system(size: 13, weight: .medium))
                Text("The board shows once metis starts.").note()
            } else {
                ProgressView().controlSize(.small)
                Text("Loading the board…").note()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Columns

    private func columns(_ shown: [BoardColumn: [BoardCard]]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(BoardColumn.allCases, id: \.self) { col in
                let cards = shown[col] ?? []
                DropColumn(onDrop: { drop($0, into: col, shown) }) { targeted in
                    VStack(alignment: .leading, spacing: 8) {
                        columnHeader(col, count: cards.count)
                        ScrollView {
                            LazyVStack(spacing: 8) { cardList(col, cards) }
                                .padding(.horizontal, 8).padding(.bottom, 8)
                        }
                        .scrollIndicators(.never)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(columnFill(targeted), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
    }

    private func foldedList(_ shown: [BoardColumn: [BoardCard]]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(BoardColumn.allCases, id: \.self) { col in
                    let cards = shown[col] ?? []
                    DropColumn(onDrop: { drop($0, into: col, shown) }) { targeted in
                        VStack(alignment: .leading, spacing: 8) {
                            columnHeader(col, count: cards.count)
                            VStack(spacing: 8) { cardList(col, cards) }.padding(.horizontal, 8).padding(.bottom, 8)
                        }
                        .background(columnFill(targeted), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
    }

    private func columnHeader(_ col: BoardColumn, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(col.title).font(.system(size: 12, weight: .semibold))
            if count > 0 { Text("\(count)").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.horizontal, 12).padding(.top, 10)
    }

    @ViewBuilder private func cardList(_ col: BoardColumn, _ cards: [BoardCard]) -> some View {
        let limit = col == .done && !allDone ? Self.doneLimit : cards.count
        if cards.isEmpty {
            Color.clear.frame(height: 44)
        }
        ForEach(cards.prefix(limit)) { c in
            CardView(card: c, today: store.today)
                .onTapGesture { open(c.id) }
                .draggable(c.id) { CardView(card: c, today: store.today).frame(width: 220) }
                .contextMenu {
                    Button("Open") { open(c.id) }
                    Divider()
                    ForEach(BoardColumn.allCases.filter { $0 != col }, id: \.self) { to in
                        Button("Move to \(to.title)") { _ = move(c.id, from: col, to: to) }
                    }
                }
        }
        if cards.count > limit {
            Button("Show all \(cards.count)") { allDone = true }.buttonStyle(.link).font(.system(size: 12)).padding(.top, 2)
        }
    }

    private func columnFill(_ targeted: Bool) -> Color { targeted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035) }

    // MARK: Moving

    private func drop(_ ids: [String], into col: BoardColumn, _ shown: [BoardColumn: [BoardCard]]) -> Bool {
        guard let id = ids.first, let from = BoardColumn.allCases.first(where: { (shown[$0] ?? []).contains { $0.id == id } }) else { return false }
        return move(id, from: from, to: col)
    }

    private func move(_ id: String, from: BoardColumn, to: BoardColumn) -> Bool {
        guard from != to else { return false }
        withAnimation(reduceMotion ? nil : .snappy) { moved[id] = to }
        Task {
            let ok = await store.column(id, to.rawValue)
            moved[id] = nil
            if ok && store.canUndo { show(to == .done ? "Finished" : "Moved to \(to.title)") }
        }
        return true
    }

    private func show(_ line: String) {
        withAnimation(reduceMotion ? nil : .snappy) { toast = line }
        toastTimer?.cancel()
        toastTimer = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .snappy) { toast = nil }
        }
    }

    @ViewBuilder private var toastView: some View {
        if let toast {
            UndoToast(line: toast) {
                self.toast = nil
                Task { await store.undo() }
            }
        }
    }
}

/// What an edit did, with Undo, in a glass capsule at the foot of the board or graph; never wider than `cap` (a long
/// line is cut short at its end).
struct UndoToast: View {
    let line: String
    var cap: CGFloat = 340
    var alignment: Alignment = .center
    /// Nil for a line saying an edit didn't go through: no Undo, a warning mark.
    var undo: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            if undo == nil { Image(systemName: "exclamationmark.circle").font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange) }
            Text(line).font(.system(size: 12, weight: .medium)).lineLimit(1)
            if let undo { Button("Undo", action: undo).buttonStyle(.link).font(.system(size: 12, weight: .semibold)).fixedSize() }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .glassCapsule()
        .frame(maxWidth: cap, alignment: alignment)
        .padding(.bottom, 18)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// A drop area that tells its content while a card is held over it.
private struct DropColumn<Content: View>: View {
    let onDrop: ([String]) -> Bool
    @ViewBuilder let content: (Bool) -> Content
    @State private var targeted = false

    var body: some View {
        content(targeted)
            .dropDestination(for: String.self) { items, _ in onDrop(items) } isTargeted: { targeted = $0 }
    }
}

/// A card's last row (tag, "Blocks N") is drawn only when it has something to say.
func cardFootShows(_ c: BoardCard) -> Bool { (c.blocks > 0 && !c.done) || c.tag != nil }

/// A task on the board: its colour as a stripe, title, priority, tag, deadline (red or orange when it presses) and how
/// many tasks it blocks.
struct CardView: View {
    let card: BoardCard
    let today: Int
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if card.done {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 11))
                }
                Text(card.title).font(.system(size: 13, weight: .medium)).lineLimit(3)
                    .foregroundStyle(card.done ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !card.done {
                // The deadline is never cut: beside the priority when it fits, under it when it doesn't.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        PriorityChip(priority: card.priority)
                        DeadlineLabel(card: card, today: today).fixedSize()
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        PriorityChip(priority: card.priority)
                        DeadlineLabel(card: card, today: today, wraps: true)
                    }
                }
            }
            if cardFootShows(card) {
                HStack(spacing: 8) {
                    if let tag = card.tag { Text(tag).lineLimit(1).truncationMode(.tail) }
                    Spacer(minLength: 0)
                    if card.blocks > 0 && !card.done { Label("Blocks \(card.blocks)", systemImage: "arrow.turn.down.right").labelStyle(.titleAndIcon) }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 13).padding(.trailing, 10).padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor), in: shape)
        .overlay(alignment: .leading) { if let colour = taskColour(card.colour) { colour.frame(width: 4) } }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(hover ? 0.18 : 0.08)))
        .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
        .contentShape(shape)
        .onHover { hover = $0 }
        .help(card.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

struct PriorityChip: View {
    let priority: Int
    var body: some View {
        let tint: Color = priority == 0 ? .red : priority == 1 ? .orange : .secondary
        Text("P\(priority)")
            .font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
            .foregroundStyle(tint)
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(tint.opacity(priority <= 1 ? 0.14 : 0.1), in: Capsule())
    }
}

/// The deadline in words with its icon, red or orange when it presses.
struct DeadlineLabel: View {
    let card: BoardCard
    let today: Int
    /// Runs onto a second line rather than being cut, where even its own line is too narrow.
    var wraps = false
    var body: some View {
        let tone = deadlineTone(card, today: today)
        let icon = card.deadline != nil ? "calendar" : card.ongoing || card.state == .ongoing ? "infinity" : "calendar.badge.exclamationmark"
        Label(deadlineLine(card, today: today), systemImage: icon)
            .labelStyle(.titleAndIcon)
            .font(.system(size: 11, weight: tone == nil ? .regular : .semibold))
            .foregroundStyle(tone?.color ?? .secondary)
            .lineLimit(wraps ? nil : 1)
            .fixedSize(horizontal: false, vertical: wraps)
    }
}

/// "N tasks are P0" with the one button that fixes it.
private struct P0Notice: View {
    let count: Int
    let demote: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(p0Line(count)).font(.system(size: 12, weight: .medium))
            Spacer(minLength: 8)
            Button("Move the oldest to P1", action: demote).glassButton()
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .glassPanel(cornerRadius: 12)
    }
}

/// Tomorrow's archive candidates, each with Keep. Three show; the rest open on "Show N more".
private struct ArchiveNotice: View {
    let tasks: [Board.Tomorrow]
    let keep: (String) -> Void
    @State private var all = false

    var body: some View {
        let shown = all ? tasks : Array(tasks.prefix(3))
        VStack(alignment: .leading, spacing: 6) {
            Label(archiveLine(tasks.count), systemImage: "archivebox").font(.system(size: 12, weight: .medium))
            ForEach(shown) { t in
                HStack(spacing: 8) {
                    Text(t.title).font(.system(size: 12)).lineLimit(1).truncationMode(.tail).help(t.title)
                    Spacer(minLength: 8)
                    Button("Keep") { keep(t.id) }.buttonStyle(.link).font(.system(size: 12, weight: .medium))
                        .help("Keep it on the board for another month")
                }
                .padding(.leading, 22)
            }
            if tasks.count > shown.count {
                Button("Show \(tasks.count - shown.count) more") { all = true }.buttonStyle(.link).font(.system(size: 11)).padding(.leading, 22)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(cornerRadius: 12)
    }
}

/// Archived tasks, latest first, each with Restore.
struct ArchiveList: View {
    @ObservedObject var store: TasksStore

    var body: some View {
        PageScroll {
            Box(title: "Archive", count: store.archived.count, empty: "Nothing in the archive") {
                ForEach(store.archived) { c in
                    BoxRow {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title).font(.system(size: 13)).lineLimit(2)
                                let facts = [c.tag, c.archivedAt.map { "Archived \(dayLabel(localDay(Date(timeIntervalSince1970: $0))))" }].compactMap { $0 }
                                if !facts.isEmpty { Text(facts.joined(separator: " · ")).note().lineLimit(1) }
                            }
                            Spacer(minLength: 8)
                            Button("Restore") { Task { await store.restore(c.id) } }.glassButton()
                        }
                    }
                }
            }
        }
    }
}
