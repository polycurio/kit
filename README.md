# kit

The Swift code the polycurio Mac apps (Mneme, Kenosis, Sema, Noema, Metis) share, and the one command that releases
them. Plain `swiftc`, no Xcode, no SwiftPM: an app links the kit as a git submodule at `Kit/` and its `build.sh`
compiles the kit files it needs together with its own, into one module.

| Folder | What | Imports |
|---|---|---|
| `Core/` | `SQLite.swift` (a small SQLite wrapper), `KeyCombo.swift` (a shortcut and how it reads), `Update.swift` (release manifest, signature and version checks, `UpdateApp`, `UpdatePref`), `Placement.swift` (`centred`: a window in the middle of a screen) | Foundation, SQLite3, Carbon, CryptoKit |
| `App/` | `Hotkey.swift` (system-wide shortcut), `Updater.swift` (checks, downloads, verifies and installs updates), `UpdatesSection.swift` (the Settings section), `Windows.swift` (`centreOnPointerScreen`, `SettingsKey.watch` for ⌘, in an accessory app), `Log.swift` (`Log.say` to ~/Library/Logs/<App>/, off the main thread) | AppKit, SwiftUI |
| `Testing/` | `Harness.swift`, the plain test runner every app's tests use | Foundation |
| `scripts/` | `common.sh` (`sign`, `bundle`, `install_app` for build.sh), `release` | zsh |
| `Tools/sign-release/` | signs a release zip and writes its `update.json` | |

## Use it in an app

```zsh
git submodule add https://github.com/polycurio/kit.git Kit
```

In `build.sh`, after `FLAGS=(...)`:

```zsh
source Kit/scripts/common.sh
KIT=(Kit/Core/{SQLite,KeyCombo,Update,Placement}.swift Kit/App/{Hotkey,Updater,UpdatesSection,Windows,Log}.swift)   # only what the app uses
# app:   bundle build/App.app App local.app Resources/Info.plist $KIT Sources/Core/*.swift Sources/App/*.swift
# tests: swiftc ... -o build/tests Kit/Testing/Harness.swift $KIT Sources/Core/*.swift Tests/*.swift
```

Updates, in the app:

```swift
let updater = Updater(app: .polycurio(name: "Mneme", slug: "mneme", bundleID: "local.mneme"))
updater.isBusy = { /* true while a restart would interrupt */ false }
updater.start()
// Settings: UpdatesSection(updater: updater) inside a Form
```

Move an app to a newer kit: `git submodule update --remote Kit && ./build.sh test`, then commit `Kit`.

## Release an app

From the app's root, with `kit.conf` there (`APP_NAME=Mneme APP_SLUG=mneme BUNDLE_ID=local.mneme`):

```zsh
Kit/scripts/release --dry-run 0.5 "What changed"   # build, sign, print the manifest; nothing leaves the Mac
Kit/scripts/release 0.5 "What changed"             # …then commit and tag, upload to homelab, swap update.json, push
```

The release key is `~/.config/polycurio/update-signing-key` (or `POLYCURIO_UPDATE_KEY`); its public half is
`UpdateApp.releaseKey`, compiled into every app. Releases are served by homelab (`polycurio/homelab`,
`services/updates`) at `https://updates.riddlelab.dev/<slug>/update.json` through a Cloudflare Tunnel.

## Tests

```zsh
./build.sh test
```
