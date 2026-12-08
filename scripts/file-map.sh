#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Writes docs/files.md: every file in the repo, grouped by folder, with one
# line on what it does. The line comes from the file's own header comment, so
# the map stays right as long as the headers do. Folders, and files that have
# no header comment (docs, presets, data), are described in this script.
# Usage: scripts/file-map.sh          rewrite docs/files.md
#        scripts/file-map.sh --check  fail when docs/files.md is out of date
set -eu

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
cd "$repo_root"

map_file=docs/files.md
missing_marker='NO DESCRIPTION'

# Prints the first paragraph of a header comment as one line. $1 is the file,
# $2 the comment marker ('//!', '#' or '//'). The shebang,
# the SPDX line and shellcheck directives are skipped; a blank comment line,
# a "Usage:" line or the first line of code ends the paragraph.
header_summary() {
	awk -v marker="^$2" '
		NR == 1 && /^#!/ { next }
		/SPDX-License-Identifier/ { next }
		/^# shellcheck/ { next }
		$0 ~ marker {
			text = $0
			sub(marker " ?", "", text)
			if (text == "" || text ~ /^Usage:/) {
				if (count > 0) exit
				next
			}
			printf "%s%s", (count > 0 ? " " : ""), text
			count++
			next
		}
		count > 0 { exit }
		NR > 3 { exit }
	' "$1"
}

# Prints the description of a file that has no header comment, or nothing.
describe_other() {
	case "$1" in
	.gitignore) echo "Folders git must not track: the Zig toolchain and cache, build output (zig-out/, dist/) and the scratch folders the checks use." ;;
	container/Containerfile) echo "The Void Linux build container: the -devel packages and the pinned Zig. Used by scripts/container-build.sh." ;;
	LICENSE) echo "The GNU General Public License, version 3. Every source file is under it (GPL-3.0-or-later)." ;;
	README.md) echo "The front page: what the shell is, how to build, run, configure and test it." ;;
	build.zig.zon) echo "The Zig package description: name, version, minimum Zig version and the files that make up the package. There are no outside Zig dependencies." ;;
	docs/architecture.md) echo "How the shell is built: the process, the event loop, config, Wayland, drawing, each surface, services, tests and how to add things." ;;
	docs/files.md) echo "This file. Written by scripts/file-map.sh; do not edit it by hand." ;;
	docs/glossary.md) echo "The words the code and docs use, and what each one means." ;;
	docs/lightness.md) echo "How light the shell is (memory, CPU, wakeups) and how that was measured." ;;
	docs/maintaining.md) echo "The maintainer's guide: set-up, the daily loop, how to make and test a change, code rules and releases." ;;
	presets/minimal.conf) echo "Preset: every config key at its default, with comments. The reference for what can be set." ;;
	presets/ryoku.conf) echo "Preset: the full Ryoku look, every surface on, motion on, colours from the wallpaper." ;;
	protocols/wlr-data-control-unstable-v1.xml) echo "The wlr data-control Wayland protocol: the clipboard history's fallback when the compositor lacks the ext version." ;;
	protocols/wlr-foreign-toplevel-management-unstable-v1.xml) echo "The wlr foreign-toplevel Wayland protocol: lets the dock list, focus and close windows." ;;
	protocols/wlr-layer-shell-unstable-v1.xml) echo "The wlr layer-shell Wayland protocol: bars and panels that sit on screen edges." ;;
	protocols/wlr-screencopy-unstable-v1.xml) echo "The wlr screencopy Wayland protocol: the screenshot tool's fallback when the compositor lacks the ext capture protocols." ;;
	protocols/wlr-virtual-pointer-unstable-v1.xml) echo "The wlr virtual-pointer Wayland protocol: the checks' fake mouse (tools/virtual_pointer.zig)." ;;
	session/mango-ryoku-shell.conf) echo "The Mango keybinds and exec_once start line that \`ryoku-shell install-session\` writes into Mango's config folder." ;;
	session/ryoku-shell.service) echo "Optional systemd user unit, written by \`ryoku-shell install-session --systemd\`." ;;
	src/wallpaper/testdata/matugen_sample.json) echo "A sample matugen colour file that the wallpaper tests read." ;;
	esac
}

