#!/bin/zsh
# Tests for scripts/sync on throwaway repos: a kit with two commits and apps that link it at the first. Run by
# ./build.sh test.
sync=${0:A:h:h}/scripts/sync
failed=0 passed=0
check() { local name=$1; shift; if "$@"; then (( passed++ )); print "  ok   Sync: $name"; else (( failed++ )); print "  FAIL Sync: $name"; fi; }
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
tmp=$(mktemp -d); trap 'rm -rf $tmp' EXIT
export TMPDIR=$tmp

git init -q -b main $tmp/kit && print one > $tmp/kit/a && git -C $tmp/kit add a && git -C $tmp/kit commit -q -m one
first=$(git -C $tmp/kit rev-parse HEAD)
# app <name> <build.sh body>: an app on main, its Kit at the kit's first commit
app() {
  git init -q -b main $tmp/$1
  git -C $tmp/$1 submodule add -q $tmp/kit Kit 2>/dev/null
  print -r -- "#!/bin/zsh
$2" > $tmp/$1/build.sh && chmod +x $tmp/$1/build.sh
  git -C $tmp/$1 add -A && git -C $tmp/$1 commit -q -m start
}
app good 'exit 0'
app bad '[[ $(cat Kit/a) == one ]]'
app busy 'exit 0'; print change >> $tmp/busy/build.sh
app branch 'exit 0'; git -C $tmp/branch checkout -q -b other
print two > $tmp/kit/a && git -C $tmp/kit commit -q -am "two: the fix"
second=$(git -C $tmp/kit rev-parse HEAD)

out=$($sync $tmp/good $tmp/bad $tmp/busy $tmp/branch 2>&1)
check "should move an app whose check passes and commit the new Kit" \
  test "$(git -C $tmp/good/Kit rev-parse HEAD)" = $second -a "$(git -C $tmp/good log -1 --format=%s)" = "Kit: two: the fix"
check "should leave the app clean after committing" test -z "$(git -C $tmp/good status --porcelain)"
check "should put Kit back and commit nothing when the check fails" \
  test "$(git -C $tmp/bad/Kit rev-parse HEAD)" = $first -a "$(git -C $tmp/bad log -1 --format=%s)" = start
check "should skip an app with uncommitted changes" test "$(git -C $tmp/busy/Kit rev-parse HEAD)" = $first
check "should skip an app that is not on main" test "$(git -C $tmp/branch/Kit rev-parse HEAD)" = $first
check "should report every app" test "$(print -r -- $out | grep -cE '^(good|bad|busy|branch): ')" = 4
out=$($sync $tmp/good 2>&1)
check "should say up to date when Kit is already at the kit's main" test "$(print -r -- $out | tail -1)" = "good: up to date"

print "\n$passed passed, $failed failed"
(( failed == 0 ))
