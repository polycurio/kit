import Foundation
import Combine

private struct Down: Error {}

private final class FakeSource: TasksSource, @unchecked Sendable {
    var sent: [(type: String, body: [String: Any])] = []
    var replies: [String: String] = [:]
    var down = false
    /// A reply for one request in particular (by its body), before `replies`.
    var replyFor: ((String, [String: Any]) -> String?)?
    /// How long a request takes, in nanoseconds.
    var delayFor: ((String, [String: Any]) -> UInt64)?
    private let lock = NSLock()

    func request(_ type: String, _ body: [String: Any]) async throws -> Data {
        if down { throw Down() }
        lock.withLock { sent.append((type, body)) }
        if let delay = delayFor?(type, body), delay > 0 { try await Task.sleep(nanoseconds: delay) }
        return Data((replyFor?(type, body) ?? replies[type] ?? #"{"type":"ok"}"#).utf8)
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
    test("should rename a task with its words tidied and give the old name back on undo") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            await store.rename("t1", "  Lead \n generation ")
            await store.undo()
        }
        let sent = source.sent.filter { $0.type == "app-task-fields" }.compactMap { $0.body["title"] as? String }
        expectEqual(sent, ["Lead generation", "Login"])
    },
    test("should send no rename when the name is empty or the same") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            await store.rename("t1", "  ")
            await store.rename("t1", "Login ")
        }
        expectEqual(source.types(), [])
    },
    test("should find a chat by words of its name or its task when he searches the ones to add") {
        let all = [ChatChoice(session: "a", name: "Noema design", part: nil, task: nil), ChatChoice(session: "b", name: "Form fixes", part: "t2", task: "Website")]
        expectEqual(ChatChoice.shown("web FORM", listed: all, found: []).map(\.session), ["b"])
        expectEqual(ChatChoice.shown("", listed: all, found: []).map(\.session), ["a", "b"])
        let older = [ChatChoice(session: "a", name: "Noema design", part: nil, task: nil), ChatChoice(session: "z", name: "Old one", part: nil, task: nil)]
        expectEqual(ChatChoice.shown("design", listed: all, found: older).map(\.session), ["a", "z"])
    },
    test("should find older chats with the task each is in and without the open task's own") {
        let source = FakeSource()
        source.replies["app-tasks"] = #"{"type":"app-tasks","view":{"tasks":[{"id":"t2","title":"Website"}],"unplaced":[],"links":{"old":"t2"}}}"#
        source.replies["app-search"] = #"{"type":"app-search","results":[{"sessionId":"s1","label":"Chat"},{"sessionId":"old","label":"Old form"},{"sessionId":"loose","label":"Loose"}]}"#
        var found: [ChatChoice] = []
        run {
            let store = await opened(source)
            _ = await store.chatChoices()
            found = await store.findChats("form")
        }
        expectEqual(found, [ChatChoice(session: "old", name: "Old form", part: "t2", task: "Website"), ChatChoice(session: "loose", name: "Loose", part: nil, task: nil)])
        expectEqual(source.last("app-search")?["q"] as? String, "form")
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
    test("should lay a month out in weeks from the first weekday when the month starts mid-week") {
        let dec = monthStart(20805) // 18 Dec 2026
        expectEqual(dayLabel(dec), "1 Dec")
        let weeks = monthWeeks(dec, firstWeekday: 1)
        expectEqual(weeks.count, 5)
        expectEqual(weeks[0], [nil, nil, dec, dec + 1, dec + 2, dec + 3, dec + 4]) // a Tuesday
        expectEqual(weeks[4], [dec + 26, dec + 27, dec + 28, dec + 29, dec + 30, nil, nil])
        expectEqual(monthWeeks(dec, firstWeekday: 2)[0][1], dec)
        expectEqual(dayLabel(monthStart(dec, adding: 1)), "1 Jan")
        expectEqual(monthWeeks(monthStart(dec, adding: 2), firstWeekday: 2).joined().compactMap { $0 }.count, 28) // Feb 2027
    },
    test("should put the details beside the graph in a wide window and above a graph that fills the rest in a narrow one") {
        expectEqual(taskPageShape(CGSize(width: 1568, height: 480), details: 200), .beside(details: 420))
        expectEqual(taskPageShape(CGSize(width: 900, height: 700), details: 200), .beside(details: 340))
        expectEqual(taskPageShape(CGSize(width: 899, height: 900), details: 200), .stacked(graph: 700))
        expectEqual(taskPageShape(CGSize(width: 480, height: 500), details: 300), .stacked(graph: 420))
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
    test("should fold to one list when four columns would be under 180 points") {
        expect(boardFolds(width: 623), "Noema's board area")
        expect(boardFolds(width: 420))
        expect(!boardFolds(width: 1000))
        expect(!boardFolds(width: 803), "ergon's board area at its default window")
        expect(!boardFolds(width: 788))
        expect(boardFolds(width: 787))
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
    test("should keep the undo and send it again when an undo fails because metis isn't running") {
        let long = String(repeating: "word ", count: 40)
        let source = FakeSource()
        var out: (Bool, Bool, String?, Bool, Bool) = (true, false, nil, false, true)
        run {
            let store = await opened(source)
            source.replies["app-task-page"] = pageReply.replacingOccurrences(of: "Ask Raj", with: long)
            await store.open("t1")
            await store.remove(store.page!.nodes.first { $0.id == "n1" }!)
            source.down = true
            let first = await store.undo()
            out.0 = first
            out.1 = store.canUndo
            out.2 = store.error
            source.down = false
            out.3 = await store.undo()
            out.4 = store.canUndo
        }
        expectEqual(out.0, false)
        expectEqual(out.1, true, "the undo is still there")
        expectEqual(out.2, "metis isn't running")
        expectEqual(out.3, true)
        expectEqual(out.4, false)
        expectEqual(source.last("app-note-add")?["text"] as? String, long)
    },
    test("should keep the undo when core refuses it") {
        let source = FakeSource()
        var out: (Bool, String?) = (false, nil)
        run {
            let store = await opened(source)
            await store.colour(node: "c1", "red")
            source.replies["app-graph-colour"] = #"{"type":"error","message":"That card is gone"}"#
            _ = await store.undo()
            out = (store.canUndo, store.error)
        }
        expectEqual(out.0, true)
        expectEqual(out.1, "That card is gone")
    },
    test("should say it couldn't bring it back when core answers restored false to an undo") {
        let source = FakeSource()
        source.replies["app-task-restore"] = #"{"type":"app-task-restore","restored":false}"#
        var out: (Bool, String?, Bool) = (true, nil, true)
        run {
            let store = await opened(source)
            await store.remove(store.page!.nodes.first { $0.id == "sub" }!)
            out.0 = await store.undo()
            out.1 = store.error
            out.2 = store.canUndo
        }
        expectEqual(out.0, false)
        expectEqual(out.1, "Couldn't bring it back")
        expectEqual(out.2, false, "core can't restore it, so there is nothing to try again")
    },
    test("should report a failed note add so the field can keep his text when core is down or refuses") {
        let source = FakeSource()
        var out: (Bool, Bool, Bool, Bool, String?) = (true, true, true, true, nil)
        run {
            let store = await opened(source)
            source.down = true
            out.0 = await store.addNote("Ask Raj about the copy")
            out.1 = await store.editNote(store.page!.nodes.first { $0.id == "n1" }!, "Ask Raj and Ana")
            out.2 = await store.addSubtask("Form")
            source.down = false
            source.replies["app-note-add"] = #"{"type":"error","message":"That task is gone"}"#
            out.3 = await store.addNote("Ask Raj about the copy")
            out.4 = store.error
        }
        expectEqual(out.0, false)
        expectEqual(out.1, false)
        expectEqual(out.2, false)
        expectEqual(out.3, false)
        expectEqual(out.4, "That task is gone")
    },
    test("should not show the last task's page when the next one can't be opened") {
        let source = FakeSource()
        var out: (String?, Bool, String?, String?) = ("x", false, "x", nil)
        run {
            let store = await opened(source)
            source.down = true
            await store.open("t2")
            out.0 = store.page?.task.id
            out.1 = store.offline
            source.down = false
            source.replies["app-task-page"] = #"{"type":"error","message":"That task is gone"}"#
            await store.open("t9")
            out.2 = store.page?.task.id
            out.3 = store.error
        }
        expectEqual(out.0, nil)
        expectEqual(out.1, true)
        expectEqual(out.2, nil)
        expectEqual(out.3, "That task is gone")
    },
    test("should keep the open page when reading it again fails") {
        let source = FakeSource()
        var out: String?
        run {
            let store = await opened(source)
            source.down = true
            await store.open("t1")
            out = store.page?.task.id
        }
        expectEqual(out, "t1")
    },
    test("should drop an older page reply when a newer page arrived first") {
        let source = FakeSource()
        let t2 = pageReply.replacingOccurrences(of: #""t1""#, with: #""t2""#)
        var out: String?
        run {
            let store = await opened(source)
            source.replyFor = { type, body in type == "app-task-page" && body["part"] as? String == "t2" ? t2 : nil }
            source.delayFor = { type, body in type == "app-task-page" && body["part"] as? String == "t1" ? 200_000_000 : 0 }
            async let slow: Void = store.refresh()
            try? await Task.sleep(nanoseconds: 30_000_000)
            await store.open("t2")
            await slow
            out = store.page?.task.id
        }
        expectEqual(out, "t2")
    },
    test("should make one more read, not one per call, when refreshes pile up") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            source.delayFor = { _, _ in 50_000_000 }
            async let a: Void = store.refresh()
            async let b: Void = store.refresh()
            async let c: Void = store.refresh()
            async let d: Void = store.refresh()
            _ = await (a, b, c, d)
        }
        let pages = source.types().filter { $0 == "app-task-page" }.count
        let boards = source.types().filter { $0 == "app-board" }.count
        expect((1...2).contains(pages), "page reads: \(pages)")
        expect((1...2).contains(boards), "board reads: \(boards)")
    },
    test("should read only the page after a graph edit and the board after a board edit") {
        let source = FakeSource()
        var after: [[String]] = []
        run {
            let store = await opened(source)
            await store.colour(node: "c1", "red")
            after.append(source.types()); source.sent = []
            await store.column("t2", "later")
            after.append(source.types()); source.sent = []
            await store.set("t1", ["priority": 0])
            after.append(source.types().sorted()); source.sent = []
            await store.set("t1", ["description": "New words"])
            after.append(source.types()); source.sent = []
            await store.move(node: "n1", x: 5, y: 6)
            after.append(source.types())
        }
        expectEqual(after[0], ["app-graph-colour", "app-task-page"])
        expectEqual(after[1], ["app-task-column", "app-board"])
        expectEqual(after[2], ["app-board", "app-task-fields", "app-task-page"])
        expectEqual(after[3], ["app-task-fields"])
        expectEqual(after[4], ["app-graph-move"])
    },
    test("should keep a saved description and a moved card on the page without reading it again") {
        let source = FakeSource()
        var out: (String?, GraphPoint?) = (nil, nil)
        run {
            let store = await opened(source)
            await store.set("t1", ["description": "New words"])
            await store.move(node: "n1", x: 5, y: 6)
            out = (store.page?.description, store.page?.layout["n1"])
        }
        expectEqual(out.0, "New words")
        expectEqual(out.1, GraphPoint(x: 5, y: 6))
    },
    test("should leave the cache file alone when the board is unchanged") {
        let cache = tempCache()
        defer { try? FileManager.default.removeItem(at: cache) }
        let source = FakeSource()
        var marker = ""
        run {
            let store = await opened(source, cache)
            try? Data("marker".utf8).write(to: cache)
            await store.refresh()
            marker = (try? String(contentsOf: cache, encoding: .utf8)) ?? ""
            source.replies["app-board"] = boardReply(next: ["t3"])
            await store.refresh()
        }
        expectEqual(marker, "marker")
        let written = try JSONDecoder().decode(Board.self, from: Data(contentsOf: cache))
        expectEqual(written.cards(.next).map(\.id), ["t3"])
    },
    test("should skip only the card it can't read and keep the cache when a card can't be read") {
        let cache = tempCache()
        defer { try? FileManager.default.removeItem(at: cache) }
        let source = FakeSource()
        var shown: ([String], [String], Int) = ([], [], 0)
        run {
            let store = await opened(source, cache)
            source.replies["app-board"] = #"{"type":"app-board","board":{"columns":{"now":[\#(card("t1")),{"title":"No id"}],"next":[\#(card("t3"))],"later":[],"done":[]},"p0":null,"tomorrow":[]}}"#
            await store.refresh()
            shown = (store.board?.cards(.now).map(\.id) ?? [], store.board?.cards(.next).map(\.id) ?? [], store.board?.unreadable ?? 0)
        }
        expectEqual(shown.0, ["t1"])
        expectEqual(shown.1, ["t3"])
        expectEqual(shown.2, 1)
        let cached = try JSONDecoder().decode(Board.self, from: Data(contentsOf: cache))
        expectEqual(cached.cards(.next).map(\.id), ["t2"], "the last whole board stays cached")
    },
    test("should skip only the graph card it can't read when a page has one") {
        let json = #"{"task":{"id":"t1"},"nodes":[{"id":"t1","kind":"task"},{"id":"w","kind":"whiteboard"},{"id":"n1","kind":"note","parent":"t1","title":"Ask Raj"}]}"#
        let page = try JSONDecoder().decode(TaskPage.self, from: Data(json.utf8))
        expectEqual(page.nodes.map(\.id), ["t1", "n1"])
    },
    test("should remember at most 50 edits to undo") {
        let source = FakeSource()
        var undone = 0
        run {
            let store = await opened(source)
            for i in 0..<60 { await store.move(node: "c1", x: Double(i), y: 0) }
            while store.canUndo, await store.undo() { undone += 1 }
        }
        expectEqual(undone, TasksStore.undoLimit)
    },
    test("should keep an overdue deadline in the picker's range and send nothing unless he picks another") {
        let today = 20803
        expectEqual(deadlineChoices(today: today, current: today - 3).min, today - 3)
        expectEqual(deadlineChoices(today: today, current: today + 3).min, today)
        expectEqual(deadlineChoices(today: today).max, today + 366)
        let overdue = BoardCard(id: "a", deadline: today - 3, state: .dated)
        expect(deadlineFields(.date(today - 3), was: overdue) == nil, "the same day sends nothing")
        expect(deadlineFields(.none, was: overdue) == nil)
        expectEqual(deadlineFields(.date(today), was: overdue)?["deadline"] as? Int, today)
        expectEqual(deadlineFields(.ongoing, was: overdue)?["ongoing"] as? Bool, true)
        expect(deadlineFields(.ongoing, was: BoardCard(id: "b", ongoing: true, state: .ongoing)) == nil)
    },
]

// MARK: The task graph: layout, camera and editing (Task 7)

private func treeItem(_ id: String, _ parent: String? = nil, w: CGFloat = 100, h: CGFloat = 20) -> TreeItem {
    TreeItem(id: id, parent: parent, size: CGSize(width: w, height: h))
}

private func overlaps(_ a: CGRect, _ b: CGRect) -> Bool { a.intersects(b) && !a.intersection(b).isEmpty }

/// A task card and a chat card as ergon's map sized them, for the tests moved from it.
private func taskItem(_ id: String, _ parent: String? = nil) -> TreeItem { treeItem(id, parent, w: 264, h: 50) }
private func chatItem(_ id: String, _ parent: String?) -> TreeItem { treeItem(id, parent, w: 244, h: 44) }

/// 2000 nodes shaped like a busy map: 40 tasks with subtasks, chats under each and a few notes, one long chain.
private func bigTree() -> [TreeItem] {
    var items: [TreeItem] = []
    for t in 0..<40 {
        items.append(treeItem("t\(t)", nil, w: 180, h: 44))
        for s in 0..<4 { items.append(treeItem("t\(t)-\(s)", "t\(t)", w: 160, h: 44)) }
    }
    var n = 0
    while items.count < 1900 {
        let task = "t\(n % 40)-\(n % 4)"
        items.append(treeItem("c\(n)", task, w: 150, h: CGFloat(30 + n % 3 * 10)))
        if n % 5 == 0 { items.append(treeItem("n\(n)", "c\(n)", w: 120, h: 28)) }
        n += 1
    }
    var up = "t0"
    while items.count < 2000 { let id = "d\(items.count)"; items.append(treeItem(id, up)); up = id }
    return items
}

/// A task's graph: the task, a subtask with a chat, two chats and notes on the task and on a chat.
private let graphNodes: [GraphNode] = [
    GraphNode(id: "t1", kind: .task, title: "Login"),
    GraphNode(id: "sub", kind: .task, parent: "t1", title: "Form"),
    GraphNode(id: "s1", kind: .chat, parent: "t1", title: "Chat one", session: "s1"),
    GraphNode(id: "s2", kind: .chat, parent: "sub", title: "Chat two", session: "s2"),
    GraphNode(id: "subsub", kind: .task, parent: "sub", title: "Field"),
    GraphNode(id: "n1", kind: .note, parent: "t1", title: "Ask Raj"),
    GraphNode(id: "n2", kind: .note, parent: "s1", title: "Keep it light"),
]

/// 300 cards: the task, 20 subtasks, 200 chats spread over them and 79 notes.
private func graphOf300() -> [GraphNode] {
    var nodes = [GraphNode(id: "t", kind: .task, title: "Root")]
    for s in 0..<20 { nodes.append(GraphNode(id: "sub\(s)", kind: .task, parent: "t", title: "Subtask \(s)")) }
    for c in 0..<200 { nodes.append(GraphNode(id: "c\(c)", kind: .chat, parent: c % 3 == 0 ? "t" : "sub\(c % 20)", title: "Chat \(c)", last: "Did a thing", session: "c\(c)")) }
    for n in 0..<79 { nodes.append(GraphNode(id: "n\(n)", kind: .note, parent: "c\(n)", title: "Note \(n)")) }
    return nodes
}

private let tasksViewReply = #"""
{"type":"app-tasks","view":{"tasks":[{"id":"t1","title":"Login"},{"id":"t9","title":"Billing"}],
"unplaced":[{"sessionId":"u1","name":"Loose chat","cwd":"/x","profile":"work","since":5}],
"links":{"s1":"t1","s9":"t9"},"setup":false}}
"""#

private let todayReply = #"""
{"type":"app-today","today":{"agent":"up","needsYou":[],"chats":[
{"sessionId":"s1","name":"Chat","place":"kit","status":"idle","since":1},
{"sessionId":"u1","name":"loose-1","place":"kit","status":"idle","since":5},
{"sessionId":"s9","name":"Invoice totals","place":"billing","status":"working","since":3}]}}
"""#

let graphTests: [TestCase] = [
    // moved from ergon's map (TaskMapTests): what is drawn near the view, and the camera
    test("should draw only the cards and edges near the view when the map is big") {
        let laid = MapLaidOut(cards: [taskItem("T")] + (0..<300).map { chatItem("c\($0)", "T") })
        let near = laid.visible(in: CGRect(x: 0, y: 0, width: 800, height: 600))
        expect(near.cards.count < 40, "only the cards near the top: \(near.cards.count)")
        expect(near.cards.contains { $0.id == "c0" }, "the first chat is near")
        expectEqual(near.edges.count, near.cards.count - (near.cards.contains { $0.id == "T" } ? 1 : 0))
        let tFrame = laid.frames["T"]!
        let far = laid.visible(in: CGRect(x: 0, y: tFrame.minY - 20, width: 400, height: 80))
        expect(far.cards.contains { $0.id == "T" }, "the task itself")
        expect(far.edges.count > 1, "edges from the task to chats out of view still show: \(far.edges.count)")
    },
    test("should run each edge from the parent's right edge to the child's left edge") {
        let laid = MapLaidOut(cards: [taskItem("P-1"), taskItem("P-2", "P-1"), chatItem("s1", "P-2")])
        let e = laid.visible(in: laid.bounds).edges.first { $0.id == "s1" }!
        let p = laid.frames["P-2"]!, c = laid.frames["s1"]!
        expectEqual(e.from, CGPoint(x: p.maxX, y: p.midY))
        expectEqual(e.to, CGPoint(x: c.minX, y: c.midY))
    },
    test("should keep the drawn area while the view pans a little") {
        let a = mapCull(scale: 1, offset: CGSize(width: -10, height: -10), view: CGSize(width: 800, height: 600))
        let b = mapCull(scale: 1, offset: CGSize(width: -30, height: -25), view: CGSize(width: 800, height: 600))
        expectEqual(a, b)
        expect(a.contains(CGRect(x: 30, y: 25, width: 800, height: 600)), "covers the view")
    },
    test("should keep the point under the pointer still when zooming") {
        let p = CGPoint(x: 300, y: 200)
        let z = mapZoomed(scale: 1, offset: CGSize(width: 40, height: 10), by: 1.5, at: p)
        expectEqual(z.scale, 1.5)
        let before = CGPoint(x: (p.x - 40) / 1, y: (p.y - 10) / 1)
        expectEqual(CGPoint(x: before.x * z.scale + z.offset.width, y: before.y * z.scale + z.offset.height), p)
        expectEqual(mapZoomed(scale: 2.4, offset: .zero, by: 2, at: p).scale, 2.5)
        expectEqual(mapZoomed(scale: 0.3, offset: .zero, by: 0.5, at: p).scale, 0.25)
    },
    test("should fit a small subtree whole and not blow it up when zoomed into") {
        let view = CGSize(width: 800, height: 600)
        let small = mapFit(CGRect(x: 100, y: 100, width: 200, height: 40), in: view)
        expectEqual(small.scale, 1.2)
        expectEqual(small.offset.width + 200 * 1.2, 400)
        let mid = mapFit(CGRect(x: 0, y: 0, width: 1000, height: 300), in: view)
        expectEqual(mid.scale, focusTransform(on: CGRect(x: 0, y: 0, width: 1000, height: 300), in: view).scale)
    },
    test("should start a tall map at its top when it does not fit") {
        let view = CGSize(width: 800, height: 600)
        let tall = mapFit(CGRect(x: 0, y: 0, width: 600, height: 9000), in: view)
        expectEqual(tall.scale, 0.7)
        expectEqual(tall.offset.height, 40)
    },
    test("should keep the drawn area while the view pans inside it when the camera moves") {
        let view = CGSize(width: 900, height: 640)
        let drawn = mapRecull(.null, scale: 1, offset: .zero, view: view)
        expect(drawn.contains(CGRect(origin: .zero, size: view)), "covers the view")
        var offset = CGSize.zero
        for _ in 0..<5 {
            offset.width -= 40
            offset.height -= 30
            expectEqual(mapRecull(drawn, scale: 1, offset: offset, view: view), drawn)
        }
    },
    test("should keep the drawn area for several pinch steps when zooming out") {
        let view = CGSize(width: 900, height: 640), p = CGPoint(x: 450, y: 320)
        var cam = (scale: CGFloat(1), offset: CGSize.zero)
        var drawn = mapRecull(.null, scale: cam.scale, offset: cam.offset, view: view)
        var rebuilds = 0
        for _ in 0..<20 {
            cam = mapZoomed(scale: cam.scale, offset: cam.offset, by: 1 / 1.05, at: p)
            let next = mapRecull(drawn, scale: cam.scale, offset: cam.offset, view: view)
            if next != drawn { rebuilds += 1; drawn = next }
            let seen = CGRect(x: -cam.offset.width / cam.scale, y: -cam.offset.height / cam.scale, width: view.width / cam.scale, height: view.height / cam.scale)
            expect(drawn.contains(seen), "covers the view at \(cam.scale)")
        }
        expect(rebuilds <= 4, "rebuilt \(rebuilds) times in 20 steps")
    },
    test("should draw a new area when the view is about to leave the drawn one") {
        let view = CGSize(width: 900, height: 640)
        let drawn = mapRecull(.null, scale: 1, offset: .zero, view: view)
        let far = mapRecull(drawn, scale: 1, offset: CGSize(width: -3000, height: 0), view: view)
        expect(far != drawn, "moved on")
        expect(far.contains(CGRect(x: 3000, y: 0, width: 900, height: 640)), "covers the new view")
    },
    test("should draw a smaller area when zoomed far in so it does not draw the whole map") {
        let view = CGSize(width: 900, height: 640)
        let wide = mapRecull(.null, scale: 0.25, offset: .zero, view: view)
        let close = mapRecull(wide, scale: 2, offset: .zero, view: view)
        expect(close.width < wide.width / 2, "shrank from \(wide.width) to \(close.width)")
    },
    test("should leave the camera alone when the map changes and the fit is the same") {
        expect(mapSameCamera((1, CGSize(width: 10, height: 20)), (1.0001, CGSize(width: 10.2, height: 19.9))), "same")
        expect(!mapSameCamera((1, .zero), (1.1, .zero)), "zoom differs")
        expect(!mapSameCamera((1, .zero), (1, CGSize(width: 4, height: 0))), "offset differs")
    },
    test("should show the whole of a wide subtree when it fits at half size") {
        let view = CGSize(width: 800, height: 600)
        let rect = CGRect(x: 0, y: 0, width: 1250, height: 300)
        let fit = mapFit(rect, in: view)
        expect(fit.scale < 0.7 && fit.scale >= 0.5, "scale \(fit.scale)")
        expect(fit.offset.width + rect.minX * fit.scale >= 0, "left edge in view")
        expect(fit.offset.width + rect.maxX * fit.scale <= view.width, "right edge in view")
    },
    test("should put every card in one tile and show only the tiles near the view when the map is big") {
        let items = (0..<40).flatMap { t in [taskItem("T\(t)")] + (0..<3).map { c in chatItem("T\(t)c\(c)", "T\(t)") } }
        let laid = MapLaidOut(cards: items)
        let all = laid.tiles.flatMap { $0.cards.map(\.id) }
        expectEqual(all.count, laid.cards.count)
        expectEqual(Set(all).count, laid.cards.count)
        expectEqual(laid.tiles.flatMap { $0.edges.map(\.id) }.count, laid.cards.filter { $0.parent != nil }.count)
        let view = CGRect(x: 0, y: 0, width: 900, height: 600)
        let shown = laid.tiles(in: view)
        expect(shown.count < laid.tiles.count, "left some out")
        let ids = Set(shown.flatMap { $0.cards.map(\.id) })
        for c in laid.visible(in: view).cards { expect(ids.contains(c.id), "\(c.id) shown") }
        for e in laid.visible(in: view).edges { expect(shown.contains { $0.edges.contains(e) }, "edge to \(e.id) shown") }
    },

    // moved from ergon's tidy tree (TaskTreeTests): layout and focus
    test("should place a parent centred on its children when laid out") {
        let f = layoutTree([treeItem("p", h: 20), treeItem("a", "p", h: 30), treeItem("b", "p", h: 30), treeItem("c", "p", h: 30)])
        let kids = f["a"]!.union(f["b"]!).union(f["c"]!)
        expectEqual(f["p"]!.midY, kids.midY)
        expectEqual(f["a"]!.minX, f["p"]!.maxX + 48)
        expectEqual([f["a"]!.minY, f["b"]!.minY, f["c"]!.minY], [0, 42, 84])
    },
    test("should never overlap siblings when their subtrees differ in height") {
        let items = [treeItem("r"), treeItem("a", "r"), treeItem("a1", "a", h: 60), treeItem("a2", "a", h: 60), treeItem("a3", "a", h: 60),
                     treeItem("b", "r", h: 90), treeItem("c", "r"), treeItem("c1", "c"), treeItem("c11", "c1", h: 200), treeItem("d", "r")]
        let f = layoutTree(items)
        expectEqual(f.count, items.count)
        let rects = items.map { f[$0.id]! }
        for i in rects.indices { for j in rects.indices where i < j { expect(!overlaps(rects[i], rects[j]), "\(items[i].id) and \(items[j].id)") } }
        for (a, b) in [("a", "b"), ("b", "c"), ("c", "d")] { expect(f[b]!.minY >= f[a]!.maxY + 12, "\(b) below \(a)") }
        expect(subtreeBounds("c", frames: f, items: items).minY >= subtreeBounds("a", frames: f, items: items).maxY + 12, "c's subtree below a's")
    },
    test("should keep a parent taller than its children from overlapping the sibling above when laid out") {
        let f = layoutTree([treeItem("r"), treeItem("a", "r"), treeItem("b", "r", h: 200), treeItem("b1", "b"), treeItem("c", "r")])
        expect(f["b"]!.minY >= f["a"]!.maxY + 12, "b below a")
        expectEqual(f["b1"]!.midY, f["b"]!.midY)
        expect(f["c"]!.minY >= f["b"]!.maxY + 12, "c below b")
    },
    test("should give every node of a depth the same x when laid out") {
        let f = layoutTree([treeItem("r", w: 200), treeItem("a", "r", w: 50), treeItem("a1", "a"), treeItem("b", "r", w: 120), treeItem("q", w: 80), treeItem("q1", "q")])
        expectEqual(f["r"]!.minX, 0)
        expectEqual(f["q"]!.minX, 0)
        expectEqual(f["a"]!.minX, f["b"]!.minX)
        expectEqual(f["a"]!.minX, 248)
        expectEqual(f["q1"]!.minX, f["a"]!.minX)
        expectEqual(f["a1"]!.minX, 248 + 120 + 48)
    },
    test("should stack roots in input order with three gaps between them when laid out") {
        let f = layoutTree([treeItem("b"), treeItem("b1", "b"), treeItem("b2", "b"), treeItem("a")])
        expectEqual(f["b"]!.minY, 16)
        expectEqual(f["a"]!.minY, subtreeBounds("b", frames: f, items: [treeItem("b"), treeItem("b1", "b"), treeItem("b2", "b")]).maxY + 36)
    },
    test("should lay out a node whose parent is missing or in a cycle as a root") {
        let f = layoutTree([treeItem("a", "b"), treeItem("b", "a"), treeItem("o", "gone")])
        expectEqual(f.count, 3)
        expectEqual(f["a"]!.minX, 0)
        expectEqual(f["o"]!.minX, 0)
        expect(f["b"]!.minX > 0, "b sits under a")
        expect(f["a"]!.minY >= f["o"]!.maxY + 36, "the cycle comes after the real roots")
    },
    test("should give nothing when there is nothing to lay out") {
        expectEqual(layoutTree([]), [:])
    },
    test("should lay out 2000 nodes in under 16 ms") {
        let items = bigTree()
        expectEqual(items.count, 2000)
        _ = layoutTree(items)
        var times: [Double] = []
        var f: [String: CGRect] = [:]
        for _ in 0..<5 {
            let start = DispatchTime.now().uptimeNanoseconds
            f = layoutTree(items)
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        let median = times.sorted()[2]
        print("       layout of 2000 nodes: median \(String(format: "%.2f", median)) ms")
        expectEqual(f.count, 2000)
        expect(median < 16, "took \(median) ms")
    },
    test("should fit a subtree inside the view with a margin when focusing") {
        let rect = CGRect(x: 300, y: 500, width: 400, height: 200)
        let view = CGSize(width: 1000, height: 800)
        let (scale, offset) = focusTransform(on: rect, in: view)
        expectEqual(scale, 2.3)
        let shown = CGRect(x: rect.minX * scale + offset.width, y: rect.minY * scale + offset.height, width: rect.width * scale, height: rect.height * scale)
        expect(abs(shown.minX - 40) < 0.001 && abs(shown.maxX - 960) < 0.001, "fills the width less the margins: \(shown)")
        expect(abs(shown.midY - 400) < 0.001, "centred down: \(shown)")
        expect(shown.minY >= 40 && shown.maxY <= 760, "inside the margins: \(shown)")
    },
    test("should clamp the focus scale between a quarter and two and a half") {
        let view = CGSize(width: 800, height: 600)
        expectEqual(focusTransform(on: CGRect(x: 0, y: 0, width: 20, height: 10), in: view).scale, 2.5)
        expectEqual(focusTransform(on: CGRect(x: 0, y: 0, width: 40_000, height: 900), in: view).scale, 0.25)
        let small = focusTransform(on: CGRect(x: 10, y: 10, width: 20, height: 10), in: view)
        expectEqual(small.offset, CGSize(width: 400 - 20 * 2.5, height: 300 - 15 * 2.5))
    },
    test("should leave the view as it is when focusing on nothing") {
        let t = focusTransform(on: .null, in: CGSize(width: 800, height: 600))
        expectEqual(t.scale, 1)
        expectEqual(t.offset, .zero)
    },
    test("should bound a node and everything under it when its subtree is asked for") {
        let items = [treeItem("r"), treeItem("a", "r"), treeItem("a1", "a", w: 300), treeItem("b", "r", h: 50)]
        let f = layoutTree(items)
        expectEqual(subtreeBounds("a", frames: f, items: items), f["a"]!.union(f["a1"]!))
        expectEqual(subtreeBounds("b", frames: f, items: items), f["b"]!)
        expectEqual(subtreeBounds("r", frames: f, items: items), f.values.reduce(CGRect.null) { $0.union($1) })
        expect(subtreeBounds("gone", frames: f, items: items).isNull, "nothing for an id not laid out")
    },

    // the task graph
    test("should keep a dragged card where it was put and lay out the rest as a tree") {
        let tree = graphLayout(graphNodes, root: "t1", saved: [:])
        let laid = graphLayout(graphNodes, root: "t1", saved: ["s1": CGPoint(x: 900, y: -40)])
        expectEqual(laid.frames["s1"]?.origin, CGPoint(x: 900, y: -40))
        expectEqual(laid.frames["s1"]?.size, tree.frames["s1"]?.size)
        for n in graphNodes where n.id != "s1" { expectEqual(laid.frames[n.id], tree.frames[n.id], n.id) }
        expectEqual(tree.frames["t1"]?.minX, 0)
        expect(tree.frames["sub"]!.minX > tree.frames["t1"]!.maxX, "the subtask sits right of its task")
        expect(laid.bounds.contains(laid.frames["s1"]!), "the bounds take in the dragged card")
        let e = laid.visible(in: laid.bounds).edges.first { $0.id == "s1" }!
        expectEqual(e.to, CGPoint(x: 900, y: laid.frames["s1"]!.midY))
    },
    test("should move the cards below down when a card's list is open") {
        let shut = graphLayout(graphNodes, root: "t1", saved: [:])
        let open = graphLayout(graphNodes, root: "t1", saved: [:], room: ["s1": 120])
        let card = open.frames["s1"]!, room = open.rooms["s1"]!
        expectEqual(card.size, shut.frames["s1"]?.size, "the card itself keeps its size")
        expectEqual(room, CGRect(x: card.minX, y: card.maxY, width: card.width, height: 120))
        for (id, f) in open.frames where id != "s1" { expect(!f.intersects(room), "\(id) is clear of the open list") }
        expect(open.frames["n1"]!.minY >= shut.frames["n1"]!.minY + 100, "the card below moved down")
        expectEqual(open.frames["sub"]?.minY, shut.frames["sub"]?.minY, "the card above stayed")
        expect(open.bounds.contains(room), "the bounds take in the open list")
        expect(shut.rooms.isEmpty, "no list open, no room")
    },
    test("should pan on scroll only when the graph fills its own pane and leave scroll to the page it sits in") {
        let seen = CGRect(x: 0, y: 0, width: 400, height: 300)
        let p = CGPoint(x: 100, y: 100)
        expectEqual(graphScroll(at: p, visible: seen, embedded: false, magnify: false, command: false), .pan)
        expectEqual(graphScroll(at: p, visible: seen, embedded: true, magnify: false, command: false), .pass)
        expectEqual(graphScroll(at: p, visible: seen, embedded: true, magnify: false, command: true), .zoom)
        expectEqual(graphScroll(at: p, visible: seen, embedded: true, magnify: true, command: false), .zoom)
        expectEqual(graphScroll(at: p, visible: seen, embedded: false, magnify: false, command: true), .zoom)
    },
    test("should leave a scroll over the part of the graph scrolled out of sight to whatever is there") {
        let seen = CGRect(x: 0, y: 200, width: 400, height: 300)
        for embedded in [true, false] {
            expectEqual(graphScroll(at: CGPoint(x: 100, y: 50), visible: seen, embedded: embedded, magnify: true, command: false), .pass)
            expectEqual(graphScroll(at: CGPoint(x: 100, y: 50), visible: seen, embedded: embedded, magnify: false, command: false), .pass)
        }
    },
    test("should keep the undo toast clear of the zoom controls when the graph is narrow") {
        for width: CGFloat in [320, 440, 600, 1200] {
            let toast = graphToastWidth(width)
            expect(toast > 0 && 14 + toast + 14 <= width - graphControlsWidth - 12, "toast fits beside the controls at \(width)")
        }
        expect(graphToastWidth(1200) <= 360, "a long line is cut short on a wide graph too")
    },
    test("should hang a card whose parent is not on the graph under the task when laid out") {
        let nodes = graphNodes + [GraphNode(id: "lost", kind: .note, parent: "gone", title: "Old note")]
        let laid = graphLayout(nodes, root: "t1", saved: [:])
        expectEqual(laid.cards.first { $0.id == "lost" }?.parent, "t1")
        expectEqual(laid.cards.first?.id, "t1")
    },
    test("should give every card of a kind one size so the layout never measures text") {
        let long = GraphNode(id: "a", kind: .chat, title: String(repeating: "long ", count: 40), last: String(repeating: "said ", count: 90))
        expectEqual(graphCardSize(long), graphCardSize(GraphNode(id: "b", kind: .chat)))
        expect(graphCardSize(GraphNode(id: "n", kind: .note)).height < graphCardSize(long).height, "notes are shorter than chats")
    },
    test("should find the task card under a drop point when re-attaching a chat") {
        let laid = graphLayout(graphNodes, root: "t1", saved: [:])
        let sub = laid.frames["sub"]!, root = laid.frames["t1"]!, s2 = laid.frames["s2"]!
        expectEqual(graphDropTarget(laid, nodes: graphNodes, dragging: "s1", at: CGPoint(x: sub.midX, y: sub.midY)), "sub")
        expectEqual(graphDropTarget(laid, nodes: graphNodes, dragging: "s1", at: CGPoint(x: root.midX, y: root.midY)), nil)
        expectEqual(graphDropTarget(laid, nodes: graphNodes, dragging: "s2", at: CGPoint(x: root.midX, y: root.midY)), "t1")
        expectEqual(graphDropTarget(laid, nodes: graphNodes, dragging: "s1", at: CGPoint(x: s2.midX, y: s2.midY)), nil)
        expectEqual(graphDropTarget(laid, nodes: graphNodes, dragging: "s1", at: CGPoint(x: -500, y: -500)), nil)
    },
    test("should never drop a task on itself or inside its own subtask and never re-attach a note or the task itself") {
        let laid = graphLayout(graphNodes, root: "t1", saved: [:])
        func centre(_ id: String) -> CGPoint { CGPoint(x: laid.frames[id]!.midX, y: laid.frames[id]!.midY) }
        expectEqual(graphDropTarget(laid, nodes: graphNodes, dragging: "sub", at: centre("subsub")), nil)
        expectEqual(graphDropTarget(laid, nodes: graphNodes, dragging: "sub", at: centre("sub")), nil)
        expectEqual(graphDropTarget(laid, nodes: graphNodes, dragging: "subsub", at: centre("t1")), "t1")
        expectEqual(graphDropTarget(laid, nodes: graphNodes, dragging: "n1", at: centre("sub")), nil)
        expectEqual(graphDropTarget(laid, nodes: graphNodes, dragging: "t1", at: centre("sub")), nil)
    },
    test("should move a card let go on empty space and re-attach or re-parent one let go on a task") {
        let at = CGPoint(x: 40, y: 50)
        let chat = graphNodes.first { $0.id == "s1" }!, sub = graphNodes.first { $0.id == "subsub" }!, note = graphNodes.first { $0.id == "n1" }!
        expectEqual(graphDrop(chat, onto: nil, at: at), .move(at))
        expectEqual(graphDrop(chat, onto: "sub", at: at), .reattach(session: "s1", task: "sub"))
        expectEqual(graphDrop(sub, onto: "t1", at: at), .reparent(part: "subsub", task: "t1"))
        expectEqual(graphDrop(note, onto: "sub", at: at), .move(at))
    },
    test("should send one move with where the card was when a card is dragged") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            await store.move(node: "n1", x: 300, y: 40, was: GraphPoint(x: 12, y: 34))
            await store.undo()
        }
        let moves = source.sent.filter { $0.type == "app-graph-move" }
        expectEqual(moves.count, 2)
        expectEqual(moves.first?.body["node"] as? String, "n1")
        expectEqual(moves.first?.body["x"] as? Double, 300)
        expectEqual(moves.last?.body["x"] as? Double, 12)
        expectEqual(moves.last?.body["y"] as? Double, 34)
        expect(moves.allSatisfy { $0.body["id"] == nil }, "no id key")
    },
    test("should undo an added note and an added subtask by removing what was made") {
        let source = FakeSource()
        source.replies["app-note-add"] = #"{"type":"app-note","id":"n7"}"#
        source.replies["app-task-create"] = #"{"type":"app-task-row","row":{"id":"t7","title":"Form"}}"#
        var undoable = (false, false)
        run {
            let store = await opened(source)
            await store.addNote("Check the copy")
            undoable.0 = store.canUndo
            await store.undo()
            await store.addSubtask("Form")
            undoable.1 = store.canUndo
            await store.undo()
        }
        expectEqual(undoable.0, true)
        expectEqual(undoable.1, true)
        expectEqual(source.last("app-note-drop")?["note"] as? String, "n7")
        expectEqual(source.last("app-task-delete")?["part"] as? String, "t7")
    },
    test("should add a note under the card it was asked on") {
        let source = FakeSource()
        source.replies["app-note-add"] = #"{"type":"app-note","id":"n8"}"#
        run {
            let store = await opened(source)
            await store.addNote("On the chat", on: store.page!.nodes.first { $0.id == "c1" })
            await store.addNote("On the subtask", on: store.page!.nodes.first { $0.id == "sub" })
        }
        let adds = source.sent.filter { $0.type == "app-note-add" }
        expectEqual(adds.first?.body["session"] as? String, "s1")
        expectEqual(adds.first?.body["parent"] as? String, nil)
        expectEqual(adds.last?.body["parent"] as? String, "sub")
    },
    test("should edit a note and undo it back to its old text") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            await store.editNote(store.page!.nodes.first { $0.id == "n1" }!, "Ask Raj and Ana")
            await store.undo()
        }
        let edits = source.sent.filter { $0.type == "app-note-edit" }
        expectEqual(edits.count, 2)
        expectEqual(edits.first?.body["note"] as? String, "n1")
        expectEqual(edits.first?.body["text"] as? String, "Ask Raj and Ana")
        expectEqual(edits.last?.body["text"] as? String, "Ask Raj")
    },
    test("should list loose chats and other tasks' chats but not this task's when adding a chat") {
        let source = FakeSource()
        var choices: [ChatChoice]?
        run {
            let store = await opened(source)
            source.replies["app-tasks"] = tasksViewReply
            source.replies["app-today"] = todayReply
            choices = await store.chatChoices()
        }
        expectEqual(choices, [ChatChoice(session: "u1", name: "Loose chat", part: nil, task: nil),
                              ChatChoice(session: "s9", name: "Invoice totals", part: "t9", task: "Billing")])
    },
    test("should still list loose chats when the names of other tasks' chats can't be read") {
        let source = FakeSource()
        var choices: [ChatChoice]?
        run {
            let store = await opened(source)
            source.replies["app-tasks"] = tasksViewReply
            source.replies["app-today"] = #"{"type":"error","message":"Today is not available"}"#
            choices = await store.chatChoices()
        }
        expectEqual(choices?.map(\.session), ["u1"])
    },
    test("should give no choices and say metis isn't running when core can't be reached for the chats") {
        let source = FakeSource()
        var choices: [ChatChoice]? = []
        var error: String?, offline: String?
        run {
            let store = await opened(source)
            source.down = true
            choices = await store.chatChoices()
            error = store.error
            offline = TasksStore.offlineLine
        }
        expect(choices == nil, "no list, so the picker never says every chat is already placed")
        expectEqual(error, offline)
    },
    test("should add a chat to the task and undo it back where it was") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            await store.addChat(ChatChoice(session: "s9", name: "Invoice totals", part: "t9", task: "Billing"))
            await store.undo()
            await store.addChat(ChatChoice(session: "u1", name: "Loose chat", part: nil, task: nil))
            await store.undo()
        }
        let moves = source.sent.filter { $0.type == "app-task-move" }
        expectEqual(moves.map { $0.body["session"] as? String }, ["s9", "s9", "u1"])
        expectEqual(moves.map { $0.body["part"] as? String }, ["t1", "t9", "t1"])
        expectEqual(source.last("app-task-unplace")?["session"] as? String, "u1")
    },
    test("should take a chat out of the task into none, however it got there, when it is removed or its adding undone") {
        let source = FakeSource()
        run {
            let store = await opened(source)
            await store.remove(store.page!.nodes.first { $0.id == "c1" }!)
            await store.addChat(ChatChoice(session: "u1", name: "Loose chat", part: nil, task: nil))
            await store.undo()
        }
        let sent = source.sent.filter { $0.type == "app-task-unplace" }
        expectEqual(sent.map { $0.body["session"] as? String }, ["s1", "u1"])
        expectEqual(sent.map { $0.body["none"] as? Bool }, [true, true])
    },
    test("should name each card's remove by what it does and offer none on the task itself") {
        expectEqual(graphRemoveTitle(GraphNode(id: "c", kind: .chat, parent: "t")), "Remove from this task")
        expectEqual(graphRemoveTitle(GraphNode(id: "n", kind: .note, parent: "t")), "Delete note")
        expectEqual(graphRemoveTitle(GraphNode(id: "s", kind: .task, parent: "t")), "Delete subtask")
        expectEqual(graphRemoveTitle(GraphNode(id: "t", kind: .task)), nil)
        expectEqual(graphColourNames, taskColourNames)
        expectEqual(graphColourNames.count, 9)
    },
    test("should open a chat card's chat on a double-click when the app can open chats") {
        expectEqual(graphDoubleClick(GraphNode(id: "c", kind: .chat, parent: "t"), canOpen: true), .open)
        expectEqual(graphDoubleClick(GraphNode(id: "n", kind: .note, parent: "t"), canOpen: true), .editNote)
        expectEqual(graphDoubleClick(GraphNode(id: "s", kind: .task, parent: "t"), canOpen: true), .nothing)
    },
    test("should leave a chat card still on a double-click when the app cannot open chats") {
        expectEqual(graphDoubleClick(GraphNode(id: "c", kind: .chat, parent: "t"), canOpen: false), .nothing)
        expectEqual(graphDoubleClick(GraphNode(id: "n", kind: .note, parent: "t"), canOpen: false), .editNote)
    },
    test("should step the camera over 300 cards in under one frame") {
        let nodes = graphOf300()
        expectEqual(nodes.count, 300)
        var start = DispatchTime.now().uptimeNanoseconds
        let laid = graphLayout(nodes, root: "t", saved: ["c5": CGPoint(x: 2000, y: 40)])
        let layoutMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        let view = CGSize(width: 1000, height: 640)
        var cam = mapFit(laid.bounds, in: view)
        var drawn = mapRecull(.null, scale: cam.scale, offset: cam.offset, view: view)
        var times: [Double] = [], shown: [Int] = []
        for i in 0..<600 {
            start = DispatchTime.now().uptimeNanoseconds
            if i % 2 == 0 {
                cam.offset.width += i % 40 < 20 ? -6 : 6
                cam.offset.height -= 12
            } else {
                cam = mapZoomed(scale: cam.scale, offset: cam.offset, by: i % 4 == 1 ? 1.03 : 1 / 1.03, at: CGPoint(x: 500, y: 320))
            }
            let next = mapRecull(drawn, scale: cam.scale, offset: cam.offset, view: view)
            if next != drawn {
                drawn = next
                shown.append(laid.tiles(in: drawn).reduce(0) { $0 + $1.cards.count })
            }
            let pointer = CGPoint(x: (500 - cam.offset.width) / cam.scale, y: (320 - cam.offset.height) / cam.scale)
            _ = graphDropTarget(laid, nodes: nodes, dragging: "c7", at: pointer)
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        let sorted = times.sorted(), p99 = sorted[sorted.count * 99 / 100]
        let mean = times.reduce(0, +) / Double(times.count), drawnMean = shown.isEmpty ? 0 : shown.reduce(0, +) / shown.count
        print("       300 cards: layout \(String(format: "%.2f", layoutMs)) ms; a pan/zoom/drag step mean \(String(format: "%.3f", mean)) ms, p99 \(String(format: "%.3f", p99)) ms, worst \(String(format: "%.3f", sorted.last!)) ms; \(shown.count) redraws of about \(drawnMean) cards")
        expect(layoutMs < 16, "layout took \(layoutMs) ms")
        expect(p99 < 16, "a step took \(p99) ms")
        expect(drawnMean > 0 && drawnMean < nodes.count, "draws only the cards near the view: \(drawnMean)")
    },
]
