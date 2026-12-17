import CoreGraphics
import Foundation

// The task graph's layout and camera, moved from ergon's map (TaskMap.swift, TaskTree.swift): a tidy tree laid out once
// per change of cards, tiles of cards so a pan draws only what comes into view, and the camera maths for pan, zoom and
// fit. A point shows at `point * scale + offset`.

/// A card to lay out: its id, its parent's (nil or one not laid out: a root) and its size.
public struct TreeItem: Equatable, Identifiable, Sendable {
    public let id: String
    public let parent: String?
    public let size: CGSize

    public init(id: String, parent: String?, size: CGSize) {
        self.id = id
        self.parent = parent
        self.size = size
    }
}

/// A tidy left-to-right tree. Depth sets x: each depth is a column as wide as its widest card, `gapX` after it. Leaves
/// stack down `gapY` apart, a parent is centred on its children (pushed down when it is taller than they are, so a
/// subtree never reaches into the one above), and roots stack with `gapY * 3` between them. Children keep input order.
/// A duplicate id is laid out once; a node in a parent cycle becomes a root after the others.
public func layoutTree(_ items: [TreeItem], gapX: CGFloat = 48, gapY: CGFloat = 12) -> [String: CGRect] {
    let n = items.count
    guard n > 0 else { return [:] }
    var index = [String: Int](minimumCapacity: n)
    for i in items.indices where index[items[i].id] == nil { index[items[i].id] = i }
    var kids = [[Int]](repeating: [], count: n)
    var roots: [Int] = []
    for i in items.indices where index[items[i].id] == i {
        if let p = items[i].parent, let pi = index[p], pi != i { kids[pi].append(i) } else { roots.append(i) }
    }

    var y = [CGFloat](repeating: 0, count: n)
    // Moves the whole subtree under a node (not the node itself) down: added up top-down at the end.
    var shift = [CGFloat](repeating: 0, count: n)
    var depth = [Int](repeating: 0, count: n)
    var up = [Int](repeating: -1, count: n)
    var visited = [Bool](repeating: false, count: n)
    var order: [Int] = []
    order.reserveCapacity(n)
    var widest: [CGFloat] = []

    /// Lays out the subtree at `i` from `top` down and gives its bottom.
    func place(_ i: Int, top: CGFloat, level: Int) -> CGFloat {
        visited[i] = true
        order.append(i)
        depth[i] = level
        if widest.count <= level { widest.append(0) }
        widest[level] = max(widest[level], items[i].size.width)
        let h = items[i].size.height
        var cursor = top, first = -1, last = -1, bottom = top
        for k in kids[i] where !visited[k] {
            up[k] = i
            bottom = place(k, top: cursor, level: level + 1)
            cursor = bottom + gapY
            if first < 0 { first = k }
            last = k
        }
        guard first >= 0 else {
            y[i] = top
            return top + h
        }
        let mid = (y[first] + y[last] + items[last].size.height) / 2
        y[i] = mid - h / 2
        if y[i] < top {
            shift[i] = top - y[i]
            y[i] = top
        }
        return max(bottom + shift[i], y[i] + h)
    }

    var top: CGFloat = 0
    for r in roots { top = place(r, top: top, level: 0) + gapY * 3 }
    for i in items.indices where index[items[i].id] == i && !visited[i] { top = place(i, top: top, level: 0) + gapY * 3 }

    var column = [CGFloat](repeating: 0, count: widest.count)
    for d in widest.indices.dropFirst() { column[d] = column[d - 1] + widest[d - 1] + gapX }
    var above = [CGFloat](repeating: 0, count: n)
    var frames = [String: CGRect](minimumCapacity: n)
    for i in order {
        if up[i] >= 0 { above[i] = above[up[i]] + shift[up[i]] }
        frames[items[i].id] = CGRect(origin: CGPoint(x: column[depth[i]], y: y[i] + above[i]), size: items[i].size)
    }
    return frames
}

/// The scale and offset that fit `rect` in the middle of a view of `size`, `margin` clear on every side; the scale stays
/// within 0.25…2.5. Nothing to fit leaves the view as it is.
public func focusTransform(on rect: CGRect, in view: CGSize, margin: CGFloat = 40) -> (scale: CGFloat, offset: CGSize) {
    guard !rect.isNull, !rect.isInfinite else { return (1, .zero) }
    let fit = min(max(view.width - margin * 2, 1) / max(rect.width, 1), max(view.height - margin * 2, 1) / max(rect.height, 1))
    let scale = min(max(fit, 0.25), 2.5)
    return (scale, CGSize(width: view.width / 2 - rect.midX * scale, height: view.height / 2 - rect.midY * scale))
}

