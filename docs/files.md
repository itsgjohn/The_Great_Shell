# Every file, and what it does

Written by `scripts/file-map.sh` from each file's header comment. Do
not edit it by hand: fix the header, then run the script. See
[maintaining.md](maintaining.md) for how the pieces fit together.

## Top level

The repo root: build files, licence and the front page.

- `.gitignore`: Folders git must not track: the Zig toolchain and cache, build output (zig-out/, dist/) and the scratch folders the checks use.
- `LICENSE`: The GNU General Public License, version 3. Every source file is under it (GPL-3.0-or-later).
- `README.md`: The front page: what the shell is, how to build, run, configure and test it.
- `build.zig`: Build script: the `ryoku-shell` executable, the `run` and `test` steps. The library links live in `build/libraries.zig`, the test tools (`fake-mango`, `virtual-pointer`, `key-probe`, the fake D-Bus services) in `build/tools.zig`.
- `build.zig.zon`: The Zig package description: name, version, minimum Zig version and the files that make up the package. There are no outside Zig dependencies.

## build/

Helpers that build.zig calls: system libraries, Wayland protocol code generation and the test tools.

- `build/libraries.zig`: Build helpers: link each system library and expose its C declarations to a module.
- `build/tools.zig`: Build helpers: the test tools (`zig build fake-mango`, `virtual-pointer`, `key-probe`, ...).
- `build/wayland_protocol.zig`: Build helper: generates the client code for one Wayland protocol XML.

## container/

Building the shell inside a container, so the host needs no compiler or -devel packages.

- `container/Containerfile`: The Void Linux build container: the -devel packages and the pinned Zig. Used by scripts/container-build.sh.

## docs/

Documentation for people working on the shell.

- `docs/architecture.md`: How the shell is built: the process, the event loop, config, Wayland, drawing, each surface, services, tests and how to add things.
- `docs/files.md`: This file. Written by scripts/file-map.sh; do not edit it by hand.
- `docs/glossary.md`: The words the code and docs use, and what each one means.
- `docs/lightness.md`: How light the shell is (memory, CPU, wakeups) and how that was measured.
- `docs/maintaining.md`: The maintainer's guide: set-up, the daily loop, how to make and test a change, code rules and releases.

## presets/

Ready-made config files that `ryoku-shell preset apply` copies to ~/.config/ryoku/shell.conf.

- `presets/minimal.conf`: Preset: every config key at its default, with comments. The reference for what can be set.
- `presets/ryoku.conf`: Preset: the full Ryoku look, every surface on, motion on, colours from the wallpaper.

## protocols/

Wayland protocol XML files the build turns into C code. The wlr ones live here because Void ships no package for them; the rest come from the system's wayland-protocols.

- `protocols/wlr-data-control-unstable-v1.xml`: The wlr data-control Wayland protocol: the clipboard history's fallback when the compositor lacks the ext version.
- `protocols/wlr-foreign-toplevel-management-unstable-v1.xml`: The wlr foreign-toplevel Wayland protocol: lets the dock list, focus and close windows.
- `protocols/wlr-layer-shell-unstable-v1.xml`: The wlr layer-shell Wayland protocol: bars and panels that sit on screen edges.
- `protocols/wlr-screencopy-unstable-v1.xml`: The wlr screencopy Wayland protocol: the screenshot tool's fallback when the compositor lacks the ext capture protocols.
- `protocols/wlr-virtual-pointer-unstable-v1.xml`: The wlr virtual-pointer Wayland protocol: the checks' fake mouse (tools/virtual_pointer.zig).

## scripts/animation/

Cases of a bigger check, sourced by the matching scripts/check-*.sh.

- `scripts/animation/motion.sh`: Bar and widget motion cases of check-animation.sh: the active-tag mark sliding after a tag switch (fake Mango), and the hover highlights of a bar module and a popout list row (fake NetworkManager). Sourced by check-animation.sh, which gives it the shared helpers.

## scripts/

POSIX shell scripts: the headless test rig, one check per feature, the Zig installer and this file map.

- `scripts/check-animation.sh`: Headless check of animation, using the battery popout. A private bus stands in for the system bus with the fake UPower on it, and a virtual pointer, driven line by line, hovers the battery module.
- `scripts/check-bar.sh`: Headless check of the default bar: tags, title and clock drawn from a fake Mango's state, the bar without Mango, a click on a tag, and a ticking clock.
- `scripts/check-clipboard.sh`: Headless check of the clipboard history and its panel. Copies are made with wl-copy, read back with wl-paste, keys typed with wtype and clicks made with virtual-pointer; every file lives in the rig's scratch folder.
- `scripts/check-common.sh`: Shared parts of the headless checks (check-config.sh, check-draw.sh, ...): start the daemon with a scratch config inside the rig, start and always stop private D-Bus daemons, read pixels, count failures. Loaded with `.` by a check script, which must set script_dir and work_dir and answer `--session` by calling daemon_session.
- `scripts/check-config.sh`: Headless check of the shell config: defaults, live reload, broken file, bar position, palette roles.
- `scripts/check-controls.sh`: Headless check of the control centre. One private bus stands in for the system and the session bus with the fakes on it (NetworkManager, BlueZ, logind with a fake backlight folder, an MPRIS player), next to a private PipeWire; clicks come from the virtual pointer, keys from wtype.
- `scripts/check-desktop-clock.sh`: Headless check of the desktop clock: each face is drawn where the config says, the date line can be turned off, windows hide the clock, the minute tick is logged, a reload changes the face, and a disabled clock does nothing. The clock is drawn in the `error` colour, which nothing else in these screenshots uses below the bar, so its exact pixels can be counted.
- `scripts/check-dock.sh`: Headless check of the dock with real windows: foot runs in the headless sway. Scratch desktop files and a PNG icon live in a scratch XDG_DATA_DIRS, the pins file in a scratch XDG_STATE_HOME. The pointer is the virtual pointer, fed from a fifo.
- `scripts/check-docs.sh`: Checks that README.md and docs/*.md still match the repo. It fails on: a backticked path or a relative link that does not exist, a `zig build <step>` that is not a build step, and a `ryoku-shell <command>` that the CLI does not know (the binary lists its words with `ryoku-shell commands`), and a docs/files.md that scripts/file-map.sh would write differently. Docs go stale without any error, so this turns stale text into a failure.
- `scripts/check-draw.sh`: Headless check of the drawing kit: the left area pill (tags), an icon from an installed icon font, and a missing icon font that is refused.
- `scripts/check-headless.sh`: Self-test of the headless rig: show a red background and check a screenshot pixel.
- `scripts/check-indicators.sh`: Headless check of the bar's indicators that read system services. A private bus stands in for the system bus (DBUS_SYSTEM_BUS_ADDRESS) with a fake service on it. Battery: no system bus by default, the charge shown and then changed live, and a missing UPower giving one log line with the bar intact. Network: wifi, then a changed strength, a wired link and no connection, and a missing NetworkManager giving one log line with the bar intact. Bluetooth: the adapter on, devices added and connected, one removed, then the adapter off, and a missing BlueZ giving one log line with the bar intact. Audio: a private PipeWire with a null sink and WirePlumber; the volume shown, then changed and muted with wpctl, and a missing PipeWire giving one log line with the off icon.
- `scripts/check-launcher.sh`: Headless check of the app launcher, with scratch desktop files (in a scratch XDG_DATA_DIRS), a scratch XDG_STATE_HOME for the use counts and a stub terminal on PATH. Keys are typed with wtype, clicks made with virtual-pointer.
- `scripts/check-lock.sh`: Headless check of the lock screen, with a private PAM folder (scripts/lock/make-test-pam.sh) that accepts only the password `ryoku-test`. Keys are typed with wtype.
- `scripts/check-mango.sh`: Headless check of the Mango IPC client: no Mango at all, a fake Mango with two monitors, and a bar that needs nothing from Mango.
- `scripts/check-notifications.sh`: Headless check of the notification server and its popups, on a private session bus with dbus-monitor recording the server's signals.
- `scripts/check-osd.sh`: Headless check of the volume and brightness on-screen display, on a private bus (standing in for the system bus) with fake-logind, a fake backlight folder and a private PipeWire.
- `scripts/check-overview.sh`: Headless check of the overview, against a fake Mango that lists five windows over tags 1, 2 and 5 (and logs every request) and scratch desktop files with PNG icons in a scratch XDG_DATA_DIRS. Keys are typed with wtype, clicks made with virtual-pointer.
- `scripts/check-popouts.sh`: Headless check of the bar popouts. A private bus stands in for the system bus with the fake services on it, and one virtual pointer, driven line by line, hovers and clicks. Battery: hovering the module opens its card under the bar and leaving closes it; a click pins it open after the pointer leaves and a second click closes it; the card's close spot closes a pinned card; with `[bar] popouts = false` hovering opens nothing.
- `scripts/check-power.sh`: Headless check of the power menu, with a private bus standing in for the system bus, fake-logind (logs Suspend, Reboot, PowerOff), a fake Mango (logs the `dispatch quit` request) and a lock command that makes a marker file. Keys are typed with wtype, clicks made with virtual-pointer.
- `scripts/check-presets.sh`: Headless check of the shipped presets (presets/minimal.conf, ryoku.conf) and `ryoku-shell preset`. Cases: minimal loads without warnings and draws the same pixels as no config file; ryoku loads without warnings with the fakes it needs (private bus with NetworkManager, BlueZ, UPower, an MPRIS player, a polkit authority, the fake Mango, a private PipeWire) and every surface logs that it came up; `preset apply` writes the file and a backup, the running daemon reloads between presets without leaking fds, and a bad name fails with a message.
- `scripts/check-prompts.sh`: Headless check of the password prompt card, drawn for the polkit agent and the keyring prompter. Everything outside the shell is a fake on a private bus: fake-polkit (polkitd) with fake-polkit-helper (the PAM helper, which accepts only `ryoku-test`), and fake-keyring-client (gnome-keyring-daemon). Keys are typed with wtype, the backdrop is clicked with virtual-pointer.
- `scripts/check-screenshot.sh`: Headless check of the screenshot tool. The wallpaper is a two-colour test picture (left half one colour, right half another), so every saved pixel is known. Drags are made with virtual-pointer, keys typed with wtype, and saved PNGs read with png-probe. A fake Mango gives window geometry.
- `scripts/check-session.sh`: Headless check of the session files (session/*.conf, *.service, runit/*/run) and `ryoku-shell install-session`. Install cases: by default only the Mango snippet is written (it starts the daemon with exec_once), --systemd adds the unit, --runit adds the runit run script (executable, shellcheck-clean), a second run changes nothing, an edited file is kept without --force and replaced with it, and the unit passes `systemd-analyze verify` (skipped when that tool cannot run here). Daemon cases: the daemon is started the way the unit's ExecStart line starts it, and again the way the runit run script starts it (the home folder points at a scratch folder holding the binary); it loads the ryoku preset, answers `ping`, runs three commands taken from the keybind snippet (launcher toggle, volume up on a private PipeWire, lock with a test PAM folder) and exits 0 soon after SIGTERM.
- `scripts/check-settings.sh`: Headless check of the settings window. Keys come from wtype, clicks from the virtual pointer; every edit is read back with `settings get`, which answers from the config the file watcher reloaded.
- `scripts/check-test-list.sh`: Checks that every src/**/*.zig file with a `test` block is imported by src/test_modules.zig (Zig only runs the tests of files that a test imports) or named in the exclusion list below. Prints each missing file and exits 1.
- `scripts/check-theme.sh`: Headless check of the generated palette file (`[theme] source = matugen`): colours taken from the file, live repaint, explicit roles win, bad or missing files keep the colours, and `static` reads nothing.
- `scripts/check-tray.sh`: Headless check of the system tray: no D-Bus by default, an item's icon drawn in the bar, a click reaching the item, the icon vanishing when the item dies, and a missing session bus giving one warning with the bar still drawn.
- `scripts/check-wallpaper.sh`: Headless check of the wallpaper: PNG, JPEG and WebP draw; each fill mode places the picture right; `wallpaper set` changes it live, is remembered across a restart and can target one output; a bad file keeps the old picture; a new picture crossfades when animation is on; with `retheme` the colours file is written and the bar repaints; a disabled wallpaper draws nothing. The test pictures are made at check time by `zig build make-test-image` (no downloads, nothing stored).
- `scripts/container-build.sh`: Builds ryoku-shell inside a Void Linux container and puts the binary in dist/bin/, so the host needs only podman (or docker) and the run-time libraries, not Zig or any -devel package. Runs the unit tests first.

## scripts/controls/

Cases of a bigger check, sourced by the matching scripts/check-*.sh.

- `scripts/controls/connections.sh`: Controls check, sourced by check-controls.sh: the Wi-Fi and Bluetooth rows case.
- `scripts/controls/disabled.sh`: Controls check, sourced by check-controls.sh: the disabled case.
- `scripts/controls/levels.sh`: Controls check, sourced by check-controls.sh: the volume and brightness case.
- `scripts/controls/media.sh`: Controls check, sourced by check-controls.sh: the media section case.
- `scripts/controls/notifications.sh`: Controls check, sourced by check-controls.sh: the notifications case.
- `scripts/controls/order.sh`: Controls check, sourced by check-controls.sh: the section order, Escape and click away case.
- `scripts/controls/toggles.sh`: Controls check, sourced by check-controls.sh: the quick toggles case.

## scripts/

POSIX shell scripts: the headless test rig, one check per feature, the Zig installer and this file map.

- `scripts/file-map.sh`: Writes docs/files.md: every file in the repo, grouped by folder, with one line on what it does. The line comes from the file's own header comment, so the map stays right as long as the headers do. Folders, and files that have no header comment (docs, presets, data), are described in this script.
- `scripts/headless-run.sh`: Run a Wayland command inside a headless sway and take a screenshot of it. The screenshot is a PNG, or a PPM if its name ends in `.ppm`.
- `scripts/install-zig.sh`: Install the pinned official Zig toolchain inside the repo (.toolchain/) and put `zig` on PATH.

## scripts/lock/

Cases of a bigger check, sourced by the matching scripts/check-*.sh.

- `scripts/lock/make-test-pam.sh`: Makes a private PAM config folder for the lock screen checks: a service file `ryoku-shell` that accepts only the test password `ryoku-test`, for any user, and never looks at a real password. Point `[lock] pam_config_dir` at the folder.

## scripts/

POSIX shell scripts: the headless test rig, one check per feature, the Zig installer and this file map.

- `scripts/measure-lightness.sh`: Measures how light the daemon is when idle: memory, CPU time and wakeups with the `minimal` and the `ryoku` preset, inside the headless rig.

## scripts/popouts/

Cases of a bigger check, sourced by the matching scripts/check-*.sh.

- `scripts/popouts/audio.sh`: Audio popout check: private PipeWire, two null sinks, wpctl. Sourced by check-popouts.sh, which gives it the shared helpers.
- `scripts/popouts/bluetooth.sh`: Bluetooth popout check: fake BlueZ with two paired devices. Sourced by check-popouts.sh, which gives it the shared helpers.
- `scripts/popouts/music.sh`: Music popout check: fake MPRIS player on a private session bus. Sourced by check-popouts.sh, which gives it the shared helpers.
- `scripts/popouts/network.sh`: Network popout check: fake NetworkManager with wifi. Sourced by check-popouts.sh, which gives it the shared helpers.

## scripts/

POSIX shell scripts: the headless test rig, one check per feature, the Zig installer and this file map.

