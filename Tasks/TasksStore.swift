import Foundation

/// How an app reaches metis core's task board: one request, one reply (`{"type": …}` JSON). Ergon's socket and Noema's
/// `/rpc` each implement it. A body never carries an `id` key: the socket sets that to the request's own id.
public protocol TasksSource {
    func request(_ type: String, _ body: [String: Any]) async throws -> Data
}

/// The task board and the open task page, for any app. Shows the cached board first, keeps it when metis isn't running,
/// and remembers the inverse of each edit so `undo()` can send it.
@MainActor
public final class TasksStore: ObservableObject {
    public static let offlineLine = "metis isn't running"

    @Published public private(set) var board: Board?
    @Published public private(set) var page: TaskPage?
    @Published public private(set) var offline = false
    @Published public private(set) var error: String?
    @Published public private(set) var canUndo = false
    /// Archived top-level tasks, latest first, after `loadArchived()`.
    @Published public private(set) var archived: [BoardCard] = []
    /// The profile the board shows; nil for every profile.
    @Published public private(set) var profile: String?
    /// Every profile with a task, as the last full board (every profile) listed them, for the profile menu.
    @Published public private(set) var profiles: [String] = []

    /// Today as a local calendar day, the unit deadlines are kept in.
    public var today: Int { localDay(Date()) }

    /// The line when core says it can't put back what Undo asked for.
    public static let undoFailedLine = "Couldn't bring it back"
    /// The most edits Undo remembers.
    nonisolated static let undoLimit = 50

    /// What an edit changed, so only that is read again: the open page, or the board (and the page when it shows the
    /// task the edit was on).
    private enum Touches: Equatable { case nothing, page, board(String?) }

    private struct Inverse {
        let type: String
        let body: [String: Any]
        var touches: Touches = .page
        var serial = 0
    }

    private let source: TasksSource
    private let cache: URL
    private var inverses: [Inverse] = []
    private var serial = 0
    private var undoing = false
    /// Which task each chat is in and the tasks' titles, as the last list of chats to add read them.
    private var placing: (links: [String: String], titles: [String: String]) = ([:], [:])
    private let boardRefresh = Coalesced()
    private let pageRefresh = Coalesced()
    /// Counts page requests; a reply from an older one than the latest is dropped.
    private var pageGeneration = 0

    public init(source: TasksSource, cache: URL) {
        self.source = source
        self.cache = cache
    }

    public func load(profile: String?) async {
        self.profile = profile
        if board == nil, let data = try? Data(contentsOf: cache), let cached = try? JSONDecoder().decode(Board.self, from: data) {
            board = cached
        }
        await boardRefresh.run { [weak self] in await self?.refreshBoard() }
    }

    /// Opens a task's page. Another task's page is cleared first, so it never shows under his click on this one.
    public func open(_ id: String) async {
        if page?.task.id != id {
            page = nil
            error = nil
        }
        await loadPage(id)
    }

    /// Reads the board and the open page again, together; for an app to call when core says the tasks changed. A call
    /// while one is running waits for one more read after it, never a read per call.
    public func refresh() async {
        async let board: Void = boardRefresh.run { [weak self] in await self?.refreshBoard() }
        async let page: Void = refreshPage()
        _ = await (board, page)
    }

    public func create(title: String, deadline: Int?, ongoing: Bool, priority: Int = 2) async -> Bool {
        var body: [String: Any] = ["title": title, "ongoing": ongoing, "priority": priority]
        if let deadline { body["deadline"] = deadline }
        return await edit("app-task-create", body, touches: .board(nil))
    }

    /// Sets fields of a task. A description alone is kept on the open page as sent, and nothing is read again.
    @discardableResult public func set(_ id: String, _ fields: [String: Any]) async -> Bool {
        let onlyDescription = fields.count == 1 && fields["description"] is String
        let ok = await edit("app-task-fields", fields.merging(["part": id]) { _, mine in mine },
                            touches: onlyDescription ? .nothing : .board(id))
        if ok, onlyDescription, page?.task.id == id, let text = fields["description"] as? String { page?.description = text }
        return ok
    }

