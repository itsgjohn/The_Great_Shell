#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks that every src/**/*.zig file with a `test` block is imported by
# src/test_modules.zig (Zig only runs the tests of files that a test imports) or
# named in the exclusion list below. Prints each missing file and exits 1.
# Usage: scripts/check-test-list.sh
set -eu

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
cd "$repo_root"

test_list=src/test_modules.zig

# Files with tests that are run some other way. One path per line, each with its reason.
# - src/dbus/dbus.zig and src/keyring/secret_exchange.zig are roots of their own
#   test modules in build/tools.zig, so `zig build test` already runs them.
# - src/test_modules.zig is the list itself and src/main.zig is the root of the
#   shell test module, so both run without being imported.
excluded_files='src/test_modules.zig
src/main.zig
src/dbus/dbus.zig
src/keyring/secret_exchange.zig'

listed=$(sed -n 's/.*@import("\([^"]*\.zig\)").*/src\/\1/p' "$test_list")
missing=0

# Listed on its own line, not inside the `for`, so that `set -e` stops the
# script when find fails: in a `for` list a failed command is ignored, the list
# is empty and the check would pass without checking anything.
zig_files=$(find src -name '*.zig')
if [ -z "$zig_files" ]; then
    echo "check-test-list: FAIL, found no .zig files under src/"
    exit 1
fi

for file in $(printf '%s\n' "$zig_files" | sort); do
    grep -Eq '^test( "|[ ]*\{)' "$file" || continue
    printf '%s\n' "$excluded_files" | grep -Fxq "$file" && continue
    printf '%s\n' "$listed" | grep -Fxq "$file" && continue
    echo "missing from $test_list: $file"
    missing=$((missing + 1))
done

if [ "$missing" -gt 0 ]; then
    echo "check-test-list: FAIL, $missing file(s) have tests that never run"
    exit 1
fi
echo "check-test-list: PASS"
