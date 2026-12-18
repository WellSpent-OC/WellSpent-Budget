#!/bin/sh
# Checks that a built app, on any platform, holds none of the launch variables
# that only a test build reads. They are compiled out of a release, so nobody
# can turn on test behaviour by launching the app with one. Their names in the
# app mean a debug build, or a check left outside its #if DEBUG.
#
#   scripts/test-names-check.sh APP_OR_FOLDER [NAMES_FILE]
#
# The names come from scripts/test-only-names.txt, one per line, the one list
# release-check.sh (Mac and iPhone) and Linux/scripts/package.sh both read. A
# name added there is refused everywhere. It reads every file under the app,
# changes nothing, and prints one line for each name it finds.
set -eu

app="${1:?usage: scripts/test-names-check.sh APP_OR_FOLDER [NAMES_FILE]}"
names="${2:-$(dirname "$0")/test-only-names.txt}"
[ -e "$app" ] || { echo "test names check: nothing at $app" >&2; exit 1; }
[ -s "$names" ] || { echo "test names check: no list of names at $names" >&2; exit 1; }

found=0
while IFS= read -r variable; do
    [ -n "$variable" ] || continue
    if grep -r -a -q -F -- "$variable" "$app"; then
        echo "test names check: the app reads $variable, a test build's launch variable" >&2
        found=1
    fi
done < "$names"
exit "$found"