/// The bounds of a card and every card under it; `CGRect.null` when it is not laid out.
public func subtreeBounds(_ id: String, frames: [String: CGRect], items: [TreeItem]) -> CGRect {
    guard frames[id] != nil else { return .null }
    var kids: [String: [String]] = [:]
    for it in items { if let p = it.parent, p != it.id { kids[p, default: []].append(it.id) } }
    var bounds = CGRect.null, seen: Set<String> = [id], todo = [id]
    while let next = todo.popLast() {
        if let f = frames[next] { bounds = bounds.union(f) }
        for k in kids[next] ?? [] where seen.insert(k).inserted { todo.append(k) }
    }
    return bounds
}

/// A line from a card to one under it: from the parent's right edge to the child's left edge. `id` is the child's.
public struct MapEdge: Equatable, Identifiable, Sendable {
    public let id: String
    public let from: CGPoint
    public let to: CGPoint
}

/// The cards whose top-left corner falls in one square of the graph, with the lines into them: the graph draws whole
/// tiles, so a tile already drawn is not built again as new ones come into view.
public struct MapTile: Equatable, Identifiable, Sendable {
    public let id: String
    public var cards: [TreeItem] = []
    public var edges: [MapEdge] = []
    /// What its cards and lines cover.
    public var bounds: CGRect = .null
}

/// The cards laid out once per change of cards; panning and zooming only move the drawn area over it. A card with a
/// place in `saved` (one he dragged) sits there; the rest keep their places in the tidy tree, so dragging one card
/// never moves the others. A card with `room` (an open list under it) takes that much more height in the tree, so the
/// cards below move down; the room is in `rooms`, the card keeps its own size.
public struct MapLaidOut: Equatable, Sendable {
    public var cards: [TreeItem] = []
    public var frames: [String: CGRect] = [:]
    public var rooms: [String: CGRect] = [:]
    public var bounds: CGRect = .null
    public var tiles: [MapTile] = []

    public init(cards: [TreeItem] = [], saved: [String: CGPoint] = [:], room: [String: CGFloat] = [:], tile: CGFloat = 480) {
        self.cards = cards
        let sized = room.isEmpty ? cards : cards.map { c in
            room[c.id].map { TreeItem(id: c.id, parent: c.parent, size: CGSize(width: c.size.width, height: c.size.height + $0)) } ?? c
        }
        frames = layoutTree(sized, gapX: 56, gapY: 10)
        for (id, at) in saved { frames[id]?.origin = at }
        for (id, extra) in room {
            guard var f = frames[id] else { continue }
            f.size.height -= extra
            frames[id] = f
            rooms[id] = CGRect(x: f.minX, y: f.maxY, width: f.width, height: extra)
        }
        bounds = frames.values.reduce(CGRect.null) { $0.union($1) }
        for r in rooms.values { bounds = bounds.union(r) }
        var byKey: [String: MapTile] = [:], order: [String] = []
        for c in cards {
            guard let f = frames[c.id] else { continue }
            let key = "\(Int((f.minX / tile).rounded(.down))),\(Int((f.minY / tile).rounded(.down)))"
            if byKey[key] == nil { order.append(key) }
            var t = byKey.removeValue(forKey: key) ?? MapTile(id: key)
            t.cards.append(c)
            t.bounds = t.bounds.union(f)
            if let p = c.parent, let pf = frames[p] {
                t.edges.append(MapEdge(id: c.id, from: CGPoint(x: pf.maxX, y: pf.midY), to: CGPoint(x: f.minX, y: f.midY)))
                t.bounds = t.bounds.union(pf)
            }
            byKey[key] = t
        }
        tiles = order.compactMap { byKey[$0] }
    }

    /// The tiles that reach into `rect`.
    public func tiles(in rect: CGRect) -> [MapTile] { tiles.filter { $0.bounds.intersects(rect) } }

    /// The cards that reach into `rect`, and every edge that does (a parent in view draws its lines to children out of
    /// view).
    public func visible(in rect: CGRect) -> (cards: [TreeItem], edges: [MapEdge]) {
        var shown: [TreeItem] = [], edges: [MapEdge] = []
        for c in cards {
            guard let f = frames[c.id] else { continue }
            if f.intersects(rect) { shown.append(c) }
            if let p = c.parent, let pf = frames[p], f.union(pf).intersects(rect) {
                edges.append(MapEdge(id: c.id, from: CGPoint(x: pf.maxX, y: pf.midY), to: CGPoint(x: f.minX, y: f.midY)))
            }
        }
        return (shown, edges)
    }
}

