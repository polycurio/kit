import AppKit
import SwiftUI

// The native renderer: SwiftUI blocks, inline marks through AttributedString(markdown:). Leaves are numbered in
// reading order, as mdSpeech numbers them, so the bar can light the word being spoken.

struct MdContext {
    var style: MdStyle
    var base: URL?
    var shade: ((Int) -> MdShade)?
    var depth = 0
    /// Neighbouring paragraphs and lists share one text view (see MarkdownFlow).
    var across = false
}

public enum MdTone: Equatable, Sendable { case plain, said, now, ahead }

public struct MdToneRun: Equatable, Sendable {
    public var range: Range<Int>
    public var tone: MdTone
    public init(range: Range<Int>, tone: MdTone) { self.range = range; self.tone = tone }
}

/// How a stretch of `length` UTF-16 units starting at `offset` in its leaf is lit: runs in the stretch's own
/// coordinates.
public func mdToneRuns(offset: Int, length: Int, shade: MdShade) -> [MdToneRun] {
    guard length > 0 else { return [] }
    switch shade {
    case .full: return [MdToneRun(range: 0..<length, tone: .plain)]
    case .said: return [MdToneRun(range: 0..<length, tone: .said)]
    case .ahead: return [MdToneRun(range: 0..<length, tone: .ahead)]
    case .now(let r):
        let a = min(max(r.location - offset, 0), length), b = min(max(r.location + r.length - offset, 0), length)
        return [MdToneRun(range: 0..<a, tone: .said), MdToneRun(range: a..<b, tone: .now), MdToneRun(range: b..<length, tone: .ahead)]
            .filter { !$0.range.isEmpty }
    }
}

let mdSpeakingBlue = mdDynamic(light: (0.05, 0.40, 0.85), dark: (0.55, 0.75, 1.0))

private func mdToneColor(_ t: MdTone) -> Color? {
    switch t {
    case .plain: return nil
    case .said: return .primary
    case .now: return mdSpeakingBlue
    case .ahead: return Color.primary.opacity(0.38)
    }
}

private let mdInlineOptions = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)

nonisolated(unsafe) private var mdAttrCache: [String: AttributedString] = [:]
private let mdAttrLock = NSLock()

/// Inline Markdown as styled text (code in its pill), made once per text and size: SwiftUI redraws a bubble on
/// every streamed part and every spoken word.
func mdAttributed(_ md: String, style: MdStyle) -> AttributedString {
    let key = "\(style.codeSize)|\(md)"
    mdAttrLock.lock(); defer { mdAttrLock.unlock() }
    if let a = mdAttrCache[key] { return a }
    var a = (try? AttributedString(markdown: md, options: mdInlineOptions)) ?? AttributedString(md)
    mdInlineParseCount += 1
    for run in a.runs where run.inlinePresentationIntent?.contains(.code) == true {
        a[run.range].font = .system(size: style.codeSize, design: .monospaced)
        a[run.range].backgroundColor = style.codeBackground
    }
    if mdAttrCache.count > 2000 { mdAttrCache.removeAll() }
    mdAttrCache[key] = a
    return a
}

/// One stretch of a drawn line: styled words, or maths between them.
enum MdPiece { case text(AttributedString), math(String) }

/// A line read once as a whole (so bold or a link around maths keeps its marks paired), then cut at its maths.
func mdPieces(_ inline: MdInline, style: MdStyle) -> [MdPiece] {
    let (md, maths) = mdJoined(inline)
    guard !md.isEmpty else { return [] }
    let a = mdAttributed(md, style: style)
    guard !maths.isEmpty else { return [.text(a)] }
    var out: [MdPiece] = []
    var start = a.startIndex, i = a.startIndex
    while i < a.endIndex {
        let next = a.characters.index(after: i)
        if let k = mdMathIndex(a.characters[i], of: maths) {
            if start < i { out.append(.text(AttributedString(a[start..<i]))) }
            out.append(.math(maths[k]))
            start = next
        }
        i = next
    }
    if start < a.endIndex { out.append(.text(AttributedString(a[start..<a.endIndex]))) }
    return out
}