- `scripts/preset-fakes.sh`: Starts the private bus and every fake the ryoku preset needs (UPower, NetworkManager, BlueZ, an MPRIS player, a polkit authority, a private PipeWire, the fake Mango). Shared by check-presets.sh and measure-lightness.sh. Loaded with `.` after check-common.sh, so script_dir, CHECK_DIR, record_daemon, start_private_bus and session_extra_pids exist.

## scripts/wallpaper/

Cases of a bigger check, sourced by the matching scripts/check-*.sh.

- `scripts/wallpaper/fade.sh`: Fade check: a new picture crossfades when animation is on, and the fade is logged once. Sourced by check-wallpaper.sh, which gives it the shared helpers.
- `scripts/wallpaper/retheme.sh`: Retheme check: with `retheme` on, the colours file is written and the bar pill repaints in the new surface colour. Sourced by check-wallpaper.sh, which gives it the shared helpers.

## session/

Files that start the shell with the desktop session (Mango, runit, systemd).

- `session/mango-ryoku-shell.conf`: The Mango keybinds and exec_once start line that `ryoku-shell install-session` writes into Mango's config folder.

## session/runit/ryoku-shell/

The optional runit service.

- `session/runit/ryoku-shell/run`: Optional runit user service for the Ryoku shell. Written by `ryoku-shell install-session --runit`.

## session/

Files that start the shell with the desktop session (Mango, runit, systemd).

- `session/ryoku-shell.service`: Optional systemd user unit, written by `ryoku-shell install-session --systemd`.

## src/anim/

Animation: easing curves, durations and moving values over time.

- `src/anim/animator.zig`: The animations of one surface: starts tweens with the config's duration_scale, knows whether something on the surface is still moving, and so whether the surface should ask the compositor for another frame. With animation off it starts nothing, and callers show end states at once.
- `src/anim/durations.zig`: How long each animation runs before `[animation] duration_scale` scales it. Kept in one place so the shell's motion feels consistent and is easy to tune.
- `src/anim/easing.zig`: Easing curves: how an animation's progress over time turns into progress of the value. Each curve is a CSS-style cubic Bézier from (0, 0) to (1, 1) with two control points, the same numbers the reference shell's `Appearance.animationCurves` uses (Material 3 motion).
- `src/anim/glide.zig`: A number that glides to a new value when told to, such as a hover amount or a slider position. With animation off it jumps at once.
- `src/anim/hover_fade.zig`: The highlight of the one hovered item (a bar module, a list row, a button): it fades in on the item under the pointer and out when the pointer leaves. Moving to another item starts that one from nothing, so only one item is ever lit.
- `src/anim/monotonic.zig`: The monotonic clock in milliseconds, for timers and animations. Unlike the wall clock it never jumps when the time is set.
- `src/anim/tween.zig`: One value moving from `from` to `to` over a fixed time with an easing curve. Plain data without clocks: the caller passes the time, so tests need no waiting.

## src/audio/

Volume and mute through PipeWire (with a small C shim).

- `src/audio/audio_state.zig`: What the bar knows about audio: whether PipeWire has a default sink, its volume as a percent (on the cubic scale `wpctl` shows) and whether it is muted, and which icon and text show that. No PipeWire here, so it can be tested alone.
- `src/audio/c.h`: The small C shim over libpipewire (pipewire_shim.c), translated to Zig as `audio_c`. PipeWire's API is mostly inline functions and macros, so the shim does the PipeWire calls and hands Zig plain values. Only src/audio/pipewire_client.zig imports it.
- `src/audio/pipewire_client.zig`: The Zig face of the PipeWire shim (pipewire_shim.c): connect, hand the loop's fd to `poll`, run PipeWire's work, and take the default sink's volume and mute when they change. No other file touches `audio_c`.
- `src/audio/pipewire_controls.c`: The C side of the audio popout's controls: sets the default sink's volume and mute and chooses the default sink. The state they act on lives in pipewire_shim.c; see pipewire_shim.h.
- `src/audio/pipewire_shim.c`: The C side of the audio indicator: connects to PipeWire, finds the default sink through the "default" metadata (`default.audio.sink`) and follows its volume and mute through the node's Props. PipeWire's API is inline functions and macros that Zig cannot call, so this shim does the PipeWire work and pipewire_client.zig only sees the functions in c.h.
- `src/audio/pipewire_shim.h`: Private to the PipeWire shim: the connection state shared by pipewire_shim.c (following sinks) and pipewire_controls.c (changing them). Zig never sees this; it only sees c.h.
- `src/audio/volume_one_shot.zig`: Changes the volume with a PipeWire connection made just for it, for `ryoku-shell volume ...` when no connection is open (the OSD is off and no bar shows `audio`). It waits for PipeWire to describe the default sink, sends the change, then waits for PipeWire to report it, so the change is really delivered before the connection closes.

## src/bar/

The bar: one per screen, its layout, clicks and drawing.

