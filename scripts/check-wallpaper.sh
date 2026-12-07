#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the wallpaper: PNG, JPEG and WebP draw; each fill mode
# places the picture right; `wallpaper set` changes it live, is remembered
# across a restart and can target one output; a bad file keeps the old
# picture; a new picture crossfades when animation is on; with `retheme` the
# colours file is written and the bar repaints; a disabled wallpaper draws
# nothing. The test pictures are made at check time by `zig build
# make-test-image` (no downloads, nothing stored).
set -eu

# Two-colour picture: left half red, right half blue.
red_rgb='224 32 32'
blue_rgb='32 32 224'
green_rgb='32 192 32'
solid_rgb='23 22 29'
rig_background_rgb='0 0 0'
picture_width=64
picture_height=32
output_width=1280
# Below the bar (rows 0..35) and well inside the output.
probe_y=300
left_x=100
right_x=1180
# JPEG is lossy; each channel may be off by this much.
jpeg_tolerance=24

start_wait_seconds=3
step_seconds=2
rig_extra_seconds=15

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

make_image=$script_dir/../zig-out/bin/make-test-image

shoot() {
	grim -t ppm "$CHECK_DIR/$1.ppm"
}

# Usage: ws words...   (the client side of the IPC)
# Prints what the client said, then `status <exit code>`: the client prints
# nothing on success and an error text on failure.
ws() {
	status=0
	"$shell_binary" wallpaper "$@" 2>&1 || status=$?
	echo "status $status"
}

reload_shell() {
	"$shell_binary" reload >/dev/null 2>&1 || true
	sleep "$step_seconds"
}

# Usage: write_config extra_lines...
write_config() {
	printf '%s\n' "$@" >"$CHECK_CONF.new"
	mv "$CHECK_CONF.new" "$CHECK_CONF"
}

# Usage: start_daemon log_suffix
start_daemon() {
	"$shell_binary" daemon 2>"$CHECK_LOG$1" &
	daemon_pid=$!
	sleep "$start_wait_seconds"
}

stop_daemon() {
	kill "$daemon_pid" 2>/dev/null || true
	wait "$daemon_pid" 2>/dev/null || true
	sleep 1
}

# Usage: expect_at description file x y rgb
expect_at() {
	shot=$2
	expect_pixel "$1" "$3" "$4" "$5"
}

# Usage: expect_near description file x y rgb tolerance
expect_near() {
	got=$(read_pixel "$2" "$3" "$4")
	if printf '%s\n%s\n' "$got" "$5" | awk -v tol="$6" '
		NR == 1 { r = $1; g = $2; b = $3 }
		NR == 2 { dr = r - $1; dg = g - $2; db = b - $3
			if (dr < 0) dr = -dr; if (dg < 0) dg = -dg; if (db < 0) db = -db
			exit !(dr <= tol && dg <= tol && db <= tol) }'; then
		report ok "$1"
	else
		report bad "$1" "got $got, wanted about $5"
	fi
}

# Usage: expect_different description file_a file_b
expect_different() {
	if cmp -s "$2" "$3"; then
		report bad "$1" "the screenshots are equal"
	else
		report ok "$1"
	fi
}

action_formats() {
	start_daemon ''
	shoot png
	ws set "$IMAGES/t.jpeg" >/dev/null
	sleep "$step_seconds"
	shoot jpeg
	ws set "$IMAGES/t.webp" >/dev/null
	sleep "$step_seconds"
	shoot webp
}

action_fills() {
	start_daemon ''
	for fill in cover contain center tile stretch; do
		write_config '[wallpaper]' 'enabled = true' "path = $IMAGES/t.png" "fill = $fill"
		reload_shell
		shoot "fill-$fill"
	done
}

action_live() {
	write_config '[wallpaper]' 'enabled = true' 'fill = stretch'
	start_daemon ''
	shoot before
	ws set "$IMAGES/t.png" >"$CHECK_DIR/set-reply.txt"
	sleep "$step_seconds"
	shoot after
	stop_daemon
	start_daemon .restart
	shoot restarted
	ws get >"$CHECK_DIR/get.txt"
}

