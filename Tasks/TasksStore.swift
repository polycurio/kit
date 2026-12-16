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

    private struct Inverse { let type: String; let body: [String: Any] }

    private let source: TasksSource
    private let cache: URL
    private var inverses: [Inverse] = []

    public init(source: TasksSource, cache: URL) {
        self.source = source
        self.cache = cache
    }

    public func load(profile: String?) async {
        self.profile = profile
        if board == nil, let data = try? Data(contentsOf: cache), let cached = try? JSONDecoder().decode(Board.self, from: data) {
            board = cached
        }
        await refreshBoard()
    }

    public func open(_ id: String) async {
        guard let reply = await call("app-task-page", ["part": id]), let fresh: TaskPage = decode(reply, "page") else { return }
        page = fresh
    }

    public func create(title: String, deadline: Int?, ongoing: Bool, priority: Int = 2) async -> Bool {
        var body: [String: Any] = ["title": title, "ongoing": ongoing, "priority": priority]
        if let deadline { body["deadline"] = deadline }
        return await edit("app-task-create", body)
    }

    public func set(_ id: String, _ fields: [String: Any]) async {
        await edit("app-task-fields", fields.merging(["part": id]) { _, mine in mine })
    }

    public func column(_ id: String, _ c: String) async {
        let old = board?.columns.first { $0.value.contains { $0.id == id } }?.key
        await edit("app-task-column", ["part": id, "column": c], undo: old.map { Inverse(type: "app-task-column", body: ["part": id, "column": $0]) })
    }

    public func keep(_ id: String) async { await edit("app-task-keep", ["part": id]) }

    public func loadArchived() async {
        var body: [String: Any] = [:]
        if let profile { body["profile"] = profile }
        guard let reply = await call("app-board-archived", body), let cards: [BoardCard] = decode(reply, "cards") else { return }
        archived = cards
    }

    public func restore(_ id: String) async {
        guard await edit("app-task-unarchive", ["part": id]) else { return }
        await loadArchived()
    }

    public func demoteP0() async {
        guard let oldest = board?.p0?.oldest else { return }
        await edit("app-board-p0-demote", ["part": oldest])
    }

    /// Keeps a card where he let it go. `was` is where it was drawn, for undo when he never dragged it before.
    public func move(node: String, x: Double, y: Double, was: GraphPoint? = nil) async {
        guard let task = page?.task.id else { return }
        let old = page?.layout[node] ?? was
        await edit("app-graph-move", ["task": task, "node": node, "x": x, "y": y],
                   undo: old.map { Inverse(type: "app-graph-move", body: ["task": task, "node": node, "x": $0.x, "y": $0.y]) })
    }

    public func colour(node: String, _ c: String?) async {
        guard let known = page?.nodes.first(where: { $0.id == node }) else { return }
        await edit("app-graph-colour", ["node": node, "colour": c ?? ""],
                   undo: Inverse(type: "app-graph-colour", body: ["node": node, "colour": known.colour ?? ""]))
    }

    public func reattach(chat session: String, to task: String) async {
        let old = page?.nodes.first { $0.kind == .chat && ($0.session ?? $0.id) == session }?.parent
        await edit("app-task-move", ["session": session, "part": task],
                   undo: old.flatMap { $0.isEmpty ? nil : Inverse(type: "app-task-move", body: ["session": session, "part": $0]) })
    }

    public func reparent(_ id: String, to parent: String?) async {
        let old = page?.nodes.first { $0.id == id }?.parent
        await edit("app-task-parent", ["part": id, "parent": parent ?? ""],
                   undo: old.map { Inverse(type: "app-task-parent", body: ["part": id, "parent": $0]) })
    }

    /// Adds a note to the page's task, or under the card given (a chat, or a task on the graph).
    public func addNote(_ text: String, on node: GraphNode? = nil) async {
        guard let task = page?.task.id else { return }
        var body: [String: Any] = ["text": text]
        if let node, node.kind == .chat { body["session"] = node.session ?? node.id } else { body["parent"] = node?.id ?? task }
        await edit("app-note-add", body) { reply in
            (reply["id"] as? String).map { Inverse(type: "app-note-drop", body: ["note": $0]) }
        }
    }

    public func editNote(_ node: GraphNode, _ text: String) async {
        await edit("app-note-edit", ["note": node.id, "text": text],
                   undo: Inverse(type: "app-note-edit", body: ["note": node.id, "text": node.text ?? node.title]))
    }

    public func addSubtask(_ title: String) async {
        guard let task = page?.task.id else { return }
        await edit("app-task-create", ["title": title, "parent": task]) { reply in
            ((reply["row"] as? [String: Any])?["id"] as? String).map { Inverse(type: "app-task-delete", body: ["part": $0]) }
        }
    }

    /// The chats he can add to the open task: loose ones first, then other tasks' chats, each named as core names it.
    /// Names of other tasks' chats come from today's chats; when those can't be read, only the loose ones are listed.
    /// Nil when core can't be reached or read (`error` says why).
    public func chatChoices() async -> [ChatChoice]? {
        guard let mine = page.map({ Set($0.nodes.filter { $0.kind == .chat }.map { $0.session ?? $0.id }) }),
              let reply = await call("app-tasks", [:]), let view: ChatChoice.View = decode(reply, "view") else { return nil }
        let loose = view.unplaced.filter { !mine.contains($0.sessionId) }.map { ChatChoice(session: $0.sessionId, name: $0.name, part: nil, task: nil) }
        let looseIDs = Set(loose.map(\.session))
        guard let data = try? await source.request("app-today", [:]),
              let today = try? JSONDecoder().decode(ChatChoice.TodayReply.self, from: data) else { return loose }
        let titles = Dictionary(view.tasks.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let others = today.today.chats.compactMap { c -> ChatChoice? in
            guard let part = view.links[c.sessionId], !mine.contains(c.sessionId), !looseIDs.contains(c.sessionId) else { return nil }
            return ChatChoice(session: c.sessionId, name: c.name, part: part, task: titles[part])
        }
        return loose + others
    }

    /// Puts a chat into the open task; undo puts it back in the task it came from, or leaves it loose again.
    public func addChat(_ choice: ChatChoice) async {
        guard let task = page?.task.id else { return }
        let back = choice.part.map { Inverse(type: "app-task-move", body: ["session": choice.session, "part": $0]) }
            ?? Inverse(type: "app-task-unplace", body: ["session": choice.session])
        await edit("app-task-move", ["session": choice.session, "part": task], undo: back)
    }

    public func remove(_ node: GraphNode) async {
        switch node.kind {
        case .task:
            await edit("app-task-delete", ["part": node.id], undo: Inverse(type: "app-task-restore", body: ["part": node.id]))
        case .chat:
            let session = node.session ?? node.id
            let undo = Inverse(type: "app-task-move", body: ["session": session, "part": node.parent])
            await edit("app-task-unplace", ["session": session], undo: node.parent.isEmpty ? nil : undo)
        case .note:
            let owner = page?.nodes.first { $0.id == node.parent }
            var back: [String: Any] = ["text": node.text ?? node.title]
            if let owner, owner.kind == .chat { back["session"] = owner.session ?? owner.id } else { back["parent"] = node.parent }
            await edit("app-note-drop", ["note": node.id], undo: Inverse(type: "app-note-add", body: back))
        }
    }

    public func undo() async {
        guard let last = inverses.popLast() else { return }
        canUndo = !inverses.isEmpty
        if await call(last.type, last.body) != nil { await refresh() }
    }

    /// One edit; its inverse is kept for undo, given outright or worked out from core's reply (what it made).
    @discardableResult private func edit(_ type: String, _ body: [String: Any], undo: Inverse? = nil,
                                         undoFrom: (([String: Any]) -> Inverse?)? = nil) async -> Bool {
        guard let reply = await call(type, body) else { return false }
        if let undo = undo ?? undoFrom?(reply) {
            inverses.append(undo)
            canUndo = true
        }
        await refresh()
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

    private func refresh() async {
        await refreshBoard()
        if let open = page?.task.id { await self.open(open) }
    }

    private func refreshBoard() async {
        var body: [String: Any] = [:]
        if let profile { body["profile"] = profile }
        guard let reply = await call("app-board", body), let fresh: Board = decode(reply, "board") else { return }
        board = fresh
        if profile == nil { profiles = Array(Set(fresh.allCards.map(\.profile).filter { !$0.isEmpty })).sorted() }
        if let data = try? JSONEncoder().encode(fresh) { try? data.write(to: cache, options: .atomic) }
    }

    private func decode<T: Decodable>(_ reply: [String: Any], _ key: String) -> T? {
        guard let part = reply[key], let data = try? JSONSerialization.data(withJSONObject: part) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
