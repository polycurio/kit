#!/bin/zsh
# Tests for scripts/leaks on throwaway folders. Run by ./build.sh test.
leaks=${0:A:h:h}/scripts/leaks
failed=0 passed=0
check() { local name=$1; shift; if "$@"; then (( passed++ )); print "  ok   Leaks: $name"; else (( failed++ )); print "  FAIL Leaks: $name"; fi; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/leaks.XXXXXX"); trap 'rm -rf $tmp' EXIT
print -l '# private words' acmecorp > $tmp/words; export LEAKS_WORDS=$tmp/words
fails() { ! one "$@"; }
one() { rm -rf $tmp/d && mkdir -p $tmp/d && print -r -- "$1" > $tmp/d/f.ts && $leaks $tmp/d 2>/dev/null; }

check 'should pass made-up paths, an SSH remote and plain code' one "const h = '/Users/h/work/repo'; const u = 'git@github.com:acme/x.git';"
check 'should fail a real home folder' fails "const p = '/Users/alice/work';"
check "should fail this Mac's user name" fails "const p = 'by $(whoami)';"
check 'should fail an email address' fails "const e = 'someone@example.org';"
check 'should fail a private word from the words file, in any case' fails "const r = 'AcmeCorp platform';"
check 'should pass when the words file is empty' env LEAKS_WORDS=/dev/null zsh -c "print ok > $tmp/e.ts; $leaks $tmp/e.ts"
check 'should fail something shaped like a token' fails "const t = 'sk-ant-abcdefghijkl';"
check 'should fail a private key block' fails "-----BEGIN OPENSSH PRIVATE KEY-----"
check 'should pass the real ts folder' $leaks

print "$passed passed, $failed failed"
(( failed == 0 ))
