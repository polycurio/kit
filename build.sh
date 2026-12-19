#!/bin/zsh
# Builds and runs the kit's own tests with swiftc (no Xcode or SwiftPM), at the oldest macOS any app targets,
# then the shared TypeScript tests in ts/ with bun.
#   ./build.sh test [filter]
#   ./build.sh catalog [page]  every UI component drawn to build/catalog/*.png, light and dark; only the pages whose
#                              names start with `page` when given (`./build.sh catalog tasks`)
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
case "${1:-test}" in
  test)
    swiftc -swift-version 5 -target arm64-apple-macos14.0 -o build/tests Core/*.swift App/*.swift UI/*.swift Tasks/*.swift Content/*.swift Markdown/*.swift(N) Markdown/SwiftMath/*.swift(N) Testing/*.swift Tests/*.swift
    ./build/tests "${@:2}"
    zsh Tests/release.zsh
    zsh Tests/sync.zsh
    zsh Tests/leaks.zsh
    scripts/leaks         # nothing private in shared TypeScript (org/0008)
    (cd ts && bun test)   # shared TypeScript (org/0008); the Swift build above never reads ts/
    bun test ./Tests/markdown-web.test.ts   # the web renderer's script, with the vendored libraries
    ;;
  catalog)
    swiftc -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library -o build/catalog-tool UI/*.swift Markdown/*.swift(N) Markdown/SwiftMath/*.swift(N) Core/{KeyCombo,Numbers}.swift Tasks/*.swift Tools/catalog/*.swift
    ./build/catalog-tool build/catalog "${@:2}"
    ;;
esac
