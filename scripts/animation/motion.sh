#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Bar and widget motion cases of check-animation.sh: the active-tag mark
# sliding after a tag switch (fake Mango), and the hover highlights of a
# bar module and a popout list row (fake NetworkManager).
# Sourced by check-animation.sh, which gives it the shared helpers.
# shellcheck disable=SC2154,SC2034 # shared names come from check-animation.sh, and it uses ours

tags_config='[animation]
enabled = true'
monitors_json='{"monitors":[{"name":"HEADLESS-1","active":true,"layout_symbol":"T","active_client":{"id":1,"title":"term","appid":"foot"}}]}'
tags_before_json='{"all_tags":[{"monitor":"HEADLESS-1","tags":[{"index":1,"is_active":false,"is_urgent":false,"client_count":1},{"index":2,"is_active":true,"is_urgent":false,"client_count":1},{"index":3,"is_active":false,"is_urgent":false,"client_count":1}],"active_tags":[2]}]}'
tags_after_json='{"all_tags":[{"monitor":"HEADLESS-1","tags":[{"index":1,"is_active":false,"is_urgent":false,"client_count":1},{"index":2,"is_active":false,"is_urgent":false,"client_count":1},{"index":3,"is_active":true,"is_urgent":false,"client_count":1}],"active_tags":[3]}]}'
# The marks of tags 2 and 3 in the 36 pixel bar: slot n is centred on
# x 27 + 26 * (n - 1) + 13, and the marks span the rows around y 17.
tag_two_x=53
tag_three_x=79
tag_y=17
bar_y=18
on_surface_rgb='245 243 255'
# The longest wait from a click to the mark's rest: the 160 ms slide plus a
# margin for the round trip to Mango and the frame clock.
slide_limit_ms=400
socket_wait_tries=5

# The network card, as in check-popouts.sh: its second list row is a
# saved network that is not connected, so it is drawn plain until hovered.
network_config='[theme]
icon_font = Material Icons
[bar]
right = network, clock'
network_x=1204
second_row_x=1100
second_row_y=194
# In the second row's left padding, clear of its icon.
second_row_pixel_x=990
hover_limit_ms=300

wait_for_socket() {
	tries=0
	while [ ! -S "$1" ] && [ "$tries" -lt "$socket_wait_tries" ]; do
		sleep 1
		tries=$((tries + 1))
	done
}

# Starts the fake Mango in the case's folder; stopped with the session.
start_fake_mango() {
	socket=$CHECK_DIR/mango.sock
	"$fake_mango_binary" "$socket" "$CHECK_DIR/monitors.json" "$CHECK_DIR/tags.json" \
		"$CHECK_DIR/tags-after.json" >"$CHECK_DIR/mango-requests.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	wait_for_socket "$socket"
	MANGO_INSTANCE_SIGNATURE=$socket
	export MANGO_INSTANCE_SIGNATURE
}

# Shoots, clicks tag 3, and shoots again once the mark has slid.
tag_switch_actions() {
	sleep "$start_wait_seconds"
	point move "$tag_two_x" "$bar_y"
	sleep "$step_seconds"
	shoot before
	point move "$tag_three_x" "$bar_y"
	point click
	sleep "$step_seconds"
	shoot after
	quit_daemon
}

# Opens the network card, shoots a row at rest, hovers it and shoots again.
row_hover_actions() {
	sleep "$start_wait_seconds"
	point move "$network_x" "$bar_y"
	sleep "$step_seconds"
	shoot rest
	point move "$second_row_x" "$second_row_y"
	sleep "$step_seconds"
	shoot lit
	quit_daemon
}

# Usage: run_tag_case name config
run_tag_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	printf '%s\n' "$monitors_json" >"$CHECK_DIR/monitors.json"
	printf '%s\n' "$tags_before_json" >"$CHECK_DIR/tags.json"
	printf '%s\n' "$tags_after_json" >"$CHECK_DIR/tags-after.json"
	CHECK_MANGO=yes
	run_animation_case_in "$1" "$2" tag_switch_actions
	CHECK_MANGO=no
}

# Usage: run_row_case name config
run_row_case() {
	CHECK_NETWORK=yes
	run_animation_case "$1" "$2" row_hover_actions
	CHECK_NETWORK=no
}

# Checks the log line of the last `anim: idle <surface>` comes after the
# last `anim: start <what>`: the motion ended, nothing is left running.
# Usage: expect_idle_after description what surface
expect_idle_after() {
	started=$(grep -n "anim: start $2\$" "$log" | tail -n 1 | cut -d: -f1)
	idled=$(grep -n "anim: idle $3 after" "$log" | tail -n 1 | cut -d: -f1)
	if [ -n "$started" ] && [ -n "$idled" ] && [ "$idled" -gt "$started" ]; then
		report ok "$1"
	else
		report bad "$1" "start at line '${started}', idle at line '${idled}'"
	fi
}

case_tag_off() {
	run_tag_case tagoff ''
	expect_pixel_in "$CHECK_DIR/before.ppm" "tag 2 is active at first" "$tag_two_x" "$tag_y" "$on_surface_rgb"
	expect_pixel_in "$CHECK_DIR/after.ppm" "without animation tag 3 is active at once" "$tag_three_x" "$tag_y" "$on_surface_rgb"
	expect_other_pixel_in "$CHECK_DIR/after.ppm" "and tag 2 is not" "$tag_two_x" "$tag_y" "$on_surface_rgb"
	expect_log_lines "without animation no tag motion starts" 'anim: start' 0
	expect_log_lines "and no frames are asked for" 'anim: 0 frames$' 1
}

case_tag_on() {
	run_tag_case tagon "$tags_config"
	expect_log_lines "a tag switch starts one slide" 'anim: start tag$' 1
	expect_idle_after "the slide ends and the bar goes idle" tag bar
	expect_pixel_in "$CHECK_DIR/after.ppm" "after the slide tag 3 is active" "$tag_three_x" "$tag_y" "$on_surface_rgb"
	expect_other_pixel_in "$CHECK_DIR/after.ppm" "and tag 2 is not" "$tag_two_x" "$tag_y" "$on_surface_rgb"
}

case_row_off() {
	run_row_case rowoff "$network_config"
	rest_pixel=$(read_pixel "$CHECK_DIR/rest.ppm" "$second_row_pixel_x" "$second_row_y")
	expect_other_pixel_in "$CHECK_DIR/lit.ppm" "without animation hovering a row lights it" "$second_row_pixel_x" "$second_row_y" "$rest_pixel"
	expect_log_lines "without animation no hover motion starts" 'anim: start' 0
	off_lit_pixel=$(read_pixel "$CHECK_DIR/lit.ppm" "$second_row_pixel_x" "$second_row_y")
}

case_row_on() {
	run_row_case rowon "$network_config
[animation]
enabled = true"
	expect_log_lines "hovering the module fades it in, leaving it out" 'anim: start bar hover$' 2
	expect_log_lines "hovering a row fades it in" 'anim: start card hover$' 1
	expect_idle_after "the row fade ends and the card goes idle" 'card hover' popout
	expect_pixel_in "$CHECK_DIR/lit.ppm" "the lit row matches the one drawn without animation" "$second_row_pixel_x" "$second_row_y" "$off_lit_pixel"
}
