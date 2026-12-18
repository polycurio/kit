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
    let nodes = graphFixture(root: "b", title: task.title)
    var source = FixtureSource(replies: [
        "app-board": ["type": "app-board", "board": json(board)],
        "app-board-archived": ["type": "app-board-archived", "cards": json([archived])],
        "app-task-page": ["type": "app-task-page", "page": ["task": pageJSON, "nodes": json(nodes), "layout": ["n1": ["x": 330, "y": -70]]]],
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

/// A task's graph: two subtasks, chats (one with a long done list, one that did nothing yet), coloured cards and notes,
/// one of them dragged off the tree.
private func graphFixture(root: String, title: String) -> [GraphNode] {
    [
        GraphNode(id: root, kind: .task, title: title, colour: "blue"),
        GraphNode(id: "sub1", kind: .task, parent: root, title: "Hook the board into ergon", colour: "green"),
        GraphNode(id: "sub2", kind: .task, parent: root, title: "Hook the board into Noema and move the old to-dos"),
        GraphNode(id: "s1", kind: .chat, parent: root, title: "Board views", colour: "purple",
                  last: "Drew the four columns, the archive list and the P0 notice",
                  done: ["Draw the board → four columns with drag between them", "Archive list → restore works", "P0 notice → says how many and offers a fix",
                         "Fold columns under 560 points", "feat(tasks): board, new task, archive notice and task page"], session: "s1"),
        GraphNode(id: "s2", kind: .chat, parent: root, title: "Graph layout", session: "s2"),
        GraphNode(id: "s3", kind: .chat, parent: "sub1", title: "ergon wiring", last: "Opened the board from ⌘1",
                  done: ["Open the board from ⌘1", "Task links open the page"], session: "s3"),
        GraphNode(id: "n1", kind: .note, parent: root, title: "Keep the board under 100 ms from the cache", colour: "yellow"),
        GraphNode(id: "n2", kind: .note, parent: "s1", title: "Ask whether Done should stop at 20 cards"),
        GraphNode(id: "n3", kind: .note, parent: "sub2",
                  title: "Noema's old to-dos move once, on the first open, and only after metis says it took them; if it is down they wait for the next open"),
    ]
}

@MainActor private func graphPage(_ store: TasksStore) -> TaskPage {
    store.page ?? TaskPage(task: BoardCard(id: "b"))
}

@MainActor func taskPages() -> [(String, AnyView)] {
    let store = fixtureStore()
    let paged = fixtureStore(page: true)
    let offline = fixtureStore(down: true)
    let today = localDay(Date())
    let actions = [TaskAction(title: "Open in ergon") { _ in }]
    func graph(_ panel: GraphPanel? = nil, toast: String? = nil, failed: Bool = false) -> GraphView {
        GraphView(store: paged, page: graphPage(paged), actions: actions, startPanel: panel, toast: toast, toastFailed: failed)
    }
    let choices = [ChatChoice(session: "u1", name: "Look at the reading overlay", part: nil, task: nil),
                   ChatChoice(session: "u2", name: "Tidy the kit's catalog", part: nil, task: nil),
                   ChatChoice(session: "s9", name: "Monthly report page", part: "d", task: "Write the monthly report page")]
    return [
        ("tasks-board-wide", AnyView(BoardView(store: store, open: { _ in }, profileNames: ["work": "Work", "polycurio": "polycurio"]).frame(width: 1100, height: 720))),
        ("tasks-board-noema", AnyView(BoardView(store: store, open: { _ in }).frame(width: 623, height: 900))),
        ("tasks-board-narrow", AnyView(BoardView(store: store, open: { _ in }).frame(width: 420, height: 980))),
        ("tasks-board-offline", AnyView(BoardView(store: offline, open: { _ in }).frame(width: 700, height: 300))),
        ("tasks-archive", AnyView(ArchiveList(store: store).frame(width: 700, height: 240))),
        ("tasks-new", AnyView(NewTaskSheet(store: store) {})),
        ("tasks-deadline-picked", AnyView(DeadlinePicker(choice: .constant(.date(today + 3)), today: today).padding(14).frame(width: 350))),
        ("tasks-deadline-overdue", AnyView(DeadlinePicker(choice: .constant(.date(today - 3)), today: today).padding(14).frame(width: 350))),
        ("tasks-page-wide", AnyView(TaskPageView(store: paged, graph: AnyView(graph()), extraActions: actions).frame(width: 1000, height: 900))),
        ("tasks-page-short", AnyView(TaskPageView(store: paged, graph: AnyView(graph()), extraActions: actions).frame(width: 1568, height: 480))),
        ("tasks-page-narrow", AnyView(TaskPageView(store: paged, graph: AnyView(graph()), extraActions: actions).frame(width: 480, height: 900))),
        ("tasks-graph-wide", AnyView(graph(.done("s1")).frame(width: 1000, height: 560))),
        ("tasks-graph-narrow", AnyView(graph(toast: "Subtask moved under “Hook the board into Noema and move the old to-dos”").frame(width: 480, height: 520))),
        ("tasks-graph-failed", AnyView(graph(toast: TasksStore.offlineLine, failed: true).frame(width: 760, height: 420))),
        ("tasks-graph-note", AnyView(graph(.editNote("n2")).frame(width: 760, height: 480))),
        ("tasks-graph-add-chat", AnyView(ChatPicker(choices: choices, failed: nil) { _ in }.padding(14))),
        ("tasks-graph-add-chat-offline", AnyView(ChatPicker(choices: nil, failed: TasksStore.offlineLine) { _ in }.padding(14))),
    ]
}
