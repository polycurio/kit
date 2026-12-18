import AppKit
import SwiftUI

// SwiftUI selects inside one Text at a time, so a reply drawn as a Text per paragraph cannot be selected past the end
// of one. With `.mdSelectsAcross()`, neighbouring paragraphs, headings, lists, quotes and rules are one read-only text
// view instead. Code, tables, pictures and display maths keep their own views, and end a selection as before.

private struct MdAcrossKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var mdAcross: Bool {
        get { self[MdAcrossKey.self] }
        set { self[MdAcrossKey.self] = newValue }
    }
}

extension View {
    /// Lets a selection run across the paragraphs and lists of a reply (native renderer, when no voice is reading it).
    public func mdSelectsAcross(_ on: Bool = true) -> some View { environment(\.mdAcross, on) }
}

// MARK: - What flows together

/// Whether a block is only words, so it can share a text view with its neighbours.
func mdFlows(_ b: MdBlock) -> Bool {
    switch b {
    case .heading, .paragraph, .rule: return true
    case .list(_, _, let items): return items.allSatisfy { $0.blocks.allSatisfy(mdFlows) }
    case .quote(let inner): return inner.allSatisfy(mdFlows)
    case .code, .math, .table, .image: return false
    }
}

/// The blocks cut into stretches: neighbours that flow together, and each other block alone.
func mdStretches(_ blocks: [MdBlock]) -> [Range<Int>] {
    var out: [Range<Int>] = []
    var flowing = false
    for (i, b) in blocks.enumerated() {
        let f = mdFlows(b)
        if f, flowing, let last = out.last { out[out.count - 1] = last.lowerBound..<(i + 1) } else { out.append(i..<(i + 1)) }
        flowing = f
    }
    return out
}

// MARK: - The text

/// What a run copies as, when that is not its own characters (a list marker, maths, the gap after a block). An object
/// per run, so two equal neighbours never merge into one.
final class MdCopyAs: NSObject {
    let text: String
    init(_ text: String) { self.text = text }
}

extension NSAttributedString.Key {
    static let mdCopyAs = NSAttributedString.Key("mdCopyAs")
    static let mdQuoteBars = NSAttributedString.Key("mdQuoteBars")   // [CGFloat], each bar's x
    static let mdRule = NSAttributedString.Key("mdRule")             // the line's x
}

/// Builds the one text of neighbouring blocks, spaced and indented as the separate views are.
struct MdFlowText {
    let style: MdStyle
    private(set) var text = NSMutableAttributedString()
    /// Where each top-level block starts in `text`.
    private(set) var starts: [Int] = []

    private struct Marker { var string: NSAttributedString; var tabs: [NSTextTab]; var from: CGFloat }
    private var pending: [Marker] = []
    private var open: (start: Int, style: NSMutableParagraphStyle)?   // the last paragraph, its gap not known yet

    init(_ blocks: ArraySlice<MdBlock>, style: MdStyle) {
        self.style = style
        for b in blocks {
            gap(style.blockGap + topPad(b))
            starts.append(text.length)
            add(b, x: 0, depth: 0, quotes: [])
        }
        close()
    }

    private func topPad(_ b: MdBlock) -> CGFloat {
        if case .heading(let level, _) = b, level <= 2 { return style.blockGap * 0.4 }
        return 0
    }

    /// Ends the last paragraph, `points` above the next; a whole block's gap copies as an empty line.
    private mutating func gap(_ points: CGFloat) {
        guard let o = open else { return }
        o.style.paragraphSpacing = max(0, points - style.lineSpacing)
        var a = text.attributes(at: text.length - 1, effectiveRange: nil)
        for k in [NSAttributedString.Key.link, .backgroundColor, .attachment, .mdCopyAs] { a[k] = nil }
        if points >= style.blockGap { a[.mdCopyAs] = MdCopyAs("\n\n") }
        text.append(NSAttributedString(string: "\n", attributes: a))
        close()
    }

    private mutating func close() {
        guard let o = open else { return }
        text.addAttribute(.paragraphStyle, value: o.style, range: NSRange(location: o.start, length: text.length - o.start))
        open = nil
    }