    /// Gives a task another title; undo gives it the old one back. An empty or unchanged one sends nothing.
    @discardableResult public func rename(_ id: String, _ title: String) async -> Bool {
        let title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let old = page?.task.id == id ? page?.task.title : board?.allCards.first { $0.id == id }?.title
        guard !title.isEmpty, title != old else { return true }
        return await edit("app-task-fields", ["part": id, "title": title], touches: .board(id),
                          undo: old.map { Inverse(type: "app-task-fields", body: ["part": id, "title": $0], touches: .board(id)) })
    }

    @discardableResult public func column(_ id: String, _ c: String) async -> Bool {
        let old = board?.columns.first { $0.value.contains { $0.id == id } }?.key
        return await edit("app-task-column", ["part": id, "column": c], touches: .board(id),
                          undo: old.map { Inverse(type: "app-task-column", body: ["part": id, "column": $0], touches: .board(id)) })
    }

    public func keep(_ id: String) async { await edit("app-task-keep", ["part": id], touches: .board(id)) }

    public func loadArchived() async {
        var body: [String: Any] = [:]
        if let profile { body["profile"] = profile }
        guard let reply = await call("app-board-archived", body), let cards: LossyList<BoardCard> = decode(reply, "cards") else { return }
        archived = cards.items
    }

    public func restore(_ id: String) async {
        guard await edit("app-task-unarchive", ["part": id], touches: .board(id)) else { return }
        await loadArchived()
    }

    public func demoteP0() async {
        guard let oldest = board?.p0?.oldest else { return }
        await edit("app-board-p0-demote", ["part": oldest], touches: .board(oldest))
    }

    /// Keeps a card where he let it go. `was` is where it was drawn, for undo when he never dragged it before. Once core
    /// has it, the open page keeps the new place; nothing is read again.
    @discardableResult public func move(node: String, x: Double, y: Double, was: GraphPoint? = nil) async -> Bool {
        guard let task = page?.task.id else { return false }
        let old = page?.layout[node] ?? was
        let ok = await edit("app-graph-move", ["task": task, "node": node, "x": x, "y": y], touches: .nothing,
                            undo: old.map { Inverse(type: "app-graph-move", body: ["task": task, "node": node, "x": $0.x, "y": $0.y]) })
        if ok, page?.task.id == task { page?.layout[node] = GraphPoint(x: x, y: y) }
        return ok
    }

    @discardableResult public func colour(node: String, _ c: String?) async -> Bool {
        guard let known = page?.nodes.first(where: { $0.id == node }) else { return false }
        return await edit("app-graph-colour", ["node": node, "colour": c ?? ""],
                          undo: Inverse(type: "app-graph-colour", body: ["node": node, "colour": known.colour ?? ""]))
    }

    @discardableResult public func reattach(chat session: String, to task: String) async -> Bool {
        let old = page?.nodes.first { $0.kind == .chat && ($0.session ?? $0.id) == session }?.parent
        return await edit("app-task-move", ["session": session, "part": task],
                          undo: old.flatMap { $0.isEmpty ? nil : Inverse(type: "app-task-move", body: ["session": session, "part": $0]) })
    }

    @discardableResult public func reparent(_ id: String, to parent: String?) async -> Bool {
        let old = page?.nodes.first { $0.id == id }?.parent
        return await edit("app-task-parent", ["part": id, "parent": parent ?? ""],
                          undo: old.map { Inverse(type: "app-task-parent", body: ["part": id, "parent": $0]) })
    }

    /// Adds a note to the page's task, or under the card given (a chat, or a task on the graph). False when core didn't
    /// take it (`error` says why), so the field can keep his text.
    @discardableResult public func addNote(_ text: String, on node: GraphNode? = nil) async -> Bool {
        guard let task = page?.task.id else { return false }
        var body: [String: Any] = ["text": text]
        if let node, node.kind == .chat { body["session"] = node.session ?? node.id } else { body["parent"] = node?.id ?? task }
        return await edit("app-note-add", body) { reply in
            (reply["id"] as? String).map { Inverse(type: "app-note-drop", body: ["note": $0]) }
        }
    }