/// One line of inline Markdown as a Text, lit by `shade`.
func mdText(_ inline: MdInline, ctx: MdContext, shade: MdShade) -> Text {
    var out = Text(verbatim: "")
    var offset = 0
    for piece in mdPieces(inline, style: ctx.style) {
        switch piece {
        case .text(var a):
            let plain = String(a.characters)
            let n = plain.utf16.count
            for run in mdToneRuns(offset: offset, length: n, shade: shade) {
                guard let color = mdToneColor(run.tone),
                      let lo = plain.utf16.index(plain.utf16.startIndex, offsetBy: run.range.lowerBound, limitedBy: plain.utf16.endIndex),
                      let hi = plain.utf16.index(plain.utf16.startIndex, offsetBy: run.range.upperBound, limitedBy: plain.utf16.endIndex) else { continue }
                let i0 = a.characters.index(a.startIndex, offsetBy: plain.distance(from: plain.startIndex, to: lo))
                let i1 = a.characters.index(a.startIndex, offsetBy: plain.distance(from: plain.startIndex, to: hi))
                a[i0..<i1].foregroundColor = color
            }
            out = out + Text(a)
            offset += n
        case .math(let tex):
            out = out + mdInlineMath(tex, ctx: ctx)
            offset += mdTexPlain(tex).utf16.count
        }
    }
    return out
}

struct MdNative: View {
    let blocks: [MdBlock]
    let ctx: MdContext

    var body: some View {
        MdBlocks(blocks: blocks, first: 0, ctx: ctx)
            .font(.system(size: ctx.style.size))
            .lineSpacing(ctx.style.lineSpacing)
            .tint(ctx.style.link)
            .textSelection(.enabled)
    }
}

struct MdBlocks: View {
    let blocks: [MdBlock]
    let first: Int      // the leaf number of the first block
    let ctx: MdContext

    var body: some View {
        let starts = blocks.reduce(into: [first]) { $0.append($0.last! + mdLeafCount($1)) }
        VStack(alignment: .leading, spacing: ctx.style.blockGap) {
            if ctx.across {
                ForEach(mdStretches(blocks), id: \.lowerBound) { r in
                    if mdFlows(blocks[r.lowerBound]) {
                        let flow = MdFlow(blocks: Array(blocks[r]), style: ctx.style)
                        flow.alignmentGuide(.firstTextBaseline) { _ in flow.firstAscent }
                    } else {
                        MdBlockView(block: blocks[r.lowerBound], leaf: starts[r.lowerBound], ctx: ctx)
                    }
                }
            } else {
                ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                    MdBlockView(block: b, leaf: starts[i], ctx: ctx)
                }
            }
        }
    }
}

struct MdBlockView: View {
    let block: MdBlock
    let leaf: Int
    let ctx: MdContext

    private var shade: MdShade { ctx.shade?(leaf) ?? .full }
    private var s: MdStyle { ctx.style }

    var body: some View {
        switch block {
        case .heading(let level, let inline):
            mdText(inline, ctx: ctx, shade: shade)
                .font(.system(size: s.size * s.headingScale[min(max(level, 1), 6) - 1], weight: .semibold))
                .padding(.top, level <= 2 ? s.blockGap * 0.4 : 0)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let inline):
            mdText(inline, ctx: ctx, shade: shade).fixedSize(horizontal: false, vertical: true)
        case .list(let ordered, let start, let items):
            MdList(ordered: ordered, start: start, items: items, leaf: leaf, ctx: ctx)
        case .quote(let inner):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(s.quoteBar).frame(width: 3)
                MdBlocks(blocks: inner, first: leaf, ctx: ctx).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let lang, let text):
            MdCodeBlock(lang: lang, text: text, style: s)
        case .math(let tex):
            MdMathBlock(tex: tex, style: s)
        case .table(let header, let align, let rows):
            MdTable(header: header, align: align, rows: rows, ctx: ctx)
        case .rule:
            Rectangle().fill(s.tableLine).frame(height: 1).padding(.vertical, s.blockGap * 0.3)
        case .image(let alt, let src):
            MdPicture(alt: alt, src: src, ctx: ctx)
        }
    }
}