    private mutating func paragraph(_ body: NSAttributedString, x: CGFloat, quotes: [CGFloat]) {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = style.lineSpacing
        p.firstLineHeadIndent = pending.first?.from ?? x
        p.headIndent = x
        p.tabStops = pending.flatMap(\.tabs)
        let start = text.length
        for m in pending { text.append(m.string) }
        pending = []
        text.append(body)
        // A paragraph with nothing in it still needs a character to hold its line.
        if text.length == start { text.append(NSAttributedString(string: "\u{200B}", attributes: [.font: NSFont.systemFont(ofSize: style.size), .mdCopyAs: MdCopyAs("")])) }
        if !quotes.isEmpty { text.addAttribute(.mdQuoteBars, value: quotes, range: NSRange(location: start, length: text.length - start)) }
        open = (start, p)
    }

    private mutating func add(_ b: MdBlock, x: CGFloat, depth: Int, quotes: [CGFloat]) {
        let color: NSColor = quotes.isEmpty ? .labelColor : .secondaryLabelColor
        switch b {
        case .heading(let level, let inline):
            let size = style.size * style.headingScale[min(max(level, 1), 6) - 1]
            paragraph(mdFlowInline(inline, style: style, size: size, weight: .semibold, color: color), x: x, quotes: quotes)
        case .paragraph(let inline):
            paragraph(mdFlowInline(inline, style: style, size: style.size, weight: .regular, color: color), x: x, quotes: quotes)
        case .quote(let inner):
            blocks(inner, x: x + 13, depth: depth, quotes: quotes + [x])
        case .list(let ordered, let start, let items):
            let from = x + (depth == 0 ? 2 : 0)
            let digits = String(start + items.count - 1).count
            for (i, item) in items.enumerated() {
                if i > 0 { gap(style.blockGap * 0.5) }
                let width = item.task != nil ? style.size * 1.1 : ordered ? style.size * 0.62 * CGFloat(digits + 1) : style.size * 0.7
                pending.append(marker(item, ordered ? start + i : nil, depth: depth, from: from, width: width))
                if item.blocks.isEmpty { paragraph(NSAttributedString(), x: from + width + 6, quotes: quotes) }
                blocks(item.blocks, x: from + width + 6, depth: depth + 1, quotes: quotes)
            }
        case .rule:
            let h = max(1, (1 + style.blockGap * 0.6).rounded())
            paragraph(NSAttributedString(string: "\u{200B}", attributes: [.font: NSFont.systemFont(ofSize: 1), .mdRule: x, .mdCopyAs: MdCopyAs("---")]), x: x, quotes: quotes)
            open?.style.minimumLineHeight = h
            open?.style.maximumLineHeight = h
        case .code, .math, .table, .image: break // never here: see mdFlows
        }
    }

    private mutating func blocks(_ all: [MdBlock], x: CGFloat, depth: Int, quotes: [CGFloat]) {
        for (i, b) in all.enumerated() {
            if i > 0 { gap(style.blockGap + topPad(b)) }
            add(b, x: x, depth: depth, quotes: quotes)
        }
    }

    private func marker(_ item: MdItem, _ number: Int?, depth: Int, from: CGFloat, width: CGFloat) -> Marker {
        let indent = String(repeating: "  ", count: depth)
        let font = NSFont.systemFont(ofSize: style.size)
        let m = NSMutableAttributedString(string: "\t")
        let tab: NSTextTab
        let copy: String
        if let done = item.task {
            m.append(mdCheckbox(done, size: style.size, font: font))
            (tab, copy) = (NSTextTab(textAlignment: .center, location: from + width / 2), done ? "[x] " : "[ ] ")
        } else if let number {
            m.append(NSAttributedString(string: "\(number)."))
            (tab, copy) = (NSTextTab(textAlignment: .right, location: from + width), "\(number). ")
        } else {
            m.append(NSAttributedString(string: ["•", "◦", "▪"][depth % 3]))
            (tab, copy) = (NSTextTab(textAlignment: .center, location: from + width / 2), "• ")
        }
        m.append(NSAttributedString(string: "\t"))
        m.addAttributes([.font: number == nil ? font : NSFont.monospacedDigitSystemFont(ofSize: style.size, weight: .regular),
                         .foregroundColor: NSColor.secondaryLabelColor, .mdCopyAs: MdCopyAs(indent + copy)],
                        range: NSRange(location: 0, length: m.length))
        return Marker(string: m, tabs: [tab, NSTextTab(textAlignment: .left, location: from + width + 6)], from: from)
    }
}

