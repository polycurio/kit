import Foundation

// One Markdown reader for everything metis writes (GFM-shaped): blocks here, inline marks left to Foundation's
// AttributedString(markdown:), inline maths split out. Pure: no AppKit, so the tests and every renderer share it.
// Forgiving by design: replies arrive half-written while streaming, so an unclosed fence, `$$` or table still shows.

public enum MdAlign: Equatable, Sendable { case left, center, right, none }

public enum MdSpan: Equatable, Sendable {
    case text(String)   // inline Markdown (bold, links, code…), drawn by AttributedString(markdown:)
    case math(String)   // TeX
}

public struct MdInline: Equatable, Sendable {
    public var spans: [MdSpan]
    public var source: String
    public init(spans: [MdSpan], source: String) { self.spans = spans; self.source = source }
}

public struct MdItem: Equatable, Sendable {
    public var task: Bool?
    public var blocks: [MdBlock]
    public init(task: Bool?, blocks: [MdBlock]) { self.task = task; self.blocks = blocks }
}

public indirect enum MdBlock: Equatable, Sendable {
    case heading(Int, MdInline)
    case paragraph(MdInline)
    case list(ordered: Bool, start: Int, items: [MdItem])
    case quote([MdBlock])
    case code(lang: String?, text: String)
    case math(String)
    case table(header: [MdInline], align: [MdAlign], rows: [[MdInline]])
    case rule
    case image(alt: String, src: String)
}

public func parseMarkdown(_ text: String) -> [MdBlock] {
    let clean = text.contains("\r") ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
    return mdParseBlocks(clean.components(separatedBy: "\n"))
}

// MARK: - Blocks

