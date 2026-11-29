import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// The web renderer: markdown-it + KaTeX + Prism in a WKWebView (all shipped in Resources/markdown, nothing fetched
// but web pictures). Behind the house-wide switch, and the yardstick the native renderer is measured against. Its
// look comes from the same MdStyle, written out as CSS variables.

// MARK: - Style as CSS

private func mdCSSColor(_ c: Color, dark: Bool) -> String {
    let ns = NSColor(c)
    var out = "transparent"
    (NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
        if let s = ns.usingColorSpace(.sRGB) {
            out = String(format: "rgba(%d, %d, %d, %.3f)", Int((s.redComponent * 255).rounded()), Int((s.greenComponent * 255).rounded()),
                         Int((s.blueComponent * 255).rounded()), s.alphaComponent)
        }
    }
    return out
}

private func mdPx(_ v: CGFloat) -> String { v == v.rounded() ? "\(Int(v))px" : "\(v)px" }
private func mdNum(_ v: CGFloat) -> String { v == v.rounded() ? "\(Int(v))" : "\(v)" }

/// Every MdStyle value as a CSS variable, for one appearance.
public func mdCSS(_ s: MdStyle, dark: Bool) -> String {
    var v: [(String, String)] = [
        ("size", mdPx(s.size)), ("line-spacing", mdPx(s.lineSpacing)), ("block-gap", mdPx(s.blockGap)),
        ("code-size", mdPx(s.codeSize)), ("max-picture", mdPx(s.maxPictureHeight)),
        ("code-bg", mdCSSColor(s.codeBackground, dark: dark)), ("quote-bar", mdCSSColor(s.quoteBar, dark: dark)),
        ("table-line", mdCSSColor(s.tableLine, dark: dark)), ("link", mdCSSColor(s.link, dark: dark)),
        ("text", mdCSSColor(.primary, dark: dark)), ("text-2", mdCSSColor(.secondary, dark: dark)),
        ("speaking", mdCSSColor(mdSpeakingBlue, dark: dark)),
    ]
    for (i, h) in s.headingScale.prefix(6).enumerated() { v.append(("h\(i + 1)", mdNum(h))) }
    for (kind, name) in [(MdTokenKind.keyword, "keyword"), (.string, "string"), (.comment, "comment"), (.number, "number"), (.type, "type")] {
        if let c = s.codeColors[kind] { v.append(("tok-\(name)", mdCSSColor(c, dark: dark))) }
    }
    return ":root{" + v.map { "--md-\($0.0):\($0.1);" }.joined() + "}"
}

/// The stylesheet for both appearances (the page follows the window's).
public func mdStyleSheet(_ s: MdStyle) -> String {
    mdCSS(s, dark: false) + "\n@media (prefers-color-scheme: dark){" + mdCSS(s, dark: true) + "}"
}

// MARK: - Local pictures

/// The file behind a `metis-file:///abs/path` address; nil unless it is a picture that exists.
func mdFileURL(_ url: URL) -> URL? {
    guard url.scheme == "metis-file" else { return nil }
    let file = URL(fileURLWithPath: url.path).standardizedFileURL
    guard UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true,
          FileManager.default.fileExists(atPath: file.path) else { return nil }
    return file
}

final class MdFileScheme: NSObject, WKURLSchemeHandler {
    static let shared = MdFileScheme()

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = mdFileURL(url), let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// MARK: - The view

func mdWebResources() -> URL? {
    if let u = Bundle.main.url(forResource: "markdown", withExtension: nil), FileManager.default.fileExists(atPath: u.appendingPathComponent("markdown.html").path) { return u }
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    for p in ["Markdown/Resources/markdown", "Kit/Markdown/Resources/markdown"] {
        let u = cwd.appendingPathComponent(p)
        if FileManager.default.fileExists(atPath: u.appendingPathComponent("markdown.html").path) { return u }
    }
    return nil
}

struct MdWeb: View {
    let text: String
    let style: MdStyle
    let base: URL?
    @State private var height: CGFloat = 0

    var body: some View {
        if mdWebResources() != nil {
            // Drawn natively until the page has laid the reply out, so there is never a blank bubble.
            ZStack(alignment: .topLeading) {
                MdWebView(text: text, style: style, base: base, height: $height)
                    .frame(height: max(height, 1))
                    .opacity(height > 0 ? 1 : 0)
                if height == 0 { MdNative(blocks: mdBlocks(text), ctx: MdContext(style: style, base: base, shade: nil)) }
            }
        } else {
            MdNative(blocks: mdBlocks(text), ctx: MdContext(style: style, base: base, shade: nil)) // not shipped: draw natively
        }
    }
}

private struct MdWebView: NSViewRepresentable {
    let text: String
    let style: MdStyle
    let base: URL?
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(MdFileScheme.shared, forURLScheme: "metis-file")
        config.userContentController.add(context.coordinator, name: "md")
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        if let dir = mdWebResources() { web.loadFileURL(dir.appendingPathComponent("markdown.html"), allowingReadAccessTo: dir) }
        context.coordinator.update(input())
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.height = $height
        context.coordinator.update(input())
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "md")
    }

    private func input() -> String {
        let o: [String: Any] = ["text": text, "css": mdStyleSheet(style), "home": FileManager.default.homeDirectoryForCurrentUser.path,
                                "base": base?.path ?? "", "webPictures": MdSettings.webPictures,
                                "hidden": MdSettings.defaults.stringArray(forKey: "mdHiddenPictures") ?? []]
        guard let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var height: Binding<CGFloat>
        weak var web: WKWebView?
        private var loaded = false
        private var pending: String?
        private var shown: String?
        private var lastDraw = Date.distantPast
        private var timer: Timer?

        init(height: Binding<CGFloat>) { self.height = height }

        /// Draws the input, at most every 100 ms while it keeps changing (a streaming reply).
        func update(_ input: String) {
            guard input != shown else { return }
            pending = input
            guard loaded else { return }
            let wait = 0.1 - Date().timeIntervalSince(lastDraw)
            if wait <= 0 { flush() } else if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in self?.timer = nil; self?.flush() }
            }
        }

        private func flush() {
            guard let p = pending, let web else { return }
            pending = nil
            shown = p
            lastDraw = Date()
            web.evaluateJavaScript("mdRender(\(p))")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true; flush() }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let u = action.request.url {
                let target = u.scheme == "metis-file" ? mdFileURL(u) : u
                if let target { NSWorkspace.shared.open(target) }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            if let h = body["height"] as? Double, abs(CGFloat(h) - height.wrappedValue) > 0.5 { height.wrappedValue = CGFloat(h) }
            if let src = body["hide"] as? String { MdHidden.set(src, hidden: true) }
            if let src = body["show"] as? String { MdHidden.set(src, hidden: false) }
        }
    }
}
