import AppKit
import SwiftUI

// Code blocks: our own small highlighter (no library), a language label and a copy button. One scanner, with a
// table of keywords and comment marks per language; an unknown language shows plain.

public enum MdTokenKind: Hashable, Sendable { case plain, keyword, string, comment, number, type }

public struct MdToken: Equatable, Sendable {
    public var kind: MdTokenKind
    public var text: String
    public init(kind: MdTokenKind, text: String) { self.kind = kind; self.text = text }
}

private struct MdLang {
    var keywords: Set<String>
    var line: [String] = []
    var block: (String, String)? = nil
    var quotes: Set<Character> = ["\""]
    var multilineQuotes: Set<Character> = []
    var types = false
    var caseless = false
}

private func mdWords(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }

private let mdLangs: [String: MdLang] = {
    let swift = MdLang(keywords: mdWords("let var func return if else guard for in while repeat struct class enum case switch default import true false nil self Self init deinit public private fileprivate internal static extension protocol throws throw try await async defer where as is break continue some any inout mutating final override lazy weak typealias associatedtype do catch"),
                       line: ["//"], block: ("/*", "*/"), quotes: ["\""], types: true)
    let ts = MdLang(keywords: mdWords("const let var function return if else for of in while do class extends implements import export from default new this super true false null undefined async await type interface enum typeof instanceof keyof readonly try catch finally throw switch case break continue yield delete void as"),
                    line: ["//"], block: ("/*", "*/"), quotes: ["\"", "'", "`"], multilineQuotes: ["`"], types: true)
    let py = MdLang(keywords: mdWords("def return if elif else for in while class import from as with try except finally raise pass True False None lambda and or not is yield async await global nonlocal assert del break continue match case"),
                    line: ["#"], quotes: ["\"", "'"])
    let go = MdLang(keywords: mdWords("func return if else for range package import var const type struct interface map chan go defer select switch case default break continue fallthrough goto nil true false"),
                    line: ["//"], block: ("/*", "*/"), quotes: ["\"", "'", "`"], multilineQuotes: ["`"], types: true)
    let sh = MdLang(keywords: mdWords("if then else elif fi for do done in case esac while until function return export local readonly echo cd source set unset exit"),
                    line: ["#"], quotes: ["\"", "'"])
    let json = MdLang(keywords: mdWords("true false null"))
    let sql = MdLang(keywords: mdWords("select from where and or not insert into values update set delete create table drop alter index join left right inner outer on group by order having limit offset as null is in like distinct count sum avg min max case when then else end with union all primary key references default"),
                     line: ["--"], block: ("/*", "*/"), quotes: ["'"], caseless: true)
    var out: [String: MdLang] = [:]
    for (names, lang) in [("swift", swift), ("ts typescript js javascript tsx jsx mjs", ts), ("py python", py), ("go golang", go),
                          ("sh bash zsh shell console", sh), ("json jsonc", json), ("sql postgres postgresql sqlite", sql)] {
        for n in names.split(separator: " ") { out[String(n)] = lang }
    }
    return out
}()

public func mdHighlight(_ code: String, lang: String?) -> [MdToken] {
    guard let l = lang.flatMap({ mdLangs[$0.lowercased()] }) else { return code.isEmpty ? [] : [MdToken(kind: .plain, text: code)] }
    let c = Array(code)
    var out: [MdToken] = []
    var plain = ""
    func emit(_ kind: MdTokenKind, _ range: Range<Int>) {
        if !plain.isEmpty { out.append(MdToken(kind: .plain, text: plain)); plain = "" }
        out.append(MdToken(kind: kind, text: String(c[range])))
    }
    func at(_ i: Int, _ s: String) -> Bool {
        let p = Array(s)
        return i + p.count <= c.count && Array(c[i..<i + p.count]) == p
    }
    func isIdent(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber || ch == "_" || ch == "$" }
    var i = 0
    while i < c.count {
        let ch = c[i]
        if let m = l.line.first(where: { at(i, $0) }) {
            _ = m
            var j = i
            while j < c.count, c[j] != "\n" { j += 1 }
            emit(.comment, i..<j); i = j; continue
        }
        if let (open, close) = l.block, at(i, open) {
            var j = i + open.count
            while j < c.count, !at(j, close) { j += 1 }
            j = min(c.count, j + close.count)
            emit(.comment, i..<j); i = j; continue
        }
        if l.quotes.contains(ch) {
            var j = i + 1
            while j < c.count, c[j] != ch {
                if c[j] == "\\" { j += 1 } else if c[j] == "\n", !l.multilineQuotes.contains(ch) { break }
                j += 1
            }
            j = min(c.count, j + (j < c.count && c[j] == ch ? 1 : 0))
            emit(.string, i..<j); i = j; continue
        }
        if ch.isNumber, i == 0 || !isIdent(c[i - 1]) {
            var j = i + 1
            while j < c.count, c[j].isLetter || c[j].isNumber || c[j] == "_" || (c[j] == "." && j + 1 < c.count && c[j + 1].isNumber) { j += 1 }
            emit(.number, i..<j); i = j; continue
        }
        if ch.isLetter || ch == "_" {
            var j = i + 1
            while j < c.count, isIdent(c[j]) { j += 1 }
            let word = String(c[i..<j])
            if l.keywords.contains(l.caseless ? word.lowercased() : word) { emit(.keyword, i..<j) }
            else if l.types, ch.isUppercase { emit(.type, i..<j) }
            else { plain += word }
            i = j; continue
        }
        plain.append(ch)
        i += 1
    }
    if !plain.isEmpty { out.append(MdToken(kind: .plain, text: plain)) }
    return out
}

nonisolated(unsafe) private var mdCodeCache: [String: AttributedString] = [:]
private let mdCodeLock = NSLock()

/// A code block coloured, once per text, language and size.
func mdHighlighted(_ code: String, lang: String?, style: MdStyle) -> AttributedString {
    let key = "\(lang ?? "")|\(style.codeSize)|\(code)"
    mdCodeLock.lock(); defer { mdCodeLock.unlock() }
    if let a = mdCodeCache[key] { return a }
    var out = AttributedString()
    for t in mdHighlight(code, lang: lang) {
        var a = AttributedString(t.text)
        if let color = style.codeColors[t.kind] { a.foregroundColor = color }
        if t.kind == .comment { a.font = .system(size: style.codeSize, design: .monospaced).italic() }
        out += a
    }
    if mdCodeCache.count > 200 { mdCodeCache.removeAll() }
    mdCodeCache[key] = out
    return out
}

struct MdCodeBlock: View {
    let lang: String?
    let text: String
    let style: MdStyle
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let lang {
                Text(verbatim: lang).font(.system(size: style.codeSize * 0.85)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.top, 6)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(mdHighlighted(text, lang: lang, style: style))
                    .font(.system(size: style.codeSize, design: .monospaced))
                    .lineSpacing(2)
                    .fixedSize()
                    .padding(.horizontal, 10).padding(.top, lang == nil ? 10 : 2).padding(.bottom, 10)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: style.codeSize * 0.85))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10).padding(.top, 6)
            .opacity(hovering || copied ? 1 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(style.codeBackground))
        .onHover { hovering = $0 }
    }
}