# Prints the description of one file: its header comment, else describe_other.
describe_file() {
	summary=
	case "$1" in
	*.zig) summary=$(header_summary "$1" '//!') ;;
	*.c | *.h) summary=$(header_summary "$1" '//') ;;
	*.sh) summary=$(header_summary "$1" '#') ;;
	*)
		if head -n 1 "$1" | grep -q '^#!/bin/sh'; then
			summary=$(header_summary "$1" '#')
		fi
		;;
	esac
	if [ -z "$summary" ]; then
		summary=$(describe_other "$1")
	fi
	if [ -z "$summary" ]; then
		summary="$missing_marker: add a header comment or a line in scripts/file-map.sh"
	fi
	printf '%s\n' "$summary"
}

# Prints what the folder $1 is for (one line).
describe_folder() {
	case "$1" in
	.) echo "The repo root: build files, licence and the front page." ;;
	container) echo "Building the shell inside a container, so the host needs no compiler or -devel packages." ;;
	build) echo "Helpers that build.zig calls: system libraries, Wayland protocol code generation and the test tools." ;;
	docs) echo "Documentation for people working on the shell." ;;
	presets) echo "Ready-made config files that \`ryoku-shell preset apply\` copies to ~/.config/ryoku/shell.conf." ;;
	protocols) echo "Wayland protocol XML files the build turns into C code. The wlr ones live here because Void ships no package for them; the rest come from the system's wayland-protocols." ;;
	scripts) echo "POSIX shell scripts: the headless test rig, one check per feature, the Zig installer and this file map." ;;
	scripts/*) echo "Cases of a bigger check, sourced by the matching scripts/check-*.sh." ;;
	session) echo "Files that start the shell with the desktop session (Mango, runit, systemd)." ;;
	session/*) echo "The optional runit service." ;;
	src) echo "The shell's source code. main.zig is where the program starts." ;;
	src/anim) echo "Animation: easing curves, durations and moving values over time." ;;
	src/audio) echo "Volume and mute through PipeWire (with a small C shim)." ;;
	src/bar) echo "The bar: one per screen, its layout, clicks and drawing." ;;
	src/bar/modules) echo "One file per bar module (clock, tags, battery, ...): what it shows, its width and how it draws." ;;
	src/battery) echo "Battery state, read from UPower over D-Bus." ;;
	src/bluetooth) echo "Bluetooth state and devices, read from BlueZ over D-Bus." ;;
	src/brightness) echo "Screen brightness: reading the backlight and setting it through logind." ;;
	src/clipboard) echo "Clipboard history and its panel." ;;
	src/clock) echo "Local time and the timer that ticks the clock." ;;
	src/config) echo "The config file: parsing shell.conf, checking values and editing the file." ;;
	src/config/apply) echo "Keys that need hand-written rules (lists, theme roles, paths); simple keys go through the settings catalog." ;;
	src/config/schema) echo "The Config struct, one file per group of sections: every key's type and default." ;;
	src/controls) echo "The control centre: quick toggles, sliders, media and notifications in one panel." ;;
	src/controls/sections) echo "One file per section of the control centre." ;;
	src/dbus) echo "The only code that talks to sd-bus: a small Zig wrapper over D-Bus." ;;
	src/desktop) echo "The clock drawn on the desktop (analogue or digital)." ;;
	src/dock) echo "The dock: pinned and running apps, launching and switching." ;;
	src/draw) echo "The drawing kit: canvas, shapes, lines and icons." ;;
	src/image) echo "Decoding PNG, JPEG and WebP pictures (wallpaper, covers, icons)." ;;
	src/ipc) echo "The Unix socket between the running shell and \`ryoku-shell\` commands." ;;
	src/keyring) echo "The keyring prompter: asks for a password when gnome-keyring needs one." ;;
	src/launcher) echo "The app launcher: finding apps, searching, the calculator and launching." ;;
	src/lock) echo "The lock screen and its password check through PAM." ;;
	src/loop) echo "The event loop's sources and features: each one connects a service or surface to the loop." ;;
	src/mango) echo "Talking to the Mango compositor over its IPC socket (tags, windows, titles)." ;;
	src/music) echo "The playing media, read from MPRIS players over D-Bus." ;;
	src/network) echo "Network and Wi-Fi state, read from NetworkManager over D-Bus." ;;
	src/notifications) echo "The notification server and the cards it draws." ;;
	src/osd) echo "The on-screen display for volume and brightness changes." ;;
	src/overlays) echo "The set of overlays (panels on top of everything) and how input reaches them." ;;
	src/overview) echo "The overview of all tags and their windows." ;;
	src/password_field) echo "The password text field the lock screen and prompts share." ;;
	src/polkit) echo "The polkit agent: asks for a password when an app needs admin rights." ;;
	src/popout) echo "Popouts: the small panels that open under bar modules." ;;
	src/popout/widgets) echo "Building blocks the popouts share (cards, buttons, rows)." ;;
	src/power) echo "The power menu: lock, log out, suspend, reboot, power off." ;;
	src/preset) echo "The \`ryoku-shell preset\` command." ;;
	src/prompt) echo "The password prompt window that polkit and the keyring share." ;;
	src/screenshot) echo "Taking screenshots: choosing an area, drawing on it and saving." ;;
	src/session) echo "The \`ryoku-shell install-session\` command and the files it writes." ;;
	src/settings) echo "The settings window and the catalog that describes every config key once." ;;
	src/settings/targets) echo "Small accessors that let the catalog reach each Config field, one file per group." ;;
	src/system) echo "The connection to the D-Bus system bus." ;;
	src/text) echo "Fonts and text: fontconfig, FreeType and HarfBuzz behind a small wrapper." ;;
	src/theme_file) echo "Reading the matugen colour file into the theme." ;;
	src/tray) echo "The system tray (StatusNotifierItem host)." ;;
	src/wallpaper) echo "The wallpaper: drawing it, fading between pictures and making colours from it." ;;
	src/wallpaper/testdata) echo "Data files the wallpaper tests read." ;;
	src/wayland) echo "The only code that touches libwayland: a small Zig wrapper over Wayland." ;;
	tools) echo "Small test programs: fake services (Mango, UPower, BlueZ, ...) and probes the checks use." ;;
	*) echo "$missing_marker: add a line to describe_folder in scripts/file-map.sh" ;;
	esac
}

# Prints every file the map covers, sorted so each folder's files are together.
# Git lists tracked and new files and leaves out ignored ones; a file deleted
# but not yet committed is still listed by git, so only files on disk count.
list_files() {
	git ls-files -co --exclude-standard | LC_ALL=C sort | while read -r file; do
		if [ -f "$file" ]; then
			echo "$file"
		fi
	done
}

# Prints the whole map as Markdown.
print_map() {
	echo "# Every file, and what it does"
	echo
	echo "Written by \`scripts/file-map.sh\` from each file's header comment. Do"
	echo "not edit it by hand: fix the header, then run the script. See"
	echo "[maintaining.md](maintaining.md) for how the pieces fit together."
	current_folder=
	for file in $(list_files); do
		folder=$(dirname "$file")
		if [ "$folder" != "$current_folder" ]; then
			current_folder=$folder
			echo
			if [ "$folder" = . ]; then
				echo "## Top level"
			else
				echo "## $folder/"
			fi
			echo
			describe_folder "$folder"
			echo
		fi
		# shellcheck disable=SC2016  # the backticks are Markdown, not a command
		printf -- '- `%s`: %s\n' "$file" "$(describe_file "$file")"
	done
}

# Writes the map, or with --check compares it with the file on disk.
main() {
	new_map=$(print_map)
	if printf '%s\n' "$new_map" | grep -q "$missing_marker"; then
		printf '%s\n' "$new_map" | grep "$missing_marker" >&2
		echo "FAIL: some files or folders have no description" >&2
		exit 1
	fi
	if [ "${1:-}" = --check ]; then
		if printf '%s\n' "$new_map" | cmp -s - "$map_file"; then
			echo "PASS: $map_file is up to date"
			exit 0
		fi
		echo "FAIL: $map_file is out of date; run scripts/file-map.sh"
		exit 1
	fi
	printf '%s\n' "$new_map" >"$map_file"
	echo "Wrote $map_file"
}

main "$@"
