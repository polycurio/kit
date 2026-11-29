import AppKit
import SwiftUI

// Maths drawn natively with SwiftMath (vendored in SwiftMath/, Latin Modern Math font in Resources/). Pictures are
// template images, so they take the text's colour (dark mode, the dimmed words while the voice reads). TeX that
// doesn't parse shows as code, never an error.

/// Where the maths font lives: the app's Resources, or the kit's own folder for the tests and the catalog.
func mdMathFontsURL() -> URL? {
    if let u = Bundle.main.url(forResource: "mathFonts", withExtension: "bundle") { return u }
    let fm = FileManager.default
    let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
    for p in ["Markdown/Resources/mathFonts.bundle", "Kit/Markdown/Resources/mathFonts.bundle"] {
        let u = cwd.appendingPathComponent(p)
        if fm.fileExists(atPath: u.appendingPathComponent("latinmodern-math.otf").path) { return u }
    }
    return nil
}

struct MdMath {
    let image: NSImage
    let descent: CGFloat
}

nonisolated(unsafe) private var mdMathCache: [String: MdMath] = [:]
private let mdMathLock = NSLock()

/// TeX drawn at `size` points: the picture and how far it reaches below the baseline; nil when it doesn't parse.
func mdMathRender(_ tex: String, size: CGFloat, display: Bool) -> MdMath? {
    let key = "\(display ? "D" : "T")\(size)|\(tex)"
    mdMathLock.lock(); defer { mdMathLock.unlock() }
    if let m = mdMathCache[key] { return m }
    guard mdMathFontsURL() != nil, let font = MTFontManager.fontManager.latinModernFont(withSize: size) else { return nil }
    var error: NSError?
    guard let list = MTMathListBuilder.build(fromString: tex, error: &error), error == nil,
          let line = MTTypesetter.createLineForMathList(list, font: font, style: display ? .display : .text) else { return nil }
    line.textColor = .black
    let pad: CGFloat = 1
    let w = ceil(line.width + 2 * pad), h = ceil(line.ascent + line.descent + 2 * pad)
    guard w > 2 * pad else { return nil }
    line.position = CGPoint(x: pad, y: line.descent + pad)
    let image = NSImage(size: NSSize(width: w, height: h), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        ctx.saveGState()
        line.draw(ctx)
        ctx.restoreGState()
        return true
    }
    image.isTemplate = true
    let m = MdMath(image: image, descent: line.descent + pad)
    if mdMathCache.count > 300 { mdMathCache.removeAll() }
    mdMathCache[key] = m
    return m
}

/// TeX as a picture in one colour; nil when it doesn't parse.
func mdMathImage(_ tex: String, size: CGFloat, color: NSColor, display: Bool) -> NSImage? {
    guard let m = mdMathRender(tex, size: size, display: display) else { return nil }
    let out = NSImage(size: m.image.size, flipped: false) { r in
        m.image.draw(in: r)
        color.set()
        r.fill(using: .sourceAtop)
        return true
    }
    return out
}

/// Inline maths, set in the line on the text's baseline.
func mdInlineMath(_ tex: String, ctx: MdContext) -> Text {
    guard let m = mdMathRender(tex, size: ctx.style.size * 1.05, display: false) else {
        return Text(verbatim: tex).font(.system(size: ctx.style.codeSize, design: .monospaced))
    }
    return Text(Image(nsImage: m.image).renderingMode(.template)).baselineOffset(-m.descent)
}

struct MdMathBlock: View {
    let tex: String
    let style: MdStyle

    var body: some View {
        if let m = mdMathRender(tex, size: style.size * 1.15, display: true) {
            let image = Image(nsImage: m.image).renderingMode(.template).foregroundStyle(.primary)
            ViewThatFits(in: .horizontal) {
                image
                ScrollView(.horizontal, showsIndicators: false) { image }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, style.blockGap * 0.3)
        } else {
            Text(verbatim: tex)
                .font(.system(size: style.codeSize, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}