    @discardableResult public func editNote(_ node: GraphNode, _ text: String) async -> Bool {
        await edit("app-note-edit", ["note": node.id, "text": text],
                   undo: Inverse(type: "app-note-edit", body: ["note": node.id, "text": node.text ?? node.title]))
    }

    @discardableResult public func addSubtask(_ title: String) async -> Bool {
        guard let task = page?.task.id else { return false }
        return await edit("app-task-create", ["title": title, "parent": task]) { reply in
            ((reply["row"] as? [String: Any])?["id"] as? String).map { Inverse(type: "app-task-delete", body: ["part": $0]) }
        }
    }

    /// The chats he can add to the open task: loose ones first, then other tasks' chats, each named as core names it.
    /// Names of other tasks' chats come from today's chats; when those can't be read, only the loose ones are listed.
    /// Nil when core can't be reached or read (`error` says why).
    public func chatChoices() async -> [ChatChoice]? {
        guard let mine = page.map({ Set($0.nodes.filter { $0.kind == .chat }.map { $0.session ?? $0.id }) }),
              let reply = await call("app-tasks", [:]), let view: ChatChoice.View = decode(reply, "view") else { return nil }
        let titles = Dictionary(view.tasks.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        placing = (view.links, titles)
        let loose = view.unplaced.filter { !mine.contains($0.sessionId) }.map { ChatChoice(session: $0.sessionId, name: $0.name, part: nil, task: nil) }
        let looseIDs = Set(loose.map(\.session))
        guard let data = try? await source.request("app-today", [:]),
              let today = try? JSONDecoder().decode(ChatChoice.TodayReply.self, from: data) else { return loose }
        let others = today.today.chats.compactMap { c -> ChatChoice? in
            guard let part = view.links[c.sessionId], !mine.contains(c.sessionId), !looseIDs.contains(c.sessionId) else { return nil }
            return ChatChoice(session: c.sessionId, name: c.name, part: part, task: titles[part])
        }
        return loose + others
    }

    /// Any chat with these words, however old, as core's chat search finds it; the open task's own are left out. Empty
    /// when the search can't answer: the chats already listed still can.
    func findChats(_ words: String) async -> [ChatChoice] {
        guard let data = try? await source.request("app-search", ["q": words, "ask": false]),
              let found = try? JSONDecoder().decode(ChatChoice.FoundReply.self, from: data) else { return [] }
        let mine = Set((page?.nodes ?? []).filter { $0.kind == .chat }.map { $0.session ?? $0.id })
        return found.results.filter { !mine.contains($0.sessionId) }.map { c in
            let part = placing.links[c.sessionId]
            return ChatChoice(session: c.sessionId, name: c.label, part: part, task: part.flatMap { placing.titles[$0] })
        }
    }

    /// Puts a chat into the open task; undo puts it back in the task it came from, or leaves it loose again.
    @discardableResult public func addChat(_ choice: ChatChoice) async -> Bool {
        guard let task = page?.task.id else { return false }
        let back = choice.part.map { Inverse(type: "app-task-move", body: ["session": choice.session, "part": $0]) }
            ?? Inverse(type: "app-task-unplace", body: ["session": choice.session, "none": true])
        return await edit("app-task-move", ["session": choice.session, "part": task], undo: back)
    }

    @discardableResult public func remove(_ node: GraphNode) async -> Bool {
        switch node.kind {
        case .task:
            return await edit("app-task-delete", ["part": node.id], undo: Inverse(type: "app-task-restore", body: ["part": node.id]))
        case .chat:
            let session = node.session ?? node.id
            let undo = Inverse(type: "app-task-move", body: ["session": session, "part": node.parent])
            return await edit("app-task-unplace", ["session": session, "none": true], undo: node.parent.isEmpty ? nil : undo)
        case .note:
            let owner = page?.nodes.first { $0.id == node.parent }
            var back: [String: Any] = ["text": node.text ?? node.title]
            if let owner, owner.kind == .chat { back["session"] = owner.session ?? owner.id } else { back["parent"] = node.parent }
            return await edit("app-note-drop", ["note": node.id], undo: Inverse(type: "app-note-add", body: back))
        }
    }

    /// Sends the inverse of the last edit. It is let go only once core has done it; when core is down or refuses, it
    /// stays for another try (the line says why). Core saying it couldn't restore a task is a failure too.
    @discardableResult public func undo() async -> Bool {
        guard !undoing, let last = inverses.last else { return false }
        undoing = true
        defer { undoing = false }
        guard let reply = await call(last.type, last.body) else { return false }
        inverses.removeAll { $0.serial == last.serial }
        canUndo = !inverses.isEmpty
        await refresh(last.touches)
        guard reply["restored"] as? Bool != false else {
            error = Self.undoFailedLine
            return false
        }
        return true
    }

    /// One edit; its inverse is kept for undo, given outright or worked out from core's reply (what it made). Then only
    /// what the edit touched is read again.
    @discardableResult private func edit(_ type: String, _ body: [String: Any], touches: Touches = .page, undo: Inverse? = nil,
                                         undoFrom: (([String: Any]) -> Inverse?)? = nil) async -> Bool {
        guard let reply = await call(type, body) else { return false }
        if var undo = undo ?? undoFrom?(reply) {
            serial += 1
            undo.serial = serial
            inverses.append(undo)
            if inverses.count > Self.undoLimit { inverses.removeFirst(inverses.count - Self.undoLimit) }
            canUndo = true
        }
        await refresh(touches)
        return true
    }

    /// One request. A thrown error means metis isn't running: the board stays as it is. A refusal from core keeps its own line.
    private func call(_ type: String, _ body: [String: Any]) async -> [String: Any]? {
        let data: Data
        do { data = try await source.request(type, body) } catch {
            offline = true
            self.error = Self.offlineLine
            return nil
        }
        offline = false
        guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            error = "metis sent an answer this app can't read"
            return nil
        }
        if reply["type"] as? String == "error" {
            error = reply["message"] as? String ?? "That didn't work"
            return nil
        }
        error = nil
        return reply
    }

