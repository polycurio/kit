import CoreGraphics

/// A window's frame in the middle of a screen's usable area (below the menu bar, beside the Dock), whole points; a
/// window bigger than the area keeps its top on screen. AppKit's `center()` sits a window high, above the middle.
func centred(_ size: CGSize, in area: CGRect) -> CGRect {
    let x = (area.midX - size.width / 2).rounded()
    let y = min((area.midY - size.height / 2).rounded(), area.maxY - size.height)
    return CGRect(x: x, y: y, width: size.width, height: size.height)
}
