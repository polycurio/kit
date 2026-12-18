import Foundation

/// The task board as metis core sends it (ADR 0077). Keys mirror core's `tasks/board.ts`; a key core leaves out decodes to
/// a default, so an older or newer core never breaks the board. Deadlines are whole local days since 1970-01-01, times
/// are unix seconds.
public enum BoardColumn: String, Codable, CaseIterable, Sendable { case now, next, later, done }
public enum DeadlineState: String, Codable, Sendable { case dated, ongoing, unset }
public enum Tone: String, Codable, Sendable { case red, orange }

private extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T { (try? decodeIfPresent(T.self, forKey: key)) ?? fallback }
    func optional<T: Decodable>(_ key: Key) -> T? { (try? decodeIfPresent(T.self, forKey: key)) ?? nil }
}

/// A list read one element at a time: an element this app can't read is left out and counted, never the whole list.
struct LossyList<T: Decodable>: Decodable {
    var items: [T] = []
    var skipped = 0

    private struct Skip: Decodable { init(from decoder: Decoder) {} }

    init(_ items: [T] = []) { self.items = items }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        items.reserveCapacity(c.count ?? 0)
        while !c.isAtEnd {
            if let v = try? c.decode(T.self) { items.append(v) } else { _ = try? c.decode(Skip.self); skipped += 1 }
        }
    }
}

public struct BoardCard: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var priority: Int
    public var deadline: Int?
    public var ongoing: Bool
    public var created: Double
    public var column: BoardColumn
    public var done: Bool
    public var blocks: Int
    public var lastActive: Double
    public var chatRanAt: Double?
    public var archivedAt: Double?
    public var tag: String?
    public var colour: String?
    public var profile: String
    public var folder: String?
    public var state: DeadlineState
    public var tone: Tone?
    public var dueIn: Int?

    public init(id: String, title: String = "", priority: Int = 2, deadline: Int? = nil, ongoing: Bool = false, created: Double = 0,
                column: BoardColumn = .next, done: Bool = false, blocks: Int = 0, lastActive: Double = 0, chatRanAt: Double? = nil,
                archivedAt: Double? = nil, tag: String? = nil, colour: String? = nil, profile: String = "", folder: String? = nil,
                state: DeadlineState = .unset, tone: Tone? = nil, dueIn: Int? = nil) {
        self.id = id; self.title = title; self.priority = priority; self.deadline = deadline; self.ongoing = ongoing
        self.created = created; self.column = column; self.done = done; self.blocks = blocks; self.lastActive = lastActive
        self.chatRanAt = chatRanAt; self.archivedAt = archivedAt; self.tag = tag; self.colour = colour; self.profile = profile
        self.folder = folder; self.state = state; self.tone = tone; self.dueIn = dueIn
    }

    enum CodingKeys: String, CodingKey {
        case id, title, priority, deadline, ongoing, created, column, done, blocks, lastActive, chatRanAt, archivedAt
        case tag, colour, profile, folder, state, tone, dueIn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), title: c.value(.title, ""), priority: c.value(.priority, 2),
                  deadline: c.optional(.deadline), ongoing: c.value(.ongoing, false), created: c.value(.created, 0),
                  column: c.value(.column, .next), done: c.value(.done, false), blocks: c.value(.blocks, 0),
                  lastActive: c.value(.lastActive, 0), chatRanAt: c.optional(.chatRanAt), archivedAt: c.optional(.archivedAt),
                  tag: c.optional(.tag), colour: c.optional(.colour), profile: c.value(.profile, ""), folder: c.optional(.folder),
                  state: c.value(.state, .unset), tone: c.optional(.tone), dueIn: c.optional(.dueIn))
    }
}

public struct Board: Codable, Equatable, Sendable {
    public struct P0: Codable, Equatable, Sendable {
        public var count: Int
        public var oldest: String
    }
    public struct Tomorrow: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var title: String
    }
    public var columns: [String: [BoardCard]]
    public var p0: P0?
    public var tomorrow: [Tomorrow]
    public var reportUrl: String?
    /// Cards core sent that this app couldn't read and left out; never cached.
    public var unreadable = 0

    public init(columns: [String: [BoardCard]] = [:], p0: P0? = nil, tomorrow: [Tomorrow] = [], reportUrl: String? = nil) {
        self.columns = columns; self.p0 = p0; self.tomorrow = tomorrow; self.reportUrl = reportUrl
    }

    enum CodingKeys: String, CodingKey { case columns, p0, tomorrow, reportUrl }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let lists: [String: LossyList<BoardCard>] = c.value(.columns, [:])
        let tomorrow: LossyList<Tomorrow> = c.value(.tomorrow, LossyList())
        self.init(columns: lists.mapValues(\.items), p0: c.optional(.p0), tomorrow: tomorrow.items, reportUrl: c.optional(.reportUrl))
        unreadable = lists.values.reduce(0) { $0 + $1.skipped }
    }

    public func cards(_ column: BoardColumn) -> [BoardCard] { columns[column.rawValue] ?? [] }
    public var allCards: [BoardCard] { BoardColumn.allCases.flatMap { cards($0) } }
}