action_outputs() {
	swaymsg -s "$(echo "$XDG_RUNTIME_DIR"/sway-ipc.*.sock)" create_output >/dev/null 2>&1 || true
	start_daemon ''
	ws set "$IMAGES/t.png" >/dev/null
	sleep "$step_seconds"
	ws set "$IMAGES/green.png" HEADLESS-1 >"$CHECK_DIR/set-reply.txt"
	sleep "$step_seconds"
	shoot outputs
	ws get HEADLESS-1 >"$CHECK_DIR/get-one.txt"
	ws get HEADLESS-2 >"$CHECK_DIR/get-two.txt"
	ws set "$IMAGES/green.png" NO-SUCH-OUTPUT >"$CHECK_DIR/set-nowhere.txt"
}

action_badfile() {
	start_daemon ''
	ws set "$IMAGES/t.png" >/dev/null
	sleep "$step_seconds"
	shoot good
	ws set "$IMAGES/bad.png" >"$CHECK_DIR/bad-reply.txt"
	ws set "$IMAGES/missing.png" >"$CHECK_DIR/missing-reply.txt"
	sleep "$step_seconds"
	shoot after_bad
	ws get >"$CHECK_DIR/get.txt"
}

action_disabled() {
	start_daemon ''
	shoot disabled
	ws set "$IMAGES/t.png" >"$CHECK_DIR/set-reply.txt"
}

# Runs inside the rig: the daemon, then the named action.
wallpaper_session() {
	begin_session
	"action_$CHECK_ACTION"
	stop_daemon
}

# Usage: run_case name action config_lines...
# Leaves screenshots and answers in $CHECK_DIR, daemon logs in $log.
run_case() {
	case_dir=$work_dir/$1
	mkdir -p "$case_dir/ryoku"
	CHECK_DIR=$case_dir
	CHECK_ACTION=$2
	shift 2
	CHECK_CONF=$case_dir/ryoku/shell.conf
	CHECK_LOG=$case_dir/daemon.log
	log=$CHECK_LOG
	printf '%s\n' "$@" >"$CHECK_CONF"
	# HOME, state and cache stay in the case folder, so nothing outside the
	# repo is read or written (matugen reads its config from there).
	HOME=$case_dir XDG_CONFIG_HOME=$case_dir XDG_STATE_HOME=$case_dir/state XDG_CACHE_HOME=$case_dir/cache \
		CHECK_DIR=$CHECK_DIR CHECK_ACTION=$CHECK_ACTION CHECK_CONF=$CHECK_CONF CHECK_LOG=$CHECK_LOG \
		IMAGES=$IMAGES CHECK_BUS_PIDS="$work_dir/bus.pids" \
		"$script_dir/headless-run.sh" -o "$case_dir/rig.ppm" -w "$case_settle_seconds" \
		-t $((case_settle_seconds + rig_extra_seconds)) -- "$0" --session >"$case_dir/rig.log" 2>&1 || {
		echo "rig failed for case $1" >&2
		tail -n 5 "$case_dir/rig.log" >&2
	}
	kill_recorded_buses
}

make_images() {
	IMAGES=$work_dir/images
	mkdir -p "$IMAGES"
	"$make_image" png "$IMAGES/t.png" "$picture_width" "$picture_height" e02020 2020e0
	"$make_image" jpeg "$IMAGES/t.jpeg" "$picture_width" "$picture_height" e02020 2020e0
	"$make_image" webp "$IMAGES/t.webp" "$picture_width" "$picture_height" e02020 2020e0
	"$make_image" png "$IMAGES/green.png" 8 8 20c020 20c020
	"$make_image" png "$IMAGES/orange.png" 32 32 e07020 e07020
	printf '\211PNG\r\n\032\nthis is not a picture' >"$IMAGES/bad.png"
}

case_formats() {
	case_settle_seconds=$((start_wait_seconds + 2 * step_seconds + 6))
	run_case formats formats '[wallpaper]' 'enabled = true' "path = $IMAGES/t.png" 'fill = stretch'
	expect_at "a PNG draws (left)" "$CHECK_DIR/png.ppm" "$left_x" "$probe_y" "$red_rgb"
	expect_at "a PNG draws (right)" "$CHECK_DIR/png.ppm" "$right_x" "$probe_y" "$blue_rgb"
	expect_near "a JPEG draws (left)" "$CHECK_DIR/jpeg.ppm" "$left_x" "$probe_y" "$red_rgb" "$jpeg_tolerance"
	expect_near "a JPEG draws (right)" "$CHECK_DIR/jpeg.ppm" "$right_x" "$probe_y" "$blue_rgb" "$jpeg_tolerance"
	expect_at "a WebP draws (left)" "$CHECK_DIR/webp.ppm" "$left_x" "$probe_y" "$red_rgb"
	expect_at "a WebP draws (right)" "$CHECK_DIR/webp.ppm" "$right_x" "$probe_y" "$blue_rgb"
	expect_log_lines "the set picture is logged" "wallpaper: .*t.webp on HEADLESS-1" 1
}