public let mapZoomRange: ClosedRange<CGFloat> = 0.25...2.5

/// The part of the laid-out graph worth drawing at a camera: the view and `margin` points round it, widened to whole
/// `grid` squares so a small pan draws nothing new.
public func mapCull(scale: CGFloat, offset: CGSize, view: CGSize, margin: CGFloat = 240, grid: CGFloat = 480) -> CGRect {
    let s = max(scale, 0.01)
    let r = CGRect(x: -offset.width / s, y: -offset.height / s, width: view.width / s, height: view.height / s).insetBy(dx: -margin / s, dy: -margin / s)
    let x0 = (r.minX / grid).rounded(.down) * grid, y0 = (r.minY / grid).rounded(.down) * grid
    let x1 = (r.maxX / grid).rounded(.up) * grid, y1 = (r.maxY / grid).rounded(.up) * grid
    return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
}

/// The drawn area to keep as the camera moves: `current` while the view, `keep` points round it, is still inside it and
/// it is not over four times what the view needs (zoomed far in); else a new one with `margin` points round the view.
/// A pan or a pinch then draws new cards only every so often, not on every step.
public func mapRecull(_ current: CGRect, scale: CGFloat, offset: CGSize, view: CGSize, keep: CGFloat = 40, margin: CGFloat = 360) -> CGRect {
    let s = max(scale, 0.01)
    let seen = CGRect(x: -offset.width / s, y: -offset.height / s, width: view.width / s, height: view.height / s).insetBy(dx: -keep / s, dy: -keep / s)
    let fresh = mapCull(scale: scale, offset: offset, view: view, margin: margin)
    if !current.isNull, current.contains(seen), current.width * current.height <= 4 * fresh.width * fresh.height { return current }
    return fresh
}

/// Two cameras the eye cannot tell apart: a fit to one of them moves nothing.
public func mapSameCamera(_ a: (scale: CGFloat, offset: CGSize), _ b: (scale: CGFloat, offset: CGSize)) -> Bool {
    abs(a.scale - b.scale) < 0.001 && abs(a.offset.width - b.offset.width) < 0.5 && abs(a.offset.height - b.offset.height) < 0.5
}

/// The camera after zooming by `factor` around `point` (in the view): what is under the pointer stays under it.
public func mapZoomed(scale: CGFloat, offset: CGSize, by factor: CGFloat, at point: CGPoint) -> (scale: CGFloat, offset: CGSize) {
    let new = min(max(scale * factor, mapZoomRange.lowerBound), mapZoomRange.upperBound)
    let k = new / max(scale, 0.01)
    return (new, CGSize(width: point.x - (point.x - offset.width) * k, height: point.y - (point.y - offset.height) * k))
}

/// The camera that shows `rect`: `focusTransform` when it fits whole at `least` or more, never larger than `most` (a lone
/// card is not blown up); else, too big to show whole, at `start`, its top `margin` in and centred across when it fits
/// that way.
public func mapFit(_ rect: CGRect, in view: CGSize, least: CGFloat = 0.5, start: CGFloat = 0.7, most: CGFloat = 1.2, margin: CGFloat = 40) -> (scale: CGFloat, offset: CGSize) {
    guard !rect.isNull, !rect.isInfinite else { return (1, .zero) }
    let fit = focusTransform(on: rect, in: view, margin: margin)
    if fit.scale >= least {
        guard fit.scale > most else { return fit }
        return (most, CGSize(width: view.width / 2 - rect.midX * most, height: view.height / 2 - rect.midY * most))
    }
    let x = rect.width * start <= view.width - margin * 2 ? view.width / 2 - rect.midX * start : margin - rect.minX * start
    return (start, CGSize(width: x, height: margin - rect.minY * start))
}

// MARK: The task graph

/// Every card of a kind is one size, so the layout never measures text: a chat has room for its title and two lines of
/// what it did last, a note for two lines.
public func graphCardSize(_ node: GraphNode) -> CGSize {
    switch node.kind {
    case .task: CGSize(width: 248, height: 50)
    case .chat: CGSize(width: 280, height: 68)
    case .note: CGSize(width: 236, height: 46)
    }
}