struct MdList: View {
    let ordered: Bool
    let start: Int
    let items: [MdItem]
    let leaf: Int
    let ctx: MdContext

    var body: some View {
        let starts = items.reduce(into: [leaf]) { acc, it in acc.append(acc.last! + it.blocks.reduce(0) { $0 + mdLeafCount($1) }) }
        let digits = String(start + items.count - 1).count
        var inner = ctx
        inner.depth += 1
        return VStack(alignment: .leading, spacing: ctx.style.blockGap * 0.5) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    marker(i, item, digits: digits)
                    MdBlocks(blocks: item.blocks, first: starts[i], ctx: inner)
                }
            }
        }
        .padding(.leading, ctx.depth == 0 ? 2 : 0)
    }

    @ViewBuilder private func marker(_ i: Int, _ item: MdItem, digits: Int) -> some View {
        let s = ctx.style
        if let done = item.task {
            Image(systemName: done ? "checkmark.square.fill" : "square")
                .font(.system(size: s.size * 0.95))
                .foregroundStyle(done ? Color.accentColor : Color.secondary)
                .frame(width: s.size * 1.1)
        } else if ordered {
            Text(verbatim: "\(start + i).").monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: s.size * 0.62 * CGFloat(digits + 1), alignment: .trailing)
        } else {
            Text(verbatim: ["•", "◦", "▪"][ctx.depth % 3]).foregroundStyle(.secondary).frame(width: s.size * 0.7)
        }
    }
}

/// A table cell written as points, "(a) one. (b) two." or "(1) … (2) …": the words before the first point, then each
/// point's marker and words. Only markers in order from (a) or (1), at least two, outside code; anything else is nil.
func mdPoints(_ cell: MdInline) -> (lead: MdInline?, points: [(marker: String, text: MdInline)])? {
    let s = cell.source
    guard s.contains("(") else { return nil }
    let chars = Array(s)
    var marks: [(at: Int, end: Int, marker: String)] = []
    var letters: Bool?
    var inCode = false
    var i = 0
    while i < chars.count {
        let ch = chars[i]
        if ch == "`" { inCode.toggle(); i += 1; continue }
        if !inCode, ch == "(", i == 0 || chars[i - 1].isWhitespace, let close = chars[i...].prefix(5).firstIndex(of: ")") {
            let inner = String(chars[i + 1..<close])
            let kind = letters ?? (inner == "a" ? true : inner == "1" ? false : nil)
            let next = kind.map { $0 ? String(UnicodeScalar(UInt8(97 + marks.count))) : String(marks.count + 1) }
            if let kind, marks.count < 26, inner == next {
                letters = kind
                marks.append((i, close + 1, "(" + inner + ")"))
                i = close + 1
                continue
            }
        }
        i += 1
    }
    guard marks.count >= 2 else { return nil }
    func piece(_ a: Int, _ b: Int) -> String { String(chars[a..<b]).trimmingCharacters(in: .whitespaces) }
    let lead = piece(0, marks[0].at)
    let points = marks.indices.map { k in
        (marker: marks[k].marker, text: mdInline(piece(marks[k].end, k + 1 < marks.count ? marks[k + 1].at : chars.count)))
    }
    return (lead.isEmpty ? nil : mdInline(lead), points)
}

/// A cell's words without their marks, for measuring.
func mdPlain(_ inline: MdInline, style: MdStyle) -> String {
    mdPieces(inline, style: style).map { p -> String in
        switch p {
        case .text(let a): return String(a.characters)
        case .math(let tex): return tex
        }
    }.joined()
}