case_fills() {
	case_settle_seconds=$((start_wait_seconds + 5 * step_seconds + 6))
	run_case fills fills '[wallpaper]' 'enabled = true'
	shot_of() { echo "$CHECK_DIR/fill-$1.ppm"; }
	# cover: 64x32 scaled to 1440x720, cut at the sides; split stays at the middle.
	expect_at "cover fills the left" "$(shot_of cover)" "$left_x" "$probe_y" "$red_rgb"
	expect_at "cover fills the right" "$(shot_of cover)" "$right_x" "$probe_y" "$blue_rgb"
	expect_at "cover reaches the bottom" "$(shot_of cover)" "$left_x" 700 "$red_rgb"
	# contain: 1280x640 with 40 rows of background above and below.
	expect_at "contain keeps the picture inside" "$(shot_of contain)" "$left_x" "$probe_y" "$red_rgb"
	expect_at "contain leaves background below" "$(shot_of contain)" "$left_x" 700 "$solid_rgb"
	expect_at "contain leaves background above" "$(shot_of contain)" "$left_x" 38 "$solid_rgb"
	# center: 64x32 at (608, 344).
	expect_at "center leaves the left empty" "$(shot_of center)" "$left_x" "$probe_y" "$solid_rgb"
	expect_at "center puts red left of the middle" "$(shot_of center)" 620 360 "$red_rgb"
	expect_at "center puts blue right of the middle" "$(shot_of center)" 660 360 "$blue_rgb"
	expect_at "center leaves the right empty" "$(shot_of center)" 700 360 "$solid_rgb"
	# tile: repeats every 64 pixels from the top left corner.
	expect_at "tile starts with red" "$(shot_of tile)" 10 200 "$red_rgb"
	expect_at "tile has blue in its first tile" "$(shot_of tile)" 40 200 "$blue_rgb"
	expect_at "tile repeats red" "$(shot_of tile)" 74 200 "$red_rgb"
	expect_at "tile repeats blue" "$(shot_of tile)" 104 200 "$blue_rgb"
	expect_at "stretch fills the left" "$(shot_of stretch)" "$left_x" "$probe_y" "$red_rgb"
	expect_at "stretch fills the right" "$(shot_of stretch)" "$right_x" "$probe_y" "$blue_rgb"
}

case_live() {
	case_settle_seconds=$((2 * start_wait_seconds + 2 * step_seconds + 6))
	run_case live live '[wallpaper]' 'enabled = true'
	expect_at "without a picture the surface colour shows" "$CHECK_DIR/before.ppm" "$left_x" "$probe_y" "$solid_rgb"
	expect_at "wallpaper set changes it live (left)" "$CHECK_DIR/after.ppm" "$left_x" "$probe_y" "$red_rgb"
	expect_at "wallpaper set changes it live (right)" "$CHECK_DIR/after.ppm" "$right_x" "$probe_y" "$blue_rgb"
	if grep -q '^status 0' "$CHECK_DIR/set-reply.txt"; then
		report ok "wallpaper set answers ok"
	else
		report bad "wallpaper set answers ok" "$(head -n 1 "$CHECK_DIR/set-reply.txt")"
	fi
	expect_at "the choice survives a restart (left)" "$CHECK_DIR/restarted.ppm" "$left_x" "$probe_y" "$red_rgb"
	expect_at "the choice survives a restart (right)" "$CHECK_DIR/restarted.ppm" "$right_x" "$probe_y" "$blue_rgb"
	if grep -q 't.png' "$CHECK_DIR/get.txt"; then
		report ok "wallpaper get names the remembered picture"
	else
		report bad "wallpaper get names the remembered picture" "$(head -n 1 "$CHECK_DIR/get.txt")"
	fi
}