/// A task's graph laid out: the task first, then its cards in core's order. A card whose parent is not on the graph hangs
/// under the task. Places he dragged cards to (`saved`, by card id) win; never-dragged cards get the tidy tree. An open
/// card (its done list or note field showing) gets `room` for it below, by card id.
public func graphLayout(_ nodes: [GraphNode], root: String, saved: [String: CGPoint], room: [String: CGFloat] = [:]) -> MapLaidOut {
    var ids = Set<String>(minimumCapacity: nodes.count)
    for n in nodes { ids.insert(n.id) }
    var items: [TreeItem] = []
    items.reserveCapacity(nodes.count)
    if let r = nodes.first(where: { $0.id == root }) { items.append(TreeItem(id: r.id, parent: nil, size: graphCardSize(r))) }
    for n in nodes where n.id != root {
        let parent = n.parent != n.id && ids.contains(n.parent) ? n.parent : (ids.contains(root) ? root : nil)
        items.append(TreeItem(id: n.id, parent: parent, size: graphCardSize(n)))
    }
    return MapLaidOut(cards: items, saved: saved, room: room)
}

/// The task card a dragged chat or subtask is let go over (`point` in the graph), when letting go there would move it:
/// never the card itself, the task it is already in, nor (for a subtask) a task inside it. Notes and the page's own task
/// are only ever moved, so they have no target.
public func graphDropTarget(_ laid: MapLaidOut, nodes: [GraphNode], dragging id: String, at point: CGPoint) -> String? {
    guard let dragged = nodes.first(where: { $0.id == id }), !dragged.parent.isEmpty, dragged.kind != .note else { return nil }
    var under: Set<String> = [id]
    if dragged.kind == .task {
        var kids: [String: [String]] = [:]
        for c in laid.cards { if let p = c.parent { kids[p, default: []].append(c.id) } }
        var todo = [id]
        while let next = todo.popLast() { for k in kids[next] ?? [] where under.insert(k).inserted { todo.append(k) } }
    }
    for n in nodes.reversed() where n.kind == .task && n.id != dragged.parent && !under.contains(n.id) {
        if laid.frames[n.id]?.contains(point) == true { return n.id }
    }
    return nil
}

/// What letting go of a dragged card does.
public enum GraphDrop: Equatable {
    /// Keep it where it was let go (its new top-left corner).
    case move(CGPoint)
    /// A chat let go on a task card: it goes into that task.
    case reattach(session: String, task: String)
    /// A subtask let go on a task card: it goes under that task.
    case reparent(part: String, task: String)
}

public func graphDrop(_ node: GraphNode, onto target: String?, at origin: CGPoint) -> GraphDrop {
    guard let target else { return .move(origin) }
    switch node.kind {
    case .chat: return .reattach(session: node.session ?? node.id, task: target)
    case .task: return .reparent(part: node.id, task: target)
    case .note: return .move(origin)
    }
}

/// The colours a card can be given on the graph: the same as on the page and the board.
public let graphColourNames = taskColourNames

/// What Remove says for a card: a chat leaves the task, a note or a subtask is deleted; the page's own task has none.
public func graphRemoveTitle(_ node: GraphNode) -> String? {
    switch node.kind {
    case .chat: "Remove from this task"
    case .note: "Delete note"
    case .task: node.parent.isEmpty ? nil : "Delete subtask"
    }
}

/// What a double-click on a card does: a note opens to edit; a chat opens in the app when the app can open one.
public enum GraphDoubleClick: Equatable { case editNote, open, nothing }

public func graphDoubleClick(_ node: GraphNode, canOpen: Bool) -> GraphDoubleClick {
    switch node.kind {
    case .note: .editNote
    case .chat: canOpen ? .open : .nothing
    case .task: .nothing
    }
}

/// What a scroll or a pinch over the graph does.
public enum GraphScroll: Equatable { case pass, pan, zoom }

/// A pinch or ⌘-scroll zooms the graph. A plain scroll pans it only when the graph fills its own pane; inside a page
/// that scrolls (`embedded`), it scrolls the page, and dragging the background pans. Only the part of the graph in
/// sight (`visible`) takes events.
public func graphScroll(at point: CGPoint, visible: CGRect, embedded: Bool, magnify: Bool, command: Bool) -> GraphScroll {
    guard visible.contains(point) else { return .pass }
    if magnify || command { return .zoom }
    return embedded ? .pass : .pan
}

/// About how wide the zoom controls at the graph's bottom right are.
public let graphControlsWidth: CGFloat = 140

/// The widest the Undo toast at the graph's bottom left may be: clear of the zoom controls, never over 340.
public func graphToastWidth(_ width: CGFloat) -> CGFloat { max(0, min(340, width - graphControlsWidth - 44)) }