private func mdTrim(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

private func mdIndent(_ s: String) -> Int {
    var n = 0
    for c in s { if c == " " { n += 1 } else if c == "\t" { n += 4 } else { break } }
    return n
}

private func mdDropIndent(_ s: String, _ n: Int) -> String {
    var left = n, i = s.startIndex
    while left > 0, i < s.endIndex, s[i] == " " || s[i] == "\t" { left -= s[i] == "\t" ? 4 : 1; i = s.index(after: i) }
    return String(s[i...])
}

private struct MdFence { let mark: Character; let count: Int; let lang: String? }

private func mdFenceOpen(_ t: String) -> MdFence? {
    guard let f = t.first, f == "`" || f == "~" else { return nil }
    let n = t.prefix { $0 == f }.count
    guard n >= 3 else { return nil }
    let info = mdTrim(String(t.dropFirst(n)))
    if f == "`", info.contains("`") { return nil }
    let lang = info.split(separator: " ").first.map(String.init)
    return MdFence(mark: f, count: n, lang: lang?.isEmpty == false ? lang : nil)
}

private func mdIsFenceClose(_ t: String, _ f: MdFence) -> Bool {
    t.count >= f.count && t.allSatisfy { $0 == f.mark }
}

private func mdHeading(_ t: String) -> (Int, String)? {
    let n = t.prefix { $0 == "#" }.count
    guard (1...6).contains(n), t.count == n || t[t.index(t.startIndex, offsetBy: n)] == " " else { return nil }
    var body = mdTrim(String(t.dropFirst(n)))
    if let r = body.range(of: #"\s+#+$"#, options: .regularExpression) { body = String(body[..<r.lowerBound]) }
    else if body.allSatisfy({ $0 == "#" }) { body = "" }
    return (n, body)
}

private func mdIsRule(_ t: String) -> Bool {
    guard let f = t.first, f == "-" || f == "*" || f == "_" else { return false }
    var n = 0
    for c in t { if c == f { n += 1 } else if c != " " { return false } }
    return n >= 3
}

private struct MdMarker { let ordered: Bool; let start: Int; let width: Int; let content: String }

private func mdListMarker(_ t: String) -> MdMarker? {
    guard let f = t.first else { return nil }
    if "-*+•".contains(f) {
        let rest = t.dropFirst()
        guard rest.isEmpty || rest.first == " " else { return nil }
        let content = rest.drop { $0 == " " }
        return MdMarker(ordered: false, start: 1, width: t.count - content.count, content: String(content))
    }
    let digits = t.prefix { $0.isASCII && $0.isNumber }
    guard (1...9).contains(digits.count) else { return nil }
    let after = t.dropFirst(digits.count)
    guard let p = after.first, p == "." || p == ")" else { return nil }
    let rest = after.dropFirst()
    guard rest.isEmpty || rest.first == " " else { return nil }
    let content = rest.drop { $0 == " " }
    return MdMarker(ordered: true, start: Int(digits) ?? 1, width: t.count - content.count, content: String(content))
}

private func mdImageAlone(_ t: String) -> (String, String)? {
    guard t.hasPrefix("!["), t.hasSuffix(")"), let mid = t.range(of: "](") else { return nil }
    let alt = String(t[t.index(t.startIndex, offsetBy: 2)..<mid.lowerBound])
    guard !alt.contains("]") else { return nil }
    let inside = t[mid.upperBound..<t.index(before: t.endIndex)]
    guard let src = inside.split(separator: " ").first, !src.contains(")") else { return nil }
    return (alt, String(src))
}

/// The cells of a table row: outer pipes dropped, split on pipes that are not escaped or inside `code`.
private func mdCells(_ t: String) -> [String] {
    var s = Substring(t)
    if s.hasPrefix("|") { s = s.dropFirst() }
    if s.hasSuffix("|") && !s.hasSuffix("\\|") { s = s.dropLast() }
    var cells: [String] = [], cur = "", inCode = false, esc = false
    for c in s {
        if esc { if c != "|" { cur.append("\\") }; cur.append(c); esc = false; continue }
        if c == "\\" { esc = true; continue }
        if c == "`" { inCode.toggle() }
        if c == "|" && !inCode { cells.append(mdTrim(cur)); cur = ""; continue }
        cur.append(c)
    }
    if esc { cur.append("\\") }
    cells.append(mdTrim(cur))
    return cells
}

private func mdDelimiter(_ t: String) -> [MdAlign]? {
    guard t.contains("-"), t.allSatisfy({ "|-: ".contains($0) }) else { return nil }
    var out: [MdAlign] = []
    for c in mdCells(t) {
        guard !c.isEmpty, c.contains("-"), c.dropFirst().dropLast().allSatisfy({ $0 == "-" }) else { return nil }
        let l = c.hasPrefix(":"), r = c.hasSuffix(":")
        out.append(l && r ? .center : l ? .left : r ? .right : .none)
    }
    return out
}

private func mdTableStart(_ lines: [String], _ i: Int) -> [MdAlign]? {
    let t = mdTrim(lines[i])
    guard t.contains("|"), i + 1 < lines.count, let d = mdDelimiter(mdTrim(lines[i + 1])), mdCells(t).count == d.count else { return nil }
    return d
}

/// Display maths fenced by `$$ … $$` or `\[ … \]`: the TeX and the line after it; nil while it is unclosed.
private func mdMathBlock(_ lines: [String], _ i: Int) -> (String, Int)? {
    let t = mdTrim(lines[i])
    let (open, close) = t.hasPrefix("$$") ? ("$$", "$$") : t.hasPrefix("\\[") ? ("\\[", "\\]") : ("", "")
    guard !open.isEmpty else { return nil }
    let first = String(t.dropFirst(2))
    func tex(_ parts: [String]) -> String {
        parts.map(mdTrim).filter { !$0.isEmpty }.joined(separator: "\n")
    }
    if first.hasSuffix(close), !mdTrim(String(first.dropLast(2))).isEmpty {
        return (tex([String(first.dropLast(2))]), i + 1)
    }
    var body = [first]
    var j = i + 1
    while j < lines.count {
        let tj = mdTrim(lines[j])
        if tj.hasSuffix(close) { body.append(String(tj.dropLast(2))); return (tex(body), j + 1) }
        body.append(tj)
        j += 1
    }
    return nil
}

/// Whether line `i` begins a block of its own (so it ends a paragraph or a lazy continuation line).
private func mdStartsBlock(_ lines: [String], _ i: Int, tables: Bool = true) -> Bool {
    let t = mdTrim(lines[i])
    return t.isEmpty || mdFenceOpen(t) != nil || mdHeading(t) != nil || mdIsRule(t) || t.hasPrefix(">")
        || mdListMarker(t) != nil || mdImageAlone(t) != nil || mdMathBlock(lines, i) != nil
        || (tables && mdTableStart(lines, i) != nil)
}

private func mdParseBlocks(_ lines: [String]) -> [MdBlock] {
    var out: [MdBlock] = []
    var para: [String] = []
    func flush() {
        if !para.isEmpty { out.append(.paragraph(mdInline(para.joined(separator: " ")))); para = [] }
    }
    var i = 0
    while i < lines.count {
        let raw = lines[i], t = mdTrim(raw)
        if t.isEmpty { flush(); i += 1; continue }
        if let f = mdFenceOpen(t) {
            flush()
            let ind = mdIndent(raw)
            var body: [String] = []
            var closed = false
            i += 1
            while i < lines.count {
                if mdIsFenceClose(mdTrim(lines[i]), f) { i += 1; closed = true; break }
                body.append(mdDropIndent(lines[i], ind))
                i += 1
            }
            if !closed { while body.last.map({ mdTrim($0).isEmpty }) == true { body.removeLast() } }
            out.append(.code(lang: f.lang, text: body.joined(separator: "\n")))
            continue
        }
        if let (tex, next) = mdMathBlock(lines, i) { flush(); out.append(.math(tex)); i = next; continue }
        if let (level, body) = mdHeading(t) { flush(); out.append(.heading(level, mdInline(body))); i += 1; continue }
        if mdIsRule(t) { flush(); out.append(.rule); i += 1; continue }
        if t.hasPrefix(">") {
            flush()
            var inner: [String] = []
            while i < lines.count {
                let tt = mdTrim(lines[i])
                if tt.hasPrefix(">") {
                    var q = tt.dropFirst()
                    if q.first == " " { q = q.dropFirst() }
                    inner.append(String(q))
                } else if !tt.isEmpty, let last = inner.last, !mdTrim(last).isEmpty, !mdStartsBlock(lines, i) {
                    inner.append(tt)
                } else { break }
                i += 1
            }
            out.append(.quote(mdParseBlocks(inner)))
            continue
        }
        if let m = mdListMarker(t) { flush(); out.append(mdParseList(lines, &i, base: mdIndent(raw), ordered: m.ordered, start: m.start)); continue }
        if let align = mdTableStart(lines, i) {
            flush()
            let header = mdCells(t)
            i += 2
            var rows: [[MdInline]] = []
            while i < lines.count, !mdStartsBlock(lines, i, tables: false) {
                var cells = mdCells(mdTrim(lines[i]))
                if cells.count < header.count { cells += Array(repeating: "", count: header.count - cells.count) }
                rows.append(cells.prefix(header.count).map(mdInline))
                i += 1
            }
            out.append(.table(header: header.map(mdInline), align: align, rows: rows))
            continue
        }
        if let (alt, src) = mdImageAlone(t) { flush(); out.append(.image(alt: alt, src: src)); i += 1; continue }
        para.append(t)
        i += 1
    }
    flush()
    return out
}

/// A list from line `i`: items of the same kind at the same indent; deeper lines belong to the item above them.
private func mdParseList(_ lines: [String], _ i: inout Int, base: Int, ordered: Bool, start: Int) -> MdBlock {
    var items: [MdItem] = []
    func sameLevel(_ j: Int) -> MdMarker? {
        guard mdIndent(lines[j]) <= base + 1, let m = mdListMarker(mdTrim(lines[j])), m.ordered == ordered, !mdIsRule(mdTrim(lines[j])) else { return nil }
        return m
    }
    while i < lines.count, let m = sameLevel(i) {
        let contentIndent = mdIndent(lines[i]) + m.width
        var body = [m.content]
        i += 1
        var ended = false
        while i < lines.count {
            let raw = lines[i], t = mdTrim(raw)
            if t.isEmpty {
                var j = i + 1
                while j < lines.count, mdTrim(lines[j]).isEmpty { j += 1 }
                if j < lines.count, mdIndent(lines[j]) > base + 1 {
                    body += Array(repeating: "", count: j - i); i = j; continue
                }
                if j < lines.count, sameLevel(j) != nil { i = j } else { ended = true }
                break
            }
            let ind = mdIndent(raw)
            if ind > base + 1 { body.append(mdDropIndent(raw, min(ind, contentIndent))); i += 1; continue }
            if sameLevel(i) != nil { break }
            if let last = body.last, !mdTrim(last).isEmpty, !mdStartsBlock(lines, i) { body.append(t); i += 1; continue }
            ended = true
            break
        }
        var task: Bool?
        if let first = body.first {
            for (mark, done) in [("[ ]", false), ("[x]", true), ("[X]", true)] where first == mark || first.hasPrefix(mark + " ") {
                task = done
                body[0] = mdTrim(String(first.dropFirst(3)))
            }
        }
        items.append(MdItem(task: task, blocks: mdParseBlocks(body)))
        if ended { break }
    }
    return .list(ordered: ordered, start: start, items: items)
}

// MARK: - Inline maths

/// A line's Markdown with its maths split out: `$…$`, `\(…\)` and `$$…$$` inside a line. A `$` opens maths only
/// when followed by something other than a space or digit and closes only after a non-space not followed by a
/// digit, so money ($5 and $10) stays text. Code spans and `\$` are left alone.
public func mdInline(_ source: String) -> MdInline {
    guard source.contains("$") || source.contains("\\(") else {
        return MdInline(spans: source.isEmpty ? [] : [.text(source)], source: source)
    }
    let c = Array(source)
    var spans: [MdSpan] = []
    var buf = ""
    func flush() { if !buf.isEmpty { spans.append(.text(buf)); buf = "" } }
    func find(_ pat: [Character], from: Int) -> Int? {
        var j = from
        while j + pat.count <= c.count {
            if c[j] == "\\" && pat.first != "\\" { j += 2; continue }
            if Array(c[j..<j + pat.count]) == pat { return j }
            j += 1
        }
        return nil
    }
    var i = 0
    while i < c.count {
        let ch = c[i]
        if ch == "`" {
            var n = 0
            while i + n < c.count, c[i + n] == "`" { n += 1 }
            var j = i + n, close = -1
            while j < c.count {
                if c[j] == "`" {
                    var m = 0
                    while j + m < c.count, c[j + m] == "`" { m += 1 }
                    if m == n { close = j; break }
                    j += m
                } else { j += 1 }
            }
            let end = close >= 0 ? close + n : i + n
            buf += String(c[i..<end]); i = end
            continue
        }
        if ch == "\\", i + 1 < c.count {
            if c[i + 1] == "(", let end = find(["\\", ")"], from: i + 2) {
                flush(); spans.append(.math(String(c[i + 2..<end]))); i = end + 2; continue
            }
            buf.append(ch); buf.append(c[i + 1]); i += 2
            continue
        }
        if ch == "$", i + 1 < c.count {
            if c[i + 1] == "$" {
                if let end = find(["$", "$"], from: i + 2), end > i + 2 {
                    flush(); spans.append(.math(mdTrim(String(c[i + 2..<end])))); i = end + 2; continue
                }
            } else if !c[i + 1].isWhitespace, !c[i + 1].isNumber {
                var j = i + 1, close = -1
                while j < c.count {
                    if c[j] == "\\" { j += 2; continue }
                    if c[j] == "$" {
                        if !c[j - 1].isWhitespace, !(j + 1 < c.count && c[j + 1].isNumber) { close = j }
                        break
                    }
                    j += 1
                }
                if close > i + 1 { flush(); spans.append(.math(String(c[i + 1..<close]))); i = close + 1; continue }
            }
        }
        buf.append(ch)
        i += 1
    }
    flush()
    return MdInline(spans: spans, source: source)
}

// MARK: - Speech

/// What the voice reads, and where each leaf starts in it. A leaf is one heading, paragraph, list-item paragraph
/// or quote paragraph (read), or one code block, maths block, table, rule or picture (shown, not read), in
/// reading order: the renderer numbers leaves the same way (`mdLeafCount`) so the spoken word can be lit.
public struct MdSpeech: Equatable, Sendable {
    public let text: String
    public let starts: [Int?]   // UTF-16 start of each leaf in `text`, as AVSpeechSynthesizer reports ranges
    public let lengths: [Int]

    /// The leaf being spoken and the word's range inside that leaf's plain text.
    public func locate(_ r: NSRange) -> (block: Int, local: NSRange)? {
        for (i, s) in starts.enumerated() {
            guard let s, r.location >= s, r.location < s + lengths[i] else { continue }
            let loc = r.location - s
            return (i, NSRange(location: loc, length: min(r.length, lengths[i] - loc)))
        }
        return nil
    }
}

nonisolated(unsafe) var mdInlineParseCount = 0
nonisolated(unsafe) private var mdPlainCache: [String: String] = [:]
private let mdPlainLock = NSLock()

/// The words of inline Markdown without its marks, read once per text (a streamed reply re-reads the same lines).
private func mdPlainText(_ md: String) -> String {
    mdPlainLock.lock(); defer { mdPlainLock.unlock() }
    if let p = mdPlainCache[md] { return p }
    let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    let p = (try? AttributedString(markdown: md, options: opts)).map { String($0.characters) } ?? md
    mdInlineParseCount += 1
    if mdPlainCache.count > 2000 { mdPlainCache.removeAll() }
    mdPlainCache[md] = p
    return p
}

/// A line read as one piece of Markdown, each maths span standing in it as one private-use character, so marks
/// around maths ("**area $x$ here**", "[the $y$ rule](…)") still pair up.
func mdJoined(_ inline: MdInline) -> (md: String, maths: [String]) {
    var md = "", maths: [String] = []
    for span in inline.spans {
        switch span {
        case .text(let t): md += t
        case .math(let tex):
            md.unicodeScalars.append(Unicode.Scalar(0xE000 + UInt32(min(maths.count, 0x18FF)))!)
            maths.append(tex)
        }
    }
    return (md, maths)
}

/// Which maths span a stand-in character holds (see mdJoined), or nil for an ordinary character.
func mdMathIndex(_ c: Character, of maths: [String]) -> Int? {
    guard c.unicodeScalars.count == 1, let v = c.unicodeScalars.first?.value, v >= 0xE000, Int(v - 0xE000) < maths.count else { return nil }
    return Int(v - 0xE000)
}

/// Maths as the voice reads it: its TeX without backslashes and braces.
func mdTexPlain(_ tex: String) -> String { tex.replacingOccurrences(of: #"[\\{}]"#, with: "", options: .regularExpression) }

/// The words of a line without their marks; maths reads as its TeX without backslashes and braces.
public func mdPlain(_ inline: MdInline) -> String {
    let (md, maths) = mdJoined(inline)
    guard !md.isEmpty else { return "" }
    let p = mdPlainText(md)
    guard !maths.isEmpty else { return p }
    var out = ""
    for ch in p { if let i = mdMathIndex(ch, of: maths) { out += mdTexPlain(maths[i]) } else { out.append(ch) } }
    return out
}

/// How many leaves a block holds (see MdSpeech).
public func mdLeafCount(_ b: MdBlock) -> Int {
    switch b {
    case .list(_, _, let items): return items.reduce(0) { $0 + $1.blocks.reduce(0) { $0 + mdLeafCount($1) } }
    case .quote(let inner): return inner.reduce(0) { $0 + mdLeafCount($1) }
    default: return 1
    }
}

/// Every leaf's spoken text in reading order; nil for one that is shown but not read.
public func mdLeafTexts(_ blocks: [MdBlock]) -> [String?] {
    var out: [String?] = []
    func walk(_ b: MdBlock) {
        switch b {
        case .heading(_, let i), .paragraph(let i): out.append(mdPlain(i))
        case .list(_, _, let items): for it in items { it.blocks.forEach(walk) }
        case .quote(let inner): inner.forEach(walk)
        default: out.append(nil)
        }
    }
    blocks.forEach(walk)
    return out
}

public func mdSpeech(_ blocks: [MdBlock]) -> MdSpeech {
    var text = ""
    var starts: [Int?] = [], lengths: [Int] = []
    for leaf in mdLeafTexts(blocks) {
        guard let p = leaf else { starts.append(nil); lengths.append(0); continue }
        if !text.isEmpty { text += "\n" }
        starts.append((text as NSString).length)
        lengths.append((p as NSString).length)
        text += p
    }
    return MdSpeech(text: text, starts: starts, lengths: lengths)
}

private let mdClosers: [(close: String, opener: Character)] = [
    ("**", "*"), ("*", "*"), ("__", "_"), ("_", "_"), ("`", "`"), ("~~", "~"), ("$", "$"), (")", "("), ("](x)", "["), ("(x)", "["), ("\\)", "\\"),
]

/// The part of a still-arriving reply's speech that later text cannot change. A mark opened in the last paragraph
/// and not yet closed ("**Note. This") reads as its literal characters now and loses them once closed, which would
/// shift every word after it; so speech stops just before it. Found by closing each open-able mark and keeping what
/// reads the same either way. `speech`: the text's speech when the caller already has it.
public func mdSettledSpeech(_ text: String, speech: MdSpeech? = nil) -> String {
    let now = Array((speech ?? mdSpeech(parseMarkdown(text))).text.utf16)
    let tail = text[(text.range(of: "\n\n", options: .backwards)?.upperBound ?? text.startIndex)...]
    var keep = now.count
    // A closing mark right after a space closes nothing ("**Note. **"), so it goes straight after the last word.
    let ended = String(text[..<(text.lastIndex { !$0.isWhitespace }.map(text.index(after:)) ?? text.startIndex)])
    for (close, opener) in mdClosers where tail.contains(opener) {
        let other = Array(mdSpeech(parseMarkdown(ended + close)).text.utf16)
        var n = 0
        while n < min(keep, other.count), now[n] == other[n] { n += 1 }
        keep = n
    }
    if keep > 0, keep < now.count, UTF16.isLeadSurrogate(now[keep - 1]) { keep -= 1 }
    return String(decoding: now[..<keep], as: UTF16.self)
}
