#!/bin/zsh
# Builds and runs the kit's own tests with swiftc (no Xcode or SwiftPM), at the oldest macOS any app targets.
#   ./build.sh test [filter]
#   ./build.sh catalog         every UI component drawn to build/catalog/*.png, light and dark
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
case "${1:-test}" in
  test)
    swiftc -swift-version 5 -target arm64-apple-macos14.0 -o build/tests Core/*.swift App/*.swift UI/*.swift Testing/*.swift Tests/*.swift
    ./build/tests "${@:2}"
    zsh Tests/release.zsh
    zsh Tests/sync.zsh
    ;;
  catalog)
    swiftc -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library -o build/catalog-tool UI/*.swift Core/{KeyCombo,Numbers}.swift Tools/catalog/main.swift
    ./build/catalog-tool build/catalog
    ;;
esac
