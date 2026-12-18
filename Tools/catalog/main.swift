import AppKit
import SwiftUI

// The kit's components, drawn into PNGs in light and dark without opening a window (like a Storybook page): look at a
// change here before it reaches the apps.   ./build.sh catalog  →  build/catalog/<page>-<light|dark>.png

@MainActor func write(_ view: some View, dark: Bool, _ out: String, wait: Double = 0.4) {
    let h = NSHostingView(rootView: view.padding(.vertical, 8).background(Color(nsColor: .windowBackgroundColor)))
    let size = h.fittingSize
    // In a real window far off every screen, captured as macOS composites it: controls and glass both show.
    let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -30000, y: -30000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.backgroundColor = .windowBackgroundColor
    w.contentView = h
    w.orderFrontRegardless()
    RunLoop.main.run(until: Date().addingTimeInterval(wait))
    Snapshot.write(w, to: out)
    w.orderOut(nil)
}

struct Page<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { Form { content() }.formStyle(.grouped).frame(width: 480).fixedSize(horizontal: false, vertical: true) }
}

struct StatusRows: View {
    var body: some View {
        Page {
            ForEach([("standard", StatusRowStyle.standard), ("iconLeading", .iconLeading), ("checklist", .checklist)], id: \.0) { name, style in
                Section(".\(name)") {
                    StatusRow("Screen Recording", detail: "Needed to capture at all.", granted: true) {}
                    StatusRow("Accessibility", detail: "Lets each capture keep the title of the window it was taken over.", granted: false) {}
                }
                .statusRowStyle(style)
            }
        }
    }
}

struct Controls: View {
    @State private var size = 0.4
    @State private var count = 12.0
    var body: some View {
        Page {
            Section("ShortcutRecorder") {
                HStack { Text("Capture"); Spacer(); ShortcutRecorder(combo: KeyCombo(keyCode: 7, modifiers: 768)) { _ in } }
                HStack { Text("Capture window"); Spacer(); ShortcutRecorder(combo: nil) { _ in } }
                HStack { Text("Open the shelf (withButtons)"); Spacer()
                    ShortcutRecorder(combo: KeyCombo(keyCode: 9, modifiers: 768), defaultCombo: KeyCombo(keyCode: 9, modifiers: 768), withButtons: true) { _ in } }
            }
            Section("NumberSlider, NumberBox, ResetButton") {
                HStack { Text("Size"); NumberSlider(value: $size, range: 0...1, step: 0.01, unit: "%", factor: 100, decimals: 0); ResetButton(isDefault: false) {} }
                HStack { Text("Keep"); Spacer(); NumberBox(value: $count, range: 1...60, step: 1, unit: "min", decimals: 0); ResetButton(isDefault: true) {} }
            }
        }
    }
}

struct Glass: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("glassPanel(), Box and BoxRow").note()
            Box(title: "Needs you", count: 2) {
                BoxRow { Text("Approve the release of Mneme 0.5") }
                BoxRow { Text("Answer: which voice for replies?") }
            }
            .frame(width: 440)
            Text("glassCapsule(), glassCapsule(tint:)").note()
            HStack {
                Label("Moved 3 items to the Trash", systemImage: "checkmark.circle").padding(.horizontal, 16).padding(.vertical, 10).glassCapsule()
                Text("Tinted").padding(.horizontal, 16).padding(.vertical, 10).glassCapsule(tint: Color.accentColor.opacity(0.25))
            }
            Text("glassButton(), glassButton(prominent: true)").note()
            HStack { Button("Not Now") {}.glassButton(); Button("Continue") {}.glassButton(prominent: true) }
        }
        .padding(20)
    }
}

/// Every Markdown fixture (Tests/markdown) as metis's replies are drawn, one column per fixture.
let mdFixtureNames = ["basics", "lists", "code", "tables", "math", "pictures", "quotes", "edge"]
func mdFixture(_ name: String) -> String { (try? String(contentsOfFile: "Tests/markdown/\(name).md", encoding: .utf8)) ?? "" }

struct MarkdownPage: View {
    let names: [String]
    var renderer: MdRenderer = .native
    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            ForEach(names, id: \.self) { n in
                VStack(alignment: .leading, spacing: 8) {
                    Text(n).note()
                    MarkdownView(mdFixture(n), style: .chat).frame(width: 320, alignment: .leading)
                }
            }
        }
        .environment(\.mdRenderer, renderer)
        .padding(20)
    }
}

