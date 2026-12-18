#!/bin/sh
# Tests scripts/test-names-check.sh with no build: a folder holding a test
# build's launch variable is refused, and named; a clean one passes; every name
# on the shared list is refused; and a name added to the list is refused too.
#
#   scripts/test-names-check-test.sh
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failed=0
check() {
    if [ "$1" = "$2" ]; then echo "pass: $3"; else echo "FAIL: $3: got [$1], wanted [$2]"; failed=1; fi
}
run() { code=0; "$root/scripts/test-names-check.sh" "$@" > "$tmp/out" 2>&1 || code=$?; }

mkdir -p "$tmp/release" "$tmp/debug/res"
printf 'WellSpent release build\nWELLSPENT_ENV is read here, which is not a test name\n' > "$tmp/release/app"

run "$tmp/release"
check "$code" 0 "a release build, with no test launch variable, passes"

for name in $(cat "$root/scripts/test-only-names.txt"); do
    printf 'binary bytes %s more bytes\n' "$name" > "$tmp/debug/res/app"
    run "$tmp/debug"
    check "$code" 1 "a build reading $name is refused"
    check "$(grep -c "reads $name," "$tmp/out")" 1 "and the name is said"
done

printf 'one\0two WELLSPENT_CLOCK_FILE\0three' > "$tmp/debug/res/app"
run "$tmp/debug"
check "$code" 1 "a name inside a binary file is found too"

printf 'WELLSPENT_NEW_TEST_NAME\n' > "$tmp/list"
printf 'x WELLSPENT_NEW_TEST_NAME x\n' > "$tmp/debug/res/app"
run "$tmp/debug" "$tmp/list"
check "$code" 1 "a name added to the list is refused"

run "$tmp/missing"
check "$code" 1 "a path that is not there stops it"
: > "$tmp/empty"
run "$tmp/release" "$tmp/empty"
check "$code" 1 "an empty list stops it, rather than passing everything"

exit "$failed"