private func mdCheckbox(_ done: Bool, size: CGFloat, font: NSFont) -> NSAttributedString {
    let config = NSImage.SymbolConfiguration(pointSize: size * 0.95, weight: .regular)
    guard let symbol = NSImage(systemSymbolName: done ? "checkmark.square.fill" : "square", accessibilityDescription: done ? "done" : "to do")?
        .withSymbolConfiguration(config) else { return NSAttributedString(string: done ? "☑" : "☐") }
    return mdAttachment(mdTinted(symbol, done ? .controlAccentColor : .secondaryLabelColor), y: (font.capHeight - symbol.size.height) / 2)
}

private func mdTinted(_ image: NSImage, _ color: NSColor) -> NSImage {
    let out = NSImage(size: image.size, flipped: false) { r in
        image.draw(in: r)
        color.set()
        r.fill(using: .sourceAtop)
        return true
    }
    out.cacheMode = .never // drawn again in the other appearance
    return out
}

private func mdAttachment(_ image: NSImage, y: CGFloat) -> NSAttributedString {
    let a = NSTextAttachment()
    a.image = image
    a.bounds = NSRect(origin: NSPoint(x: 0, y: y), size: image.size)
    return NSAttributedString(attachment: a)
}

/// A line's words with their marks, as `mdText` draws them.
func mdFlowInline(_ inline: MdInline, style: MdStyle, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
    let out = NSMutableAttributedString()
    for piece in mdPieces(inline, style: style) {
        switch piece {
        case .math(let tex):
            let m: NSMutableAttributedString
            if let r = mdMathRender(tex, size: style.size * 1.05, display: false) {
                m = NSMutableAttributedString(attributedString: mdAttachment(mdTinted(r.image, color), y: -r.descent))
            } else {
                m = NSMutableAttributedString(string: tex, attributes: [.foregroundColor: color])
            }
            m.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: style.codeSize, weight: .regular), .mdCopyAs: MdCopyAs("$\(tex)$")],
                            range: NSRange(location: 0, length: m.length))
            out.append(m)
        case .text(let a):
            for run in a.runs {
                let intent = run.inlinePresentationIntent ?? []
                let heavy = intent.contains(.stronglyEmphasized) ? NSFont.Weight.bold : weight
                var font = intent.contains(.code) ? NSFont.monospacedSystemFont(ofSize: style.codeSize, weight: intent.contains(.stronglyEmphasized) ? .bold : .regular)
                    : NSFont.systemFont(ofSize: size, weight: heavy)
                if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                var at: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                if intent.contains(.code) { at[.backgroundColor] = NSColor(style.codeBackground) }
                if intent.contains(.strikethrough) { at[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link { at[.link] = link }
                // A line break inside a paragraph must not start a new one (it would indent and space like one).
                out.append(NSAttributedString(string: String(a[run.range].characters).replacingOccurrences(of: "\n", with: "\u{2028}"), attributes: at))
            }
        }
    }
    return out
}

/// A selection as it is pasted: real list markers, empty lines between blocks, TeX for maths, and none of the
/// screen's colours or indents.
func mdCopied(_ selection: NSAttributedString) -> NSAttributedString {
    let out = NSMutableAttributedString()
    let all = NSRange(location: 0, length: selection.length)
    selection.enumerateAttributes(in: all) { at, r, _ in
        var keep = at.filter { [.font, .link, .strikethroughStyle].contains($0.key) }
        if at[.link] != nil { keep[.underlineStyle] = nil }
        if let c = at[.mdCopyAs] as? MdCopyAs {
            // A marker holds several runs (its tabs and its picture): written once, for the first.
            var whole = NSRange()
            _ = selection.attribute(.mdCopyAs, at: r.location, longestEffectiveRange: &whole, in: all)
            if whole.location == r.location { out.append(NSAttributedString(string: c.text, attributes: keep)) }
        } else {
            let s = (selection.string as NSString).substring(with: r).replacingOccurrences(of: "\u{2028}", with: "\n")
            out.append(NSAttributedString(string: s, attributes: keep))
        }
    }
    return out
}