/// Each fixture drawn natively and in the web renderer, side by side: every visible difference is a gap the native
/// renderer still has to close (listed in the README under "Native vs web").
struct MarkdownCompare: View {
    let names: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(names, id: \.self) { n in
                HStack(alignment: .top, spacing: 32) {
                    ForEach([MdRenderer.native, .web], id: \.self) { r in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(n) · \(r.rawValue)").note()
                            MarkdownView(mdFixture(n), style: .chat).frame(width: 320, alignment: .leading).environment(\.mdRenderer, r)
                        }
                    }
                }
            }
        }
        .padding(20)
    }
}

/// A picture drawn now, shown as a reply would show it, plus one he hid.
struct MarkdownPictures: View {
    let file: String = {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("catalog-picture.png")
        let img = NSImage(size: NSSize(width: 640, height: 400), flipped: false) { r in
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: r, angle: 30)
            return true
        }
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try? rep.representation(using: .png, properties: [:])?.write(to: url) }
        let hidden = url.deletingLastPathComponent().appendingPathComponent("catalog-hidden.png")
        try? FileManager.default.removeItem(at: hidden)
        try? FileManager.default.copyItem(at: url, to: hidden)
        MdHidden.set(hidden.path, hidden: true)
        return url.path
    }()
    var body: some View {
        MarkdownView("A picture from the Mac:\n\n![board](\(file))\n\nOne he hid:\n\n![hidden](\(file.replacingOccurrences(of: "catalog-picture", with: "catalog-hidden")))\n\nA missing one: ![gone](/nope/x.png)", style: .chat)
            .frame(width: 320, alignment: .leading).padding(20)
    }
}

@main struct Catalog {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        MdSettings.defaults = UserDefaults(suiteName: "kit.catalog") ?? .standard // never his real settings
        let dir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/catalog"
        // Only the pages whose names start with this (`./build.sh catalog tasks`); every page when none is given.
        let only = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let pages: [(String, AnyView)] = [("status-rows", AnyView(StatusRows())), ("controls", AnyView(Controls())), ("glass", AnyView(Glass())),
                                         ("markdown-native-1", AnyView(MarkdownPage(names: Array(mdFixtureNames.prefix(4))))),
                                         ("markdown-native-2", AnyView(MarkdownPage(names: Array(mdFixtureNames.suffix(4))))),
                                         ("markdown-across-1", AnyView(MarkdownPage(names: Array(mdFixtureNames.prefix(4))).mdSelectsAcross())),
                                         ("markdown-across-2", AnyView(MarkdownPage(names: Array(mdFixtureNames.suffix(4))).mdSelectsAcross())),
                                         ("markdown-pictures", AnyView(MarkdownPictures()))].filter { $0.0.hasPrefix(only) }
            + ("tasks".hasPrefix(only) || only.hasPrefix("tasks") ? taskPages().filter { $0.0.hasPrefix(only) } : [])
        for (name, view) in pages {
            for dark in [false, true] { write(view, dark: dark, "\(dir)/\(name)-\(dark ? "dark" : "light").png") }
        }
        guard only.isEmpty else { return print("wrote \(pages.count * 2) pictures to \(dir)") }
        let compare = stride(from: 0, to: mdFixtureNames.count, by: 2).map { Array(mdFixtureNames[$0..<min($0 + 2, mdFixtureNames.count)]) }
        for (i, names) in compare.enumerated() {
            for dark in [false, true] { write(MarkdownCompare(names: names), dark: dark, "\(dir)/markdown-compare-\(i + 1)-\(dark ? "dark" : "light").png", wait: 2.5) }
        }
        // Maths at 1x, as his external display shows it (thin strokes are where 1x breaks first).
        let r = ImageRenderer(content: MarkdownView(mdFixture("math"), style: .chat).frame(width: 320, alignment: .leading).padding(12)
            .background(Color.white).environment(\.colorScheme, .light))
        r.scale = 1
        if let cg = r.cgImage { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/markdown-math-1x.png")) }
        print("wrote \(pages.count * 2 + 1) pictures to \(dir)")
    }
}
