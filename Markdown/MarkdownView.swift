import AppKit
import SwiftUI

// The one view for metis's words in every app: parses once (cached) and draws natively, or in a web view when the
// house-wide switch says web. Both renderers take their sizes and colours from the same MdStyle, so a look is
// changed in one place.

public enum MdRenderer: String, Sendable { case native, web }

/// How one leaf is lit while the voice reads it (see MdSpeech): already said, being said (the word's range in
/// the leaf's plain text), not yet said, or no speech at all.
public enum MdShade: Equatable, Sendable { case full, said, now(NSRange), ahead }

public struct MdStyle: Sendable {
    public var size: CGFloat
    public var lineSpacing: CGFloat
    public var blockGap: CGFloat
    public var headingScale: [CGFloat]          // h1…h6, times `size`
    public var codeSize: CGFloat
    public var codeBackground: Color
    public var quoteBar: Color
    public var tableLine: Color
    public var link: Color
    public var maxPictureHeight: CGFloat
    public var codeColors: [MdTokenKind: Color]

    public init(size: CGFloat, lineSpacing: CGFloat, blockGap: CGFloat, headingScale: [CGFloat] = [1.45, 1.25, 1.1, 1, 1, 1],
                codeSize: CGFloat, codeBackground: Color = Color.primary.opacity(0.07), quoteBar: Color = Color.primary.opacity(0.22),
                tableLine: Color = Color.primary.opacity(0.14), link: Color = .accentColor, maxPictureHeight: CGFloat,
                codeColors: [MdTokenKind: Color] = MdStyle.defaultCodeColors) {
        self.size = size; self.lineSpacing = lineSpacing; self.blockGap = blockGap; self.headingScale = headingScale
        self.codeSize = codeSize; self.codeBackground = codeBackground; self.quoteBar = quoteBar; self.tableLine = tableLine
        self.link = link; self.maxPictureHeight = maxPictureHeight; self.codeColors = codeColors
    }

    /// Chat bubbles (Noema's sidebar).
    public static let chat = MdStyle(size: 12.5, lineSpacing: 2, blockGap: 7, codeSize: 11.5, maxPictureHeight: 180)
    /// The bar's floating bubbles; multiply by chatScale with `.scaled(k)`.
    public static let card = MdStyle(size: 13, lineSpacing: 2, blockGap: 6, codeSize: 12, maxPictureHeight: 160)
    /// The metis window's pages.
    public static let page = MdStyle(size: 13.5, lineSpacing: 3, blockGap: 10, codeSize: 12.5, maxPictureHeight: 320)

    public func scaled(_ k: CGFloat) -> MdStyle {
        var s = self
        s.size *= k; s.lineSpacing *= k; s.blockGap *= k; s.codeSize *= k; s.maxPictureHeight *= k
        return s
    }

    public static let defaultCodeColors: [MdTokenKind: Color] = [
        .keyword: mdDynamic(light: (0.61, 0.13, 0.58), dark: (0.99, 0.37, 0.64)),
        .string: mdDynamic(light: (0.77, 0.10, 0.09), dark: (0.99, 0.42, 0.36)),
        .comment: mdDynamic(light: (0.42, 0.47, 0.52), dark: (0.50, 0.55, 0.60)),
        .number: mdDynamic(light: (0.11, 0.00, 0.81), dark: (0.82, 0.75, 0.41)),
        .type: mdDynamic(light: (0.04, 0.37, 0.47), dark: (0.36, 0.85, 1.00)),
    ]
}

/// A colour with a light and a dark value (r, g, b in 0…1).
public func mdDynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
    Color(nsColor: NSColor(name: nil) { a in
        let c = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
    })
}

/// The house-wide switch and picture setting, shared by every app through one defaults suite.
public enum MdSettings {
    nonisolated(unsafe) public static var defaults = UserDefaults(suiteName: "polycurio.shared") ?? .standard

    public static var renderer: MdRenderer {
        get { defaults.string(forKey: "mdRenderer").flatMap(MdRenderer.init(rawValue:)) ?? .native }
        set { defaults.set(newValue.rawValue, forKey: "mdRenderer") }
    }

