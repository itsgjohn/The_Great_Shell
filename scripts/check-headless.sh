#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Self-test of the headless rig: show a red background and check a screenshot pixel.
set -eu

test_colour='#ff0000'
expected_rgb='255 0 0'
# A binary PPM starts with three text lines: `P6`, "width height" and `255`.
ppm_header_lines=3
bytes_per_pixel=3
run_limit_seconds=60

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=

clean_up() {
	if [ -n "$work_dir" ]; then
		rm -rf "$work_dir"
	fi
}

fail() {
	echo "FAIL: $1"
	exit 1
}

# Prints the centre pixel of a binary PPM as "r g b".
read_centre_pixel() {
	header=$(head -n "$ppm_header_lines" "$1")
	# Command substitution drops the final newline, so count it back in.
	header_bytes=$(($(printf '%s' "$header" | wc -c) + 1))
	size=$(printf '%s\n' "$header" | sed -n 2p)
	width=${size% *}
	height=${size#* }
	centre_x=$((width / 2))
	centre_y=$((height / 2))
	offset=$((header_bytes + (centre_y * width + centre_x) * bytes_per_pixel))
	# `od` pads its numbers with spaces, so squeeze them to single ones.
	od -An -tu1 -j "$offset" -N "$bytes_per_pixel" "$1" |
		sed 's/^ *//; s/  */ /g'
}

trap clean_up EXIT
# Turn signals into a normal exit so the EXIT trap still cleans up.
trap 'exit 1' HUP INT TERM

# Inside the repo (`.rt`), never /tmp.
mkdir -p "$script_dir/../.rt"
work_dir=$(mktemp -d "$script_dir/../.rt/check.XXXXXX")
screenshot=$work_dir/screen.ppm

timeout "$run_limit_seconds" "$script_dir/headless-run.sh" -o "$screenshot" \
	-- swaybg -c "$test_colour" >/dev/null ||
	fail "the rig could not take a screenshot"

rgb=$(read_centre_pixel "$screenshot")
[ "$rgb" = "$expected_rgb" ] || fail "got $rgb"
echo PASS
