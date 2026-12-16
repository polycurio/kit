import AppKit
import SwiftUI

// The task board, new task, archive and task page drawn from made-up work, wide and narrow.
//   ./build.sh catalog tasks   →  build/catalog/tasks-*.png

private struct FixtureSource: TasksSource {
    var replies: [String: Any]
    var down = false
    struct Down: Error {}

    func request(_ type: String, _ body: [String: Any]) async throws -> Data {
        if down { throw Down() }
        return try JSONSerialization.data(withJSONObject: replies[type] ?? ["type": "ok"])
    }
}

private func json<T: Encodable>(_ v: T) -> Any { try! JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) }

@MainActor private func fixtureStore(down: Bool = false, page: Bool = false) -> TasksStore {
    let today = localDay(Date())
    let now = Date().timeIntervalSince1970
    func card(_ id: String, _ title: String, _ p: Int, _ col: BoardColumn, due: Int? = nil, ongoing: Bool = false, tag: String? = nil,
              colour: String? = nil, blocks: Int = 0, done: Bool = false, profile: String = "work") -> BoardCard {
        BoardCard(id: id, title: title, priority: p, deadline: due.map { today + $0 }, ongoing: ongoing, created: now - 86400 * 9,
                  column: col, done: done, blocks: blocks, tag: tag, colour: colour, profile: profile,
                  state: due != nil ? .dated : ongoing ? .ongoing : .unset)
    }
    let board = Board(columns: [
        "now": [card("a", "Fix the sign-in redirect on the client portal", 0, .now, due: -2, tag: "portal", colour: "red"),
                card("b", "Ship the task board to both Mac apps", 0, .now, due: 1, tag: "kit", colour: "blue", blocks: 2),
                card("c", "Weekly look over open chats", 1, .now, ongoing: true, tag: "ergon")],
        "next": [card("d", "Write the monthly report page", 1, .next, due: 5, tag: "sonder", colour: "green"),
                 card("e", "Find out why the reading overlay loses its place when pictures load in slowly and the page reflows under it",
                      2, .next, due: 19, tag: "reading", profile: "polycurio"),
                 card("f", "Tidy old notes", 3, .next, tag: "noema", profile: "polycurio")],
        "later": [card("g", "Try the new drag and drop calls", 3, .later, due: 40, tag: "learn", profile: "polycurio")],
        "done": [card("h", "Timer practice report", 2, .done, due: -4, tag: "kairos", done: true),
                 card("i", "Rename chats from the sidebar", 1, .done, tag: "ergon", colour: "purple", done: true)],
    ], p0: Board.P0(count: 4, oldest: "a"),
       tomorrow: [Board.Tomorrow(id: "x", title: "Old idea about voice shortcuts"), Board.Tomorrow(id: "y", title: "Look at another markdown library")],
       reportUrl: "https://example.org/tasks-report")
    var archived = card("z", "Port the old timers app", 2, .later, tag: "kairos")
    archived.archivedAt = now - 86400 * 3
    let task = board.cards(.now)[1]
    var pageJSON = json(task) as! [String: Any]
    pageJSON["description"] = """
    Both Mac apps show **one** board from the kit.

    - Columns: Now, Next, Later, Done
    - [ ] Hook it into ergon
    - [ ] Hook it into Noema
    """
    let nodes = [GraphNode(id: "b", kind: .task, title: task.title), GraphNode(id: "s1", kind: .chat, parent: "b", title: "Board views", session: "s1")]
    var source = FixtureSource(replies: [
        "app-board": ["type": "app-board", "board": json(board)],
        "app-board-archived": ["type": "app-board-archived", "cards": json([archived])],
        "app-task-page": ["type": "app-task-page", "page": ["task": pageJSON, "nodes": json(nodes), "layout": [String: Any]()]],
    ])
    source.down = down
    let live = TasksStore(source: source, cache: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("catalog-tasks-\(UUID()).json"))
    settle {
        await live.load(profile: nil)
        await live.loadArchived()
        if page { await live.open("b") }
    }
    return live
}

@MainActor private func settle(_ body: @escaping @MainActor () async -> Void) {
    var finished = false
    Task { @MainActor in
        await body()
        finished = true
    }
    let limit = Date().addingTimeInterval(5)
    while !finished && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

private struct GraphPlaceholder: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.035))
            .overlay(Text("The graph goes here").note())
            .padding(.horizontal, 20).padding(.bottom, 20)
    }
}

@MainActor func taskPages() -> [(String, AnyView)] {
    let store = fixtureStore()
    let paged = fixtureStore(page: true)
    let offline = fixtureStore(down: true)
    let today = localDay(Date())
    let actions = [TaskAction(title: "Open in ergon") { _ in }]
    return [
        ("tasks-board-wide", AnyView(BoardView(store: store, open: { _ in }, profileNames: ["work": "Work", "polycurio": "polycurio"]).frame(width: 1100, height: 720))),
        ("tasks-board-narrow", AnyView(BoardView(store: store, open: { _ in }).frame(width: 420, height: 980))),
        ("tasks-board-offline", AnyView(BoardView(store: offline, open: { _ in }).frame(width: 700, height: 300))),
        ("tasks-archive", AnyView(ArchiveList(store: store).frame(width: 700, height: 240))),
        ("tasks-new", AnyView(NewTaskSheet(store: store) {})),
        ("tasks-deadline-picked", AnyView(DeadlinePicker(choice: .constant(.date(today + 3)), today: today).padding(14).frame(width: 350))),
        ("tasks-page-wide", AnyView(TaskPageView(store: paged, graph: AnyView(GraphPlaceholder()), extraActions: actions).frame(width: 1000, height: 760))),
        ("tasks-page-narrow", AnyView(TaskPageView(store: paged, graph: AnyView(GraphPlaceholder()), extraActions: actions).frame(width: 480, height: 820))),
    ]
}
