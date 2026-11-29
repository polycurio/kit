import AppKit
import SwiftUI

// Pictures in replies.

struct MdPicture: View {
    let alt: String
    let src: String
    let ctx: MdContext

    var body: some View {
        Text(verbatim: alt.isEmpty ? src : alt).foregroundStyle(ctx.style.link)
    }
}
