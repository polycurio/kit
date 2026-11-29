# Vendored in Kit/Markdown

Code and fonts copied in, each with its licence beside it. Update by replacing the files from the same source at a
newer version, re-applying the patches below, and running `./build.sh test` and `./build.sh catalog`.

| What | Version | Source | Licence | Where |
|---|---|---|---|---|
| SwiftMath (MathRender, MathBundle) | 1.7.3 (fa8244e) | github.com/mgriebling/SwiftMath | MIT (`SwiftMath/LICENSE`) | `SwiftMath/*.swift` |
| Latin Modern Math font + metrics | from SwiftMath 1.7.3 | same | GUST Font License (`Resources/mathFonts.bundle/GUST-FONT-LICENSE.txt`) | `Resources/mathFonts.bundle/latinmodern-math.{otf,plist}` |

## Patches

- SwiftMath: `Bundle.module.url(forResource: "mathFonts", withExtension: "bundle")` → `mdMathFontsURL()` (no SwiftPM
  here; see `MarkdownMath.swift`). Only the Latin Modern font ships; the other fonts SwiftMath names are not used.
- SwiftMath `MathFont.swift`: the `debugPrint` lines on font registration removed.