// MARK: - The view

/// AppKit fills a wrapped background to the end of the line; code's grey stops where its words do.
final class MdLayout: NSLayoutManager {
    /// `rects` cut to the words of `chars` on each line. `origin` is where the text container sits in the view.
    func hugging(_ rects: [NSRect], chars: NSRange, origin: NSPoint) -> [NSRect] {
        guard let box = textContainers.first else { return rects }
        let text = (textStorage?.string ?? "") as NSString
        var words: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: chars, actualCharacterRange: nil)) { [self] _, _, _, line, _ in
            var r = NSIntersectionRange(characterRange(forGlyphRange: line, actualGlyphRange: nil), chars)
            // The space a line wraps at is not one of its words.
            if NSMaxRange(r) < NSMaxRange(chars) {
                while r.length > 0, let c = Unicode.Scalar(text.character(at: NSMaxRange(r) - 1)), CharacterSet.whitespacesAndNewlines.contains(c) { r.length -= 1 }
            }
            guard r.length > 0 else { return }
            words.append(boundingRect(forGlyphRange: glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: box).offsetBy(dx: origin.x, dy: origin.y))
        }
        return rects.flatMap { a in words.map { a.intersection($0) }.filter { !$0.isEmpty } }
    }

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor) {
        // A selection is drawn here too, in its own colour, and keeps its full lines.
        guard let storage = textStorage, charRange.location < storage.length,
              storage.attribute(.backgroundColor, at: charRange.location, effectiveRange: nil) as? NSColor == color else {
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        let cut = hugging(Array(UnsafeBufferPointer(start: rectArray, count: rectCount)), chars: charRange, origin: firstTextView?.textContainerOrigin ?? .zero)
        guard !cut.isEmpty else { return }
        super.fillBackgroundRectArray(cut, count: cut.count, forCharacterRange: charRange, color: color)
    }
}

final class MdTextView: NSTextView {
    var barColor = NSColor.separatorColor
    var ruleColor = NSColor.separatorColor

    /// TextKit 1, whose layout answers a height question without the view being on screen.
    static func make() -> MdTextView {
        let storage = NSTextStorage(), layout = MdLayout(), box = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        box.lineFragmentPadding = 0
        box.widthTracksTextView = true
        layout.addTextContainer(box)
        storage.addLayoutManager(layout)
        let v = MdTextView(frame: .zero, textContainer: box)
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = false
        v.textContainerInset = .zero
        v.isVerticallyResizable = false
        v.isHorizontallyResizable = false
        v.isAutomaticLinkDetectionEnabled = false
        return v
    }

    /// The size the text takes in `width` points.
    func size(in width: CGFloat) -> CGSize {
        guard let box = textContainer, let layout = layoutManager else { return .zero }
        box.widthTracksTextView = false
        // Tracking only follows a frame that changes: a width tried for a view that stays put would stick to its words.
        defer {
            if bounds.width > 0, box.size.width != bounds.width { box.size.width = bounds.width }
            box.widthTracksTextView = true
        }
        if box.size.width != width { box.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
        layout.ensureLayout(for: box)
        let used = layout.usedRect(for: box)
        return CGSize(width: min(width, used.maxX.rounded(.up)), height: used.maxY.rounded(.up))
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let storage = textStorage, let layout = layoutManager, let box = textContainer else { return }
        let all = NSRange(location: 0, length: storage.length)
        func bounds(_ r: NSRange) -> NSRect {
            layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: box)
        }
        // One bar for each quote, however many paragraphs or quotes inside it: neighbours that share a bar's x join.
        var bars: [(x: CGFloat, top: CGFloat, bottom: CGFloat, end: Int)] = []
        storage.enumerateAttribute(.mdQuoteBars, in: all) { value, r, _ in
            guard let xs = value as? [CGFloat] else { return }
            let b = bounds(r)
            for x in xs {
                if let i = bars.lastIndex(where: { $0.x == x && $0.end == r.location }) { bars[i].bottom = b.maxY; bars[i].end = NSMaxRange(r) }
                else { bars.append((x, b.minY, b.maxY, NSMaxRange(r))) }
            }
        }
        barColor.setFill()
        for b in bars { NSBezierPath(roundedRect: NSRect(x: b.x, y: b.top, width: 3, height: b.bottom - b.top), xRadius: 1.5, yRadius: 1.5).fill() }
        storage.enumerateAttribute(.mdRule, in: all) { value, r, _ in
            guard let x = value as? CGFloat else { return }
            ruleColor.setFill()
            NSRect(x: x, y: bounds(r).midY.rounded(), width: self.bounds.width - x, height: 1).fill(using: .sourceOver)
        }
    }

