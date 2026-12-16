# Shared by every app's build.sh (zsh): `source Kit/scripts/common.sh` from the app's root, after setting FLAGS.

# Ad-hoc signed with a requirement on the bundle id, not on this build's hash, so the permissions macOS grants
# (Accessibility, Screen Recording, Full Disk Access…) still apply after the next build.
# sign <app> <bundle id>
sign() { codesign --force --sign - --identifier "$2" --requirements "=designated => identifier \"$2\"" "$1" >/dev/null; }

# bundle <app path> <executable name> <bundle id> <plist> <sources...>   (compiles with "${FLAGS[@]}")
bundle() {
  local app=$1 exe=$2 id=$3 plist=$4; shift 4
  rm -rf "$app.tmp"
  mkdir -p "$app.tmp/Contents/MacOS" "$app.tmp/Contents/Resources"
  swiftc "${FLAGS[@]}" -parse-as-library -o "$app.tmp/Contents/MacOS/$exe" "$@"
  cp "$plist" "$app.tmp/Contents/Info.plist"
  [[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$app.tmp/Contents/Resources/"
  [[ " $* " == *" Kit/Markdown/"* ]] && md_resources "$app.tmp"
  sign "$app.tmp" "$id"
  rm -rf "$app" && mv "$app.tmp" "$app"
  echo "built $app"
}

# install_app <built app>: puts it in ~/Applications, replacing the old copy only once the new one is in place.
install_app() {
  local app=$1 name=${1:t}
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/$name.new"
  cp -R "$app" "$HOME/Applications/$name.new"
  rm -rf "$HOME/Applications/$name" && mv "$HOME/Applications/$name.new" "$HOME/Applications/$name"
  echo "installed ~/Applications/$name"
}

# version_newer <candidate> <current>: true when candidate is later, by the rule the apps use (versionIsNewer in
# Core/Update.swift): numbers part by part, a missing part is 0, so 0.5.0 is not newer than 0.5.
version_newer() {
  local -a a b; a=(${(s:.:)1}) b=(${(s:.:)2}); local i x y
  for (( i = 1; i <= ${#a} || i <= ${#b}; i++ )); do
    x=$(( 10#${a[i]:-0} )) y=$(( 10#${b[i]:-0} ))
    (( x != y )) && { (( x > y )); return; }
  done
  return 1
}

# The UI library and what it needs from Core. Compile it into the app target (not the tests, which have no UI):
#   bundle ... $KIT_UI <other kit files> Sources/...
# When the app's own list already has KeyCombo or Numbers (its tests use them), add only the rest: ${KIT_UI:|KIT}.
# A new file in Kit/UI comes with the next kit update; no app's build.sh has to change.
KIT_UI=(Kit/UI/*.swift Kit/Core/KeyCombo.swift Kit/Core/Numbers.swift)

# metis's replies drawn as Markdown (Kit/Markdown): only apps that show metis output opt in. Add $KIT_MD to the app
# build and run `md_resources <app bundle>` before signing, so the maths fonts and the web renderer's files ship.
KIT_MD=(Kit/Markdown/*.swift(N) Kit/Markdown/SwiftMath/*.swift(N))
md_resources() {
  [[ -d Kit/Markdown/Resources ]] && cp -R Kit/Markdown/Resources/. "$1/Contents/Resources/"
  return 0
}

# The task board's model, source protocol, store and views (Kit/Tasks: BoardView, NewTaskSheet, TaskPageView), for apps
# that show metis's task board. Add $KIT_TASKS to the app build together with $KIT_UI and $KIT_MD (the task page draws
# its description with MarkdownView, so run `md_resources` too); the app supplies a TasksSource (its socket) and a cache file.
KIT_TASKS=(Kit/Tasks/*.swift)
