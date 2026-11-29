import AppKit
import SwiftUI

// Code blocks: our own small highlighter (no library), a language label and a copy button.

public enum MdTokenKind: Hashable, Sendable { case plain, keyword, string, comment, number, type }

struct MdCodeBlock: View {
    let lang: String?
    let text: String
    let style: MdStyle

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: style.codeSize, design: .monospaced))
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(style.codeBackground))
    }
}
