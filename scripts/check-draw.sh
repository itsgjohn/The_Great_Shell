#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the drawing kit: the left area pill (tags), an icon
# from an installed icon font, and a missing icon font that is refused.
set -eu

surface_rgb='23 22 29'
surface_container_rgb='38 36 45'
# The middle row of the default 36 px bar.
middle_row=18
# Inside the left pill's round end (pill starts at x 6), left of its content.
pill_probe_x=10
# Right of the left pill (it ends near x 256), on the bare bar; no title
# pill without Mango.
bare_probe_x=400
# Where the pill content (first tag mark, or the icon in front of it) starts,
# and how much of it to compare.
content_x=14
content_probe_length=18

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# Prints the bytes of `length` pixels of row y from x on, as numbers.
read_row_segment() {
	header=$(head -n "$ppm_header_lines" "$1")
	header_bytes=$(($(printf '%s' "$header" | wc -c) + 1))
	size=$(printf '%s\n' "$header" | sed -n 2p)
	width=${size% *}
	offset=$((header_bytes + ($3 * width + $2) * bytes_per_pixel))
	od -An -tu1 -v -j "$offset" -N "$(($4 * bytes_per_pixel))" "$1" | tr -s ' \n' ' '
}

content_segment() {
	read_row_segment "$shot" "$content_x" "$middle_row" "$content_probe_length"
}

case_default_pill() {
	run_case default '' ''
	expect_pixel "the pill is drawn in surface_container" "$pill_probe_x" "$middle_row" "$surface_container_rgb"
	expect_pixel "right of the pill is the bar surface" "$bare_probe_x" "$middle_row" "$surface_rgb"
	expect_log_lines "the default config opens no icon font" 'icons:' 0
	default_segment=$(content_segment)
}

case_icon() {
	run_case icon "[theme]
icon_font = Material Icons
[bar]
label_icon = home" ''
	expect_log_lines "the icon font is opened" 'icons: opened' 1
	if [ "$(content_segment)" != "$default_segment" ]; then
		report ok "an icon is drawn where the content started"
	else
		report bad "an icon is drawn where the content started" "same pixels as without icon"
	fi
}

case_missing_font() {
	run_case missing "[theme]
icon_font = No Such Font
[bar]
label_icon = home" ''
	expect_log_lines "a missing icon font warns once" 'icons: cannot use' 1
	expect_pixel "the bar is still drawn" "$pill_probe_x" "$middle_row" "$surface_container_rgb"
	if [ "$(content_segment)" = "$default_segment" ]; then
		report ok "no icon is drawn without its font"
	else
		report bad "no icon is drawn without its font" "pixels differ from the default bar"
	fi
}

if [ "${1:-}" = --session ]; then
	daemon_session
	exit 0
fi

begin_check draw

case_default_pill
case_icon
case_missing_font

[ "$failures" -eq 0 ]
