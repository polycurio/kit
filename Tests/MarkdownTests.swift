import AppKit
import Foundation
import ImageIO
import SwiftUI
import Combine

private func fixture(_ name: String) -> String {
    (try? String(contentsOfFile: "Tests/markdown/\(name).md", encoding: .utf8)) ?? ""
}

private func sources(_ blocks: [MdBlock]) -> [String] {
    blocks.compactMap { if case .paragraph(let i) = $0 { return i.source }; return nil }
}

/// Every word of the text that a reader would see, in order (marks and fences left out).
private func words(_ blocks: [MdBlock]) -> [String] {
    var out: [String] = []
    func inl(_ i: MdInline) { out += i.source.split(whereSeparator: { $0.isWhitespace }).map(String.init) }
    func walk(_ b: MdBlock) {
        switch b {
        case .heading(_, let i), .paragraph(let i): inl(i)
        case .list(_, _, let items): for it in items { it.blocks.forEach(walk) }
        case .quote(let bs): bs.forEach(walk)
        case .code(_, let t), .math(let t): out += t.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        case .table(let h, _, let rows): h.forEach(inl); rows.forEach { $0.forEach(inl) }
        case .rule: break
        case .image(let alt, _): out += alt.split(separator: " ").map(String.init)
        }
    }
    blocks.forEach(walk)
    return out
}