/// Each column as wide as its widest cell on one line, but at most `cap`: short columns stay tight, a long one wraps,
/// and a table with more than the page holds scrolls sideways instead of squeezing every column to the same width.
func mdColumnWidths(header: [String], rows: [[String]], size: CGFloat, cap: CGFloat) -> [CGFloat] {
    let regular = NSFont.systemFont(ofSize: size), bold = NSFont.systemFont(ofSize: size, weight: .semibold)
    func width(_ s: String, _ font: NSFont) -> CGFloat {
        s.split(separator: "\n").map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    }
    return header.indices.map { c in
        let widest = max(width(header[c], bold), rows.map { c < $0.count ? width($0[c], regular) : 0 }.max() ?? 0)
        return min(cap, (widest * 1.04 + 2).rounded(.up))
    }
}

struct MdTable: View {
    let header: [MdInline]
    let align: [MdAlign]
    let rows: [[MdInline]]
    let ctx: MdContext

    private func alignment(_ c: Int) -> HorizontalAlignment {
        switch c < align.count ? align[c] : .none {
        case .center: return .center
        case .right: return .trailing
        default: return .leading
        }
    }

    var body: some View {
        let s = ctx.style
        let widths = mdColumnWidths(header: header.map { mdPlain($0, style: s) }, rows: rows.map { $0.map { mdPlain($0, style: s) } },
                                    size: s.size, cap: s.size * 26)
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { c, h in
                        cell(h, c, widths).fontWeight(.semibold).gridColumnAlignment(alignment(c))
                    }
                }
                .background(s.codeBackground.opacity(0.6))
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Rectangle().fill(s.tableLine).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { c, v in cell(v, c, widths) }
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(s.tableLine))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .fixedSize()
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    @ViewBuilder private func cellText(_ v: MdInline) -> some View {
        if let p = mdPoints(v) {
            VStack(alignment: .leading, spacing: ctx.style.size * 0.35) {
                if let lead = p.lead { mdText(lead, ctx: ctx, shade: .full).fixedSize(horizontal: false, vertical: true) }
                ForEach(p.points.indices, id: \.self) { k in
                    HStack(alignment: .firstTextBaseline, spacing: ctx.style.size * 0.35) {
                        Text(p.points[k].marker).foregroundStyle(.secondary)
                        mdText(p.points[k].text, ctx: ctx, shade: .full).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } else {
            mdText(v, ctx: ctx, shade: .full).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func cell(_ v: MdInline, _ c: Int, _ widths: [CGFloat]) -> some View {
        cellText(v).modifier(MdCopyLinks(links: mdCellLinks(v, style: ctx.style)))
            .frame(width: c < widths.count ? widths[c] : nil, alignment: Alignment(horizontal: alignment(c), vertical: .top))
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, ctx.style.size * 0.7)
            .padding(.vertical, ctx.style.size * 0.35)
    }
}

/// Puts a link's whole address on the clipboard, ready to paste as text or as a link.
public func mdCopyLink(_ url: URL, to board: NSPasteboard = .general) {
    board.clearContents()
    let item = NSPasteboardItem()
    item.setString(url.absoluteString, forType: .string)
    item.setString(url.absoluteString, forType: .URL)
    board.writeObjects([item])
}

/// The web and mail links in a table cell, each with its words, once each.
func mdCellLinks(_ v: MdInline, style: MdStyle) -> [(words: String, url: URL)] {
    var out: [(words: String, url: URL)] = []
    for case .text(let a) in mdPieces(v, style: style) {
        for (link, range) in a.runs[\.link] {
            guard let link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? ""), !out.contains(where: { $0.url == link }) else { continue }
            out.append((String(a[range].characters), link))
        }
    }
    return out
}

/// A cell's words are a `Text`, whose links have no menu of their own: a right click copies a link in the cell.
private struct MdCopyLinks: ViewModifier {
    let links: [(words: String, url: URL)]

    func body(content: Content) -> some View {
        if links.isEmpty { content } else {
            content.contentShape(Rectangle()).contextMenu {
                ForEach(links, id: \.url) { l in
                    Button(links.count == 1 ? "Copy Link" : "Copy Link to “\(l.words.count > 40 ? l.words.prefix(40) + "…" : l.words)”") { mdCopyLink(l.url) }
                }
            }
        }
    }
}