    // A selection goes when he clicks elsewhere, as a Text's does: otherwise every reply he touched keeps a grey one.
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { setSelectedRange(NSRange(location: selectedRange().location, length: 0)) }
        return ok
    }

    override func cancelOperation(_ sender: Any?) { nextResponder?.doCommand(by: #selector(cancelOperation(_:))) }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string, .rtf] }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let storage = textStorage, selectedRange().length > 0 else { return false }
        let copied = mdCopied(storage.attributedSubstring(from: selectedRange()))
        switch type {
        case .string: return pboard.setString(copied.string, forType: .string)
        case .rtf: return copied.rtf(from: NSRange(location: 0, length: copied.length), documentAttributes: [:]).map { pboard.setData($0, forType: .rtf) } ?? false
        default: return super.writeSelection(to: pboard, type: type) // Copy Link asks for a link's own types
        }
    }
}

struct MdFlow: NSViewRepresentable {
    let blocks: [MdBlock]
    let style: MdStyle

    final class Coordinator: NSObject, NSTextViewDelegate {
        var blocks: [MdBlock] = []
        var starts: [Int] = []
        var sizes: [CGFloat: CGSize] = [:]
        var metrics: [CGFloat] = []
        var open: OpenURLAction?

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL, let open else { return false }
            open(url)
            return true
        }

        /// Writes only from the first block that changed, so a reply streaming in is not laid out again from the top
        /// and a selection above the new words stays.
        func show(_ new: [MdBlock], style: MdStyle, in view: MdTextView) {
            let m = [style.size, style.lineSpacing, style.blockGap, style.codeSize] + style.headingScale
            guard new != blocks || m != metrics, let storage = view.textStorage else { return }
            var same = m == metrics ? zip(new, blocks).prefix { $0 == $1 }.count : 0
            same = max(0, same - 1) // the gap after a block belongs to it and depends on the next one
            let made = MdFlowText(new[same...], style: style)
            let at = same < starts.count ? starts[same] : 0
            let selected = view.selectedRange()
            storage.replaceCharacters(in: NSRange(location: at, length: storage.length - at), with: made.text)
            starts = Array(starts.prefix(same)) + made.starts.map { $0 + at }
            let a = min(selected.location, storage.length)
            view.setSelectedRange(NSRange(location: a, length: min(selected.length, storage.length - a)))
            (blocks, metrics, sizes) = (new, m, [:])
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MdTextView {
        let v = MdTextView.make()
        v.delegate = context.coordinator
        return v
    }

    func updateNSView(_ v: MdTextView, context: Context) {
        let c = context.coordinator
        c.open = context.environment.openURL
        guard c.blocks != blocks || c.metrics.isEmpty || c.metrics[0] != style.size else { return }
        v.barColor = NSColor(style.quoteBar)
        v.ruleColor = NSColor(style.tableLine)
        v.linkTextAttributes = [.foregroundColor: NSColor(style.link), .cursor: NSCursor.pointingHand]
        c.show(blocks, style: style, in: v)
        v.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MdTextView, context: Context) -> CGSize? {
        let width = min(max(proposal.width ?? 100_000, 1), 100_000)
        if let s = context.coordinator.sizes[width] { return s }
        let s = nsView.size(in: width)
        context.coordinator.sizes[width] = s
        return s
    }

    /// Where the first line sits, for a list marker drawn beside it.
    var firstAscent: CGFloat {
        if case .heading(let level, _)? = blocks.first { return NSFont.systemFont(ofSize: style.size * style.headingScale[min(max(level, 1), 6) - 1], weight: .semibold).ascender }
        return NSFont.systemFont(ofSize: style.size).ascender
    }
}
