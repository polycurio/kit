#!/bin/zsh
# Tests for the release command's shell helpers. Run by ./build.sh test.
source "${0:A:h:h}/scripts/common.sh"
failed=0 passed=0
check() { local name=$1; shift; if "$@"; then (( passed++ )); print "  ok   Release: $name"; else (( failed++ )); print "  FAIL Release: $name"; fi; }
not() { ! "$@"; }
check "should call a later version newer, part by part as numbers" version_newer 0.10 0.9
check "should call a longer version newer when its extra part is above zero" version_newer 0.4.1 0.4
check "should not call 0.5.0 newer than 0.5, as the apps do not" not version_newer 0.5.0 0.5
check "should not call 0.04 newer than 0.4, as the apps do not" not version_newer 0.04 0.4
check "should not call an older version newer" not version_newer 0.3 0.4
check "should not call the same version newer" not version_newer 1.2 1.2
print "\n$passed passed, $failed failed"
(( failed == 0 ))