    private func refresh(_ touches: Touches) async {
        switch touches {
        case .nothing: return
        case .page: await refreshPage()
        case .board(let id):
            guard let id, id == page?.task.id else { return await boardRefresh.run { [weak self] in await self?.refreshBoard() } }
            await refresh()
        }
    }

    private func refreshPage() async {
        await pageRefresh.run { [weak self] in
            guard let self, let open = self.page?.task.id else { return }
            await self.loadPage(open)
        }
    }

    private func loadPage(_ id: String) async {
        pageGeneration += 1
        let generation = pageGeneration
        guard let reply = await call("app-task-page", ["part": id]), generation == pageGeneration,
              let fresh: TaskPage = decode(reply, "page") else { return }
        if fresh != page { page = fresh }
    }

    /// The cache is written only when the board changed and every card was read: a partial board never replaces it.
    private func refreshBoard() async {
        let asked = profile
        var body: [String: Any] = [:]
        if let asked { body["profile"] = asked }
        guard let reply = await call("app-board", body), asked == profile, let fresh: Board = decode(reply, "board") else { return }
        if asked == nil {
            let all = Array(Set(fresh.allCards.map(\.profile).filter { !$0.isEmpty })).sorted()
            if all != profiles { profiles = all }
        }
        guard fresh != board else { return }
        board = fresh
        if fresh.unreadable == 0, let data = try? JSONEncoder().encode(fresh) { try? data.write(to: cache, options: .atomic) }
    }

    private func decode<T: Decodable>(_ reply: [String: Any], _ key: String) -> T? {
        guard let part = reply[key], let data = try? JSONSerialization.data(withJSONObject: part) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

/// One read at a time: a call while it runs asks for one more read after it, and waits for that. Many calls during a
/// read make one more read, not one each.
@MainActor private final class Coalesced {
    private var running: Task<Void, Never>?
    private var again = false

    func run(_ work: @escaping @MainActor () async -> Void) async {
        again = true
        if let running { return await running.value }
        let task = Task { @MainActor in
            while again {
                again = false
                await work()
            }
            running = nil
        }
        running = task
        await task.value
    }
}
