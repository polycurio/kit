# kit

The Swift code the polycurio Mac apps (Mneme, Kenosis, Sema, Noema, Metis) share, and the one command that releases
them. Plain `swiftc`, no Xcode, no SwiftPM: an app links the kit as a git submodule at `Kit/` and its `build.sh`
compiles the kit files it needs together with its own, into one module.

| Folder | What | Imports |
|---|---|---|
| `Core/` | `SQLite.swift` (a small SQLite wrapper; `Database(path:readOnly:)` for reading another app's store), `KeyCombo.swift` (a shortcut, how it reads, `KeyCombo(event:)`), `Numbers.swift` (`stepped`, `nudge`), `Update.swift` (release manifest, signature and version checks, `UpdateApp`, `UpdatePref`), `Placement.swift` (`centred`: a window in the middle of a screen) | Foundation, SQLite3, Carbon, CryptoKit |
| `Content/` | `Days.swift` (`dayKey`, `dayStart`: a day runs 04:00 to 04:00), `ContentModel.swift` (the reel and rhythm logic of the content apps: `Reel`, `ContentSeries`, `ContentRhythm`, `contentFill`, `contentRows`, the review step, `parseIdeaText`) | Foundation |
| `App/` | `Hotkey.swift` (system-wide shortcut), `Updater.swift` (checks, downloads, verifies and installs updates), `UpdatesSection.swift` (the Settings section), `Windows.swift` (`centreOnPointerScreen`, `SettingsKey.watch` for ⌘, in an accessory app), `Log.swift` (`Log.say` to ~/Library/Logs/<App>/, off the main thread) | AppKit, SwiftUI |
| `UI/` | the UI library (below) | SwiftUI, AppKit, ServiceManagement |
| `Testing/` | `Harness.swift`, the plain test runner every app's tests use | Foundation |
| `scripts/` | `common.sh` (`sign`, `bundle`, `install_app` for build.sh), `release`, `sync`, `leaks` (fails when `ts/` holds a real home path, user name, email, a private word from `~/.config/polycurio/leak-words` (kept off this repo) or a token) | zsh |
| `ts/` | shared TypeScript for Bun tools (org/0008): `read/` (Claude chat readers) and `map/` (the code map; `baseline.ts` so far). No apps compile it; `bun test` inside, run by `./build.sh test`. Code only: no private paths or data | Bun (`bun:sqlite`, `node:fs`) |
| `Tools/sign-release/` | signs a release zip and writes its `update.json` | |

## Use it in an app

```zsh
git submodule add https://github.com/polycurio/kit.git Kit
```

In `build.sh`, after `FLAGS=(...)`:

```zsh
source Kit/scripts/common.sh
KIT=(Kit/Core/{SQLite,KeyCombo,Update,Placement}.swift Kit/App/{Hotkey,Updater,UpdatesSection,Windows,Log}.swift)   # only what the app uses
# app:   bundle build/App.app App local.app Resources/Info.plist $KIT ${KIT_UI:|KIT} Sources/Core/*.swift Sources/App/*.swift
# tests: swiftc ... -o build/tests Kit/Testing/Harness.swift $KIT Sources/Core/*.swift Tests/*.swift
```

Updates, in the app:

```swift
let updater = Updater(app: .polycurio(name: "Mneme", slug: "mneme", bundleID: "local.mneme"))
updater.isBusy = { /* true while a restart would interrupt */ false }
updater.start()
// Settings: UpdatesSection(updater: updater) inside a Form
```

Move an app to a newer kit: `git submodule update --remote Kit && ./build.sh test`, then commit `Kit`. Or move them
all: `scripts/sync [--push]` from the kit (below).

## The UI library (`UI/`)

Like a component package in web work: one place for the controls the apps share, each app compiling the same files.
An app adds `$KIT_UI` (from `common.sh`) to its app build; it is a glob, so a component added here reaches every app
with the next kit update and no app's `build.sh` changes.

| Web | Here |
|---|---|
| a component | a SwiftUI `View`: `ShortcutRecorder`, `NumberBox`, `NumberSlider`, `ResetButton`, `StatusRow`, `Box` + `BoxRow`, `PageScroll` + `Columns` |
| props | the view's init arguments (`StatusRow("Accessibility", detail: …, granted: ok) { ask() }`) |
| `children` / slots | `@ViewBuilder` arguments |
| CSS variables, a theme provider | `Tokens`: `Tokens.app` set once at launch, `.tokens { $0.ok = .mint }` for one part of a window |
| a style variant / render prop | `.statusRowStyle(.iconLeading)`; an app makes its own with `StatusRowStyle { row in … }` |
| a utility class | a view modifier: `.note()` (small grey text), `.pageFrame()`, `.glassPanel()`, `.glassSurface(shape)`, `.glassCapsule(tint:)`, `.glassShape(shape, tint:)`, `.glassButton()` |
| wrapping a library component | an app view that builds the kit's with its own settings (Mneme's `HotkeyRecorder`) |
| extending a type | `extension Tokens { var cardRadius: CGFloat { panelRadius - 4 } }`, in the app's own files |

