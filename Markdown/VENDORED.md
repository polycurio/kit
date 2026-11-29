# Vendored in Kit/Markdown

Code and fonts copied in, each with its licence beside it. Update by replacing the files from the same source at a
newer version, re-applying the patches below, and running `./build.sh test` and `./build.sh catalog`.

| What | Version | Source | Licence | Where |
|---|---|---|---|---|
| SwiftMath (MathRender, MathBundle) | 1.7.3 (fa8244e) | github.com/mgriebling/SwiftMath | MIT (`SwiftMath/LICENSE`) | `SwiftMath/*.swift` |
| markdown-it (browser UMD build) | 15.0.3 | npm via jsDelivr, `dist/browser/markdown-it.umd.min.js` | MIT (`Resources/markdown/licenses/markdown-it-LICENSE`) | `Resources/markdown/markdown-it.min.js` (sha256 391f2aa638e75e6c…) |
| KaTeX (JS, CSS, woff2 fonts) | 0.19.1 | npm via jsDelivr, `dist/` | MIT (`Resources/markdown/licenses/katex-LICENSE`) | `Resources/markdown/katex.min.{js,css}` (sha256 fa140498b8cfc830…, 00e0b094171b07f5…), `fonts/*.woff2` |
| Prism (core + clike, markup, javascript, typescript, swift, python, go, bash, json, sql) | 1.30.0 | npm via jsDelivr, `components/*.min.js`, joined in that order | MIT (`Resources/markdown/licenses/prism-LICENSE`) | `Resources/markdown/prism.js` (sha256 3e7056e080f9dbd8…) |
| Latin Modern Math font + metrics | from SwiftMath 1.7.3 | same | GUST Font License (`Resources/mathFonts.bundle/GUST-FONT-LICENSE.txt`) | `Resources/mathFonts.bundle/latinmodern-math.{otf,plist}` |

## Patches

- SwiftMath: `Bundle.module.url(forResource: "mathFonts", withExtension: "bundle")` → `mdMathFontsURL()` (no SwiftPM
  here; see `MarkdownMath.swift`). Only the Latin Modern font ships; the other fonts SwiftMath names are not used.
- SwiftMath `MathFont.swift`: the `debugPrint` lines on font registration removed.
- KaTeX: only the `.woff2` fonts ship (WebKit reads them; the CSS's `.woff`/`.ttf` fallbacks are never fetched).