let markdownTests: [TestCase] = [
    test("should split paragraphs on blank lines and join soft line breaks when parsing text") {
        expectEqual(sources(parseMarkdown("first\nsecond\n\nthird")), ["first second", "third"])
    },
    test("should read headings 1 to 6 when a line starts with hashes and a space") {
        let b = parseMarkdown("# one\n## two\n###### six\n####### seven\n#nohash")
        expectEqual(b.count, 4)
        if case .heading(1, let i) = b[0] { expectEqual(i.source, "one") } else { expect(false, "\(b[0])") }
        if case .heading(2, _) = b[1] {} else { expect(false, "\(b[1])") }
        if case .heading(6, let i) = b[2] { expectEqual(i.source, "six") } else { expect(false, "\(b[2])") }
        expectEqual(sources(Array(b[3...])), ["####### seven #nohash"])
    },
    test("should nest lists by indent and keep the start number when parsing lists") {
        let b = parseMarkdown("3. a\n4. b\n   - c")
        guard case .list(true, 3, let items) = b.first, items.count == 2 else { expect(false, "\(b)"); return }
        expectEqual(sources(items[0].blocks), ["a"])
        guard items[1].blocks.count == 2, case .list(false, _, let inner) = items[1].blocks[1] else { expect(false, "\(items[1])"); return }
        expectEqual(sources(inner[0].blocks), ["c"])
        let t = parseMarkdown("- [ ] x\n- [x] y\n- z")
        guard case .list(false, _, let ti) = t.first else { expect(false, "\(t)"); return }
        expectEqual(ti.map(\.task), [false, true, nil])
        expectEqual(sources(ti[0].blocks), ["x"])
    },
    test("should keep a list's items together when they are nested two deep") {
        guard case .list(false, _, let items) = parseMarkdown(fixture("lists"))[1] else { expect(false); return }
        expectEqual(items.count, 3)
        guard case .list(false, _, let inner) = items[1].blocks.last else { expect(false, "\(items[1])"); return }
        expectEqual(inner.count, 2)
        guard case .list = inner[1].blocks.last else { expect(false, "\(inner[1])"); return }
    },
    test("should keep code verbatim with its language when a fence opens with backticks or tildes") {
        expectEqual(parseMarkdown("```swift\nlet x = 1\n  y\n```"), [.code(lang: "swift", text: "let x = 1\n  y")])
        expectEqual(parseMarkdown("~~~\n# not a heading\n~~~"), [.code(lang: nil, text: "# not a heading")])
        expectEqual(parseMarkdown("```\nopen\nfence"), [.code(lang: nil, text: "open\nfence")])
        expectEqual(parseMarkdown("```\nopen\n\n"), [.code(lang: nil, text: "open")])
    },
    test("should read display maths when it is fenced by $$ or \\[ \\]") {
        expectEqual(parseMarkdown("$$\nx^2\n$$"), [.math("x^2")])
        expectEqual(parseMarkdown("$$x^2$$"), [.math("x^2")])
        expectEqual(parseMarkdown("\\[\na + b\n\\]"), [.math("a + b")])
    },
    test("should keep an unclosed $$ as text so far when the closing line has not come") {
        expectEqual(sources(parseMarkdown("$$\nx^2 +")), ["$$ x^2 +"])
    },
    test("should split inline maths when it is fenced by $ or \\( \\)") {
        expectEqual(mdInline("area $\\pi r^2$ here").spans, [.text("area "), .math("\\pi r^2"), .text(" here")])
        expectEqual(mdInline("so \\(e^x\\)").spans, [.text("so "), .math("e^x")])
        expectEqual(mdInline("`$x$` stays code").spans, [.text("`$x$` stays code")])
        expectEqual(mdInline("an escaped \\$x$ stays").spans, [.text("an escaped \\$x$ stays")])
    },
    test("should leave money as text when a dollar sign is followed by a digit or a space") {
        expectEqual(mdInline("$5 and $10").spans, [.text("$5 and $10")])
        expectEqual(mdInline("costs $3.50").spans, [.text("costs $3.50")])
        expectEqual(mdInline("a $ b $ c").spans, [.text("a $ b $ c")])
    },
    test("should read a table with alignment when a header row is followed by a dash row") {
        let b = parseMarkdown("| a | b |\n|:--|--:|\n| 1 | 2 |")
        guard case .table(let h, let al, let rows) = b.first else { expect(false, "\(b)"); return }
        expectEqual(h.map(\.source), ["a", "b"])
        expectEqual(al, [.left, .right])
        expectEqual(rows.map { $0.map(\.source) }, [["1", "2"]])
        guard case .table(_, let al2, let rows2) = parseMarkdown(fixture("tables"))[1] else { expect(false); return }
        expectEqual(al2, [.left, .center, .right])
        expectEqual(rows2.count, 3)
        expectEqual(sources(parseMarkdown("| only a header |")), ["| only a header |"])
    },
    test("should pad or cut a table row when it has a different number of cells than the header") {
        guard case .table(_, _, let rows) = parseMarkdown("a | b\n--|--\n1\n1 | 2 | 3").first else { expect(false); return }
        expectEqual(rows.map { $0.map(\.source) }, [["1", ""], ["1", "2"]])
    },
    test("should read a quote with blocks inside when lines start with >") {
        let b = parseMarkdown(fixture("quotes"))
        guard case .quote(let inner) = b.first else { expect(false, "\(b)"); return }
        expectEqual(sources(inner), ["**metis:** It rounds the frame count down; use ceil in Export.swift."])
        guard case .list = inner.last else { expect(false, "\(inner)"); return }
        expectEqual(sources(Array(b.dropFirst())), ["Back to normal."])
    },
    test("should read a rule when a line is --- or ***") {
        expectEqual(parseMarkdown("a\n\n---\n\n***\nb").filter { $0 == .rule }.count, 2)
    },
    test("should read a picture block when an image is alone on its line") {
        expectEqual(parseMarkdown("![cat](~/x.png)"), [.image(alt: "cat", src: "~/x.png")])
        expectEqual(sources(parseMarkdown("see ![t](x.png) here")), ["see ![t](x.png) here"])
    },
    test("should return no blocks when the text is empty or only spaces") {
        expectEqual(parseMarkdown(""), [])
        expectEqual(parseMarkdown("  \n\n \t"), [])
    },
    test("should parse a 10 KB reply in under 5 ms when the reply is long") {
        let all = ["basics", "lists", "code", "tables", "math", "quotes"].map(fixture).joined(separator: "\n\n")
        var big = ""
        while big.utf8.count < 10_000 { big += all + "\n\n" }
        var times: [Double] = []
        for _ in 0..<20 {
            let t = Date()
            _ = parseMarkdown(big)
            times.append(Date().timeIntervalSince(t))
        }
        let median = times.sorted()[10]
        expect(median < 0.005, "median \(median * 1000) ms")
    },
    test("should show half-written Markdown as text when a reply is cut mid-block") {
        for name in ["tables", "math", "code", "lists"] {
            let full = fixture(name)
            let lines = full.components(separatedBy: "\n")
            for n in 1...lines.count {
                let cut = lines.prefix(n).joined(separator: "\n")
                let seen = Set(words(parseMarkdown(cut)))
                for line in lines.prefix(n) {
                    for w in line.split(separator: " ") where w.count > 3 && w.allSatisfy({ $0.isLetter }) {
                        expect(seen.contains(String(w)) || seen.contains(where: { $0.contains(w) }), "\(name) cut at \(n) lost '\(w)'")
                    }
                }
            }
        }
    },
    test("should read every fixture without losing a word when the whole file is parsed") {
        for name in ["basics", "edge", "pictures"] {
            let seen = words(parseMarkdown(fixture(name))).joined(separator: " ")
            for w in fixture(name).split(whereSeparator: { $0.isWhitespace }) where w.count > 4 && w.allSatisfy({ $0.isLetter }) {
                expect(seen.contains(w), "\(name) lost '\(w)'")
            }
        }
    },
    test("should read a formatted reply as paragraphs, bullets, numbered steps and code") {
        let md = "Two chats are running:\n- **zebra**: replying PONG\n- copilot: empty state\n\n1. Open `devs`\n2. Restart\n```\ndevs up\n```"
        let b = parseMarkdown(md)
        expectEqual(b.count, 4)
        expectEqual(sources([b[0]]), ["Two chats are running:"])
        guard case .list(false, _, let bullets) = b[1], case .list(true, 1, let steps) = b[2] else { expect(false, "\(b)"); return }
        expectEqual(bullets.flatMap { sources($0.blocks) }, ["**zebra**: replying PONG", "copilot: empty state"])
        expectEqual(steps.flatMap { sources($0.blocks) }, ["Open `devs`", "Restart"])
        expectEqual(b[3], .code(lang: nil, text: "devs up"))
    },
    test("should speak a formatted reply without its marks and skip code") {
        let m = mdSpeech(parseMarkdown("Running:\n- **zebra** chat\n```\nx\n```\nDone."))
        expectEqual(m.text, "Running:\nzebra chat\nDone.")
        expectEqual(m.starts, [0, 9, nil, 20])
    },
    test("should find which block and where in it the spoken word is") {
        let m = mdSpeech(parseMarkdown("Running:\n- **zebra** chat"))
        expectEqual(m.locate(NSRange(location: 9, length: 5))?.block, 1)
        expectEqual(m.locate(NSRange(location: 9, length: 5))?.local, NSRange(location: 0, length: 5))
        expectEqual(m.locate(NSRange(location: 0, length: 7))?.block, 0)
        expectEqual(m.locate(NSRange(location: 99, length: 1))?.block, nil)
    },
    test("should size each table column to its widest cell when every cell fits under the cap") {
        let w = mdColumnWidths(header: ["Id", "Name"], rows: [["1", "A much longer name"], ["22", "B"]], size: 13, cap: 340)
        expectEqual(w.count, 2)
        expect(w[0] < 40, "\(w)")
        expect(w[1] > w[0] * 2 && w[1] < 340, "\(w)")
    },
    test("should cap a column at the given width when a cell is a long sentence") {
        let long = String(repeating: "word ", count: 80)
        let w = mdColumnWidths(header: ["Cause", "Fix"], rows: [[long, "ok"]], size: 13, cap: 340)
        expectEqual(w[0], 340)
        expect(w[1] < 60, "\(w)")
    },
    test("should measure a short row's missing cells as empty when a row has fewer cells than the header") {
        let w = mdColumnWidths(header: ["a", "b", "c"], rows: [["1"]], size: 13, cap: 340)
        expectEqual(w.count, 3)
        expect(w.allSatisfy { $0 > 0 && $0 < 30 }, "\(w)")
    },
    test("should split a table cell into points when it is written (a) … (b) …") {
        guard let p = mdPoints(mdInline("Two causes: (a) The reader stores `cost (x)` lines. (b) Amounts are 100,000 times too big.")) else { expect(false); return }
        expectEqual(p.lead?.source, "Two causes:")
        expectEqual(p.points.map(\.marker), ["(a)", "(b)"])
        expectEqual(p.points.map(\.text.source), ["The reader stores `cost (x)` lines.", "Amounts are 100,000 times too big."])
    },
    test("should split numbered points with no words before them when a cell starts with (1)") {
        let p = mdPoints(mdInline("(1) parse (2) check (3) print"))
        expect(p?.lead == nil)
        expectEqual(p?.points.map(\.marker) ?? [], ["(1)", "(2)", "(3)"])
    },
    test("should leave a cell whole when it has one marker, markers out of order or brackets that are not points") {
        expect(mdPoints(mdInline("only (a) one")) == nil)
        expect(mdPoints(mdInline("(b) then (a)")) == nil)
        expect(mdPoints(mdInline("call f(a) and g(b)")) == nil)
        expect(mdPoints(mdInline("`(a) x (b) y`")) == nil)
        expect(mdPoints(mdInline("no brackets")) == nil)
    },
    test("should read a cell's words without their marks when measuring it") {
        guard case .table(_, _, let rows) = parseMarkdown("a | b\n--|--\n**bold** and `code` | 2").first else { expect(false); return }
        expectEqual(mdPlain(rows[0][0], style: .chat), "bold and code")
    },
    test("should skip tables and maths when building what the voice reads") {
        let m = mdSpeech(parseMarkdown("Here:\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n$$\nx^2\n$$\n\n# Done"))
        expectEqual(m.text, "Here:\nDone")
        expectEqual(m.starts, [0, nil, nil, 6])
    },
    test("should hold back speech from an unclosed mark when a reply is still streaming in") {
        expectEqual(mdSettledSpeech("Note. **This is").count, 6)        // "Note. "
        expectEqual(mdSettledSpeech("**Note. This").count, 0)
        expectEqual(mdSettledSpeech("**Note. ").count, 0)
        expectEqual(mdSettledSpeech("See [the docs. ").count, 4)
        expectEqual(mdSettledSpeech("See [the docs. Here]").count, 4)
        expectEqual(mdSettledSpeech("See [the docs](https://exa").count, 4) // "See "
        expectEqual(mdSettledSpeech("Run `make te").count, 4)             // "Run "
        expectEqual(mdSettledSpeech("Area is $x^2").count, 8)            // "Area is "
    },
    test("should settle all of a streaming reply's speech when no mark is open") {
        for s in ["Plain. Text", "5 * 3 is 15. Next", "my_var is set. Then", "It costs $5. And $10", "**Bold** done. More"] {
            expectEqual(mdSettledSpeech(s), mdSpeech(parseMarkdown(s)).text, s)
        }
        expectEqual(mdSettledSpeech("One.\n\n**Two"), "One.\n")
    },
    test("should number leaves the same way for speech and drawing when lists and quotes nest") {
        let b = parseMarkdown(fixture("lists") + "\n\n" + fixture("quotes"))
        expectEqual(b.map(mdLeafCount).reduce(0, +), mdSpeech(b).starts.count)
    },
    test("should default to native when nothing is stored") {
        let keep = MdSettings.defaults
        let d = UserDefaults(suiteName: "kit.tests.md")!
        d.removePersistentDomain(forName: "kit.tests.md")
        MdSettings.defaults = d
        defer { MdSettings.defaults = keep; d.removePersistentDomain(forName: "kit.tests.md") }
        expectEqual(MdSettings.renderer, .native)
        expectEqual(MdSettings.webPictures, true)
    },
    test("should store the renderer in the shared suite when it is changed") {
        let keep = MdSettings.defaults
        let d = UserDefaults(suiteName: "kit.tests.md")!
        MdSettings.defaults = d
        defer { MdSettings.defaults = keep; d.removePersistentDomain(forName: "kit.tests.md") }
        MdSettings.renderer = .web
        expectEqual(d.string(forKey: "mdRenderer"), "web")
        expectEqual(MdSettings.renderer, .web)
        MdSettings.webPictures = false
        expectEqual(d.object(forKey: "mdWebPictures") as? Bool, false)
    },
    test("should parse a text once when it is drawn twice") {
        let text = "cache me \(UUID().uuidString)"
        let before = mdParseCount
        _ = mdBlocks(text); _ = mdBlocks(text)
        expectEqual(mdParseCount - before, 1)
    },
    test("should multiply every size when a style is scaled") {
        let s = MdStyle.card.scaled(1.5)
        expectEqual(s.size, MdStyle.card.size * 1.5)
        expectEqual(s.codeSize, MdStyle.card.codeSize * 1.5)
        expectEqual(s.blockGap, MdStyle.card.blockGap * 1.5)
        expectEqual(s.lineSpacing, MdStyle.card.lineSpacing * 1.5)
        expectEqual(s.maxPictureHeight, MdStyle.card.maxPictureHeight * 1.5)
        expectEqual(s.headingScale, MdStyle.card.headingScale)
    },
    test("should light said words, the spoken word and the rest when a leaf is being spoken") {
        expectEqual(mdToneRuns(offset: 0, length: 10, shade: .full), [MdToneRun(range: 0..<10, tone: .plain)])
        expectEqual(mdToneRuns(offset: 0, length: 10, shade: .ahead), [MdToneRun(range: 0..<10, tone: .ahead)])
        expectEqual(mdToneRuns(offset: 0, length: 10, shade: .now(NSRange(location: 3, length: 2))),
                    [MdToneRun(range: 0..<3, tone: .said), MdToneRun(range: 3..<5, tone: .now), MdToneRun(range: 5..<10, tone: .ahead)])
        // A span that starts at offset 4 sees the word from its own start.
        expectEqual(mdToneRuns(offset: 4, length: 6, shade: .now(NSRange(location: 3, length: 2))),
                    [MdToneRun(range: 0..<1, tone: .now), MdToneRun(range: 1..<6, tone: .ahead)])
    },
    test("should mark keywords strings comments and numbers when highlighting swift") {
        let t = mdHighlight("let x = \"a\" // c\nreturn 42", lang: "swift").filter { $0.kind != .plain }
        expectEqual(t, [MdToken(kind: .keyword, text: "let"), MdToken(kind: .string, text: "\"a\""),
                        MdToken(kind: .comment, text: "// c"), MdToken(kind: .keyword, text: "return"), MdToken(kind: .number, text: "42")])
        expectEqual(mdHighlight("let v: Int = 1", lang: "swift").first { $0.kind == .type }?.text, "Int")
    },
    test("should keep a string with an escaped quote whole") {
        let t = mdHighlight("print(\"a \\\"b\\\" c\")", lang: "py")
        expectEqual(t.filter { $0.kind == .string }.map(\.text), ["\"a \\\"b\\\" c\""])
    },
    test("should treat # as a comment when the language is python or shell") {
        expectEqual(mdHighlight("x = 1 # note", lang: "python").last, MdToken(kind: .comment, text: "# note"))
        expectEqual(mdHighlight("echo hi # say", lang: "bash").last, MdToken(kind: .comment, text: "# say"))
        expectEqual(mdHighlight("SELECT 1 -- one", lang: "sql").last, MdToken(kind: .comment, text: "-- one"))
        expectEqual(mdHighlight("/* a */ const b = `t`", lang: "ts").map(\.kind).filter { $0 != .plain }, [.comment, .keyword, .string])
    },
    test("should return the code as one plain token when the language is unknown") {
        expectEqual(mdHighlight("let x = 1", lang: "cobol"), [MdToken(kind: .plain, text: "let x = 1")])
        expectEqual(mdHighlight("let x = 1", lang: nil), [MdToken(kind: .plain, text: "let x = 1")])
    },
    test("should give back exactly the input when the tokens are joined") {
        for b in parseMarkdown(fixture("code")) {
            guard case .code(let lang, let text) = b else { continue }
            expectEqual(mdHighlight(text, lang: lang).map(\.text).joined(), text, lang ?? "none")
        }
        expectEqual(mdHighlight("\"unclosed", lang: "js").map(\.text).joined(), "\"unclosed")
    },
    test("should read a picture from the Mac when its path is absolute or starts with ~/") {
        let f = mdTempPNG(width: 4, height: 4)
        expectEqual(mdPictureSource(f.path, base: nil), .file(f))
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if f.path.hasPrefix(home) {
            expectEqual(mdPictureSource("~" + f.path.dropFirst(home.count), base: nil), .file(f))
        }
        let missing = "~/no-such-picture-\(UUID().uuidString).png"
        expectEqual(mdPictureSource(missing, base: nil), .link(missing))
    },
    test("should show a link when the picture's file does not exist") {
        let src = "/tmp/no-such-\(UUID().uuidString).png"
        expectEqual(mdPictureSource(src, base: nil), .link(src))
    },
    test("should read a relative path against the base folder when one is given") {
        let f = mdTempPNG(width: 4, height: 4)
        let base = f.deletingLastPathComponent()
        expectEqual(mdPictureSource(f.lastPathComponent, base: base), .file(f))
        expectEqual(mdPictureSource(f.lastPathComponent, base: nil), .link(f.lastPathComponent))
    },
    test("should load a web picture unless web pictures are turned off") {
        let keep = MdSettings.defaults
        let d = UserDefaults(suiteName: "kit.tests.md")!
        MdSettings.defaults = d
        defer { MdSettings.defaults = keep; d.removePersistentDomain(forName: "kit.tests.md") }
        let u = "https://example.com/cat.jpg"
        expectEqual(mdPictureSource(u, base: nil), .web(URL(string: u)!))
        MdSettings.webPictures = false
        expectEqual(mdPictureSource(u, base: nil), .link(u))
    },
    test("should return no thumbnail when the file is not an image") {
        let f = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("md-\(UUID().uuidString).txt")
        try? "hello".write(to: f, atomically: true, encoding: .utf8)
        expect(mdThumbnail(f) == nil)
        expectEqual(mdPictureSource(f.path, base: nil), .link(f.path))
    },
    test("should cap a large picture at 1200 pixels when making its thumbnail") {
        let f = mdTempPNG(width: 4000, height: 3000)
        guard let t = mdThumbnail(f), let cg = t.cgImage(forProposedRect: nil, context: nil, hints: nil) else { expect(false, "no thumbnail"); return }
        expectEqual(max(cg.width, cg.height), 1200)
    },
    test("should remember a hidden picture when it is hidden and forget it when shown again") {
        let keep = MdSettings.defaults
        let d = UserDefaults(suiteName: "kit.tests.md")!
        MdSettings.defaults = d
        defer { MdSettings.defaults = keep; d.removePersistentDomain(forName: "kit.tests.md") }
        expectEqual(MdHidden.isHidden("a.png"), false)
        MdHidden.set("a.png", hidden: true)
        expectEqual(MdHidden.isHidden("a.png"), true)
        MdHidden.set("a.png", hidden: false)
        expectEqual(MdHidden.isHidden("a.png"), false)
    },
    test("should treat a hidden picture's path the same when it is written with %-escapes") {
        let keep = MdSettings.defaults
        let d = UserDefaults(suiteName: "kit.tests.md")!
        MdSettings.defaults = d
        defer { MdSettings.defaults = keep; d.removePersistentDomain(forName: "kit.tests.md") }
        MdHidden.set("/a/caf%C3%A9.png", hidden: true)
        expectEqual(MdHidden.isHidden("/a/café.png"), true)
        MdHidden.set("/a/café.png", hidden: false)
        expectEqual(MdHidden.isHidden("/a/caf%C3%A9.png"), false)
    },
    test("should find a picture on the Mac when its path is written with %-escapes") {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("md-\(UUID().uuidString)").standardizedFileURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("my café.png")
        try? FileManager.default.moveItem(at: mdTempPNG(width: 4, height: 4), to: f)
        defer { try? FileManager.default.removeItem(at: dir) }
        expectEqual(mdPictureSource(dir.path + "/my%20caf%C3%A9.png", base: nil), .file(f))
        expectEqual(mdPictureSource("my%20caf%C3%A9.png", base: dir), .file(f))
    },
    test("should read maths inside bold or a link without the marks when the voice reads it") {
        expectEqual(mdPlain(mdInline("**area $x^2$ here** now")), "area x^2 here now")
        expectEqual(mdPlain(mdInline("see [the $y$ rule](https://a.b) ok")), "see the y rule ok")
    },
    test("should draw maths inside bold or a link with the words around it styled when drawn natively") {
        let pieces = mdPieces(mdInline("**area $x^2$ here** now"), style: .chat)
        expectEqual(pieces.count, 3)
        guard pieces.count == 3, case .text(let a) = pieces[0], case .math(let tex) = pieces[1], case .text(let b) = pieces[2] else { return }
        expectEqual(String(a.characters), "area ")
        expectEqual(tex, "x^2")
        expectEqual(String(b.characters), " here now")
        expect(a.runs.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true, "the words before the maths are bold")
        let link = mdPieces(mdInline("see [the $y$ rule](https://a.b)"), style: .chat)
        guard case .text(let l) = link.last else { return expect(false, "no text after the maths") }
        expectEqual(l.runs.first?.link, URL(string: "https://a.b"))
    },
    test("should draw an image when the TeX is valid") {
        let img = mdMathImage("x^2 + \\frac{a}{b}", size: 14, color: .black, display: false)
        expect(img != nil)
        expect((img?.size.width ?? 0) > 20, "width \(img?.size.width ?? 0)")
    },
    test("should return nil when the TeX does not parse") {
        expect(mdMathImage("\\frac{", size: 14, color: .black, display: false) == nil)
    },
    test("should draw display maths taller than inline maths for the same TeX") {
        let tex = "\\sum_{k=1}^{n} k"
        guard let a = mdMathImage(tex, size: 14, color: .black, display: false), let b = mdMathImage(tex, size: 14, color: .black, display: true) else {
            expect(false, "no image"); return
        }
        expect(b.size.height > a.size.height, "display \(b.size.height) vs inline \(a.size.height)")
    },
    test("should write every style value as a CSS variable when making the stylesheet") {
        let css = mdCSS(.chat, dark: false)
        for v in ["--md-size:12.5px", "--md-line-spacing:2px", "--md-block-gap:7px", "--md-code-size:11.5px", "--md-max-picture:180px",
                  "--md-h1:1.45", "--md-h6:1", "--md-code-bg:", "--md-quote-bar:", "--md-table-line:", "--md-link:", "--md-text:",
                  "--md-tok-keyword:", "--md-tok-string:", "--md-tok-comment:", "--md-tok-number:", "--md-tok-type:"] {
            expect(css.contains(v), "missing \(v) in \(css)")
        }
    },
    test("should use the dark colours when the appearance is dark") {
        expect(mdCSS(.chat, dark: false).contains("--md-tok-keyword:rgba(156, 33, 148, 1.000)"), mdCSS(.chat, dark: false))
        expect(mdCSS(.chat, dark: true).contains("--md-tok-keyword:rgba(252, 94, 163, 1.000)"), mdCSS(.chat, dark: true))
        expect(mdStyleSheet(.chat).contains("@media (prefers-color-scheme: dark)"))
    },
    test("should map a metis-file address to its file when it is an image") {
        let f = mdTempPNG(width: 4, height: 4)
        var c = URLComponents(); c.scheme = "metis-file"; c.path = f.path
        expectEqual(mdFileURL(c.url!), f)
    },
    test("should refuse a metis-file address when the file is not an image") {
        let f = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("md-\(UUID().uuidString).txt")
        try? "x".write(to: f, atomically: true, encoding: .utf8)
        var c = URLComponents(); c.scheme = "metis-file"; c.path = f.path
        expect(mdFileURL(c.url!) == nil)
        expect(mdFileURL(URL(string: "https://example.com/a.png")!) == nil)
    },
    test("should tell views to redraw when the renderer setting changes in the shared suite") {
        let d = UserDefaults(suiteName: "kit.tests.md.live")!
        defer { d.removePersistentDomain(forName: "kit.tests.md.live") }
        let live = MdLive(defaults: d)
        var fired = 0
        let sub = live.objectWillChange.sink { fired += 1 }
        d.set("web", forKey: "mdRenderer")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        expect(fired >= 1, "fired \(fired)")
        d.set(false, forKey: "mdWebPictures")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        expect(fired >= 2, "fired \(fired)")
        sub.cancel()
    },
    test("should keep a text that is drawn often when many new texts arrive") {
        let keep = "kept \(UUID().uuidString)"
        let before = mdParseCount
        _ = mdBlocks(keep)
        for i in 0..<200 {
            _ = mdBlocks("streamed part \(i) \(UUID().uuidString)")
            if i % 10 == 0 { _ = mdBlocks(keep) }
        }
        expectEqual(mdParseCount - before, 201) // the kept text was parsed once, every new part once
    },
    test("should cut a reply into stretches of words when code, a table or a picture sits between them") {
        let b = parseMarkdown("One.\n\n- a\n- b\n\n```\nx\n```\n\n# Two\n\n> three\n\n---\n\nFour.")
        expectEqual(mdStretches(b), [0..<2, 2..<3, 3..<7])
        expect(!mdFlows(parseMarkdown("1. step\n\n   ```\n   x\n   ```")[0]), "a list with code inside keeps its own views")
        expectEqual(mdStretches([]), [])
    },
    test("should copy a whole reply with its list markers and empty lines when everything is selected") {
        let v = mdFlowView("Running, so it is **active**.\n\n- **Load:** low\n- fine\n  - nested\n\n1. Copy\n2. Paste\n\n- [x] done\n\n---\n\nEnd with $x^2$.")
        expectEqual(mdCopy(v, NSRange(location: 0, length: v.textStorage!.length)),
                    "Running, so it is active.\n\n• Load: low\n• fine\n\n  • nested\n\n1. Copy\n2. Paste\n\n[x] done\n\n---\n\nEnd with $x^2$.")
    },
    test("should copy formatting without the screen's colours when a selection is copied as rich text") {
        let v = mdFlowView("A **bold** [link](https://example.com).")
        v.setSelectedRange(NSRange(location: 0, length: v.textStorage!.length))
        let pb = NSPasteboard(name: NSPasteboard.Name("md-\(UUID().uuidString)"))
        pb.declareTypes([.rtf], owner: nil)
        expect(v.writeSelection(to: pb, type: .rtf))
        guard let d = pb.data(forType: .rtf), let a = NSAttributedString(rtf: d, documentAttributes: nil) else { return expect(false, "no rich text") }
        let bold = (a.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold)
        expectEqual(bold, true)
        expect(a.attribute(.foregroundColor, at: 0, effectiveRange: nil) == nil)
    },
    test("should put the link's address on the clipboard when a link in the words is copied") {
        let v = mdFlowView("A [link](https://example.com/a?b=1).")
        v.setSelectedRange(NSRange(location: 2, length: 4))
        let pb = NSPasteboard(name: NSPasteboard.Name("md-\(UUID().uuidString)"))
        pb.declareTypes([.URL], owner: nil)
        expect(v.writeSelection(to: pb, type: .URL))
        expectEqual(pb.string(forType: .URL), "https://example.com/a?b=1")
    },
    test("should put the whole address on the clipboard when a link is copied") {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("old words", forType: .string)
        let long = URL(string: "https://example.com/console/a-report?tab=2&q=a%20b#part")!
        mdCopyLink(long, to: board)
        expectEqual(board.string(forType: .string), long.absoluteString)
        expectEqual(board.string(forType: .URL), long.absoluteString)
    },
    test("should offer each web link in a table cell once when its links are copied") {
        guard case .table(_, _, let rows)? = mdBlocks("| a |\n|---|\n| [one](https://a.b) and [two](https://c.d), [again](https://a.b), [app](other-app://x) |\n| words |").first
        else { return expect(false, "no table") }
        let links = mdCellLinks(rows[0][0], style: .page)
        expectEqual(links.map(\.words), ["one", "two"])
        expectEqual(links.map(\.url.absoluteString), ["https://a.b", "https://c.d"])
        expect(mdCellLinks(rows[1][0], style: .page).isEmpty)
    },
    test("should select from a paragraph into the list below it when the mouse is dragged down") {
        let v = mdFlowView("First paragraph here.\n\n- one\n- two\n\nLast.")
        let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView?.addSubview(v)
        func mouse(_ t: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: v.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let end = NSPoint(x: 300, y: v.frame.height - 30)
        w.postEvent(mouse(.leftMouseDragged, end), atStart: false)
        w.postEvent(mouse(.leftMouseUp, end), atStart: false)
        v.mouseDown(with: mouse(.leftMouseDown, NSPoint(x: 1, y: 5)))
        expect(mdCopy(v, v.selectedRange()).hasPrefix("First paragraph here.\n\n• one"), mdCopy(v, v.selectedRange()))
    },
    test("should keep the selection above the new words when a reply is still streaming in") {
        let c = MdFlow.Coordinator(), v = MdTextView.make()
        c.show(parseMarkdown("One.\n\nTwo.\n\nThr"), style: .chat, in: v)
        v.setSelectedRange(NSRange(location: 0, length: 6))
        c.show(parseMarkdown("One.\n\nTwo.\n\nThree.\n\n- four"), style: .chat, in: v)
        expectEqual(v.selectedRange(), NSRange(location: 0, length: 6))
        let whole = MdFlowText(parseMarkdown("One.\n\nTwo.\n\nThree.\n\n- four")[...], style: .chat)
        expectEqual(v.string, whole.text.string)
        expectEqual(c.starts, whole.starts)
    },
    test("should stop the grey behind code where its words stop when the code wraps onto another line") {
        let v = mdFlowView("Run `one two three four five six seven eight nine ten eleven-is-a-much-longer-word twelve` now.")
        guard let layout = v.layoutManager as? MdLayout, let storage = v.textStorage else { return expect(false, "another layout") }
        let code = (storage.string as NSString).range(of: "one two three four five six seven eight nine ten eleven-is-a-much-longer-word twelve")
        let full = (0..<3).map { NSRect(x: 0, y: CGFloat($0) * 20, width: 400, height: 20) }
        let cut = layout.hugging(full, chars: code, origin: .zero)
        expect(!cut.isEmpty)
        var ends: [CGFloat] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(forCharacterRange: code, actualCharacterRange: nil)) { _, used, _, _, _ in ends.append(used.maxX) }
        expect(ends.count > 1, "the code did not wrap")
        expect(cut.allSatisfy { r in r.maxX <= (ends.max() ?? 0) + 0.5 }, "\(cut) \(ends)")
        expect(cut[0].minX > 20, "the words before the code got its grey")
    },
    test("should draw no grey past the last word of a wrapped line of code, and still draw it behind the words") {
        let v = mdFlowView("")
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        v.textStorage?.setAttributedString(NSAttributedString(string: "aaaa bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", attributes: [.font: font, .backgroundColor: NSColor.red, .foregroundColor: NSColor.red]))
        v.frame = NSRect(x: 0, y: 0, width: 400, height: v.size(in: 400).height)
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return expect(false, "no picture") }
        v.cacheDisplay(in: v.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / v.bounds.width
        func red(_ x: CGFloat, _ y: CGFloat) -> Bool { (rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0) > 0.5 }
        expect(red(10, 8), "nothing behind the words")
        expect(!red(300, 8), "grey runs on to the end of the line")
        expect(red(300, 24), "nothing behind the second line")
    },
    test("should keep the words as wide as the view when another width is measured after it is placed") {
        let v = mdFlowView(String(repeating: "word ", count: 80))
        _ = v.size(in: 1)
        expectEqual(v.textContainer?.size.width, 400)
        _ = v.size(in: 100_000)
        expectEqual(v.textContainer?.size.width, 400)
        v.setFrameSize(NSSize(width: 300, height: 200))
        expectEqual(v.textContainer?.size.width, 300)
    },
    test("should fill its place on screen when the page tries a narrower width without moving it") {
        MainActor.assumeIsolated {
            let blocks = parseMarkdown(String(repeating: "word ", count: 80))
            func page(_ tried: CGFloat) -> some View { TriesWidth(tried: tried) { MdFlow(blocks: blocks, style: .chat) }.frame(width: 600, height: 400) }
            let host = NSHostingView(rootView: page(600))
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = host
            func flow(_ v: NSView) -> MdTextView? { v as? MdTextView ?? v.subviews.lazy.compactMap(flow).first }
            for tried: CGFloat in [600, 57] {
                host.rootView = page(tried)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                guard let v = flow(host), let l = v.layoutManager, let box = v.textContainer else { return expect(false, "no text view") }
                l.ensureLayout(for: box)
                expectEqual(box.size.width, v.frame.width)
                expect(l.usedRect(for: box).maxY <= v.frame.height + 1, "\(l.usedRect(for: box)) in \(v.frame)")
            }
        }
    },
    test("should take more height when the same words get less width, and none when there are none") {
        let v = mdFlowView(String(repeating: "word ", count: 80))
        expect(v.size(in: 200).height > v.size(in: 600).height)
        expect(v.size(in: 200).width <= 200)
        expectEqual(MdFlowText([], style: .chat).text.length, 0)
    },
    test("should read an inline span once when it is drawn or spoken twice") {
        let md = "a **bold** word \(UUID().uuidString)"
        let before = mdInlineParseCount
        _ = mdAttributed(md, style: .chat); _ = mdAttributed(md, style: .chat)
        _ = mdPlain(mdInline(md)); _ = mdPlain(mdInline(md))
        expectEqual(mdInlineParseCount - before, 2) // once for drawing, once for speech
    },
]

/// A plain PNG of the given size in the temporary folder.
func mdTempPNG(width: Int, height: Int) -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("md-\(width)x\(height)-\(UUID().uuidString).png").standardizedFileURL
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return url
}

/// Places its one view at full width, and also asks how it would fit in `tried`, as a page does while it settles.
private struct TriesWidth: Layout {
    let tried: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let s = subviews[0].sizeThatFits(proposal)
        _ = subviews[0].sizeThatFits(ProposedViewSize(width: tried, height: nil))
        return s
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private func mdFlowView(_ md: String) -> MdTextView {
    let v = MdTextView.make()
    v.textStorage?.setAttributedString(MdFlowText(parseMarkdown(md)[...], style: .page).text)
    v.frame = NSRect(origin: .zero, size: CGSize(width: 400, height: v.size(in: 400).height))
    return v
}

private func mdCopy(_ v: MdTextView, _ r: NSRange) -> String {
    guard let t = v.textStorage, r.length > 0 else { return "" }
    return mdCopied(t.attributedSubstring(from: r)).string
}
