#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Checks that README.md and docs/*.md still match the repo. It fails on:
# a backticked path or a relative link that does not exist, a `zig build <step>`
# that is not a build step, and a `ryoku-shell <command>` that the CLI does not
# know (the binary lists its words with `ryoku-shell commands`), and a
# docs/files.md that scripts/file-map.sh would write differently. Docs go stale without any error, so this turns stale text into a failure.
# Usage: scripts/check-docs.sh   (needs zig on PATH and a built zig-out/bin/ryoku-shell)
set -eu

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
cd "$repo_root"

# Paths under these folders are made by the build or the rig, so a fresh clone
# does not have them yet. They are not checked.
generated_pattern='^(zig-out/|dist/|\.zig-cache/|\.toolchain/|\.scratch/|\.rt/)'
# Files that the user's machine gets, not files in this repo (the shell's own
# config and the Mango session file it writes). Docs may name them.
external_names='shell.conf ryoku-shell.conf'
shell_binary=zig-out/bin/ryoku-shell

misses=0
checked=0

# Prints a miss for the doc $1 when the named item $2 is wrong.
report_miss() {
	echo "MISS $1: $2"
	misses=$((misses + 1))
}

# The one place that counts: runs the test "$@" (a function and its arguments)
# and reports the message $2 for the doc $1 when the test fails.
expect() {
	doc=$1
	message=$2
	shift 2
	checked=$((checked + 1))
	if "$@"; then
		return 0
	fi
	report_miss "$doc" "$message"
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

# True when the name $1 is one of the external names above.
# shellcheck disable=SC2329  # called through expect
is_external_name() {
	case " $external_names " in
	*" $1 "*) return 0 ;;
	*) return 1 ;;
	esac
}

# True when the path $1 exists. A name with a folder must exist where it says.
# A bare name must be a file or folder name somewhere in the repo, so
# `fit_text.zig` is found in src/text/. $repo_files lists what git knows, which
# also leaves out the zig cache and other ignored folders.
# shellcheck disable=SC2329  # called through expect
path_exists() {
	name=${1%/}
	if is_external_name "$name"; then
		return 0
	fi
	case "$name" in
	*/*) [ -e "$name" ] ;;
	*)
		escaped=$(printf '%s' "$name" | sed 's/\./\\./g')
		printf '%s\n' "$repo_files" | grep -q -E "(^|/)$escaped(/|\$)"
		;;
	esac
}

# True when the link target $2 exists; it is relative to the folder of doc $1.
# shellcheck disable=SC2329  # called through expect
link_exists() {
	[ -e "$(dirname "$1")/$2" ]
}

# True when the word $1 is a line of the list $2.
# shellcheck disable=SC2329  # called through expect
is_listed() {
	printf '%s\n' "$2" | grep -q -x -F "$1"
}

# Prints the relative link targets in file $1, without any #anchor.
relative_links() {
	grep -o -E '\]\([^)]*\)' "$1" | sed -e 's/^](//' -e 's/)$//' -e 's/#.*//' \
		| grep -v -E '^(https?:|mailto:)' | grep -v '^$' || true
}

# Prints the words that follow `ryoku-shell` in file $1, one per line. Only
# inline code spans and fenced code blocks count, so prose such as
# "ryoku-shell is the daemon" is not mistaken for a command.
ryoku_shell_commands() {
	# shellcheck disable=SC2016
	awk '
		/^```/ { in_fence = !in_fence; next }
		in_fence { print; next }
		{
			line = $0
			while (match(line, /`[^`]*`/)) {
				print substr(line, RSTART + 1, RLENGTH - 2)
				line = substr(line, RSTART + RLENGTH)
			}
		}
	' "$1" \
		| grep -o -E '(^|[^A-Za-z0-9./-])ryoku-shell [a-z][a-z-]*' \
		| sed -e 's/.*ryoku-shell //' || true
}

# Prints the build step names that doc $1 mentions after `zig build`.
zig_build_steps_in() {
	grep -o -E 'zig build [a-z][a-z0-9-]*' "$1" | sed -e 's/zig build //' || true
}

# Loads the build steps, the command words and the repo's file list. Fails
# early if one is missing, because an empty list would make every check fail
# for the wrong reason.
load_known_names() {
	if ! command -v zig >/dev/null 2>&1; then
		echo "FAIL: zig is not on PATH"
		exit 1
	fi
	if [ ! -x "$shell_binary" ]; then
		echo "FAIL: build first with zig build"
		exit 1
	fi
	steps=$(zig build -l | awk '/^  [a-z]/ { print $1 }')
	known=$("$shell_binary" commands)
	repo_files=$(git ls-files -co --exclude-standard)
	if [ -z "$steps" ] || [ -z "$known" ] || [ -z "$repo_files" ]; then
		echo "FAIL: could not read the build steps, the command words or the file list"
		exit 1
	fi
}

# Checks every reference in one doc file $1.
check_doc() {
	for path in $(backticked_paths "$1"); do
		expect "$1" "path $path does not exist" path_exists "$path"
	done
	for link in $(relative_links "$1"); do
		expect "$1" "link $link does not exist" link_exists "$1" "$link"
	done
	for command in $(ryoku_shell_commands "$1"); do
		expect "$1" "ryoku-shell $command is not a known command" is_listed "$command" "$known"
	done
	for step in $(zig_build_steps_in "$1"); do
		expect "$1" "zig build $step is not a build step" is_listed "$step" "$steps"
	done
}

load_known_names
for doc in README.md docs/*.md; do
	# The file map quotes the source files' header comments, whose paths are
	# relative to their own folder, so the reference checks do not fit it.
	# It is checked as a whole below instead.
	if [ "$doc" = docs/files.md ]; then
		continue
	fi
	check_doc "$doc"
done

# The file map is written by a script, so it goes stale whenever a file is
# added, removed or gets a new header comment.
checked=$((checked + 1))
if ! sh "$script_dir/file-map.sh" --check >/dev/null; then
	report_miss docs/files.md "out of date or missing a description; run scripts/file-map.sh"
fi

if [ "$misses" -eq 0 ]; then
	echo "PASS: $checked doc references checked (paths, links, commands, build steps)"
	exit 0
fi
echo "FAIL: $misses of $checked doc references are wrong"
exit 1