case_outputs() {
	case_settle_seconds=$((start_wait_seconds + 2 * step_seconds + 8))
	run_case outputs outputs '[wallpaper]' 'enabled = true' 'fill = stretch'
	second=$((output_width + left_x))
	second_right=$((output_width + right_x))
	expect_at "the chosen output shows its own picture" "$CHECK_DIR/outputs.ppm" "$left_x" "$probe_y" "$green_rgb"
	expect_at "the other output keeps the shared picture (left)" "$CHECK_DIR/outputs.ppm" "$second" "$probe_y" "$red_rgb"
	expect_at "the other output keeps the shared picture (right)" "$CHECK_DIR/outputs.ppm" "$second_right" "$probe_y" "$blue_rgb"
	if grep -q 'green.png' "$CHECK_DIR/get-one.txt" && grep -q 't.png' "$CHECK_DIR/get-two.txt"; then
		report ok "wallpaper get answers per output"
	else
		report bad "wallpaper get answers per output" "$(head -n 1 "$CHECK_DIR/get-one.txt") / $(head -n 1 "$CHECK_DIR/get-two.txt")"
	fi
	if grep -q '^status [1-9]' "$CHECK_DIR/set-nowhere.txt"; then
		report ok "an unknown output is refused"
	else
		report bad "an unknown output is refused" "$(head -n 1 "$CHECK_DIR/set-nowhere.txt")"
	fi
}

case_badfile() {
	case_settle_seconds=$((start_wait_seconds + 2 * step_seconds + 6))
	run_case badfile badfile '[wallpaper]' 'enabled = true' 'fill = stretch'
	expect_at "the good picture draws first" "$CHECK_DIR/good.ppm" "$left_x" "$probe_y" "$red_rgb"
	if cmp -s "$CHECK_DIR/good.ppm" "$CHECK_DIR/after_bad.ppm"; then
		report ok "a corrupt file keeps the previous pixels"
	else
		report bad "a corrupt file keeps the previous pixels" "the screenshot changed"
	fi
	expect_log_lines "a corrupt file is logged" 'wallpaper: cannot load .*bad.png' 1
	expect_log_lines "a missing file is logged" 'wallpaper: cannot load .*missing.png' 1
	if grep -q '^status [1-9]' "$CHECK_DIR/bad-reply.txt" && grep -q '^status [1-9]' "$CHECK_DIR/missing-reply.txt"; then
		report ok "bad files are answered with an error"
	else
		report bad "bad files are answered with an error" "$(head -n 1 "$CHECK_DIR/bad-reply.txt")"
	fi
	if grep -q 't.png' "$CHECK_DIR/get.txt"; then
		report ok "the bad file is not remembered"
	else
		report bad "the bad file is not remembered" "$(head -n 1 "$CHECK_DIR/get.txt")"
	fi
}

case_disabled() {
	case_settle_seconds=$((start_wait_seconds + step_seconds + 6))
	run_case disabled disabled '[wallpaper]' 'enabled = false' "path = $IMAGES/t.png"
	expect_at "a disabled wallpaper draws nothing" "$CHECK_DIR/disabled.ppm" "$left_x" "$probe_y" "$rig_background_rgb"
	expect_log_lines "a disabled wallpaper logs nothing" 'wallpaper:' 0
	if grep -q '^status [1-9]' "$CHECK_DIR/set-reply.txt"; then
		report ok "wallpaper set says the wallpaper is off"
	else
		report bad "wallpaper set says the wallpaper is off" "$(head -n 1 "$CHECK_DIR/set-reply.txt")"
	fi
}

# shellcheck source=scripts/wallpaper/retheme.sh
. "$script_dir/wallpaper/retheme.sh"
# shellcheck source=scripts/wallpaper/fade.sh
. "$script_dir/wallpaper/fade.sh"

if [ "${1:-}" = --session ]; then
	wallpaper_session
	exit 0
fi

begin_check wallpaper
[ -x "$make_image" ] || {
	echo "FAIL: build the picture writer first with zig build make-test-image"
	exit 1
}
make_images

# CHECK_CASES narrows the run while a case is being fixed.
for case_name in ${CHECK_CASES:-formats fills live outputs badfile fade retheme disabled}; do
	"case_$case_name"
done

[ "$failures" -eq 0 ]
