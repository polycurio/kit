import AppKit

/// Pictures of an app's own windows and views, for review without anyone at the screen (an app's `--snapshot`
/// mode, the kit's catalog).
@MainActor
enum Snapshot {
    private typealias WindowImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// The window as macOS composites it, glass included. Only this window is captured (by its own number), which
    /// needs no Screen Recording permission. `framing` keeps the frame and shadow macOS draws around it (default:
    /// the environment variable SNAPSHOT_FRAMING is set). Falls back to the view drawing itself.
    @discardableResult
    static func write(_ window: NSWindow, to path: String, framing: Bool = ProcessInfo.processInfo.environment["SNAPSHOT_FRAMING"] != nil) -> Bool {
        var data: Data?
        if let number = UInt32(exactly: window.windowNumber), number > 0,
           let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
            let create = unsafeBitCast(sym, to: WindowImage.self)
            // IncludingWindow (1 << 3); ImageBoundsIgnoreFraming (1 << 0) unless the frame is wanted.
            if let img = create(.null, 1 << 3, number, framing ? 0 : 1 << 0)?.takeRetainedValue(), img.width > 10 {
                data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
            }
        }
        if data == nil, let view = window.contentView?.superview ?? window.contentView, view.bounds.width > 0,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            data = rep.representation(using: .png, properties: [:])
        }
        return finish(data, path)
    }

    /// A view drawn by itself at `size`, never on screen. Glass does not show this way (macOS draws it on screen):
    /// put the view in a window and use `write(_ window:)` for that.
    @discardableResult
    static func write(_ view: NSView, size: CGSize, to path: String, appearance: NSAppearance? = NSAppearance(named: .darkAqua)) -> Bool {
        view.frame = CGRect(origin: .zero, size: size)
        view.appearance = appearance
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return finish(nil, path) }
        view.cacheDisplay(in: view.bounds, to: rep)
        return finish(rep.representation(using: .png, properties: [:]), path)
    }

    private static func finish(_ data: Data?, _ path: String) -> Bool {
        var ok = false
        if let data { ok = (try? data.write(to: URL(fileURLWithPath: path))) != nil }
        FileHandle.standardError.write("snapshot: \(ok ? path : "failed: " + path)\n".data(using: .utf8)!)
        return ok
    }
}
