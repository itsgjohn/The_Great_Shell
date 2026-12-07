#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks that README.md and docs/*.md still match the repo. It fails on:
# a backticked path or a relative link that does not exist, a `zig build <step>`
# that is not a build step, and a `ryoku-shell <command>` that the CLI does not
# know. Docs go stale without any error, so this turns stale text into a failure.
# Usage: scripts/check-docs.sh   (needs zig on PATH for the build-step check)
set -eu

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
cd "$repo_root"

# Paths under these folders are made by the build or the rig, so a fresh clone
# does not have them yet. They are not checked.
generated_pattern='^(zig-out/|\.scratch/|\.rt/)'
# The command word that the CLI takes on top of the daemon's commands
# (see the usage text in src/main.zig).
cli_only_commands='daemon preset install-session'
# Files that the user's machine gets, not files in this repo (the shell's own
# config and the Mango session file it writes). Docs may name them.
external_names='shell.conf ryoku-shell.conf'

misses=0
checked=0

# Prints a miss for the doc $1 when the named item $2 is wrong.
report_miss() {
	echo "MISS $1: $2"
	misses=$((misses + 1))
}

# Prints the backticked words in file $1 that look like repo paths: a folder
# path or a file name with a known extension. Absolute paths (they name the
# machine, not the repo) and the generated folders are left out.
backticked_paths() {
	# shellcheck disable=SC2016
	grep -o '`[^`]*`' "$1" | tr -d '`' \
		| grep -E '^[A-Za-z0-9._/-]+$' \
		| grep -E '/|\.(zig|sh|md|conf|service|txt|json|yml|png)$' \
		| grep -v -E '^/' \
		| grep -v -E "$generated_pattern" || true
}

# Prints the files and folders in the repo that have the name $1, leaving out
# git's folder, the generated folders and the zig cache.
find_by_name() {
	find . \( -path ./.git -o -path ./.scratch -o -path ./.rt -o -path ./zig-out -o -path ./.zig-cache \) -prune -o -name "$1" -print
}

# True when the name $1 is one of the external names above.
is_external_name() {
	case " $external_names " in
	*" $1 "*) return 0 ;;
	*) return 1 ;;
	esac
}

# True when the path $1 exists. A name with a folder must exist where it says.
# A bare name must exist somewhere in the repo, so `fit_text.zig` is found in
# src/text/.
path_exists() {
	case "$1" in
	*/*) [ -e "$1" ] ;;
	*) [ -n "$(find_by_name "$1")" ] ;;
	esac
}

# Prints the relative link targets in file $1, without any #anchor.
relative_links() {
	grep -o -E '\]\([^)]*\)' "$1" | sed -e 's/^](//' -e 's/)$//' -e 's/#.*//' \
		| grep -v -E '^(https?:|mailto:)' | grep -v '^$' || true
}

# Prints the words that follow `ryoku-shell` in file $1, one per line.
ryoku_shell_commands() {
	grep -o -E '(^|[^A-Za-z0-9./-])ryoku-shell [a-z][a-z-]*' "$1" \
		| sed -e 's/.*ryoku-shell //' || true
}

# Prints the daemon's command names (from the Command enum in src/ipc/protocol.zig)
# and the CLI-only words, one per line.
known_commands() {
	sed -n 's/^pub const Command = enum { \(.*\) };$/\1/p' src/ipc/protocol.zig \
		| tr ',' '\n' | tr -d ' '
	for word in $cli_only_commands; do
		printf '%s\n' "$word"
	done
}

# Prints the build step names that doc $1 mentions after `zig build`.
zig_build_steps_in() {
	grep -o -E 'zig build [a-z][a-z0-9-]*' "$1" | sed -e 's/zig build //' || true
}

# Checks the path $2 named in the doc $1. A trailing slash (`apply/`) is ignored.
check_path() {
	checked=$((checked + 1))
	name=${2%/}
	if is_external_name "$name" || path_exists "$name"; then
		return 0
	fi
	report_miss "$1" "path $2 does not exist"
}

# Checks the relative link $2 in the doc $1; it is relative to the doc's folder.
check_link() {
	checked=$((checked + 1))
	target="$(dirname "$1")/$2"
	if [ ! -e "$target" ]; then
		report_miss "$1" "link $2 does not exist"
	fi
}

# Checks that the command word $2 from the doc $1 is one the CLI knows.
check_command() {
	checked=$((checked + 1))
	if ! printf '%s\n' "$known" | grep -qx "$2"; then
		report_miss "$1" "ryoku-shell $2 is not a known command"
	fi
}

# Checks that the build step $2 named in the doc $1 is in `zig build -l`.
check_step() {
	checked=$((checked + 1))
	if ! printf '%s\n' "$steps" | grep -qx "$2"; then
		report_miss "$1" "zig build $2 is not a build step"
	fi
}

# Loads the build steps and the command names. Fails early if either is empty,
# because an empty list would make every check fail for the wrong reason.
load_known_names() {
	if ! command -v zig >/dev/null 2>&1; then
		echo "FAIL: zig is not on PATH"
		exit 1
	fi
	listing=$(zig build -l)
	steps=$(printf '%s\n' "$listing" | awk '/^  [a-z]/ { print $1 }')
	if ! grep -q '^pub const Command = enum' src/ipc/protocol.zig; then
		echo "FAIL: no Command enum in src/ipc/protocol.zig"
		exit 1
	fi
	known=$(known_commands)
	if [ -z "$steps" ] || [ -z "$known" ]; then
		echo "FAIL: could not read the build steps or the command names"
		exit 1
	fi
}

# Checks every reference in one doc file $1.
check_doc() {
	for path in $(backticked_paths "$1"); do
		check_path "$1" "$path"
	done
	for link in $(relative_links "$1"); do
		check_link "$1" "$link"
	done
	for command in $(ryoku_shell_commands "$1"); do
		check_command "$1" "$command"
	done
	for step in $(zig_build_steps_in "$1"); do
		check_step "$1" "$step"
	done
}

load_known_names
for doc in README.md docs/*.md; do
	check_doc "$doc"
done

if [ "$misses" -eq 0 ]; then
	echo "PASS: $checked doc references checked (paths, links, commands, build steps)"
	exit 0
fi
echo "FAIL: $misses of $checked doc references are wrong"
exit 1
