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