    /// Whether pictures from web addresses load (on by default).
    public static var webPictures: Bool {
        get { defaults.object(forKey: "mdWebPictures") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "mdWebPictures") }
    }
}

/// Redraws views when the house-wide settings change, here or in another app (the suite is shared).
public final class MdLive: NSObject, ObservableObject {
    public static let shared = MdLive(defaults: MdSettings.defaults)
    private let defaults: UserDefaults
    private static let keys = ["mdRenderer", "mdWebPictures"]

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        super.init()
        for k in Self.keys { defaults.addObserver(self, forKeyPath: k, options: [.new], context: nil) }
    }

    deinit { for k in Self.keys { defaults.removeObserver(self, forKeyPath: k) } }

    public override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if Thread.isMainThread { objectWillChange.send() } else { DispatchQueue.main.async { self.objectWillChange.send() } }
    }
}

private struct MdRendererKey: EnvironmentKey {
    static let defaultValue: MdRenderer? = nil
}

extension EnvironmentValues {
    /// Forces one renderer for part of a window (the catalog's comparison); nil follows the house-wide setting.
    public var mdRenderer: MdRenderer? {
        get { self[MdRendererKey.self] }
        set { self[MdRendererKey.self] = newValue }
    }
}

/// The house-wide reply settings, for any app's Settings: one switch for metis, Noema and the rest.
public struct MdSettingsSection: View {
    @ObservedObject private var live = MdLive.shared
    public init() {}

    public var body: some View {
        SwiftUI.Section("Replies") {
            Picker("Draw replies", selection: Binding(get: { MdSettings.renderer }, set: { MdSettings.renderer = $0 })) {
                Text("Native (light)").tag(MdRenderer.native)
                Text("Web (exact)").tag(MdRenderer.web)
            }
            Toggle("Load pictures from the web", isOn: Binding(get: { MdSettings.webPictures }, set: { MdSettings.webPictures = $0 }))
            Text("One setting for metis and Noema. Web draws replies like the chat websites, using more memory.").note()
        }
    }
}

// MARK: - Parse cache

nonisolated(unsafe) var mdParseCount = 0
nonisolated(unsafe) private var mdCache: [String: [MdBlock]] = [:]
nonisolated(unsafe) private var mdCacheOrder: [String] = []
private let mdCacheLock = NSLock()

/// The blocks of a text, parsed once: the 64 most recently drawn texts are kept (a chat redraws the same replies often).
func mdBlocks(_ text: String) -> [MdBlock] {
    mdCacheLock.lock(); defer { mdCacheLock.unlock() }
    if let b = mdCache[text] {
        // Least recently used goes first: a reply streaming in (a new text per part) never pushes out the chat's others.
        if let i = mdCacheOrder.lastIndex(of: text) { mdCacheOrder.remove(at: i) }
        mdCacheOrder.append(text)
        return b
    }
    let b = parseMarkdown(text)
    mdParseCount += 1
    mdCache[text] = b
    mdCacheOrder.append(text)
    if mdCacheOrder.count > 64 { mdCache[mdCacheOrder.removeFirst()] = nil }
    return b
}

// MARK: - The view

public struct MarkdownView: View {
    let text: String
    let style: MdStyle
    let pictureBase: URL?
    let shade: ((Int) -> MdShade)?
    @Environment(\.mdRenderer) private var forced
    @Environment(\.mdAcross) private var across
    @ObservedObject private var live = MdLive.shared

    public init(_ text: String, style: MdStyle = .chat, pictureBase: URL? = nil, shade: ((Int) -> MdShade)? = nil) {
        self.text = text; self.style = style; self.pictureBase = pictureBase; self.shade = shade
    }

    public var body: some View {
        if (forced ?? MdSettings.renderer) == .web && shade == nil {
            MdWeb(text: text, style: style, base: pictureBase)
        } else {
            MdNative(blocks: mdBlocks(text), ctx: MdContext(style: style, base: pictureBase, shade: shade, across: across && shade == nil))
        }
    }
}