See every component, light and dark, without running an app: `./build.sh catalog` draws them to `build/catalog/*.png`,
glass included. Look there first after changing a component. An app's own `--snapshot` mode uses the same
`Snapshot.write(window, to:)`: the window as macOS composites it, with no Screen Recording permission.

Also: `makeSettingsWindow(title:pages:size:)` with `SettingsPage(title, symbol, view)` (a toolbar of fixed or
fitted pages), and `LoginItem.isOn` / `LoginItem.set(_:)` for open at login.

Everything compiles into the app's own module, so an app can extend any kit type; it cannot have a file or a type of
the same name (the build says so). Kit code holds no app's names or rules: what differs between apps is an argument,
a token or a style.

## Move every app to the latest kit

```zsh
scripts/sync            # each app: Kit → origin/main, its check, commit "Kit: <subject>"
scripts/sync --push     # …and push
```

The apps are listed in `~/.config/polycurio/apps`, one root per line. An app not on `main` or with uncommitted
changes is skipped; one whose check fails keeps its old Kit. The check is `CHECK` in the app's `kit.conf`, or
`./build.sh test && ./build.sh app`.

## Release an app

From the app's root, with `kit.conf` there (`APP_NAME=Mneme APP_SLUG=mneme BUNDLE_ID=local.mneme`):

```zsh
Kit/scripts/release --dry-run 0.5 "What changed"   # build, sign, print the manifest; nothing leaves the Mac
Kit/scripts/release 0.5 "What changed"             # …then commit and tag, upload to homelab, swap update.json, push
```

To send someone an app: `https://updates.riddlelab.dev/<slug>` (for example `/mneme`) is a page that always offers
the latest release, checks they are on a Mac that can run it, and starts the download with the steps to open it.

The release key is `~/.config/polycurio/update-signing-key` (or `POLYCURIO_UPDATE_KEY`); its public half is
`UpdateApp.releaseKey`, compiled into every app. Releases are served by homelab (`polycurio/homelab`,
`services/updates`) at `https://updates.riddlelab.dev/<slug>/update.json` through a Cloudflare Tunnel.

## Tests

```zsh
./build.sh test
```

## Markdown (`Markdown/`, opt in with `$KIT_MD`)

metis's words in every app: one reader (`parseMarkdown`), one view (`MarkdownView(text, style:)`), drawn natively
by default or in a web view (markdown-it, KaTeX, Prism) when the house-wide switch (`MdSettings.renderer`, suite
`polycurio.shared`) says web. Both take their sizes and colours from `MdStyle` (`.chat`, `.card`, `.page`). Maths
natively through vendored SwiftMath (see `Markdown/VENDORED.md`). An app adds `$KIT_MD` to its build; `bundle()`
then ships `Markdown/Resources`. `./build.sh catalog` draws every fixture in `Tests/markdown` both ways
(`markdown-compare-*.png`).

## Tasks (`Tasks/`, opt in with `$KIT_TASKS`)

The task board metis core serves, for any app: `Board`, `BoardCard`, `TaskPage` and `GraphNode` mirror core's JSON (a missing
optional decodes to a default), `TasksSource` is the one-request protocol an app's socket implements, and `TasksStore` is
the observable store. It shows the cached board first, then the fresh one, and rewrites the cache. When metis isn't running
it keeps the board, sets `offline` and answers edits with "metis isn't running". Every edit remembers its inverse for
`undo()`. Bodies never carry an `id` key: the socket owns it. An app adds `$KIT_TASKS` to its build.

The views: `BoardView(store:open:)` (Now / Next / Later / Done with drag, the P0 warning, tomorrow's archive notice with Keep,
the month's report link, a profile menu and the Archive with Restore; one list under 560 pt wide), `NewTaskSheet` (title, a
date or Ongoing, priority) and `TaskPageView(store:graph:extraActions:)` (fields in a row, the description as Markdown edited
in place, the app's graph below; `TaskAction`s are the app's own buttons, such as "Open in ergon"). They need `$KIT_UI` and
`$KIT_MD` too. `./build.sh catalog tasks` draws them from made-up work, wide and narrow.

### Native vs web (gaps the native renderer still has)

Close each by making the compare pictures match; remove the line when they do.

- Table columns split the width evenly; the web sizes columns to their content.
- A picture inside a sentence shows as plain text (its alt); the web shows a link.
- List bullets and their gaps are a little smaller than the web's.
- Web display maths has more space above and below.
