import AppKit
import SwiftUI

// The kit's components, drawn into PNGs in light and dark without opening a window (like a Storybook page): look at a
// change here before it reaches the apps. Glass is drawn by the window server on screen, so it is not in here.   ./build.sh catalog  →  build/catalog/<page>-<light|dark>.png

@MainActor func write(_ view: some View, dark: Bool, _ out: String) {
    let h = NSHostingView(rootView: view.padding(.vertical, 8).background(Color(nsColor: .windowBackgroundColor)))
    h.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let size = h.fittingSize
    // AppKit draws some controls (the slider) only inside a window: one far off every screen, never shown.
    let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -30000, y: -30000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = h.appearance
    w.contentView = h
    h.layoutSubtreeIfNeeded()
    h.displayIfNeeded()
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    h.displayIgnoringOpacity(h.bounds, in: NSGraphicsContext.current!)
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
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

@main struct Catalog {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let dir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/catalog"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let pages: [(String, AnyView)] = [("status-rows", AnyView(StatusRows())), ("controls", AnyView(Controls()))]
        for (name, view) in pages {
            for dark in [false, true] { write(view, dark: dark, "\(dir)/\(name)-\(dark ? "dark" : "light").png") }
        }
        print("wrote \(pages.count * 2) pictures to \(dir)")
    }
}