public struct GraphNode: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case task, chat, note }
    public var id: String
    public var kind: Kind
    public var parent: String
    public var title: String
    public var colour: String?
    public var last: String?
    public var done: [String]?
    public var at: Double
    public var session: String?
    /// A note's whole text, when `title` is its clamped form for a card; nil for anything else.
    public var text: String?

    /// The longest a note's title runs on a card (about two lines).
    public static let noteTitleLimit = 80

    public static func clamped(_ s: String, limit: Int = noteTitleLimit) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > limit else { return t }
        let cut = String(t.prefix(limit))
        let atWord = cut.lastIndex(of: " ").map { String(cut[..<$0]) }
        let base = atWord.flatMap { $0.count >= limit / 2 ? $0 : nil } ?? cut
        return base.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    public init(id: String, kind: Kind, parent: String = "", title: String = "", colour: String? = nil, last: String? = nil,
                done: [String]? = nil, at: Double = 0, session: String? = nil) {
        self.id = id; self.kind = kind; self.parent = parent; self.colour = colour; self.last = last
        self.done = done; self.at = at; self.session = session
        if kind == .note, Self.clamped(title) != title.trimmingCharacters(in: .whitespacesAndNewlines) {
            self.title = Self.clamped(title); self.text = title
        } else {
            self.title = title
        }
    }

    enum CodingKeys: String, CodingKey { case id, kind, parent, title, colour, last, done, at, session }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), kind: try c.decode(Kind.self, forKey: .kind),
                  parent: c.value(.parent, ""), title: c.value(.title, ""), colour: c.optional(.colour), last: c.optional(.last),
                  done: c.optional(.done), at: c.value(.at, 0), session: c.optional(.session))
    }
}

public struct GraphPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public struct TaskPage: Decodable, Equatable, Sendable {
    public var task: BoardCard
    public var description: String
    public var nodes: [GraphNode]
    public var layout: [String: GraphPoint]

    public init(task: BoardCard, description: String = "", nodes: [GraphNode] = [], layout: [String: GraphPoint] = [:]) {
        self.task = task; self.description = description; self.nodes = nodes; self.layout = layout
    }

    enum CodingKeys: String, CodingKey { case task, nodes, layout }
    private struct Described: Decodable { var description: String? }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(task: try c.decode(BoardCard.self, forKey: .task),
                  description: (try? c.decode(Described.self, forKey: .task).description) ?? "",
                  nodes: c.value(.nodes, LossyList<GraphNode>()).items, layout: c.value(.layout, [:]))
    }
}

/// A chat he can add to a task: a loose one (`part` nil) or one in another task (`part`, its title in `task`).
public struct ChatChoice: Equatable, Identifiable, Sendable {
    public var session: String
    public var name: String
    public var part: String?
    public var task: String?
    public var id: String { session }

    public init(session: String, name: String, part: String?, task: String?) {
        self.session = session; self.name = name; self.part = part; self.task = task
    }

    /// The choices with every one of his words in the chat's name or its task's, in the order given.
    static func matching(_ words: String, _ all: [ChatChoice]) -> [ChatChoice] {
        let words = words.split(whereSeparator: \.isWhitespace)
        return all.filter { c in words.allSatisfy { c.name.localizedStandardContains($0) || c.task?.localizedStandardContains($0) == true } }
    }

    /// The listed chats with his words, then the ones the search found that are not listed yet.
    static func shown(_ words: String, listed: [ChatChoice], found: [ChatChoice]) -> [ChatChoice] {
        let near = matching(words, listed)
        let known = Set(near.map(\.session))
        return near + found.filter { !known.contains($0.session) }
    }

    /// What `app-search` says that the picker needs.
    struct FoundReply: Decodable {
        struct Chat: Decodable { var sessionId: String; var label: String }
        var results: [Chat]
    }

    /// What `app-tasks` and `app-today` say that the picker needs.
    struct View: Decodable {
        struct Row: Decodable { var id: String; var title: String }
        struct Loose: Decodable { var sessionId: String; var name: String }
        var tasks: [Row]
        var unplaced: [Loose]
        var links: [String: String]
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tasks = c.value(.tasks, []); unplaced = c.value(.unplaced, []); links = c.value(.links, [:])
        }
        enum CodingKeys: String, CodingKey { case tasks, unplaced, links }
    }
    struct TodayReply: Decodable {
        struct Chat: Decodable { var sessionId: String; var name: String }
        struct Today: Decodable { var chats: [Chat] }
        var today: Today
    }
}
