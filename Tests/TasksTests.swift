import Foundation
import Combine

private struct Down: Error {}

private final class FakeSource: TasksSource, @unchecked Sendable {
    var sent: [(type: String, body: [String: Any])] = []
    var replies: [String: String] = [:]
    var down = false

    func request(_ type: String, _ body: [String: Any]) async throws -> Data {
        if down { throw Down() }
        sent.append((type, body))
        return Data((replies[type] ?? #"{"type":"ok"}"#).utf8)
    }

    func types() -> [String] { sent.map(\.type) }
    func last(_ type: String) -> [String: Any]? { sent.last { $0.type == type }?.body }
}

private func card(_ id: String, _ extra: String = "") -> String {
    #"{"id":"\#(id)","title":"Task \#(id)","priority":1,"deadline":null,"ongoing":false,"created":10,"column":"next","done":false,"blocks":0,"lastActive":20,"chatRanAt":null,"archivedAt":null,"tag":null,"colour":null,"profile":"work","folder":null,"state":"unset","tone":null,"dueIn":null\#(extra)}"#
}

private func boardReply(now: [String] = [], next: [String] = [], p0: String = "null") -> String {
    func list(_ ids: [String]) -> String { "[" + ids.map { card($0) }.joined(separator: ",") + "]" }
    return #"{"type":"app-board","board":{"columns":{"now":\#(list(now)),"next":\#(list(next)),"later":[],"done":[]},"p0":\#(p0),"tomorrow":[],"reportUrl":null}}"#
}

private let pageReply = #"""
{"type":"app-task-page","page":{"task":{"id":"t1","title":"Login","description":"Fix it","priority":1,"created":1,"column":"now","state":"ongoing","ongoing":true},
"nodes":[{"id":"t1","kind":"task","parent":"","title":"Login","colour":null,"at":1},
{"id":"c1","kind":"chat","parent":"t1","title":"Chat","colour":"blue","at":2,"session":"s1"},
{"id":"n1","kind":"note","parent":"t1","title":"Ask Raj","colour":null,"at":3},
{"id":"sub","kind":"task","parent":"t1","title":"Form","colour":null,"at":4}],
"layout":{"c1":{"x":10,"y":20}}}}
"""#

private func tempCache() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("kit-tasks-\(UUID().uuidString).json")
}

@MainActor private func opened(_ source: FakeSource, _ cache: URL = tempCache()) async -> TasksStore {
    source.replies["app-board"] = boardReply(now: ["t1"], next: ["t2"])
    source.replies["app-task-page"] = pageReply
    let store = TasksStore(source: source, cache: cache)
    await store.load(profile: nil)
    await store.open("t1")
    source.sent = []
    return store
}

private func run(_ body: @escaping @MainActor () async -> Void) {
    var finished = false
    Task { @MainActor in
        await body()
        finished = true
    }
    let limit = Date().addingTimeInterval(5)
    while !finished && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    expect(finished, "the store never finished")
}

let tasksTests: [TestCase] = [
    test("should decode the board core sends including unset and ongoing deadlines") {
        let json = #"""
        {"columns":{"now":[{"id":"a","title":"Task a","deadline":19700,"state":"dated","tone":"orange","dueIn":2}],
        "next":[{"id":"b","title":"Daily","ongoing":true,"state":"ongoing"},{"id":"c","title":"Someday"}],"later":[],"done":[]},
        "p0":{"count":4,"oldest":"a"},"tomorrow":[{"id":"c","title":"Someday"}],"reportUrl":null}
        """#
        let board = try JSONDecoder().decode(Board.self, from: Data(json.utf8))
        expectEqual(board.cards(.now).first?.deadline, 19700)
        expectEqual(board.cards(.now).first?.state, .dated)
        expectEqual(board.cards(.now).first?.tone, .orange)
        expectEqual(board.cards(.next).map(\.state), [.ongoing, .unset])
        expectEqual(board.cards(.next).last?.deadline, nil)
        expectEqual(board.cards(.next).last?.priority, 2)
        expectEqual(board.p0, Board.P0(count: 4, oldest: "a"))
        expectEqual(board.tomorrow.map(\.title), ["Someday"])
        expectEqual(board.cards(.done).count, 0)
    },
    test("should decode a task page with its description, chats, notes and layout") {
        let reply = try JSONSerialization.jsonObject(with: Data(pageReply.utf8)) as! [String: Any]
        let page = try JSONDecoder().decode(TaskPage.self, from: JSONSerialization.data(withJSONObject: reply["page"]!))
        expectEqual(page.description, "Fix it")
        expectEqual(page.task.state, .ongoing)
        expectEqual(page.nodes.map(\.kind), [.task, .chat, .note, .task])
        expectEqual(page.nodes[1].session, "s1")
        expectEqual(page.layout["c1"], GraphPoint(x: 10, y: 20))
    },
    test("should show the cached board first and then the fresh one when loading") {
        let cache = tempCache()
        defer { try? FileManager.default.removeItem(at: cache) }
        let cached = try JSONSerialization.jsonObject(with: Data(boardReply(next: ["old"]).utf8)) as! [String: Any]
        try JSONSerialization.data(withJSONObject: cached["board"]!).write(to: cache)

        let source = FakeSource()
        source.replies["app-board"] = boardReply(next: ["fresh"])
        var seen: [[String]] = []
        run {
            let store = TasksStore(source: source, cache: cache)
            let watch = store.$board.sink { seen.append($0?.cards(.next).map(\.id) ?? []) }
            await store.load(profile: "work")
            watch.cancel()
        }
        expectEqual(seen, [[], ["old"], ["fresh"]])
        expectEqual(source.last("app-board")?["profile"] as? String, "work")
        let written = try JSONDecoder().decode(Board.self, from: Data(contentsOf: cache))
        expectEqual(written.cards(.next).map(\.id), ["fresh"])
    },
    test("should refuse edits with a plain line and keep the board when core is unreachable") {
        let cache = tempCache()
        defer { try? FileManager.default.removeItem(at: cache) }
        let source = FakeSource()
        var results: (Bool, Bool, String?, [String]?, Bool) = (true, false, nil, nil, false)
        run {
            let store = await opened(source, cache)
            source.down = true
            let made = await store.create(title: "New", deadline: nil, ongoing: true)
            await store.set("t1", ["priority": 0])
            results = (made, store.offline, store.error, store.board?.cards(.now).map(\.id), store.canUndo)
        }
        expectEqual(results.0, false)
        expectEqual(results.1, true)
        expectEqual(results.2, "metis isn't running")
        expectEqual(results.3 ?? [], ["t1"])
        expectEqual(results.4, false)
    },
    test("should show the cached board with the offline line when core is down at load") {
        let cache = tempCache()
        defer { try? FileManager.default.removeItem(at: cache) }
        try JSONEncoder().encode(Board(columns: ["next": [BoardCard(id: "kept")]])).write(to: cache)
        let source = FakeSource()
        source.down = true
        var state: ([String]?, Bool, String?) = (nil, false, nil)
        run {
            let store = TasksStore(source: source, cache: cache)
            await store.load(profile: nil)
            state = (store.board?.cards(.next).map(\.id), store.offline, store.error)
        }
        expectEqual(state.0 ?? [], ["kept"])
        expectEqual(state.1, true)
        expectEqual(state.2, "metis isn't running")
    },
    test("should keep core's own line when it refuses a new task") {
        let source = FakeSource()
        source.replies["app-task-create"] = #"{"type":"error","message":"Pick a date or Ongoing"}"#
        var out: (Bool, String?, Bool) = (true, nil, true)
        run {
            let store = await opened(source)
            let made = await store.create(title: "New", deadline: nil, ongoing: false)
            out = (made, store.error, store.offline)
        }
        expectEqual(out.0, false)
        expectEqual(out.1, "Pick a date or Ongoing")
        expectEqual(out.2, false)
    },
    test("should send the keys core reads and never an id key") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            _ = await store.create(title: "New", deadline: 19800, ongoing: false)
            await store.set("t1", ["priority": 0])
            await store.column("t2", "now")
            await store.keep("t2")
            await store.move(node: "c1", x: 1, y: 2)
            await store.colour(node: "c1", "red")
            await store.reattach(chat: "s1", to: "sub")
            await store.reparent("sub", to: nil)
            await store.addNote("Remember")
            await store.addSubtask("Form")
        }
        expectEqual(source.sent.contains { $0.body["id"] != nil }, false)
        expectEqual(source.last("app-task-create")?["parent"] as? String, "t1")
        expectEqual(source.last("app-task-fields")?["part"] as? String, "t1")
        expectEqual(source.last("app-graph-move")?["task"] as? String, "t1")
        expectEqual(source.last("app-note-add")?["parent"] as? String, "t1")
        expectEqual(source.last("app-task-move")?["session"] as? String, "s1")
    },
    test("should demote the oldest P0 task the board named and nothing else") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            await store.demoteP0()
            source.replies["app-board"] = boardReply(now: ["t1"], p0: #"{"count":4,"oldest":"t9"}"#)
            await store.load(profile: nil)
            source.sent = []
            await store.demoteP0()
        }
        expectEqual(source.last("app-board-p0-demote")?["part"] as? String, "t9")
        expectEqual(source.types().filter { $0 == "app-board-p0-demote" }.count, 1)
    },
    test("should undo a move, a colour and a column change by sending the old value") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            await store.move(node: "c1", x: 99, y: 98)
            await store.undo()
            await store.colour(node: "c1", "red")
            await store.undo()
            await store.column("t2", "later")
            await store.undo()
        }
        let move = source.sent.filter { $0.type == "app-graph-move" }
        expectEqual(move.count, 2)
        expectEqual(move.last?.body["x"] as? Double, 10)
        expectEqual(move.last?.body["y"] as? Double, 20)
        let colour = source.sent.filter { $0.type == "app-graph-colour" }
        expectEqual(colour.last?.body["colour"] as? String, "blue")
        let column = source.sent.filter { $0.type == "app-task-column" }
        expectEqual(column.last?.body["column"] as? String, "next")
        expectEqual(column.last?.body["part"] as? String, "t2")
    },
    test("should undo removing a subtask by restoring it") {
        let source = FakeSource()
        var canUndo: (Bool, Bool) = (false, true)
        run {
            let store = await opened(source)
            let sub = store.page!.nodes.first { $0.id == "sub" }!
            await store.remove(sub)
            let before = store.canUndo
            await store.undo()
            canUndo = (before, store.canUndo)
        }
        expectEqual(source.last("app-task-delete")?["part"] as? String, "sub")
        expectEqual(source.last("app-task-restore")?["part"] as? String, "sub")
        expectEqual(canUndo.0, true)
        expectEqual(canUndo.1, false)
    },
    test("should undo removing a note by adding it again and a chat by attaching it again") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            await store.remove(store.page!.nodes.first { $0.id == "n1" }!)
            await store.undo()
            await store.remove(store.page!.nodes.first { $0.id == "c1" }!)
            await store.undo()
        }
        expectEqual(source.last("app-note-drop")?["note"] as? String, "n1")
        expectEqual(source.last("app-note-add")?["text"] as? String, "Ask Raj")
        expectEqual(source.last("app-note-add")?["parent"] as? String, "t1")
        expectEqual(source.last("app-task-unplace")?["session"] as? String, "s1")
        expectEqual(source.last("app-task-move")?["session"] as? String, "s1")
        expectEqual(source.last("app-task-move")?["part"] as? String, "t1")
    },
    test("should clamp a long note title on its card at a word and keep short notes whole") {
        let long = String(repeating: "word ", count: 40)
        let node = try JSONDecoder().decode(GraphNode.self, from: Data(#"{"id":"n","kind":"note","title":"\#(long)"}"#.utf8))
        expect(node.title.count <= GraphNode.noteTitleLimit + 1, "title was \(node.title.count) long")
        expect(node.title.hasSuffix("word…"), node.title)
        expectEqual(node.text, long)
        let short = try JSONDecoder().decode(GraphNode.self, from: Data(#"{"id":"n","kind":"note","title":"Ask Raj"}"#.utf8))
        expectEqual(short.title, "Ask Raj")
        expectEqual(short.text, nil)
        let chat = try JSONDecoder().decode(GraphNode.self, from: Data(#"{"id":"c","kind":"chat","title":"\#(long)"}"#.utf8))
        expectEqual(chat.title, long)
    },
    test("should re-add a removed note with its full text on undo") {
        let long = String(repeating: "word ", count: 40)
        let source = FakeSource()
        source.replies["app-task-page"] = pageReply.replacingOccurrences(of: "Ask Raj", with: long)
        run {
            let store = await opened(source)
            source.replies["app-task-page"] = pageReply.replacingOccurrences(of: "Ask Raj", with: long)
            await store.open("t1")
            await store.remove(store.page!.nodes.first { $0.id == "n1" }!)
            await store.undo()
        }
        expectEqual(source.last("app-note-add")?["text"] as? String, long)
    },
    test("should do nothing when there is nothing to undo") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            await store.undo()
        }
        expectEqual(source.sent.count, 0)
    },
    test("should say due today and not overdue on the deadline day") {
        let today = 20803
        let c = BoardCard(id: "a", deadline: today, state: .dated)
        expectEqual(deadlineLine(c, today: today), "Due today")
        expectEqual(deadlineTone(c, today: today), .orange)
        expectEqual(deadlineLine(c, today: today + 1), "Overdue by 1 day")
        expectEqual(deadlineTone(c, today: today + 1), .red)
    },
    test("should say how far a date is in plain words when it is near and the date when it is not") {
        let today = 20803
        func line(_ d: Int) -> String { deadlineLine(BoardCard(id: "a", deadline: d, state: .dated), today: today) }
        expectEqual(line(today - 2), "Overdue by 2 days")
        expectEqual(line(today + 1), "Due tomorrow")
        expectEqual(line(today + 3), "Due in 3 days")
        expectEqual(line(today + 6), "Due in 6 days")
        expectEqual(line(20822), "Due 4 Jan")
    },
    test("should say needs a deadline for an unset task and ongoing for an ongoing one") {
        expectEqual(deadlineLine(BoardCard(id: "a"), today: 20803), "Needs a deadline")
        expectEqual(deadlineLine(BoardCard(id: "b", ongoing: true, state: .ongoing), today: 20803), "Ongoing")
        expectEqual(deadlineTone(BoardCard(id: "b", ongoing: true, state: .ongoing), today: 20803), nil)
    },
    test("should colour only open dated tasks due within three days or overdue") {
        let today = 20803
        expectEqual(deadlineTone(BoardCard(id: "a", deadline: today + 3, state: .dated), today: today), .orange)
        expectEqual(deadlineTone(BoardCard(id: "a", deadline: today + 4, state: .dated), today: today), nil)
        expectEqual(deadlineTone(BoardCard(id: "a", deadline: today - 5, done: true, state: .dated), today: today), nil)
    },
    test("should cap the deadline picker at one year") {
        let range = deadlineChoices(today: 20803)
        expectEqual(range.min, 20803)
        expectEqual(range.max, 20803 + 366)
    },
    test("should turn a local calendar day into its day number and back in any time zone") {
        for zone in ["Asia/Kolkata", "America/Los_Angeles", "Pacific/Kiritimati"] {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: zone)!
            let lateEvening = cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 23, minute: 59))!
            expectEqual(localDay(lateEvening, calendar: cal), 20803, zone)
            expectEqual(cal.dateComponents([.year, .month, .day], from: dateOf(day: 20803, calendar: cal)),
                        DateComponents(year: 2026, month: 12, day: 16), zone)
        }
    },
    test("should allow Create only with a title and a date or Ongoing") {
        expect(!canCreate(title: "Ship it", deadline: .none))
        expect(!canCreate(title: "  ", deadline: .ongoing))
        expect(canCreate(title: "Ship it", deadline: .ongoing))
        expect(canCreate(title: "Ship it", deadline: .date(20810)))
    },
    test("should fold the columns into one list when the board is narrower than 560") {
        expect(boardFolds(width: 559))
        expect(!boardFolds(width: 560))
    },
    test("should show a dropped card in its new column at once and leave the others where they are") {
        let board = Board(columns: ["now": [BoardCard(id: "a", column: .now)], "next": [BoardCard(id: "b"), BoardCard(id: "c")]])
        let shown = columnsWith(board, moved: ["c": .now])
        expectEqual(shown[.now]?.map(\.id), ["c", "a"])
        expectEqual(shown[.next]?.map(\.id), ["b"])
        expectEqual(shown[.done]?.map(\.id), [])
        expectEqual(columnsWith(board, moved: ["a": .now])[.now]?.map(\.id), ["a"])
    },
    test("should word the header notices in plain words with the right plural") {
        expectEqual(p0Line(4), "4 tasks are P0")
        expectEqual(archiveLine(1), "Going to the archive tomorrow: 1 task")
        expectEqual(archiveLine(3), "Going to the archive tomorrow: 3 tasks")
    },
    test("should name a profile by its name when given and Other for tasks under no profile") {
        expectEqual(boardProfileName("polycurio", names: ["polycurio": "Polycurio"]), "Polycurio")
        expectEqual(boardProfileName("work", names: [:]), "work")
        expectEqual(boardProfileName("other", names: [:]), "Other")
        expectEqual(boardProfileName(nil, names: [:]), "All")
    },
    test("should send the priority picked for a new task") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            _ = await store.create(title: "New", deadline: 20810, ongoing: false, priority: 0)
            _ = await store.create(title: "Plain", deadline: nil, ongoing: true)
        }
        let made = source.sent.filter { $0.type == "app-task-create" }.map { $0.body["priority"] as? Int }
        expectEqual(made, [0, 2])
    },
    test("should list archived tasks and restore one to the board") {
        let source = FakeSource()
        source.replies["app-board-archived"] = #"{"type":"app-board-archived","cards":[\#(card("old"))]}"#
        var seen: ([String], [String]) = ([], [])
        run {
            let store = await opened(source)
            await store.loadArchived()
            seen.0 = store.archived.map(\.id)
            source.replies["app-board-archived"] = #"{"type":"app-board-archived","cards":[]}"#
            await store.restore("old")
            seen.1 = store.archived.map(\.id)
        }
        expectEqual(seen.0, ["old"])
        expectEqual(source.last("app-task-unarchive")?["part"] as? String, "old")
        expectEqual(seen.1, [])
        expect(source.types().contains("app-board"))
    },
    test("should keep every profile of the full board in the menu after one is picked") {
        let source = FakeSource()
        var out: ([String], String?) = ([], nil)
        run {
            let store = await opened(source)
            source.replies["app-board"] = boardReply(next: ["only"])
            await store.load(profile: "polycurio")
            out = (store.profiles, store.profile)
        }
        expectEqual(out.0, ["work"])
        expectEqual(out.1, "polycurio")
    },
    test("should save a changed tag and nothing when the tag is unchanged when the field loses focus") {
        expectEqual(tagToSave("  kit ", was: nil), "kit")
        expectEqual(tagToSave("kit", was: "kit"), nil)
        expectEqual(tagToSave(" ", was: nil), nil)
        expectEqual(tagToSave("", was: "kit"), "")
    },
    test("should say not saved and keep editing when a description save failed") {
        expectEqual(afterSave(error: nil), .saved)
        expectEqual(afterSave(error: "metis isn't running"), .failed)
        expectEqual(DescriptionSave.failed.line, "Not saved")
        expectEqual(DescriptionSave.saving.line, "Saving…")
        expect(doneLeavesEditing(.saved))
        expect(!doneLeavesEditing(.failed))
        expect(!doneLeavesEditing(.saving))
    },
    test("should refuse a second create when one is already being made") {
        expect(createAllowed(title: "Ship it", deadline: .ongoing, saving: false))
        expect(!createAllowed(title: "Ship it", deadline: .ongoing, saving: true))
        expect(!createAllowed(title: "Ship it", deadline: .none, saving: false))
    },
    test("should draw a card's last row only when it has a tag or blocks open work") {
        expect(!cardFootShows(BoardCard(id: "a", done: true, blocks: 2)))
        expect(cardFootShows(BoardCard(id: "a", blocks: 2)))
        expect(cardFootShows(BoardCard(id: "a", done: true, tag: "kit")))
        expect(!cardFootShows(BoardCard(id: "a")))
    },
]
