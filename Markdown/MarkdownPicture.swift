import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Pictures in replies: any picture file on the Mac, and web pictures unless he turned them off. Each can be hidden
// (remembered), folding to a one-line chip.

public enum MdPictureSource: Equatable, Sendable { case file(URL), web(URL), link(String) }

/// Where a picture comes from: a file (absolute, `~/`, `file://`, or relative to `base`), a web address, or a link
/// when it can't be shown (missing file, not a picture, no base for a relative path, web pictures off).
public func mdPictureSource(_ src: String, base: URL?) -> MdPictureSource {
    if src.hasPrefix("http://") || src.hasPrefix("https://") {
        guard let u = URL(string: src), MdSettings.webPictures else { return .link(src) }
        return .web(u)
    }
    let url: URL
    let src = src.hasPrefix("file://") ? src : (src.removingPercentEncoding ?? src) // "my%20pic.png" is "my pic.png"
    if src.hasPrefix("file://"), let u = URL(string: src) { url = u }
    else if src.hasPrefix("~/") { url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(String(src.dropFirst(2))) }
    else if src.hasPrefix("/") { url = URL(fileURLWithPath: src) }
    else if let base { url = base.appendingPathComponent(src) }
    else { return .link(src) }
    let file = url.standardizedFileURL
    guard UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true,
          FileManager.default.fileExists(atPath: file.path) else { return .link(src) }
    return .file(file)
}

/// A picture's thumbnail, at most `maxPixels` on its long side; nil when the file is not a picture.
func mdThumbnail(_ url: URL, maxPixels: Int = 1200) -> NSImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else { return nil }
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                 kCGImageSourceCreateThumbnailWithTransform: true]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
}

/// A picture's thumbnail off the main thread: read from the file, or fetched (through the shared URL cache).
func mdLoadPicture(_ source: MdPictureSource) async -> NSImage? {
    switch source {
    case .file(let url):
        return await withCheckedContinuation { (k: CheckedContinuation<NSImage?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async { k.resume(returning: mdThumbnail(url)) }
        }
    case .web(let url):
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return await withCheckedContinuation { (k: CheckedContinuation<NSImage?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return k.resume(returning: nil) }
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1200,
                                             kCGImageSourceCreateThumbnailWithTransform: true]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return k.resume(returning: nil) }
                k.resume(returning: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
            }
        }
    case .link:
        return nil
    }
}

/// Pictures he hid, by their `src`, kept with the house-wide settings.
public enum MdHidden {
    /// One key however the path is written ("caf%C3%A9.png" or "café.png"), so both renderers agree.
    static func key(_ src: String) -> String { src.removingPercentEncoding ?? src }

    public static func isHidden(_ src: String) -> Bool {
        (MdSettings.defaults.stringArray(forKey: "mdHiddenPictures") ?? []).contains(key(src))
    }

    public static func set(_ src: String, hidden: Bool) {
        var all = MdSettings.defaults.stringArray(forKey: "mdHiddenPictures") ?? []
        let k = key(src)
        all.removeAll { key($0) == k }
        if hidden { all.append(k) }
        MdSettings.defaults.set(Array(all.suffix(500)), forKey: "mdHiddenPictures")
    }
}

struct MdPicture: View {
    let alt: String
    let src: String
    let ctx: MdContext
    @State private var hidden: Bool
    @State private var hovering = false
    @State private var thumb: NSImage?
    @State private var failed = false

    init(alt: String, src: String, ctx: MdContext) {
        self.alt = alt; self.src = src; self.ctx = ctx
        _hidden = State(initialValue: MdHidden.isHidden(src))
    }

    private var maxH: CGFloat { ctx.style.maxPictureHeight }

    var body: some View {
        let source = mdPictureSource(src, base: ctx.base)
        if case .link(let s) = source {
            link(s)
        } else if hidden {
            chip
        } else {
            picture(source)
        }
    }

    /// A shown picture: its own rounded corners, the hide button on its corner when hovered.
    private func framed(_ image: Image, ratio: CGFloat, maxWidth: CGFloat) -> some View {
        image.resizable().aspectRatio(ratio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button { set(hidden: true) } label: {
                    Image(systemName: "eye.slash").font(.system(size: 11, weight: .medium)).padding(6)
                        .background(Circle().fill(.ultraThinMaterial))
                }
                .buttonStyle(.plain).padding(6).help("Hide this picture").opacity(hovering ? 1 : 0)
            }
            .onHover { hovering = $0 }
            .frame(maxWidth: maxWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func picture(_ source: MdPictureSource) -> some View {
        Group {
            if let thumb, thumb.size.height > 0 {
                let ratio = thumb.size.width / thumb.size.height
                framed(Image(nsImage: thumb), ratio: ratio, maxWidth: min(thumb.size.width / 2, maxH * ratio))
            } else if failed {
                link(src)
            } else {
                placeholder
            }
        }
        .onTapGesture {
            switch source {
            case .file(let u), .web(let u): NSWorkspace.shared.open(u)
            case .link: break
            }
        }
        .task(id: src) {
            thumb = await mdLoadPicture(source)
            failed = thumb == nil
        }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ctx.style.codeBackground)
            .frame(width: maxH * 1.4, height: maxH * 0.75)
    }

    private func link(_ s: String) -> some View {
        Text(verbatim: alt.isEmpty ? s : alt).foregroundStyle(ctx.style.link).underline()
            .help(s)
            .onTapGesture {
                if let u = URL(string: s), u.scheme != nil { NSWorkspace.shared.open(u) }
            }
    }

    private var chip: some View {
        HStack(spacing: 6) {
            Image(systemName: "photo").foregroundStyle(.secondary)
            Text("Picture hidden").foregroundStyle(.secondary)
            Button("Show") { set(hidden: false) }.buttonStyle(.plain).foregroundStyle(ctx.style.link)
        }
        .font(.system(size: ctx.style.size * 0.9))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(ctx.style.codeBackground))
    }

    private func set(hidden h: Bool) {
        MdHidden.set(src, hidden: h)
        withAnimation(.easeOut(duration: 0.15)) { hidden = h }
    }
}