- `src/bar/area_content.zig`: What one area of the bar holds while it is measured and painted: the items in order and the width of each.
- `src/bar/bar.zig`: The bar on one monitor: the modules the config puts in its left, center and right areas, each area in a rounded pill. It keeps a copy of what it shows (its Mango monitor's tags and title, the clock text, the tray icons) and repaints only when one of those changes or the compositor asks.
- `src/bar/bar_modules.zig`: The values sources hand to the bars, one tagged union case per kind of value. `BarSet.update` takes one and every bar passes it to its modules, which decide whether they need a redraw. A `switch` over the union picks the module, so a missing case is a compile error.
- `src/bar/bar_painter.zig`: Measures and paints one bar: every area's modules in its pill, the title fitted to the room the others leave. It also notes where the tags, the tray and each popout trigger were drawn, for the pointer.
- `src/bar/bar_set.zig`: The bars of the shell, one per monitor. Main and the event loop share this so that starting up and reloading the config build the bars the same way.
- `src/bar/icon_policy.zig`: Decides when the bars need the icon font, so the default config never loads one.
- `src/bar/layout.zig`: Where the bar's three areas (left, center, right) go. Each area that shows something is one rounded pill; this file only does the arithmetic, so it can be tested without a compositor.

## src/bar/modules/

One file per bar module (clock, tags, battery, ...): what it shows, its width and how it draws.

- `src/bar/modules/audio.zig`: The audio module: a speaker icon and the default sink's volume as text. Without a sink only the off icon shows, dimmed; muted audio is dimmed too. Without an icon font only the text shows.
- `src/bar/modules/battery.zig`: The battery module: a charge icon and the percent as text, hidden when the machine has no battery. Without an icon font only the text shows.
- `src/bar/modules/bluetooth.zig`: The bluetooth module: one icon for off, on or a device connected. Without an icon font there is nothing to draw, so it takes no room.
- `src/bar/modules/clock.zig`: The clock module: the local time as `HH:MM` or `HH:MM:SS`. The text comes from the event loop's clock timer; each bar keeps its own `Clock`, which decides when a new text needs a redraw, and measures and draws it.
- `src/bar/modules/controls.zig`: The controls module: one icon that opens and closes the control centre when clicked. Without an icon font it shows a short word instead, so the button never disappears.
- `src/bar/modules/music.zig`: The music module: a note icon and "title - artist" of the chosen MPRIS player, shortened with "…" to `label_max_width`. Hidden while no player is on the bus; dimmed while the player is not playing.
- `src/bar/modules/network.zig`: The network module: one icon for wifi strength, a wired link or no connection. Without an icon font there is nothing to draw, so it takes no room.
- `src/bar/modules/paint_context.zig`: What every bar module may use to measure and draw itself, so all modules share one `width` and one `draw` signature and the painter calls them the same way.
- `src/bar/modules/tags.zig`: The tags module: one small mark per Mango tag 1-9, sized and coloured by the tag's state, and the slot under a click.
- `src/bar/modules/title.zig`: The title module: the focused window title of the bar's own monitor, shortened with "…" when it is too wide.
- `src/bar/modules/tray.zig`: The tray module: one icon per visible StatusNotifierItem, left to right in the order they registered, and the icon under a click. An item without a usable picture gets its first letter in a small circle.

## src/bar/

The bar: one per screen, its layout, clicks and drawing.

- `src/bar/pointer_router.zig`: Follows the pointer across the bars, the open popout card and the overlays, and turns its moves, clicks and scrolls into what they ask the shell for: a tag switch, a tray item action, a popout pinned or closed, a card control, or an overlay's input (the overlay set says which).

## src/battery/

Battery state, read from UPower over D-Bus.

- `src/battery/battery_state.zig`: What the bar knows about the battery: whether there is one, its charge and what it is doing, and which icon and text show that. No D-Bus here, so it can be tested alone.
- `src/battery/upower_reader.zig`: Follows UPower's display device on the system bus: one `GetAll` for the start state, then `PropertiesChanged`. Logs one line per change.

## src/bluetooth/

Bluetooth state and devices, read from BlueZ over D-Bus.

- `src/bluetooth/bluetooth_state.zig`: What the bar knows about bluetooth: whether the adapter is on, how many devices are connected, and which icon and log line show that. No D-Bus here, so it can be tested alone.
- `src/bluetooth/bluez_entry.zig`: The objects `bluez_reader.zig` keeps for each BlueZ adapter and device, and the sorted list of paired devices built from them.
- `src/bluetooth/bluez_reader.zig`: Follows BlueZ on the system bus: whether an adapter is powered (`Adapter1.Powered`) and how many devices are connected (`Device1.Connected`). One `GetManagedObjects` for the start state, then `InterfacesAdded`, `InterfacesRemoved` and `PropertiesChanged`. Logs one line per change.

## src/brightness/

Screen brightness: reading the backlight and setting it through logind.

- `src/brightness/backlight.zig`: One backlight in sysfs (`/sys/class/backlight/<name>`): find it and read its level. The folder is configurable so checks can use a fake one.
- `src/brightness/backlight_watcher.zig`: Tells the loop when a backlight's level may have changed, with no polling timer. Two ways, because neither covers both cases:  - inotify `IN_MODIFY` on `brightness` sees writes made through the    file, which is how a fake folder in a check changes. The kernel does    not raise it when the driver moves the level itself.  - A real backlight announces its own changes by waking `poll` with    `POLLPRI` on `actual_brightness` (after the file was read once). A    plain file never does, so the fake folder simply has no such file. Either way the caller then reads the level; a spurious wake costs one read.
- `src/brightness/brightness_control.zig`: Runs a `brightness up|down|set N` command: read the level, work out the target, hand it to the setter, and say what percent it asked for.
- `src/brightness/brightness_setter.zig`: Changes the backlight. First through logind (`SetBrightness` on the session, so no root is needed); when logind is missing or refuses, by writing the sysfs file, which works only with the right permissions.
- `src/brightness/percent.zig`: The maths between a backlight's raw number (0..max_brightness, whatever range the driver picked) and the percent people think in. Pure, so it is tested alone.

## src/

The shell's source code. main.zig is where the program starts.

- `src/cli.zig`: Reading the command line: which way `ryoku-shell` was asked to run, and the line a client sends to the daemon.
- `src/client_mode.zig`: `ryoku-shell <command>`: passes the words to the running daemon and turns its answer into output and an exit status that scripts can rely on.

## src/clipboard/

Clipboard history and its panel.

- `src/clipboard/clipboard.zig`: The clipboard history as the shell runs it: follows `[clipboard]`, keeps the history while enabled (and nothing while off), logs what it stores, and saves the starred entries when `persist_starred` is on. Wayland and the pipes are the loop source's part (`loop/clipboard_source.zig`).
- `src/clipboard/clipboard_panel.zig`: The clipboard panel on screen: one overlay layer surface covering the first output (a dimmed backdrop with the panel in it) that takes the keyboard while it is shown, made on show and destroyed on hide. A click on the backdrop closes it. With animation on it fades in. Laid out like the panel's surface (`launcher/launcher_panel.zig`), with its own rows.
- `src/clipboard/history.zig`: The clipboard history: entries newest first, a copy that is already there moves to the front, and only unstarred entries count toward the size limit. Starred entries survive `clear` and overflow. Plain data, no Wayland, so every rule is tested here.
- `src/clipboard/mime.zig`: The clipboard's MIME rules: which offered types the history knows, which one it reads from a new selection (or why it skips it), and which types it offers when it puts an entry back. Plain Zig, so the rules are testable.
- `src/clipboard/nonblocking.zig`: Puts an fd into non-blocking mode, so the clipboard's pipes never stall the shell's loop when the other side is slow.
- `src/clipboard/picker.zig`: The clipboard panel's behaviour: opening, filtering the history by the search text, turning keys and clicks into a new selection, a star, a delete, a copy or a close, and saying what the panel shows. The history itself belongs to `Clipboard`; the picker keeps only the indexes of the entries it shows, and is refreshed whenever the history changes.
- `src/clipboard/picker_layout.zig`: Where the clipboard panel's parts sit: the launcher's panel, search field and rows, plus a star and a delete control at the right end of each row. Also says what a pointer position is over. Pure geometry.
- `src/clipboard/picker_painter.zig`: Draws the clipboard panel onto its full-screen surface: the launcher's dimmed backdrop, panel and search field, and one row per entry (a thumbnail for an image, the text preview, a star and a delete control), the selected row lifted. Same premultiplied-alpha scheme as the launcher.
- `src/clipboard/receiver.zig`: Reads one selection from its owner through a pipe, a piece at a time as the loop finds data waiting, with a size cap and a deadline, so a large or stuck owner can never block the shell.
- `src/clipboard/sender.zig`: Writes the shell's selection to a client that pasted it, a piece at a time as the pipe has room, so a slow reader never blocks the shell.
- `src/clipboard/starred_store.zig`: Keeps the starred clipboard entries across restarts, in `$XDG_STATE_HOME/ryoku/clipboard/` (else `~/.local/state/...`): one file per entry, named by its content hash, and an `index` file listing them newest first as `<kind> <hash>`. Every file is written to a temporary name and renamed, so a crash never leaves half a file. Unstarred entries are never written.
- `src/clipboard/thumbnails.zig`: Small pictures of the image entries for the panel's rows: each PNG is decoded and scaled once, remembered by the hash of its bytes, and all are freed when the panel closes. A picture that cannot be decoded is remembered as missing, so it is not tried again on every key.

## src/clock/

Local time and the timer that ticks the clock.

- `src/clock/c.h`: The C declarations local time needs, translated to Zig as `time_c`.
- `src/clock/clock_feed.zig`: The clock as the event loop sees it: one timer, shared by the bar clock and the desktop clock, open only while either is shown, and the current time text to hand to the bars.
- `src/clock/clock_timer.zig`: A timerfd that fires on every whole minute (or second), so the clock is redrawn exactly when its text changes and never polled.
- `src/clock/local_time.zig`: Local wall-clock time as text. The only file that touches C time functions, because the standard library cannot convert to a time zone.

## src/config/

The config file: parsing shell.conf, checking values and editing the file.

- `src/config/apply.zig`: Fills a `Config` from the text of `shell.conf`. Bad values reject the whole text; unknown sections and keys are reported as warnings and skipped. Nothing is logged here, the caller decides what to print. This file finds the section of each entry; the `apply/` files hold the keys of each section group.

## src/config/apply/

Keys that need hand-written rules (lists, theme roles, paths); simple keys go through the settings catalog.

- `src/config/apply/appearance.zig`: Applies the colour role keys of `[theme]`; the other look-and-feel keys come from the catalog. Returns false for a key the section lacks.
- `src/config/apply/bar.zig`: Applies the module lists of `[bar]`; the simple bar keys and the `[clock]` and `[tray]` sections come from the catalog. Returns false for a key it does not handle.
- `src/config/apply/controls.zig`: Applies the `[controls]` section. The section and toggle lists skip an unknown name with a warning instead of rejecting the file, so a config written for a newer shell (with a section this one lacks) still opens.
- `src/config/apply/desktop_clock.zig`: Applies the `outputs` and `color` keys of `[desktop_clock]`; its other keys come from the catalog. Returns false for a key it does not handle.
- `src/config/apply/dock.zig`: Applies the `pinned` list of `[dock]`; its other keys come from the catalog. Returns false for a key it does not handle.
- `src/config/apply/from_catalog.zig`: Applies the simple keys of `shell.conf` from the settings catalog: the catalog entry gives the kind and range, its target gives the field. So a simple key's name and range are written once, in the catalog.
- `src/config/apply/overlays_test.zig`: Tests of the overlay sections (`[osd]`, `[notifications]`, `[launcher]`, `[power]`, `[lock]`, `[overview]`, `[clipboard]`): their keys are applied from the catalog, and these tests check each section end to end.
- `src/config/apply/screenshot.zig`: Applies the `directory` and `filename` keys of `[screenshot]`; its other keys come from the catalog. Returns false for a key it does not handle.
- `src/config/apply/test_kit.zig`: Test helpers shared by the `shell.conf` apply tests: a warning collector and a check that a text is rejected at the right line.
- `src/config/apply/wallpaper_test.zig`: Tests of the `[wallpaper]` section, whose keys are all applied from the catalog.

## src/config/

The config file: parsing shell.conf, checking values and editing the file.

- `src/config/config_edit.zig`: Edits the text of `shell.conf` one key at a time: set a key's value or remove its line, keeping every other line (comments, blank lines, unknown sections) byte for byte and in order. Nothing is checked here; the writer validates values before it calls in. The lines are read the way `ini_reader` reads them, so both agree on where a key lives.
- `src/config/config_path.zig`: Where `shell.conf` lives: `$XDG_CONFIG_HOME/ryoku/shell.conf`, else `$HOME/.config/ryoku/shell.conf`. Pure text work, no file access.
- `src/config/config_store.zig`: Holds the current `Config` and (re)loads it from `shell.conf`. A broken file never replaces a good config; the reason is logged once and handed back to the caller for the IPC reply.
- `src/config/config_watcher.zig`: Watches the config directory with inotify so edits to `shell.conf` reload the shell at once. The directory is watched, not the file, because editors save by writing a new file and renaming it over the old one, which would leave a watch on the file pointing at nothing.
- `src/config/config_writer.zig`: Writes one setting into `shell.conf`: checks the value the way loading would, edits the text with `config_edit` (other lines stay as they are) and replaces the file through a temporary file and a rename, so the config watcher never sees half a file. A missing file (and folder) is created. Nothing is logged here; the caller reports the outcome.
- `src/config/ini_reader.zig`: Reads the INI-style text of `shell.conf`: walks the lines and yields one entry per `key = value`, plus a helper that splits comma separated lists. Nothing is allocated; every result points into the text being read.
- `src/config/schema.zig`: The shape of `shell.conf` once it is read: one struct per section. The field defaults are the default config, so `Config{}` is what the shell runs with when there is no file. Nothing here owns memory.

## src/config/schema/

The Config struct, one file per group of sections: every key's type and default.

- `src/config/schema/appearance.zig`: The look of the shell as the config sets it: `[theme]` (colours and the icon font) and `[animation]` (motion, off by default).
- `src/config/schema/bar.zig`: The bar sections of the config: `[bar]` with the module lists of its three areas, and the sections of single bar modules (`[clock]`, `[tray]`).
- `src/config/schema/common.zig`: Small value types the config sections share: fixed-capacity text for names and paths, and an on/off switch. They own no memory, so a `Config` can be copied freely.
- `src/config/schema/controls.zig`: The `[controls]` section: the control centre, a panel that slides in from a screen edge with the sections and quick toggles the config lists, in the order it lists them. Off by default: then nothing is created.
- `src/config/schema/desktop_clock.zig`: The `[desktop_clock]` section: an opt-in clock drawn on the desktop, under the windows. Off by default; then no surface is made and no timer runs for it.
- `src/config/schema/dock.zig`: The `[dock]` section: an opt-in bar of app icons at a screen edge. Off by default; then nothing is bound, indexed or drawn.
- `src/config/schema/overlays.zig`: The config sections of the surfaces that sit over the desktop: `[notifications]`, `[osd]`, `[launcher]`, `[power]`, `[lock]`, `[overview]` and `[clipboard]`. All are off by default.
- `src/config/schema/screenshot.zig`: The `[screenshot]` section: the opt-in screenshot tool. Off by default; then the `screenshot` verbs reply `disabled` and no capture protocol is bound.
- `src/config/schema/wallpaper.zig`: The `[wallpaper]` section: an opt-in picture drawn on each output's background layer. Off by default; then nothing is decoded, drawn or run.

## src/config/

The config file: parsing shell.conf, checking values and editing the file.

- `src/config/value_parser.zig`: Turns the text after `=` into typed values. On failure each parser fills in the diagnostic message and returns `error.InvalidValue`; the caller has already set the diagnostic's line number.

## src/controls/

The control centre: quick toggles, sliders, media and notifications in one panel.

- `src/controls/control_action.zig`: What a control of the panel asks the shell to do. The panel only says what was asked; the loop carries it out on the reader or setter that owns the thing, so the sections stay free of I/O.
- `src/controls/control_centre.zig`: The control centre's behaviour: opening and closing on the `controls` commands, moving the keyboard focus, turning keys and clicks into a close or a request for the caller (open the power menu, run the settings command), and saying what the panel shows. It does no I/O: what the header shows about the machine and what the other sections show is handed in. While `[controls] enabled` is false it never opens.
- `src/controls/control_centre_test.zig`: Tests for `control_centre.zig`: opening and closing, keys, clicks and what the controls ask for.
- `src/controls/controls_panel.zig`: The control centre on screen: a panel surface anchored to one edge of the first output (full height, clear of the bar's zone) that takes the keyboard, and behind it a see-through surface over the whole output that catches clicks away from the panel. Both are made on show and destroyed on hide, so a closed panel holds nothing. With animation on the panel slides in from its edge.
- `src/controls/panel_data.zig`: What the readers know that the control centre's sections show: plain copies of the audio, brightness, network, bluetooth, media and notification state, gathered by the loop each turn while the panel is open. The sections draw from this and never reach into a reader.
- `src/controls/reader_demand.zig`: Which data readers an open control centre needs, from the sections and toggles the config lists. The readers themselves stay with their loop sources (system bus, PipeWire, MPRIS, backlight); a source opens a reader when the bar shows its module or this demand asks for it, so the panel shares a reader with the bar and never opens a second one. A closed panel demands nothing.
- `src/controls/section_layout.zig`: Where the control centre's sections sit on the panel, and the order the keyboard focus walks through their controls. Sections stack top to bottom in the configured order; one whose height is 0 right now (such as media with no player) takes no room, and one that does not fit is left off. Pure geometry: no drawing, no Wayland.

## src/controls/sections/

One file per section of the control centre.

- `src/controls/sections/connections_section.zig`: The connections section: a Wi-Fi row (what the machine is connected to) and a Bluetooth row (how many devices are connected). A click on a row folds open the same list the bar's popout has (access points, paired devices), drawn with the popout's own row builders; a click on a listed row joins the network or connects the device. One list is open at a time.
- `src/controls/sections/focus_ring.zig`: The mark of the control that has the keyboard focus: a ring a few pixels outside it, drawn before the control so the control covers the middle.
- `src/controls/sections/header_section.zig`: The header section: who is logged in and how long the machine has been up on the left, and on the right a settings button (when `[controls] settings_command` is set) and a power button (when `[power]` is on).
- `src/controls/sections/levels_section.zig`: The levels section: a row for the output volume (a mute button and a slider) and one for the screen brightness (a slider). A row whose thing is not there (no sound server, no backlight) is left out. A click on a slider sets the value under the pointer; Left and Right step it.
- `src/controls/sections/media_section.zig`: The media section: the title and artist of the playing track with previous, play-pause and next buttons beside them. With no player the section is left out.
- `src/controls/sections/notifications_section.zig`: The notification history section: the newest few entries as compact rows (app and summary, with the time at the right) under a "Clear all" button. A click on a row uses its default action when the sender still offers one, else drops the entry from the history.
- `src/controls/sections/pointed.zig`: The small types every section shares for answering the panel: which of its controls is under the pointer, and what using a control does.
- `src/controls/sections/section_content.zig`: What the control centre shows and how each section answers the three questions the panel asks of it: how tall it is now, how many controls take the focus, and which control lies under the pointer; plus drawing it. Every section kind is handled here by name, so adding what a section shows means one file in `sections/` and one line per question here.
- `src/controls/sections/section_title.zig`: The title row at the top of a section (an icon and a name), so each block of the panel says what it is.
- `src/controls/sections/toggles_section.zig`: The quick toggles section: Wi-Fi, Bluetooth, Do Not Disturb and idle inhibit as tiles two to a row, in the configured order. A tile in the primary colour is on; a dim one cannot be used now (no wifi device, no adapter, notifications off). Idle inhibit is left out when the compositor cannot do it.

## src/controls/

The control centre: quick toggles, sliders, media and notifications in one panel.

- `src/controls/system_info.zig`: What the header shows about the machine: the login name (from the password database, not `$USER`) and how long the system has been up (from `/proc/uptime`), written as "up 3 h 12 min".

## src/dbus/

The only code that talks to sd-bus: a small Zig wrapper over D-Bus.

- `src/dbus/bus.zig`: A connection to a D-Bus bus: opening it, the fd and timeout the event loop polls, bus names, and sending messages or blocking method calls. Signal matches and non-blocking calls are in `callbacks.zig`.
- `src/dbus/c.h`: The sd-bus declarations the D-Bus wrapper needs, translated to Zig as `dbus_c`. Only files in src/dbus/ import it.
- `src/dbus/callbacks.zig`: Things the bus calls back later, from `Bus.process`: signal matches and replies to non-blocking method calls. Handlers get a plain `Message` and the context pointer they were registered with.
- `src/dbus/dbus.zig`: The D-Bus wrapper as one import, for test tools built outside the shell (`tools/fake_tray_item.zig`). The shell itself imports the files directly.
- `src/dbus/interface.zig`: Describes a D-Bus interface the shell exports: its methods, properties and signals, with Zig handlers. `object.zig` serves it on a path and `introspect.zig` turns it into introspection XML.
- `src/dbus/introspect.zig`: Writes the introspection XML for an exported interface. Some clients (Qt's D-Bus interfaces, debugging tools) ask for it before calling.
- `src/dbus/message.zig`: One D-Bus message: header fields, and writing or reading its body one value at a time. Wraps `sd_bus_message`; no C type leaves this file except through `Message.handle`, which only other src/dbus/ files use.
- `src/dbus/object.zig`: Serves one `Interface` on an object path: routes its method calls to the Zig handlers and answers `Properties.Get/GetAll` and `Introspect` for it. Uses a plain sd-bus object callback rather than sd-bus vtables, whose C bitfield layout does not translate to Zig.
- `src/dbus/object_test.zig`: Tests for `object.zig` and the signal matches in `callbacks.zig`: one connection exports a test object on a private bus, a second one calls it, reads its properties and listens to its signals.
- `src/dbus/properties.zig`: Reading an object's D-Bus properties and following their changes: one blocking `GetAll` to learn the start state, then a match on `PropertiesChanged` so nothing is ever polled. Both hand each property to the same `Listener`, so a reader needs one code path for both.
- `src/dbus/result.zig`: Turns sd-bus return codes into Zig errors. sd-bus returns a negative errno on failure and zero or a positive count on success.
- `src/dbus/test_bus.zig`: A private `dbus-daemon` for tests, so they never touch the real session bus. Tests skip when the `dbus-daemon` binary is not installed.

## src/desktop/

The clock drawn on the desktop (analogue or digital).

- `src/desktop/analog_face.zig`: Draws the round face of the analog desktop clock: a disc, twelve ticks, the hour and minute hands in the chosen colour and, when asked, a second hand in the accent colour. Sizes are fractions of the face's radius.
- `src/desktop/clock_placement.zig`: Where on an output the desktop clock sits: which edges its surface sticks to and how far from them. A surface with no anchor on an axis is centred on it by the compositor.
- `src/desktop/desktop_clock_panel.zig`: The desktop clock on screen: one layer surface per chosen output on the `bottom` layer (under windows, above the wallpaper), click-through, with no keyboard and no exclusive zone. Nothing exists while the clock is off. The surfaces are redrawn when the minute (or second) changes, when the palette changes and when the config changes.
- `src/desktop/face_painter.zig`: Draws the desktop clock's four faces (digital, column, analog, minimal) into a canvas from a fixed time, and says how big each one is. These are plain functions of their inputs, so a test can draw any moment. Everything is drawn from the top left corner of the canvas, with each text line centred in the canvas width.
- `src/desktop/translucent.zig`: Paints anything that draws with opaque colours into a see-through (premultiplied ARGB) buffer. The drawing code only knows how to blend onto an opaque background, so it is run twice, over black and over white. A pixel's colour over black is `colour * alpha`, which is exactly the premultiplied value; over white it is that plus `255 * (1 - alpha)`, so the difference between the two tells the alpha.

## src/dock/

The dock: pinned and running apps, launching and switching.

- `src/dock/app_match.zig`: Decides which desktop app a window belongs to. A window only has an `app_id`, and compositors fill it with different things (the desktop id, the `StartupWMClass`, or just the program name), so three rules are tried in order of how sure they are.
- `src/dock/click_cycle.zig`: Which window a left click on a running app's icon should activate. The first click goes to the most recently active window; while one of the app's windows already has focus, each further click moves to the next one.
- `src/dock/dock_actions.zig`: What the dock's clicks do outside the dock: start an app from its desktop entry, and keep the pins in their state file.
- `src/dock/dock_behaviour.zig`: The dock's timing rules, without clocks or surfaces: which item is hovered, when its tooltip shows, whether the menu is open, and when an auto-hiding dock hides. Times are passed in, so tests need no waiting.
- `src/dock/dock_clicks.zig`: Turns pointer input on the dock into what it asks for. Hover and leave go to the timing rules (`dock_behaviour.zig`). A left click activates a running app's next window or launches a pinned one, a middle click launches a new instance, a right click opens the menu; a menu row starts a new window, pins, unpins or closes the app's windows.
- `src/dock/dock_input.zig`: What the pointer did on the dock's surfaces, as the bars' pointer router hands it to the dock source: which surface, what part of it, and which button.
- `src/dock/dock_layout.zig`: Where things go on the dock: the plate's size for a number of items, each item's cell and icon, its indicator dots, and the boxes of the tooltip and menu, which live on their own surfaces centred on the same edge as the dock. Pure arithmetic, so it is tested without a compositor.
- `src/dock/dock_menu.zig`: The dock's right-click menu: which entries an item gets (New window, Pin or Unpin, and Close only while it runs), their labels, the box they need and which row the pointer is over. Pure, so it is tested alone.
- `src/dock/dock_model.zig`: What the dock shows, worked out from three plain lists: the pinned ids, the known desktop apps and the open windows. Pinned apps come first in their order, then running apps that are not pinned in first-seen order. No Wayland and no files here, so the rules are easy to test.
- `src/dock/dock_painter.zig`: Draws the dock and its two small popups. The dock: a rounded plate in `surface_container`, each item's icon (or a tile with its first letter), the hovered cell lifted, and one dot per window under running apps, the focused app's dots in `primary`. The tooltip: the app's name on a small plate. The menu: its rows, the hovered one lifted. Buffers are premultiplied ARGB, cleared to see-through, then given alpha by the launcher's `applyAlpha`, so the rounded corners blend.
- `src/dock/dock_panel.zig`: The dock on screen: the dock surface, the trigger strip of a hidden auto-hiding dock, the tooltip and the right-click menu, each a layer surface that exists only while shown. With animation on the dock slides off its edge when it hides and back when it shows.
- `src/dock/dock_placement.zig`: How the dock's layer surfaces are placed: the dock centred on its edge, the thin trigger strip along the whole edge, and the tooltip and menu surfaces centred on the same edge just past the dock. Plain option values, so they are tested without a compositor.
- `src/dock/pin_store.zig`: The dock's pinned apps and the state file that keeps them. The file is `$XDG_STATE_HOME/ryoku/dock-pins` (else `~/.local/state/...`), one desktop id per line. Once it exists it wins over the `[dock] pinned` config list, so pinning from the menu survives restarts without editing the config.
- `src/dock/surface_slot.zig`: One of the dock's layer surfaces with its two buffers: made when shown, destroyed when hidden. The dock, its trigger strip, the tooltip and the menu each use one.

## src/draw/

The drawing kit: canvas, shapes, lines and icons.

- `src/draw/canvas.zig`: A canvas to draw into: XRGB8888 pixels in memory that someone else owns.
- `src/draw/icon_set.zig`: Icons drawn from a ligature icon font such as "Material Symbols Rounded": the font turns an icon's name, for example `home`, into one glyph when it is shaped, so drawing an icon is drawing its name as text.
- `src/draw/lines.zig`: Anti-aliased lines with round ends and filled circles at any position, for the analog clock's hands and ticks.
- `src/draw/shapes.zig`: Filled shapes with smooth edges: rectangles, rounded rectangles and circles.

## src/

The shell's source code. main.zig is where the program starts.

- `src/event_loop.zig`: The shell's main loop: it waits for the compositor, a client, a config file change, a request to stop or one of the optional sources (Mango, the clock, the tray, ... see `loop/sources.zig`), and redraws the bars when the compositor asks. Pointer input on the bars goes to the sources that own what was hit (`loop/pointer_routes.zig`). Keys, pointer input on overlays and closed overlay surfaces come from the overlay set and go to the sources that own them (`loop/overlay_routes.zig`). What sources ask of each other goes through the request router once per turn (`loop/request_delivery.zig`); this file names no source.

## src/image/

Decoding PNG, JPEG and WebP pictures (wallpaper, covers, icons).

- `src/image/c.h`: The C declarations PNG decoding uses, translated to Zig as `png_c`. Only libpng's "simplified" API is used: it needs no setjmp error handling.
- `src/image/decode.zig`: Opens a picture file as RGBA, whatever its format: the first bytes say whether it is a PNG, a JPEG or a WebP, so a wrong file extension does not matter.
- `src/image/jpeg.zig`: Decodes (and, for tests and tools, encodes) JPEG images with libjpeg through the small C shim in `jpeg_shim.c`. This is the only file that touches the shim; callers see plain Zig slices.
- `src/image/jpeg_c.h`: The small C shim over libjpeg (jpeg_shim.c), translated to Zig as `jpeg_c`. libjpeg reports errors by calling a handler that must not return, which Zig cannot do, so the shim catches them with setjmp and hands Zig plain return codes. Only src/image/jpeg.zig imports it.
- `src/image/jpeg_shim.c`: libjpeg calls with errors caught by setjmp; see jpeg_c.h for why.
- `src/image/png.zig`: Decodes PNG images into 8-bit RGBA with libpng. This is the only file that touches libpng; callers see plain Zig slices.
- `src/image/png_write.zig`: Encodes XRGB8888 pixels (the shell's own pixel format) as an opaque RGB PNG with libpng's simplified API. Callers see plain Zig slices.
- `src/image/scale.zig`: Resizes straight-alpha RGBA pictures to a square or a rectangle. Each output pixel is the average of the source pixels it covers (a box filter), which is cheap and looks fine for shrinking icons; when enlarging it repeats pixels.
- `src/image/webp.zig`: Decodes (and, for tests and tools, encodes) WebP images with libwebp. This is the only file that touches libwebp; callers see plain Zig slices.
- `src/image/webp_c.h`: The C declarations WebP decoding uses, translated to Zig as `webp_c`.

## src/

The shell's source code. main.zig is where the program starts.

- `src/image_tool_api.zig`: The image encoders that `tools/make_test_image.zig` may use, as the module `shell_images`. A module can only import files below its root, so the tool reaches the JPEG and WebP wrappers through this file.

## src/ipc/

The Unix socket between the running shell and `ryoku-shell` commands.

- `src/ipc/client.zig`: The client's end of the socket: send one command line to the running daemon and collect its reply.
- `src/ipc/protocol.zig`: The words spoken over the daemon's socket: a client sends one command line, the daemon answers with one reply line. Only text is handled here.
- `src/ipc/server.zig`: The daemon's end of the socket. It makes sure only one daemon runs, then answers one command per connection.
- `src/ipc/socket_path.zig`: Where the daemon's socket and its lock file live. The names match upstream Ryoku, so both sides of a connection find each other.
- `src/ipc/timed_read.zig`: Reading from the daemon's socket without waiting for ever. Both ends use it, so neither can be hung by a peer that stays silent.

## src/keyring/

The keyring prompter: asks for a password when gnome-keyring needs one.

- `src/keyring/aes_cbc.zig`: AES-128 in CBC mode with PKCS#7 padding, the cipher of the keyring's `sx-aes-1` exchange (gcr pads with `egg_padding_pkcs7_pad`, so a text that already fills whole blocks still gets one more block of padding).
- `src/keyring/exchange_wire.zig`: The wire form of the keyring's `sx-aes-1` secret exchange: a GLib key file with one `[sx-aes-1]` group whose `public`, `secret` and `iv` values are base64. Only that form is written; reading is lenient about spaces and comments, as GLib is, but insists on the group header.
- `src/keyring/prompt_props.zig`: What one keyring prompt shows: its type and the gcr prompt properties (`title`, `message`, `warning`, the choice checkbox, button labels...). gnome-keyring sends only the properties that changed since the last `PerformPrompt`, so a prompt's properties are merged, not replaced.
- `src/keyring/prompt_session.zig`: One caller's prompt across its life, from `BeginPrompting` to `StopPrompting`: who called, their callback object, the secret exchange (set up once and reused for every prompt of the session) and the merged prompt properties.
- `src/keyring/prompter.zig`: The GNOME keyring system prompter on the session bus: it owns `org.gnome.keyring.SystemPrompter` and serves gcr's `org.gnome.keyring.internal.Prompter`, which gnome-keyring-daemon drives when it needs the keyring password. It draws nothing: a surface reads `activePrompt` and hands the user's answer to `answer`.
- `src/keyring/prompter_test.zig`: Drives the prompter on a private bus the way gnome-keyring-daemon does: a client exports a callback object, begins, performs a password prompt, decrypts the secret from the answer, and stops. The answers come from `Prompter.answer` directly, the path a surface also uses.
- `src/keyring/secret_exchange.zig`: The keyring's `sx-aes-1` secret exchange (gcr's GcrSecretExchange), so the typed keyring password reaches gnome-keyring-daemon without crossing the bus in clear. It must match gcr byte for byte:   - Diffie-Hellman over the 1536-bit MODP group of RFC 3526 (group 5),     generator 2; public keys go out as minimal big-endian bytes;   - the shared secret is left-padded with zeros to 192 bytes, then     HKDF-SHA256 (salt of 32 zero bytes, empty info) gives a 16-byte key;   - the secret is AES-128-CBC with PKCS#7 padding under a random IV. The wire form is in `exchange_wire.zig`, the cipher in `aes_cbc.zig`.

## src/launcher/

The app launcher: finding apps, searching, the calculator and launching.

- `src/launcher/app_icons.zig`: The pictures of the apps in the result rows: each desktop file's `Icon` looked up like tray icons (PNG only), scaled once to the row's icon size and kept while the launcher is open. An icon that cannot be found is remembered as missing too, so it is not searched for on every key.
- `src/launcher/app_index.zig`: The list of installed apps: reads every `.desktop` file under the `applications` folders of the XDG data directories, keeps the ones the launcher should show, and notices when a folder changed so the list can be rebuilt.
- `src/launcher/app_launch.zig`: Starts the app of a desktop entry: its `Exec` line split into arguments (field codes dropped), put behind the configured terminal for `Terminal=true` apps, then run detached from the shell in the home folder.
- `src/launcher/calculator.zig`: The launcher's calculator: evaluates arithmetic typed in the search field (`+ - * / % ^`, parentheses, decimals). Text that is not arithmetic gives an error, so the launcher then shows only apps.
- `src/launcher/desktop_entry.zig`: Reads one `.desktop` file into an `Entry` and decides whether the launcher should list it. Only the `[Desktop Entry]` group and unlocalised keys are read; `Name[de]` and friends are ignored for now.
- `src/launcher/exec_line.zig`: Turns the `Exec=` value of a desktop file into an argument list: splits it by shell-like quoting rules and removes the field codes (`%f`, `%U`, ...) that stand for files or URLs the launcher never passes.
- `src/launcher/fuzzy.zig`: Fuzzy matching and ranking of apps for the launcher. A query matches a text when its letters appear in order (case ignored); runs of consecutive letters and letters at the start of a word score higher.
- `src/launcher/launcher.zig`: The launcher's behaviour: opening (building or refreshing the app list and reading the use counts), turning keys and clicks into a new search, a new selection, a launch or a close, and saying what the panel shows. While `[launcher] enabled` is false it holds nothing and opens never.
- `src/launcher/launcher_layout.zig`: Where the launcher's parts sit on its full-screen surface: the panel centred across, a quarter down; the search field at its top; the result rows below. Also says what a pointer position is over. Pure geometry.
- `src/launcher/launcher_painter.zig`: Draws the launcher onto its full-screen surface: a dimmed backdrop, the panel with the search field (text and caret, or a hint when empty), and the result rows (icon, name, generic name), the selected one lifted. The buffer is premultiplied ARGB: shapes are drawn as opaque colours over a backdrop already darkened by its alpha, then `applyAlpha` gives every pixel its alpha, so the anti-aliased panel corners blend correctly.
- `src/launcher/launcher_panel.zig`: The launcher on screen: one overlay layer surface covering the first output (a dimmed backdrop with the panel in it) that takes the keyboard while it is shown. The surface and the keyboard are made on show and destroyed on hide, so a closed launcher holds neither. A click on the backdrop closes the launcher: covering the output is what lets the shell see that click. With animation on it fades in.
- `src/launcher/launcher_results.zig`: The rows the launcher shows for a search text: a calculator answer first when the text is arithmetic, then the best matching apps. Pure and allocation-free; the rows are kept in fixed arrays.
- `src/launcher/launcher_state.zig`: What the launcher's search field holds and which result row is selected, and what each key does to them. Pure: no Wayland and no files, so every key rule is tested here.
- `src/launcher/spawner.zig`: Starts a program fully detached from the shell: it gets its own session, no terminal, `/dev/null` for stdio, and is not our child, so it never becomes a zombie and survives the shell. This is the only launcher file that calls fork and exec.
- `src/launcher/usage.zig`: How often each app was launched, kept in a small text file with one `count<TAB>desktop-id` line per app. The launcher ranks used apps higher.

## src/lock/

The lock screen and its password check through PAM.

- `src/lock/auth_check.zig`: One password check in a child process, so a slow or hanging PAM module never blocks the shell. The shell writes the password into a pipe; the child runs PAM and writes one result byte into another pipe (see `auth_protocol.zig`), which the shell's loop polls. A check that takes longer than `timeout_ms` is killed.
- `src/lock/auth_protocol.zig`: What the shell and its password-checking child say to each other over two pipes: the shell writes the password and closes its end; the child reads it to the end, runs PAM and answers with one result byte.
- `src/lock/auth_target.zig`: Whose password the lock screen checks and with which PAM service: the user the shell runs as, and `[lock] pam_service` when its service file exists, else `login`. Worked out once per lock, before the child that runs PAM is forked, so the child only reads it.
- `src/lock/c.h`: The C headers that the build translates into the `pam_c` Zig module. Only `pam_auth.zig` in this folder uses that module.
- `src/lock/failure_delay.zig`: Slows down guessing: after a few wrong passwords in a row, the next try has to wait a while. A correct password resets the count.
- `src/lock/lock_painter.zig`: Draws one lock surface: the theme's surface colour over the whole monitor, a password field in the middle with one dot per typed character, a status line under it, and above it the user name, the date and the big time. Colours come from the theme: `error` marks a wrong password.
- `src/lock/lock_panel.zig`: The lock screen on the screen: the session lock, one lock surface per monitor (made for monitors that appear while locked, dropped for ones that go), and the keyboard. Everything is made by `begin` and freed by `unlock`, so an unlocked shell holds none of it. If the shell stops while locked, `deinit` lets go without unlocking: the screen stays locked.
- `src/lock/lock_state.zig`: The lock screen's behaviour without any I/O: whether the screen is locked, the typed password, the line under the field, and what keys and check results lead to. The caller starts the PAM check when this says `submit` and unlocks when it says `unlock`.
- `src/lock/pam_auth.zig`: Checks a password with PAM: `pam_authenticate` and then `pam_acct_mgmt` for one user and service, answering PAM's password questions with the given password. It may block for as long as the PAM modules like, so the shell only calls it in a child process (`auth_check.zig`). This is the only file that touches the PAM C API.

## src/loop/

The event loop's sources and features: each one connects a service or surface to the loop.

- `src/loop/audio_source.zig`: Hooks audio into the loop: one slot for the PipeWire loop's fd, connected only while a bar shows `audio` or the OSD is on, and the default sink's volume and mute handed to the bars (and the OSD) when they change. Also runs the `volume` commands.
- `src/loop/client_requests.zig`: Takes each client's request off the socket and answers the loop's own commands (`ping`, `quit`, `reload`); every feature command goes to `commands.zig`. Also reloads the config, whether a client asked or the file changed.
- `src/loop/clipboard_source.zig`: Hooks the clipboard history into the loop: it binds data-control while `[clipboard]` is on, reads each new selection through a polled pipe, serves pastes of the selection it sets, and answers `clipboard list|clear|copy <index>`. Nothing is bound or stored while off.
- `src/loop/clock_source.zig`: Hooks the clock into the loop: one slot for its timer, open only while a bar or the desktop clock shows time, and the time text handed to the bars on each tick. The desktop clock's surfaces are redrawn from here too, so one timer serves both.
- `src/loop/commands.zig`: Answers the features' commands over IPC (`launcher show`, `clipboard copy 3`, `volume up`, ...). For each one it parses the verb, runs the feature's command, shows the result and sends the one reply line. The loop's own commands (`ping`, `quit`, `reload`) stay in `client_requests.zig`.
- `src/loop/controls_feature.zig`: Hooks the control centre into the loop: it follows `[controls]`, runs the `controls toggle|show|hide` commands, takes the keys and clicks the panel delivers, keeps the header's uptime current (the loop's poll timeout, only while the panel is open and shows the header), runs the settings command, keeps the idle inhibit toggle's inhibitor, and leaves requests when the panel wants the power menu, the settings window, different data readers or fresh data. It polls nothing.
- `src/loop/deadline_timer.zig`: A one-shot timer on the monotonic clock for a source with a single deadline (the dock's tooltip and hide delays): a timerfd that the loop polls, set to an absolute time in milliseconds or stopped.
- `src/loop/dock_source.zig`: Hooks the dock into the loop: while `[dock] enabled` is on it follows the compositor's window list, keeps the desktop-app index, the pinned ids and the item icons, rebuilds the items whenever a window or pin changes, turns pointer input into activations, launches, pins and closes, and runs the one timer of the tooltip and auto-hide delays. Nothing is bound, indexed or drawn while it is off.
- `src/loop/keyring_source.zig`: Hooks the keyring prompter into the loop: one slot for its session bus, open only while `[keyring] enabled` is true. The prompt card is drawn by `prompt_source.zig`; in debug builds the `RYOKU_TEST_KEYRING_ANSWER` variable makes the source answer every prompt with its value, so checks can drive the protocol without a surface.
- `src/loop/launcher_feature.zig`: Hooks the app launcher into the loop: it follows `[launcher]`, runs the `launcher toggle|show|hide` commands, takes the keys the launcher's keyboard delivers, and hands the bars what the panel shows. It polls no file descriptors: keys come over the Wayland connection, and the key repeat timer belongs to the panel's keyboard (polled by the event loop).
- `src/loop/lock_source.zig`: Hooks the lock screen into the loop: it follows `[lock]`, answers the `lock` command, takes the keys the lock surfaces deliver, runs the PAM check in a child (its result pipe is this source's poll slot, with the check's timeout), and hands the panel what to show. The screen is only unlocked after PAM accepted the password; turning `[lock]` off while locked does not unlock.
- `src/loop/mango_source.zig`: Hooks Mango into the loop: one slot per watch connection, open only while a bar shows tags or a title, the Mango state handed to the bars, and tag switches sent back to Mango.
- `src/loop/music_source.zig`: Hooks the music module into the loop: one slot for its own session bus, open only while a bar shows `music`, the chosen player's state and cover art handed to the bars, and the popout's buttons sent to the player.
- `src/loop/notification_source.zig`: Hooks the notification server into the loop: one slot for its session bus, open only while `[notifications] enabled` is true, and the expiry timer folded into the poll timeout. It copies the popups out of the store into cards for the popup surface and carries card clicks back.
- `src/loop/osd_requests.zig`: Answers the `volume` and `brightness` commands. They work whether or not the OSD is on; the OSD (when on) shows the change because it follows the volume and the backlight, not because of the command.
- `src/loop/osd_source.zig`: Hooks the volume and brightness display into the loop. While `[osd] enabled` it follows the backlight (see `backlight_watcher.zig`), is told the volume by the audio source, and keeps the hide countdown as the loop's poll timeout. Off, it holds no descriptors and costs nothing. The panel itself is drawn by the bars' `osd` (see `osd_panel.zig`). The backlight watcher is also what the open control centre's brightness slider reads, so it runs while either of them wants it, and only once.
- `src/loop/overlay_routes.zig`: Hands the overlays' input to the sources that own them: keys, what the pointer did, and surfaces the compositor closed. The overlay set decides which overlay an input is for; this file only knows which source owns that overlay, with one switch per kind of input.
- `src/loop/overview_feature.zig`: Hooks the overview into the loop: it follows `[overview]`, runs the `overview toggle|show|hide` commands, fetches Mango's monitors and windows when it opens (and again on Mango changes while open, see `refresh`), takes the keys and clicks the overview's surface delivers, and sends the tag switch or window focus they lead to. Nothing is fetched or kept while it is closed. It polls nothing.
- `src/loop/pointer_routes.zig`: Hands what the pointer did on the bars and popout cards to the sources that own what was hit: tags go to Mango, tray icons to the tray, popout triggers and cards to the popouts (and their sliders and buttons to audio, the system indicators and music), the control centre button to the control centre, and input on an overlay to `overlay_routes.zig`.
- `src/loop/polkit_source.zig`: Hooks the polkit agent into the loop: one slot for its system bus and one for the helper of the shown request, open only while `[polkit] enabled` is true. The prompt card is drawn by `prompt_source.zig`; in debug builds the `RYOKU_TEST_POLKIT_ANSWER` variable makes the source answer every question with its value, so checks can drive the protocol without a surface.
- `src/loop/poll_slot.zig`: What every loop source shares: an empty poll slot, the "wait forever" timeout, and how two sources' timeouts combine into one `poll` timeout.
- `src/loop/popout_source.zig`: Hooks the popouts into the loop: the open/close logic of `popout_controller.zig` and the one timer it needs, a timerfd on the monotonic clock. The timer exists only while popouts are on and some shown module has one; the card itself is made only when a popout opens.
- `src/loop/power_feature.zig`: Hooks the power menu into the loop: it follows `[power]`, runs the `power toggle|show|hide` commands, takes the keys and clicks the menu's surface delivers, runs the action the menu hands back (or asks the lock screen for Lock, see `leaveRequests`), and gives the bars what the panel shows. It polls nothing: keys come over the Wayland connection, and the key repeat timer belongs to the panel's keyboard.
- `src/loop/prompt_source.zig`: The prompt card and the two things that ask for a password, which it owns: the polkit agent and the keyring prompter. It polls their buses; after they did their work, `follow` looks at what they wait for and shows the card for it (polkit first). Keys and clicks on the card are turned into answers (`handleKey`, `handlePress`) that go back to the backend that asked. The typed password lives only in the card's state and is wiped as soon as it is sent. Nothing here logs a password.
- `src/loop/request.zig`: The requests one source leaves for another. A request is plain data: it names what should happen, never who does it, so the sender needs no pointer to the receiver. The request router delivers them (see request_router.zig).
- `src/loop/request_delivery.zig`: Carries out the requests sources leave for each other: the receiver the request router hands each request to (see request_router.zig). This is the one file that knows which source does what another one asked for, so sources never call each other.
- `src/loop/request_router.zig`: The request router: the one place requests between sources are delivered. Sources push requests into a fixed-size queue while they work; after each loop wake the router drains the queue and hands each request to a receiver, which knows which source carries it out.
- `src/loop/screenshot_source.zig`: Hooks the screenshot tool into the loop: answers `screenshot ...`, freezes the screen and shows the selection overlay, takes its keys and pointer input, saves pictures, then copies them (through the clipboard history when it is on, else through a selection of its own) and announces them with a notification. Off (`[screenshot] enabled = false`): the verbs reply `disabled` and nothing is bound.
- `src/loop/settings_feature.zig`: Hooks the settings window into the loop: it follows the loaded config (`[settings] enabled` and the values the window shows), runs `settings toggle|show|hide [section]`, takes the keys and clicks the window's surface delivers, and writes what the window asks for into `shell.conf`. The file watcher then reloads the shell, and the window shows the reloaded values. It polls nothing.
- `src/loop/sources.zig`: The optional sources and features the loop follows, kept in one table so the loop handles them all the same way. Sources (Mango, the clock, the tray, the system-bus indicators, audio, music, the OSD, notifications, the password prompt with its polkit agent and keyring prompter, the popouts, the lock screen, the clipboard, the palette file, the wallpaper, the screenshot tool) have file descriptors to poll. Features (the launcher, the power menu, the control centre, the overview, the settings window) have nothing to poll: they only answer commands, keys and clicks.
- `src/loop/stop_signals.zig`: SIGINT and SIGTERM as a file descriptor, so the loop can wait for a stop request like for any other event.
- `src/loop/system_source.zig`: Hooks the system-bus indicators into the loop: one slot for the shared system bus, open only while a bar shows battery, network or bluetooth (or the open control centre needs their readers), and each reader started only while its module is shown or the control centre asks for it.
- `src/loop/theme_source.zig`: Hooks the generated palette file into the loop. While `[theme] source = matugen` it watches the file's directory, reads the file when it changes and hands the bars the palette: the config's colours with the file's on top, except roles the config set by hand. With `source = static` it opens and reads nothing.
- `src/loop/tray_source.zig`: Hooks the tray into the loop: one slot for its session bus, open only while a bar shows the tray, its icons handed to the bars, and clicks on icons sent to their items.
- `src/loop/wallpaper_retheme.zig`: Makes the theme colours from the wallpaper: runs `matugen` on the picture in a child (so the loop never waits), maps its JSON to the palette file with `matugen_colors.zig` and writes `[theme] colors_file` through a temporary file and a rename. The theme source's watcher then repaints the shell. A missing or failing matugen is logged once and the theme stays.
- `src/loop/wallpaper_source.zig`: Hooks the wallpaper into the loop. It waits on nothing (no poll slot): the wallpaper changes only when the config does or a client sends `wallpaper set`, so this source loads the remembered choices at `sync`, answers the `wallpaper` command and hands the panel what to show.

## src/

The shell's source code. main.zig is where the program starts.

- `src/main.zig`: Entry point of `ryoku-shell`. As `daemon` it shows a bar on every monitor and answers commands until told to stop; with other words it is the client that sends them to the daemon.

## src/mango/

Talking to the Mango compositor over its IPC socket (tags, windows, titles).

- `src/mango/fake_mango.zig`: A stand-in for Mango's socket, for tests only. It listens in a temporary directory; a test accepts a connection and plays Mango's side by hand.
- `src/mango/line_splitter.zig`: Cuts the byte stream from Mango's socket into lines. A stream socket may split one line over several reads or deliver several lines in one read, so the bytes are kept here until a `\n` shows up. The buffer is fixed, so there is no heap use.
- `src/mango/mango_clients.zig`: Mango's list of windows (its "clients"), as `get all-clients` reports it: `{"clients":[{"id":3,"title":..,"appid":..,"monitor":..,"tags":[1], "x":..,"y":..,"width":..,"height":..,"is_floating":..,...}]}`. Parsing is pure: one JSON line in, a fixed-capacity `ClientList` out, so the list owns no heap memory.
- `src/mango/mango_socket.zig`: Talks to Mango over its unix socket: long-lived `watch` connections that feed a `MangoState`, and one-shot requests such as switching the tag.
- `src/mango/mango_state.zig`: What the shell knows about Mango: its monitors, which one is focused, the tags 1-9 of each and the focused window title. `applyLine` feeds it one JSON line from Mango's IPC. The state owns no heap memory, so the bar can copy it freely.
- `src/mango/mango_watcher.zig`: Follows Mango's state for the daemon: two `watch` connections (monitors and tags) feeding one `MangoState`, read from the event loop. When Mango goes away the watcher stops; there is no reconnect timer, a config reload opens a new watcher instead.

## src/music/

The playing media, read from MPRIS players over D-Bus.

- `src/music/cover_art.zig`: The cover art the music popout shows: the PNG file the player names, decoded and scaled once when the path changes, and kept until the next change. Anything that is not a readable PNG gives no picture.
- `src/music/fixed_text.zig`: Text copied out of a D-Bus message, which only lives for one callback, into a fixed buffer, so keeping it costs no allocation. The buffer is zero-filled past the text, so two equal texts compare equal byte for byte (`std.meta.eql`), which is how the bars see whether anything changed.
- `src/music/mpris_reader.zig`: Follows the MPRIS media players on the session bus: which `org.mpris.MediaPlayer2.*` names exist (`ListNames`, then `NameOwnerChanged`), and each player's `PlaybackStatus` and `Metadata` (`GetAll`, then `PropertiesChanged` on `/org/mpris/MediaPlayer2`). The bar shows the player `PlayerList` chooses. The reader owns its own bus connection, which exists only while a bar shows `music`.
- `src/music/mpris_reader_test.zig`: Tests of `mpris_reader.zig`, against a small player served on a private bus in the same thread: the reader finds it, reads its track, follows a change and notices it leaving.
- `src/music/music_state.zig`: What the music module and its popout show: the chosen MPRIS player's playback status and track. Plain values with fixed buffers, so the bars can keep a copy and compare it to see whether to repaint.
- `src/music/player_list.zig`: The MPRIS players on the session bus and which one the shell follows: a playing one, else the one active most recently. No bus code here, so the choice can be tested on its own.

## src/network/

Network and Wi-Fi state, read from NetworkManager over D-Bus.

- `src/network/network_manager_reader.zig`: Follows NetworkManager on the system bus: the manager's `State`, `PrimaryConnection` and `PrimaryConnectionType`, and for wifi the `Strength` of the access point the primary connection uses. One `GetAll` for each start state, then `PropertiesChanged`. Logs one line per change.
- `src/network/network_state.zig`: What the bar knows about the network: how the machine is connected, the wifi signal strength, and which icon and log line show that. No D-Bus here, so it can be tested alone.
- `src/network/path_buffer.zig`: A D-Bus object path copied out of a message, which only lives for one callback. Fixed size, so keeping one costs no allocation.
- `src/network/wifi_reader.zig`: Follows NetworkManager's wifi for the network popout: whether the radio is on (`WirelessEnabled`), the access points the wifi device sees, and which of them have a saved connection. Also carries out the popout's two requests: switch the radio, and join a saved network. Runs only while a bar shows the network with popouts on. Reads once, then re-reads the list when the device announces `AccessPointAdded`, `AccessPointRemoved` or a new active access point.
- `src/network/wifi_reader_test.zig`: Tests of `wifi_reader.zig`.
- `src/network/wifi_state.zig`: What the network popout knows about wifi: whether it is on and the access points in range, best first. No D-Bus here, so it can be tested alone.

## src/notifications/

The notification server and the cards it draws.

- `src/notifications/bounded_text.zig`: A piece of text with a fixed capacity, stored inside its owner. Senders of notifications control the text, so every string is cut to a named size instead of allocating whatever arrives.
- `src/notifications/card_layout.zig`: Where everything on a notification card goes, and what a click at a point of the card hits. Pure numbers, so the drawing and the clicks always agree and both are tested without a compositor.
- `src/notifications/card_painter.zig`: Draws one notification card onto a canvas exactly its size (see `card_layout.zig` for where things go): background, icon, app name and time, close spot, summary, body lines and action buttons. The rounded corners are cut by the caller, after any fade.
- `src/notifications/expiry.zig`: How long a notification stays up: the timer rule in one pure function.
- `src/notifications/hints.zig`: Reads the `a{sv}` hints of a `Notify` call: urgency, transient, an icon path and icon pixels. Other hints are skipped.
- `src/notifications/image_hint.zig`: Turns the raw pixels of an `image-data` hint into the RGBA image the cards draw. Senders pick the layout (rows may be padded, alpha is optional), so every size is checked before a byte is read.
- `src/notifications/ipc_reply.zig`: Answers the `notifications` and `dnd` commands of `ryoku-shell`: the text the client prints, built from the running server.
- `src/notifications/markup.zig`: Turns a notification body into plain text for the card. Senders may use the spec's simple markup (`<b>`, `<i>`, `<u>`, `<a href=...>`, `<img>`); the card draws one plain font, so tags are dropped, the five XML entities become their characters, and line breaks become spaces (the card wraps the text itself).
- `src/notifications/notification.zig`: One notification as the shell keeps it: the text fields in fixed buffers with named size caps, the actions, and an optional icon image.
- `src/notifications/notification_store.zig`: The notifications the shell holds: a history and the popups on screen, with the rules for replacing, repeating, expiring and Do Not Disturb. It knows nothing of D-Bus or drawing, so every rule is tested here. Time is passed in (monotonic milliseconds) so tests need no clock.
- `src/notifications/notification_store_test.zig`: Tests for `notification_store.zig`: the replace, repeat, expiry, history and Do Not Disturb rules, with time passed in by hand.
- `src/notifications/popup_icon.zig`: The picture a notification card shows: the sender's `image-data` pixels when it sent some, else its icon name (looked up in the icon theme like tray icons) or file path, decoded as PNG. Scaled once to the card's icon size; anything else (SVG icons, missing files) gives no picture and the card draws its plain fallback.
- `src/notifications/popup_motion.zig`: How a new notification card looks part of the way through appearing: it slides in from the screen edge of its corner and fades in. Applied to a finished card (premultiplied ARGB with its corners cut), so fading is scaling every channel, alpha included.
- `src/notifications/popup_stack.zig`: The notification popups on screen: one overlay layer surface in the configured corner holding the cards stacked, newest nearest the corner. The surface is made when the first popup appears and destroyed when the last one goes, so with no popups nothing is held. It grows and shrinks with the stack. With animation on, each new card slides in and fades in.
- `src/notifications/popup_view.zig`: What the popup cards show, copied out of the store: plain values (text, the buttons, the scaled icon), so the drawing side never points into the store. `CardList` rebuilds the copies when the store changed and keeps the icons of cards whose content did not.
- `src/notifications/server.zig`: The `org.freedesktop.Notifications` service on the session bus. It claims the name only while it exists, turns `Notify` calls into entries of the store, and sends `NotificationClosed` and `ActionInvoked` back. It draws nothing: popups are the job of a surface that reads `store`.
- `src/notifications/server_test.zig`: Tests for `server.zig`: a client on a private bus calls the notification service and listens to its signals.

## src/osd/

The on-screen display for volume and brightness changes.

- `src/osd/osd_commands.zig`: The words of the `volume` and `brightness` commands (`volume up`, `brightness set 40`, ...) and what each does to a level. Pure text and numbers, so keybinds can rely on it and tests cover it.
- `src/osd/osd_model.zig`: What the on-screen display shows and when: a pure model with no windows and no clock of its own (the caller passes the time), so the rules are tested alone. A change shows the panel and starts the hide countdown; the first reading of a source and anything within the grace period after it connects is only remembered, so logging in does not flash the panel.
- `src/osd/osd_panel.zig`: The on-screen display on screen: one small overlay card with an icon, a value bar and the percent. The surface is made when a value is shown and destroyed when it is hidden, so while hidden nothing is held. It has an empty input region, so clicks pass through to the windows below. With animation on it fades in when it appears.

## src/overlays/

The set of overlays (panels on top of everything) and how input reaches them.

- `src/overlays/overlay_input.zig`: Keyboard and pointer input of the overlays, for the overlay set. Only one keyboard is open at a time, so the keys come from whichever keyboard overlay holds it, and the one key-repeat timer follows that overlay. The pointer goes to the overlay that owns the surface under it. Each overlay answers in its own feature's terms; this file wraps the answer in a union named after the overlay, so the loop routes it with one switch. The helpers are generic over the set so tests can use stand-in overlays.
- `src/overlays/overlay_screen.zig`: What every overlay needs to make, size and fill its surfaces. The bar set lends one to the overlay set for each show, so a source hands over only a view and never a Wayland handle.
- `src/overlays/overlay_set.zig`: The overlay set: every overlay surface of the shell (notification popups, volume display, launcher, power menu, overview, lock screen, control centre, dock, wallpaper, settings window and the rest), one field each. It owns their lifetime: showing, the own icon font, redraw and letting the pointer go from a surface that went. It also owns their input: the one key-repeat timer, the key drain, surface loss and pointer hit-testing (see `overlay_input.zig`). Sources hand it a view through the bar set's `showOverlay`; a new overlay adds a field here, not to the bars. The popout card stays with the bars because it draws the bars' data.
- `src/overlays/pointer_gesture.zig`: What the pointer did on an overlay surface, in the one shape every overlay's `pointerInput` takes: where it is and what it did there. The pointer router turns Wayland pointer events into this; each overlay turns it into its own feature's input.

## src/overview/

The overview of all tags and their windows.

- `src/overview/overview_contents.zig`: What the overview shows, sorted into its nine tag cells: the windows of one monitor (from Mango's client list) grouped by tag, plus which tags are active or urgent and the monitor's area, which scales window positions into a cell. Pure: built from parsed Mango data, no I/O.
- `src/overview/overview_icons.zig`: The pictures of the overview's windows: a window's app id names its desktop file (`<app id>.desktop`, case ignored), whose `Icon` is looked up through the launcher's app index and icon cache. Without a desktop file the app id itself is tried as an icon name. Everything is loaded on open and freed on close, so a closed overview holds no pictures.
- `src/overview/overview_layout.zig`: Where the overview's parts sit on its full-screen surface: a centred panel holding a grid of nine tag cells (shaped like the monitor), each with its tag number on top and its windows as boxes placed where they sit on the monitor, scaled down. Also says what a pointer position is over. Pure geometry.
- `src/overview/overview_model.zig`: The overview's behaviour: opening and closing on the `overview` commands, the selected cell and window, and turning keys and clicks into a new selection, a tag to show, a window to focus or a close. It does no I/O: the caller fills `contents` from Mango before opening and sends the switch the model hands back. While `[overview] enabled` is false it never opens.
- `src/overview/overview_painter.zig`: Draws the overview onto its full-screen surface: a dimmed backdrop, the panel, and the nine tag cells with their number and window boxes (app icon centred, title below). The active tag is outlined in `primary`, an urgent tag's number is drawn in `error`, empty tags are dimmed (or left blank with `show_empty = false`). Colours come from the theme; the alpha is set like the launcher's (`launcher_painter.applyAlpha`).
- `src/overview/overview_panel.zig`: The overview on screen: one overlay layer surface covering the focused monitor's output (a dimmed backdrop with the grid in it) that takes the keyboard while it is shown. The surface and the keyboard are made on show and destroyed on hide, so a closed overview holds neither. A click on the backdrop closes it: covering the output is what lets the shell see that click. With animation on it fades in. Shaped like the power menu's panel.

## src/password_field/

The password text field the lock screen and prompts share.

- `src/password_field/password_field.zig`: The lock screen's password, typed into a fixed buffer that never grows (so no copy is left behind in freed memory) and is wiped with `secureZero` whenever it is cleared. Its bytes are never logged.

## src/polkit/

The polkit agent: asks for a password when an app needs admin rights.

- `src/polkit/agent.zig`: The PolicyKit authentication agent on the system bus. It registers with polkitd for our login session; polkitd then calls `BeginAuthentication(action_id, message, icon_name, details, cookie, identities)` when an app asks for rights that need a password, and waits for the reply: an empty one when the user authenticated, an error when not. The PAM conversation runs in polkit's privileged helper (see `conversation.zig`), which tells polkitd the result itself. One request is shown at a time; others wait in `request_queue.zig`.
- `src/polkit/agent_test.zig`: Tests for `agent.zig` on a private bus: a stand-in polkitd owns the authority name, accepts (or refuses) the registration and calls `BeginAuthentication`; a shell script plays polkit's helper and accepts only `ryoku-test`. Nothing here talks to the real polkit.
- `src/polkit/conversation.zig`: One authentication: the talk with polkit's helper for one request, with up to `max_attempts` tries as upstream allows. It keeps what a prompt surface shows (the helper's question, info and error lines) and passes the typed answer on. The password is written straight to the helper and never kept or logged here.
- `src/polkit/helper_process.zig`: Opens one conversation with polkit's privileged helper, which runs PAM for the agent and tells polkitd the result itself. polkit 126 and newer run the helper from a systemd socket (`/run/polkit/agent-helper.socket`): connecting starts a privileged helper on that connection, which first reads the user name and the cookie as two lines. Older installs have a setuid binary instead, run here over two pipes: setuid, it takes the user as its argument and reads only the cookie; without setuid it takes `--socket-activated` and reads both lines (that is also what the checks' fake helper gets). Either way the rest is the line protocol in `helper_protocol.zig`.
- `src/polkit/helper_protocol.zig`: The line protocol of polkit's `polkit-agent-helper-1`, which runs the PAM conversation for the agent. The helper prints one line per PAM message: `PAM_PROMPT_ECHO_OFF <text>` and `PAM_PROMPT_ECHO_ON <text>` wait for one answer line on its stdin, `PAM_TEXT_INFO <text>` and `PAM_ERROR_MSG <text>` are only shown, and a last `SUCCESS` or `FAILURE` gives the verdict. The helper escapes each text with GLib's `g_strescape`, so `unescape` turns it back (GLib's `g_strcompress`).
- `src/polkit/identity.zig`: Which user the agent authenticates as. polkitd lists the identities that may authorise an action (`a(sa{sv})`: a kind such as `unix-user` and its details, here the `uid`). The agent prefers the user running the shell when listed (the common "an app wants your password" case), else the first unix user (usually root for admin actions), and names it with the login name that polkit's helper expects.
- `src/polkit/request_queue.zig`: The `BeginAuthentication` calls waiting for an answer. polkitd may ask again before the first request is done (two apps at once); the agent shows one at a time, oldest first, and keeps the others here with the call it must still reply to.
- `src/polkit/subject.zig`: Who the agent speaks for. polkitd ties an agent to a login session: the `unix-session` subject with its `session-id`. The id comes from `XDG_SESSION_ID` when the session manager set it, else from logind's `GetSessionByPID` for our own process. Also the locale polkitd uses for the action messages it sends.
- `src/polkit/test_script.zig`: For tests only: writes a small shell script into a testing temp folder and gives its absolute path, so tests can stand in a fake polkit helper without touching the real one.

## src/popout/

Popouts: the small panels that open under bar modules.

- `src/popout/audio_popout.zig`: The audio popout: the output device's name, a volume slider with its percent, a mute switch and the list of output devices, where a click makes one the default.
- `src/popout/battery_popout.zig`: The battery popout: a big battery icon with the charge, what the battery is doing, and UPower's estimate of the time to empty or to full.
- `src/popout/bluetooth_popout.zig`: The bluetooth popout: a power switch and the paired devices. A click on a device connects it, or disconnects it when it is connected. There is no pairing and no scanning.
- `src/popout/music_popout.zig`: The music popout: the cover art (only a local PNG), the title, artist and length of the track, and previous / play-pause / next buttons. The position in the track is not shown.
- `src/popout/network_popout.zig`: The network popout: how the machine is connected, a switch for the wifi radio, and the access points in range. A click on one joins it when a saved connection for it exists; there is no password entry.
- `src/popout/popout_content.zig`: Sends each popout to its own file: how big its card is, how it draws and what a click on it asks for. A new popout adds one line to each switch and, when it shows new state, a field to `Data`.
- `src/popout/popout_control.zig`: Opens and closes the popout card for the bar set, and says what it shows. Kept apart from `bar_set.zig` so that the set only manages bars.
- `src/popout/popout_controller.zig`: When a popout opens and closes. Hovering a trigger opens its popout after a short delay; leaving both the trigger and the card closes it after a grace delay, so the pointer can cross the gap between them. A click on the trigger pins the popout open until the trigger is clicked again, the bar is clicked elsewhere or the card's close spot is clicked.
- `src/popout/popout_input.zig`: The pointer inputs a popout card reacts to, and the actions they can ask the shell for. A popout with controls adds its actions here (for example `set_volume`) and the event loop carries them out.
- `src/popout/popout_kind.zig`: Which popouts exist, which bar module opens each, and how the pointer's place is described to the popout logic: over a trigger module on some bar, over the open card, or elsewhere.
- `src/popout/popout_reveal.zig`: How a card looks part of the way through opening or closing: it unrolls from the bar (only the rows nearest the bar show, with rounded corners on the part that shows) while its content fades in from the plain card colour. The fade pre-mixes colours, so the buffer needs no extra alpha. Fully shown, the card is exactly what `card.finish` makes.
- `src/popout/popout_surface.zig`: One open popout: a layer-shell card under (or, for a bottom bar, above) its trigger module, centred on it and kept on the output. It is made when the popout opens and freed when it closes, so a closed popout costs nothing. It never takes the keyboard. With animation on it unrolls from the bar on open and rolls back up before it goes on close.

## src/popout/widgets/

Building blocks the popouts share (cards, buttons, rows).

- `src/popout/widgets/card.zig`: The card a popout draws on: the whole surface in `surface_container` with rounded corners. The surface's buffer has an alpha channel; widgets draw opaque colours as usual and `finish` then makes the corners see-through, so the desktop shows past the curve.
- `src/popout/widgets/close_spot.zig`: A small round close button with a cross: the close spot at the end of a popout's header row and on each notification card.
- `src/popout/widgets/header_row.zig`: The first row of a card: an icon and a title on the left and, at the right end, a close spot that shuts the popout when clicked.
- `src/popout/widgets/icon_button.zig`: A round button with an icon in the middle, such as play or next. The main button of a row is filled with the primary colour, the others with a raised surface colour.
- `src/popout/widgets/list_row.zig`: A clickable row of a list, such as a device or an access point: an icon, a text and a trailing state on the right. The selected row is lifted with a lighter background.
- `src/popout/widgets/paint_kit.zig`: What every popout widget draws with (fonts, icons, colours) and the few measures they share, so the widgets line up in every card.
- `src/popout/widgets/slider.zig`: A horizontal slider for a percent, such as the volume: a thin track, its filled part in the primary colour and a round handle. A click or drag sets the value where the pointer is; a scroll steps it.
- `src/popout/widgets/text_row.zig`: A row of a card with a dim label on the left and its value on the right, such as "State  Discharging".
- `src/popout/widgets/toggle_button.zig`: An on/off switch: a pill-shaped track with a round knob, on the right and in the primary colour when on.

## src/power/

The power menu: lock, log out, suspend, reboot, power off.

- `src/power/power_actions.zig`: What the power menu's buttons do. Suspend, restart and shut down are calls to logind on the system bus (`org.freedesktop.login1.Manager`), which is opened only for the moment of the call. Lock and log out run a command from `[power]` when one is set; otherwise log out asks Mango to quit (`dispatch quit`) and lock only logs. With `[lock]` on, Lock (and Suspend with `lock_before_suspend`) go to the shell's own lock screen instead; see `lockRequestFor`. This is the only power file that touches the bus or a process.
- `src/power/power_layout.zig`: Where the power menu's parts sit on its full-screen surface: one panel in the middle holding either the row of five round action buttons with a label under each, or the confirm step's question with two wide buttons. Also says what a pointer position is over. Pure geometry.
- `src/power/power_menu.zig`: The power menu's behaviour: opening and closing on the `power` commands, turning keys and clicks into a new selection, a confirm step, an action to run or a close, and saying what the panel shows. It does no I/O: the action is handed back to the caller, which runs it. While `[power] enabled` is false it never opens.
- `src/power/power_painter.zig`: Draws the power menu onto its full-screen surface: a dimmed backdrop, the panel, and either the five round action buttons with their labels or the confirm step's question with Cancel and Confirm. Colours come from the theme; a button the system refuses is drawn dim. The backdrop and the panel's rounded corners are made see-through the same way as the launcher's (`launcher_painter.applyAlpha`).
- `src/power/power_panel.zig`: The power menu on screen: one overlay layer surface covering the first output (a dimmed backdrop with the panel in it) that takes the keyboard while it is shown. The surface and the keyboard are made on show and destroyed on hide, so a closed menu holds neither. A click on the backdrop closes the power: covering the output is what lets the shell see that click. With animation on it fades in.
- `src/power/power_state.zig`: What the power menu shows and what each key does to it: the five session actions, which one is selected, and the confirm step that asks again before an action that ends the session. Pure: no Wayland, no D-Bus, so every rule is tested here.

## src/preset/

The `ryoku-shell preset` command.

- `src/preset/preset_command.zig`: `ryoku-shell preset list|show <name>|apply <name>`. A file operation: it never talks to the daemon, which notices the new `shell.conf` through its config watcher.
- `src/preset/presets.zig`: The example configs shipped with the shell. The files live in `presets/` and are compiled into the binary, so `preset apply` works when the binary is installed alone. Also the pure parts of applying one: finding a preset by name and naming the backup of the file it replaces.

## src/prompt/

The password prompt window that polkit and the keyring share.

- `src/prompt/prompt_layout.zig`: Where the parts of the prompt card sit on its full-screen surface, and what a pointer position is over. The card is centred; from the top it holds a lock icon, the title, a message line, a detail line, the password field or fields, an optional checkbox, an error line and the Cancel and OK buttons. Pure geometry.
- `src/prompt/prompt_painter.zig`: Draws the prompt card onto its full-screen surface: a dimmed backdrop, the card with a lock icon, the title, the message lines, a field of dots per password, an optional checkbox, an error line and the Cancel and OK buttons. Colours come from the theme. Long lines are cut with an ellipsis so they stay inside the card.
- `src/prompt/prompt_panel.zig`: The prompt card on screen: one overlay layer surface covering the first output (a dimmed backdrop with the card in it) that takes the keyboard while it is shown. The surface and the keyboard are made on show and destroyed on hide. A click on the backdrop cancels the prompt: covering the output is what lets the shell see that click. Both the polkit agent and the keyring prompter use this one panel.
- `src/prompt/prompt_state.zig`: The prompt card's behaviour without any I/O: the typed password (or the new password and its confirmation), which field has the focus, the checkbox, and what keys and clicks lead to. The caller sends the answer when this says `submit` and tells the backend when it says `cancel`. The fields are fixed buffers wiped with `secureZero`; nothing here logs.

## src/screenshot/

Taking screenshots: choosing an area, drawing on it and saving.

- `src/screenshot/annotations.zig`: The marks drawn on a selected region before it is saved: rectangles, arrows, pen strokes and redactions (pixelated blocks). Points are kept in the region's own surface pixels, so the same marks can be drawn on the overlay and, scaled, on the captured picture that is saved.
- `src/screenshot/area.zig`: Rectangles and sizes for the screenshot tool: a rectangle from two drag corners, hit tests, clamping to an output, and moving a rectangle from surface (logical) pixels to captured pixels.
- `src/screenshot/image_selection.zig`: Puts one screenshot on the clipboard as `image/png` when the clipboard history is off: a data-control binding of its own, held only while the picture is the seat's selection, and the pastes it serves. With the history on, the clipboard source does this instead.
- `src/screenshot/overlay_painter.zig`: Draws one output's screenshot overlay: the frozen screen dimmed, the chosen rectangle clear with an outline, the marks on it, the toolbar under it and a hint naming the mode.
- `src/screenshot/save_path.zig`: Where a screenshot is saved: the configured folder with `~` turned into the home folder, and the file name pattern filled with the local time.
- `src/screenshot/screenshot_overlay.zig`: The screenshot overlay on screen: one overlay layer surface per output, each showing that output's frozen picture, and a keyboard taken by the surface on the focused output. Surfaces, keyboard and the frozen copies at surface size are made on show and freed on hide, so a closed tool holds nothing. What each surface shows comes from the open session.
- `src/screenshot/screenshot_session.zig`: One open screenshot: the frozen pictures of every output, what the user is choosing on them, the marks drawn on a chosen region, and the picture that is saved at the end. Keys and pointer input come in here and say whether the overlay must be drawn again, and whether to save or cancel. Pure (no compositor), so it is tested directly.
- `src/screenshot/screenshot_tool.zig`: The screenshot tool's saving: capture an output, encode the pixels as a PNG and write it under the configured folder and file name. Copying and notifying are the loop's job (see `screenshot_source.zig`), as they reach into the clipboard and the notification server.
- `src/screenshot/selection.zig`: What the user is choosing on the frozen screen: a dragged region, a whole output or a window. Positions are surface (logical) pixels of one output. Pure, so every rule is tested without a compositor.
- `src/screenshot/toolbar.zig`: The small toolbar under a selected region: where its buttons go and which one the pointer is on. Drawing is `overlay_painter.zig`'s job.
- `src/screenshot/window_fetch.zig`: Asks Mango where the windows are, for window mode: the monitors and their active tags (from the bars' watch when there is one, else asked once) and `get all-clients`. Without Mango window mode is hidden.
- `src/screenshot/window_targets.zig`: Turns Mango's window list into the rectangles window mode offers: the windows shown on each output's active tags, moved from Mango's global layout pixels into the output's own, topmost first (fullscreen, then floating, then tiled windows).

## src/session/

The `ryoku-shell install-session` command and the files it writes.

- `src/session/bind_syntax.zig`: A tiny reader for Mango's `bind[flags]=MODIFIERS,KEY,COMMAND,PARAMETERS` lines (syntax from Mango's wiki, "bindings-keys"), used to test that every key in `session/mango-ryoku-shell.conf` runs a real `ryoku-shell` command.
- `src/session/session_command.zig`: `ryoku-shell install-session [--print] [--force] [--systemd] [--runit]`: writes the Mango keybind snippet (and, when asked, the systemd user unit or the runit service) under `$XDG_CONFIG_HOME`, or prints them. It never talks to the daemon and never starts or enables anything itself.
- `src/session/session_files.zig`: The session files the shell ships (Mango keybinds, an optional systemd user unit and an optional runit service): their text, where they are installed, and what installing one should do. Pure text work; `session_command.zig` touches the disk.

## src/settings/

The settings window and the catalog that describes every config key once.

- `src/settings/catalog.zig`: The description of every setting the shell has: one entry per `shell.conf` section and key, with a label, a help line and the kind of control that edits it. The settings window and the `settings` commands read only this table; defaults and current values come from `schema` (see `valueText`). `catalog_test.zig` checks that this table and the schema never drift apart.
- `src/settings/catalog_targets.zig`: Where each simple catalog setting lives in a `Config`. The catalog names one small accessor per key, so the loader can set the field from the catalog's kind and range without looking fields up by their name. The accessors themselves live per section group in `targets/`. Keys without an accessor (lists, palette roles, values with extra checks) keep hand-written apply code in `config/apply/`.
- `src/settings/catalog_test.zig`: Keeps the settings catalog and the config schema in step: every schema field has a catalog entry, every entry is a real key whose default (and range ends and choices) the loader accepts, so the settings window can never offer a value the shell would reject.
- `src/settings/settings_keys.zig`: Turns a key press into what it means in the settings window, so the window's logic reads in words (next, step left, activate, ...) instead of `XKB_KEY_*` numbers.
- `src/settings/settings_layout.zig`: Where the settings window's parts sit on its surface: the window centred (its named size, clamped to the surface), the section list on the left, the page title, the scrolled rows of the page on the right and a status line at the bottom. Also the parts inside one row and what a pointer position is over. Pure geometry; the painter and the hit test share it.
- `src/settings/settings_message.zig`: The status line of the settings window: why the last write was refused, kept in a fixed buffer so the window's state can be copied.
- `src/settings/settings_painter.zig`: Draws the settings window onto its surface: a dimmed backdrop, the window, the section list (sections that are off are dimmed and carry a quick switch), the page title, the page's rows (`settings_row_painter`) and the status line. Only rows wholly inside their area are drawn, which is how scrolling clips. Colours come from the theme.
- `src/settings/settings_panel.zig`: The settings window on screen: one layer `top` surface over the first output (clear of the bar), a dimmed backdrop with the window centred in it, that takes the keyboard while shown. The surface and keyboard are made on show and destroyed on hide, so a closed window holds neither. A click on the backdrop closes the window.
- `src/settings/settings_requests.zig`: Answers `settings get|set|reset <section>.<key> [value]` (the window verbs `toggle|show|hide` go to `settings_feature.zig`): reads a value from the loaded config, or writes one into `shell.conf` through the config writer. The file watcher then reloads the shell, so nothing here changes the running config. Off (`[settings] enabled = false`) every verb replies `disabled`.
- `src/settings/settings_row_painter.zig`: Draws one row of a settings page: a setting (label, help line, its control and a Reset button), an item of an ordered list (name, Up, Down, Remove) or a list's add row (`<` name `>`, Add). The focused row is lit; a text field being typed into shows the typed text and a cursor.
- `src/settings/settings_stops.zig`: The focusable rows of one settings page, in order: one per setting, plus for an ordered module list one row per item and an "add" row. Tab and the arrow keys walk this list, and the layout gives each entry one row, so the two always agree. Built from the catalog and the loaded config (a list's rows depend on how many items it holds now).
- `src/settings/settings_types.zig`: The plain types the settings window shares with its panel and tests: commands, panes, outcomes, pointer input, a text edit and the view the panel draws.
- `src/settings/settings_window.zig`: The settings window's behaviour: opening on a page, moving between the section list and the page's rows, and turning keys, clicks and the wheel into a new focus, a scroll, a text edit or a write for the caller to do. It keeps no copy of the values: they are read from the loaded config, which the file watcher reloads after each write. No I/O here. While `[settings] enabled` is false it never opens.
- `src/settings/settings_window_test.zig`: Tests for `settings_window.zig`: opening, the focus model, the writes a key or click asks for, text editing and scrolling.
- `src/settings/settings_writes.zig`: The writes a settings control asks for: from the loaded value and what was pressed, the `section.key = value` (or the key to remove) that the settings source then writes into `shell.conf`. Pure: it reads the config and the catalog and returns the write.

## src/settings/targets/

Small accessors that let the catalog reach each Config field, one file per group.

- `src/settings/targets/appearance.zig`: Where the simple keys of `[theme]` and `[animation]` live in a `Config`; see `catalog_targets.zig`.
- `src/settings/targets/bar.zig`: Where the simple keys of `[bar]`, `[clock]` and `[tray]` live in a `Config`; see `catalog_targets.zig`.
- `src/settings/targets/controls.zig`: Where the simple keys of `[controls]` live in a `Config`; see `catalog_targets.zig`.
- `src/settings/targets/desktop_clock.zig`: Where the simple keys of `[desktop_clock]` live in a `Config`; see `catalog_targets.zig`.
- `src/settings/targets/dock.zig`: Where the simple keys of `[dock]` live in a `Config`; see `catalog_targets.zig`.
- `src/settings/targets/overlays.zig`: Where the simple keys of the overlay sections (launcher, notifications, osd, power, lock, overview, clipboard, polkit, keyring, settings) live in a `Config`; see `catalog_targets.zig`.
- `src/settings/targets/screenshot.zig`: Where the simple keys of `[screenshot]` live in a `Config`; see `catalog_targets.zig`.
- `src/settings/targets/wallpaper.zig`: Where the simple keys of `[wallpaper]` live in a `Config`; see `catalog_targets.zig`.

## src/settings/

The settings window and the catalog that describes every config key once.

- `src/settings/value_edit.zig`: The new file text a control asks for, worked out from the current value text: flip a switch, step a number, pick the next choice or palette role, and move, remove or add an item of an ordered list. Pure text in, text out; the settings source writes the result through the config writer, which still checks it the way loading would.
- `src/settings/value_text.zig`: Writes a config value back as the text `shell.conf` would hold for it, so the settings window and `settings get` show what the file means, and the catalog test can check that defaults survive a round trip.

## src/system/

The connection to the D-Bus system bus.

- `src/system/system_bus.zig`: The one system bus connection the battery, network and bluetooth indicators share. It is opened only while a bar shows one of them or an open control centre needs one of their readers, so the default config never touches the system bus.

## src/

The shell's source code. main.zig is where the program starts.

- `src/test_modules.zig`: Registers every module whose tests `zig build test` runs.

## src/text/

Fonts and text: fontconfig, FreeType and HarfBuzz behind a small wrapper.

- `src/text/c.h`: The C declarations text rendering uses, translated to Zig as `text_c`.
- `src/text/defaults.zig`: The font families the shell asks for until the config (task 10) can choose.
- `src/text/fit_text.zig`: Shortens a string so it fits a pixel width, for window titles.
- `src/text/font.zig`: The text API of the shell: open a font by family name, measure strings and draw them into a canvas.
- `src/text/font_face.zig`: FreeType: loads a font file at a pixel size, reports its line measures and turns single glyphs into coverage bitmaps.
- `src/text/font_finder.zig`: Asks fontconfig which font file to use for a family name.
- `src/text/glyph_cache.zig`: Keeps the glyph bitmaps of one face, so each glyph is rasterised only once.
- `src/text/shaper.zig`: HarfBuzz: turns a string into the glyphs of one face and says where each one goes, with kerning and ligatures applied.
- `src/text/wrap_text.zig`: Breaks a string into a few lines that each fit a pixel width, breaking at spaces where it can. The last line that is allowed gets an ellipsis when the text does not end there. Used for notification bodies.

## src/

The shell's source code. main.zig is where the program starts.

- `src/theme.zig`: The colours the shell draws with: the `Rgb` type and the palette of Material colour roles that every surface takes its colours from.

## src/theme_file/

Reading the matugen colour file into the theme.

- `src/theme_file/colors_path.zig`: Where the generated palette file lives: `[theme] colors_file` if set, else `$XDG_CACHE_HOME/ryoku/colors.json`, else `$HOME/.cache/ryoku/colors.json`. Pure text work, no file access.
- `src/theme_file/colors_reader.zig`: Reads the generated palette file (`colors.json`, written by matugen) and turns it into colour overrides for the palette. Pure text work: the caller reads the file.
- `src/theme_file/role_key.zig`: Turns the camelCase colour names of the generated palette file (`surfaceContainerHigh`) into the snake_case role names of the palette (`surface_container_high`).

## src/

The shell's source code. main.zig is where the program starts.

- `src/tool_api.zig`: The parts of the shell that the test tools in `tools/` may use, as the module `shell`. A module can only import files below its root, so the tools reach the Wayland wrapper through this file.

## src/tray/

The system tray (StatusNotifierItem host).

- `src/tray/host.zig`: The tray host: connects to the watcher (serving it ourselves when nobody else does), keeps `TrayState` in step with the items that register and leave, and re-reads an item's properties when it says they changed.
- `src/tray/host_test.zig`: Tests for the watcher and host on a private bus. A fake tray item is exported on its own connection, registers with the watcher the host serves, and changes or leaves while the host's state is watched.
- `src/tray/icon_lookup.zig`: Finds the PNG file for a tray item's icon name. Only PNG is looked for: an SVG-only icon is not found, and the tray draws a letter instead.
- `src/tray/item_action.zig`: What a click or scroll on a tray icon asks the item to do, and the StatusNotifierItem method call that carries it out.
- `src/tray/item_address.zig`: Turns the string an item passes to `RegisterStatusNotifierItem` into a bus name plus object path. Items send either their bus name, an object path (the bus name is then the message sender), or `name/path`.
- `src/tray/item_reader.zig`: Reads the reply of `Properties.GetAll` on `org.kde.StatusNotifierItem` into `ItemProperties`. The only place that knows the property names and their D-Bus types.
- `src/tray/tray_icon.zig`: Turns what a tray item offers (an ARGB32 pixmap, or an icon name that points at a PNG) into a square RGBA picture the bar can blit.
- `src/tray/tray_icons.zig`: The tray icons ready to draw: one entry per visible item, in registration order. An item's picture is decoded once and kept until what it was made from (icon name, theme path or pixmap) changes.
- `src/tray/tray_service.zig`: The tray as the event loop sees it: one session bus connection, the watcher/host on it, and the icons ready to draw. It exists only while the bar shows the `tray` module, so the default config opens no bus at all.
- `src/tray/tray_state.zig`: What the tray shows: the list of StatusNotifierItems and their properties, as plain Zig data with no D-Bus types. `generation` goes up whenever something visible changes, so the bar knows when to repaint.
- `src/tray/watcher.zig`: The `org.kde.StatusNotifierWatcher` service: the registry where tray items and tray hosts announce themselves. The shell serves it only when no other program already owns the name (see `host.zig`).

## src/

The shell's source code. main.zig is where the program starts.

- `src/version.zig`: The version of the shell, kept here so no other source file repeats it.

## src/wallpaper/

The wallpaper: drawing it, fading between pictures and making colours from it.

- `src/wallpaper/crossfade.zig`: A crossfade between two wallpaper pictures of the same size: the old pixels, the new pixels and a tween from 0 to 1. The two pixel copies exist only while the fade runs; `deinit` frees them.
- `src/wallpaper/fill_placement.zig`: The maths of the wallpaper fill modes: where a picture goes on an output and at what size. Pure numbers, no pixels, so every mode is tested here.
- `src/wallpaper/matugen_colors.zig`: Turns the JSON that `matugen image ... --json hex` prints into the shell's own palette file (`colors.json`, camelCase keys, `#rrggbb` values; see `theme_file/colors_reader.zig`). Pure text work: the caller runs matugen and writes the file.
- `src/wallpaper/retheme_child.zig`: Runs a program in a child process and collects what it prints, without ever blocking the loop: the loop polls `output_fd`, calls `readReady` when it is readable and `cancel` when `timeLeftMs` has run out. The wallpaper uses it for `matugen`, which may take a second on a big picture. The only wallpaper file that calls fork and exec.

## src/wallpaper/testdata/

Data files the wallpaper tests read.

- `src/wallpaper/testdata/matugen_sample.json`: A sample matugen colour file that the wallpaper tests read.

## src/wallpaper/

The wallpaper: drawing it, fading between pictures and making colours from it.

- `src/wallpaper/wallpaper_painter.zig`: Draws a decoded picture onto a wallpaper canvas in a fill mode: the `surface` colour first, then the picture placed by `fill_placement.zig`. The scaled copy is made once, drawn and freed, so only the output-sized buffer stays in memory.
- `src/wallpaper/wallpaper_panel.zig`: The wallpaper on screen: one layer surface per output on the `background` layer, click-through, with no keyboard and no exclusive zone of its own (-1 so that bars do not push it around). Nothing exists while the wallpaper is off. A picture is decoded only when a surface needs it painted, scaled once into the output-sized buffer, and then freed; a picture that cannot be read leaves what the surface already shows.
- `src/wallpaper/wallpaper_state.zig`: What `wallpaper set` chose, kept across restarts: a picture per output, or one for every output. Stored as `<output>\t<path>` lines in `$XDG_STATE_HOME/ryoku/wallpaper` (else `$HOME/.local/state/...`), where `*` stands for every output. Once an entry exists it wins over the config's `[wallpaper] path`.

## src/wayland/

The only code that touches libwayland: a small Zig wrapper over Wayland.

- `src/wayland/buffer_pair.zig`: Two shm buffers for one surface, so the shell can draw the next frame while the compositor still reads the last one.
- `src/wayland/c.h`: The C headers that the build translates into the `wayland_c` Zig module. Only the Wayland wrapper in this folder should import that module.
- `src/wayland/capture_ext.zig`: One output capture over `ext-image-copy-capture-v1`: a capture source for the output, a session that names the buffer size and formats, then one frame copied into shared memory. Used by `screen_capture.zig` only.
- `src/wayland/capture_pixels.zig`: Turns the bytes a compositor copied an output into (its pixel format, row stride, transform and y-inversion) into upright XRGB8888 pixels. Plain Zig with no C, so it is tested without a compositor.
- `src/wayland/capture_wlr.zig`: One output capture over `wlr-screencopy-unstable-v1`, the fallback for compositors without the ext capture protocols. The frame names the buffers it accepts, then copies into one. Used by `screen_capture.zig` only. This protocol does not report the output's rotation, so a rotated output comes out as the compositor stored it.
- `src/wayland/connection.zig`: The shell's connection to the Wayland compositor and the globals bound on it. Raw C pointers from `wayland_c` stay inside this folder.
- `src/wayland/data_control.zig`: The clipboard through the data-control protocol: it follows the seat's selection without a focused surface, reads it through a pipe, and can set a selection of its own. Binds `ext-data-control-v1` when the compositor offers it, else the older `wlr-data-control-unstable-v1`. The two have the same requests and events under different C names, so one generic binding serves both. Bound only while the clipboard history is on.
- `src/wayland/event_queue.zig`: A fixed-size first-in first-out queue for input events. libwayland calls the listeners while events are dispatched; they push here and the event loop pops afterwards. Pointer and keyboard each keep one.
- `src/wayland/foreign_toplevel.zig`: The compositor's list of open windows, through `wlr-foreign-toplevel-management`: each window's title, app id and state, a flag when anything changed, and requests to activate or close one. Bound only while the dock is on. Wlroots compositors (sway, Mango) offer the protocol.
- `src/wayland/frame_callback.zig`: A `wl_surface.frame` request: the compositor answers it with `done` when it is a good time to draw the next frame. Animations ask for one per frame only while something moves, so a still shell never wakes up for frames. The answer is a flag the owner reads on its next update.
- `src/wayland/globals.zig`: Which Wayland globals the shell uses and which version of each it binds. Plain Zig with no C, so these rules can be tested without a compositor.
- `src/wayland/idle_inhibitor.zig`: Keeps the screen from idling (no lock, no blanking) while on, through the `idle-inhibit-unstable-v1` protocol. The protocol ties an inhibitor to a visible surface, so while on the shell shows a 1x1 see-through layer surface that nobody can click. Off, nothing exists. The state lives only in memory: a restart of the shell lets the screen idle again.
- `src/wayland/key_repeat.zig`: Repeats a held key. Wayland leaves repeating to the client: the compositor only says how fast (`repeat_info`). A monotonic timerfd fires first after the delay, then once per repeat, so the event loop can poll it like any other source.
- `src/wayland/keyboard.zig`: The keyboard of the seat, turned into plain Zig key events with symbols, text and modifiers (through `xkb.zig`). It exists only while a surface that wants keys is open: the owner creates it then and destroys it on close. Held keys repeat through a timerfd that the keyboard borrows from its creator (the overlay set keeps the one timer); the event loop polls it and then calls `handleRepeatTimer`.
- `src/wayland/layer_surface.zig`: A surface placed by wlr-layer-shell: stuck to the edges of one monitor, outside the normal windows, as bars and panels are.
- `src/wayland/lock_surface.zig`: A lock surface of `ext-session-lock-v1`: the only thing the compositor shows on one monitor while the session is locked. The compositor picks its size (the whole monitor) and says so with a configure.
- `src/wayland/output_listener.zig`: The libwayland listener for `wl_output`. Only the output name matters to the shell; the other events need a handler anyway because they are sent.
- `src/wayland/pointer.zig`: The mouse pointer of the seat, turned into plain Zig events. libwayland calls the listeners while events are dispatched; they queue events here and the event loop drains the queue afterwards.
- `src/wayland/screen_capture.zig`: Copies what an output shows into memory, for the screenshot tool. Uses `ext-image-copy-capture-v1` with `ext-image-capture-source-v1` when the compositor offers them, else `wlr-screencopy-unstable-v1`. The managers are bound for one capture and let go after it, so nothing stays bound while the tool is idle or off.
- `src/wayland/session_lock.zig`: The session lock of `ext-session-lock-v1`: while it holds, the compositor shows only our lock surfaces and sends input only to them. If the shell dies while locked, the compositor keeps the screen locked, so the only way out is `unlockAndDestroy`, which the lock screen calls after a correct password.
- `src/wayland/shm_buffer.zig`: A drawable buffer in memory that the shell shares with the compositor (`wl_shm`), so pixels reach the screen without being sent over the socket.
- `src/wayland/xkb.zig`: The keymap the compositor sends, wrapped around xkbcommon: it turns key codes into key symbols and text, and tracks the modifiers. Only `keyboard.zig` uses it.

## tools/

Small test programs: fake services (Mango, UPower, BlueZ, ...) and probes the checks use.

- `tools/fake_bluez.zig`: `fake-bluez`: a stand-in for BlueZ for the indicator checks. It claims `org.bluez` on the system bus (the one `DBUS_SYSTEM_BUS_ADDRESS` names), exports one adapter and an object manager at `/` with up to three devices, and changes them on stdin lines, announcing each change like BlueZ:   `power on|off`, `connect <n>`, `disconnect <n>`, `add <n>`, `remove <n>` where n is a device number 1..3. Devices are paired, named "Device <n>" and device 1 is a headset. `Powered` can be set, and `Connect` and `Disconnect` on a device log a line and change `Connected`.
- `tools/fake_keyring_client.zig`: `fake-keyring-client`: plays gnome-keyring-daemon against the shell's keyring prompter on the session bus that `DBUS_SESSION_BUS_ADDRESS` names (a private test bus, never the real one). It exports a callback object, calls `BeginPrompting`, finishes the `sx-aes-1` exchange, performs one prompt, waits for `PromptReady`, decrypts the secret and compares it with the expected one, then calls `StopPrompting` and waits for `PromptDone`. Prints `reply <yes|no>`, then for a password prompt `secret ok`, `secret wrong` or `no secret`, then `done`. Exit status: 0 when the reply is yes (and the secret matched), 1 when not, 2 for bad arguments, 3 when the prompter did not answer in time.
- `tools/fake_logind.zig`: `fake-logind`: a stand-in for logind's session for the brightness checks. It claims `org.freedesktop.login1` on the system bus (the one `DBUS_SYSTEM_BUS_ADDRESS` names), exports `/org/freedesktop/login1/session/auto` and, on `SetBrightness("backlight", name, value)`, writes the value into `<backlight dir>/<name>/brightness`, as the real logind does for the kernel. It also exports the manager at `/org/freedesktop/login1` for the power menu: `CanSuspend`, `CanReboot` and `CanPowerOff` answer "yes" unless an argument says otherwise, and `Suspend`, `Reboot`, `PowerOff` and `TerminateSession` log one line each (`Suspend`, `Reboot`, `PowerOff`, `TerminateSession <id>`) without doing anything.
- `tools/fake_mango_server.zig`: `fake-mango`: a stand-in for Mango's IPC socket, for the headless checks.
- `tools/fake_mpris_player.zig`: `fake-mpris-player`: a stand-in media player for the music checks. It claims `org.mpris.MediaPlayer2.fake` on the session bus (the one `DBUS_SESSION_BUS_ADDRESS` names) and serves `PlaybackStatus` and `Metadata` on `/org/mpris/MediaPlayer2`. It starts playing "First Song" by "Test Band" and changes on stdin lines, announcing each change:   `status Playing|Paused|Stopped`, `track <title>|<artist>[|<art url>]` `PlayPause`, `Play`, `Pause`, `Next` and `Previous` log a line; the first three also change the status.
- `tools/fake_network_manager.zig`: `fake-network-manager`: a stand-in for NetworkManager for the indicator checks. It claims `org.freedesktop.NetworkManager` on the system bus (the one `DBUS_SYSTEM_BUS_ADDRESS` names) and exports the manager, an active wifi connection with its access point, and an active wired connection. A line on stdin changes what is primary and announces it with `PropertiesChanged`: `wifi <strength>`, `ethernet` or `offline`. For the network popout it also serves a wifi device with three access points (the third appears on the stdin line `ap_add`), two saved connections, `WirelessEnabled` (settable) and `ActivateConnection`, which it only logs.
- `tools/fake_polkit.zig`: `fake-polkit`: plays polkitd for the shell's polkit agent on the system bus that `DBUS_SYSTEM_BUS_ADDRESS` names (a private test bus, never the real one). It owns `org.freedesktop.PolicyKit1`, serves the authority's `RegisterAuthenticationAgent` and `UnregisterAuthenticationAgent`, and once an agent registered calls its `BeginAuthentication` for a test action, one round after another, waiting for each reply. With `--cancel-after-ms` it withdraws each request with `CancelAuthentication` after that long. Prints `registered <session id>` (or `refused` with `--refuse`), then per round `begin <action>` and `reply ok` or `reply error <name>: <text>`, and `unregistered` when the agent leaves. Exit status: 0 after the last round (or the refusal), 2 for bad arguments, 3 when no agent registered or answered in time.
- `tools/fake_polkit_helper.zig`: `fake-polkit-helper`: stands in for polkit's `polkit-agent-helper-1` in the checks. It speaks the helper's line protocol on stdin and stdout: reads the user and cookie (both as lines with `--socket-activated`, else the user is the argument and only the cookie is read), asks `PAM_PROMPT_ECHO_OFF Password: `, and ends with `SUCCESS` only when the answer is `ryoku-test`, else `PAM_ERROR_MSG Authentication failure` and `FAILURE`. It checks no real password and tells no polkitd anything.
- `tools/fake_tray_item.zig`: `fake-tray-item`: a StatusNotifierItem for the headless tray checks. It shows a solid square of the colour given on the command line, registers with the session bus's watcher (again whenever a new watcher appears) and prints each call it gets, such as `Activate 0 0`, to stdout. It runs until killed. Usage: fake-tray-item <#rrggbb> [id]
- `tools/fake_upower.zig`: `fake-upower`: a stand-in for UPower's display device for the indicator checks. It claims `org.freedesktop.UPower` on the system bus (the one `DBUS_SYSTEM_BUS_ADDRESS` names), exports the display device with the given charge and state, and changes them whenever a line such as `55 discharging` arrives on stdin, announcing it with `PropertiesChanged`. A line `absent` makes the battery not present, and `time <to empty> <to full>` sets the estimates in seconds (at start 7500 to empty, none to full).
- `tools/fake_wifi.zig`: The wifi half of `fake-network-manager`: a wifi device with three access points (the third appears on `ap_add`), two saved connections, a settable `WirelessEnabled` and an `ActivateConnection` that only logs. The manager file serves the interfaces defined here.
- `tools/key_probe.zig`: `key-probe`: shows a small overlay surface that takes the keyboard and logs every key event the shell's keyboard wrapper produces, for checking keyboard input headless (with `wtype`). Usage: key-probe <seconds>. When the time is up it logs `key-probe: typed "<text>"` and `key-probe: repeats <count>`, then exits.
- `tools/make_test_image.zig`: Writes a tiny two-colour test picture for the wallpaper check: the left half one colour, the right half another. The check needs images in all three formats and no image downloads, so this makes them at check time.
- `tools/png_probe.zig`: `png-probe`: prints a PNG's size and the colours of chosen pixels, for the screenshot check, which has no image library in POSIX sh.
- `tools/virtual_pointer.h`: C declarations for `virtual-pointer`, translated by the build.
- `tools/virtual_pointer.zig`: `virtual-pointer`: moves the compositor's pointer and clicks the left button, for the headless checks. Usage: virtual-pointer <x> <y> <output width> <output height>. With `--stdin <output width> <output height>` it keeps one pointer and follows commands, one per line on stdin, until stdin closes: `move <x> <y>`, `click [left|middle|right]`, `press`, `release`, `scroll <amount>`. The headless sway has no input device, so no seat has a pointer until a client creates a virtual one; `wlrctl` does that too, but its pointer lives for under a millisecond, which is too short for the shell to bind it. This tool keeps its pointer for a few waits.
