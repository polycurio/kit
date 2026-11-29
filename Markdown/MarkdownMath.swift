import AppKit
import SwiftUI

// Maths. Until SwiftMath is in, TeX shows in code style (also the fallback for TeX that doesn't parse).

func mdInlineMath(_ tex: String, ctx: MdContext) -> Text {
    Text(verbatim: tex).font(.system(size: ctx.style.codeSize, design: .monospaced))
}

struct MdMathBlock: View {
    let tex: String
    let style: MdStyle

    var body: some View {
        Text(verbatim: tex)
            .font(.system(size: style.codeSize, design: .monospaced))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .center)
    }
}
