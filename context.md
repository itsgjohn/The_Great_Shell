# Ryoku shell context: Zig rebuild of the Ryoku desktop shell

Last updated: 2026-12-07. Source of truth for future sessions on the
Ryoku shell.

## Purpose and editing rules

- Keep this file small. Record only how we got here, the present state, and
  the next steps.
- Do not log history or repeat decisions. Update the present state and
  roadmap after major changes instead of appending progress logs.
- Give detail only to the present situation. Past and future stay brief.
- Work one step at a time. Agree on large changes before editing code.
- Do not change `.github/workflows` or `.git` without explicit permission.
  Do not commit unless explicitly asked.
  Do not look at secrets or API keys.
  Do not try to gain control outside the container.

## Sibling projects

- **Image** (separate folder and container): builds the immutable Void
  Linux OCI image. This project does not track its work.
- **Installer** (separate folder and container): installs, updates and
  rolls back that image. This project does not track its work.

## Target

- Rebuild the Ryoku shell in Zig.
- Scope: the shell only, including its settings (control centre and the
  shell's own settings UI).
- Out of scope: Ryoku's apps (Ryotunes, Ryostore, Ryomanager), its
  installer, system tools and anything else.
- The original Quickshell (QML) shell is a reference for behaviour and
  design only.
- Goal: an extremely light shell that grows only as its config asks. With no
  config it is a plain bar (like a default waybar) that runs on a 20-year-old
  laptop. One declarative dotfile in `~/.config/` turns on modules, surfaces,
  styling and animation, up to the full Ryoku shell. Copying that one file
  copies the whole setup.

## How we got here

- Chose to rebuild the shell in Zig instead of reusing the QML original.

## Decisions

| Topic | Decision |
| --- | --- |
| Language | Zig |
| Scope | Shell and its settings only |
| Reference | Upstream Ryoku `v1.1.0` (github.com/Ryoku-dev/ryoku, GPL-3.0), kept read-only in `/work/reference/ryoku/` |
| Licence | GPL-3.0, same as upstream; LICENSE at /work/LICENSE, SPDX header GPL-3.0-or-later in every source file |
| Target distro | Void Linux (runit, elogind, no systemd): `exec_once` is the default start path. sd-bus comes from `-Dsd_bus=systemd\|elogind\|auto` (default `auto`: `libsystemd` if pkg-config finds it, else `libelogind` from Void's `elogind-devel`) |
| Compositor | Mango (mangowc) 0.19.7 only, via its JSON IPC socket at `$MANGO_INSTANCE_SIGNATURE` (not dwl-ipc); behind one small compositor interface. Bar shows Mango tags 1-9 with Mango semantics. |
| Architecture | One Zig program `ryoku-shell`. `ryoku-shell daemon` runs all surfaces and a Unix socket; `ryoku-shell <cmd>` is a thin client keeping upstream command names (`launcher`, `bar <id>`, `overview`, `lock`, `reload`, `ping`, `quit`). |
| Lightness | Base has no animation, no GPU, CPU drawing into shm only. A module the config leaves out costs nothing: no memory, sockets, timers or threads. Event-driven: no polling, redraw only what changed, idle wakeups only for enabled modules (clock wakes once a minute unless seconds are shown). |
| Config | One declarative file `~/.config/ryoku/shell.conf` in INI style (`[section]`, `key = value`, `#` comments), the only place features are turned on. Missing file or key means the minimal default. Live reload. Unknown keys log one warning, never crash. Settings UI writes the same file. |
| Presets | Shipped example configs: `minimal` (the default) and `ryoku` (full Ryoku look and features) |
| Bar style | Bar layout and look come from config; the upstream `orpheus` look is the `ryoku` preset |
| Zig | 0.17.1, official tarball pinned with checksum |
| Wayland | System `libwayland-client` and `wayland-scanner` C code; no third-party Zig deps |
| Text | System fontconfig (find), FreeType (rasterise) and HarfBuzz (shape); 8-bit grayscale anti-aliasing, whole-pixel sizes; UI family "Space Grotesk" with fontconfig fallback |
| Code style | Human readable, rules in CLAUDE.md "Code style" |
| Scripts | POSIX `/bin/sh` only |
| Testing | Headless sway + grim for screenshots; fake Mango socket replaying JSON in `zig build test` |
| VM | None; no `/dev/kvm` |
| CI | No workflow changes without permission |
| Module depth | Overlays, IPC commands, cross-source requests, bar modules and config keys each have one owning module (tasks 37-42); vocabulary in `GLOSSARY.md` |

## Current state

- Zig 0.17.1 is installed by `scripts/install-zig.sh` (re-run it after a
  container rebuild).
- `ryoku-shell daemon` prints its version (`src/version.zig`,
  `build.zig.zon`), claims the socket, connects to Wayland (compositor, shm,
  outputs, layer-shell) and runs until `quit`, SIGINT or SIGTERM. Without a
  compositor it logs one error line and exits 1.
- `ryoku-shell <cmd>` is the client (`src/client_mode.zig`); commands so far:
  `ping`, `quit`, `reload`. No arguments prints usage and exits 2.
- Socket (`src/ipc/`): `$XDG_RUNTIME_DIR/ryoku-shell.sock` (else `/tmp`), one
  daemon per socket by `flock` on `<socket>.lock`; one command line and one
  reply line per connection (`ok`, `err ...` or text), as upstream.
- The Wayland wrapper lives in `src/wayland/` (only files in `src/wayland/`
  touch C pointers; `globals.zig` is pure Zig). Protocol XML is in
  `protocols/`; `build/wayland_protocol.zig` runs `wayland-scanner` on it at build time.
- Default bar (`src/bar/bar.zig`, one layer-shell bar per output, owned by
  `src/bar/bar_set.zig`): area pills from `src/bar/layout.zig` in
  `[theme] surface_container`, filled from `[bar] left/center/right`
  (default `tags` / `title` / `clock`). Modules in `src/bar/modules/`: tags
  1-9 (Mango marks), focused title of the bar's own monitor, clock
  (`src/clock/`; its timerfd runs only while a bar shows it). Bars match Mango
  monitors by output name. A bar repaints only when what it shows changes,
  using two `ShmBuffer`s. A left click on a tag sends `dispatch view,N`
  (pointer in `src/wayland/pointer.zig`). `scripts/check-bar.sh` checks it headless; its
  click case uses the virtual pointer `tools/virtual_pointer.zig`
  (`zig build virtual-pointer`).
- D-Bus (`src/dbus/`): a small wrapper over sd-bus (libsystemd, `dbus_c`
  C module). Only that folder touches C. Connect to the session bus, call and
  reply, properties, signals and exported objects. Tests run on a private
  `dbus-daemon`; they skip when the binary is missing.
- Tray (opt-in `tray` module in `[bar]`): `src/tray/` opens the bus only when
  an area lists `tray`. It owns `org.kde.StatusNotifierWatcher` when the name
  is free, else follows the existing watcher. Items are read as
  StatusNotifierItem properties; icons come from `IconPixmap` or a PNG found
  by name (`src/tray/icon_lookup.zig`, decoded by `src/image/png.zig` with
  libpng). Items with only SVG icons show a letter. Config: `[tray]
  icon_theme` (default `hicolor`). Left, middle and right click and wheel call
  Activate, SecondaryActivate, ContextMenu and Scroll. Test helpers:
  `tools/fake_tray_item.zig` (`zig build fake-tray-item`) and
  `scripts/check-tray.sh`.
- Text rendering lives in `src/text/`: `font.zig` is the public API (open by
  family, `measure`, `draw` into a `Canvas`), with a glyph cache. Only
  `font_finder.zig`, `font_face.zig` and `shaper.zig` touch C (`text_c`). The
  daemon opens one font and logs the matched file.
- Drawing kit (`src/draw/`): `shapes.zig` (rects, anti-aliased rounded
  rects and circles) and `icon_set.zig` (ligature icon font, chosen by
  `[theme] icon_font`, default "Material Symbols Rounded"). The icon font
  is opened by `BarSet` only when an icon is drawn, and refused with one
  warning when fontconfig cannot match that exact family.
  `scripts/check-draw.sh` checks it headless; shared check helpers are in
  `scripts/check-common.sh`.
- Reference sources of Ryoku v1.1.0 (commit `0bf11741`) are in
  `/work/reference/ryoku/` (109M). See `/work/reference/README.md`.
- Headless test rig: `scripts/headless-run.sh` runs a command in a 1280x720
  headless sway and screenshots it; `scripts/check-headless.sh` self-tests it.
  The rig and checks keep temp dirs in `/work/.rt/` and scratch in
  `/work/.scratch/`, so no command touches `/tmp` or `$HOME`.
- Config (`src/config/`): `$XDG_CONFIG_HOME/ryoku/shell.conf` (else
  `$HOME/.config/ryoku/shell.conf`), INI style with `#` comments. A missing
  file means defaults. A syntax or bad value rejects the whole file: one
  `config: <path>:<line>: <message>` log line, and the last good config
  stays. Unknown sections or keys only warn. The file is re-read on
  `ryoku-shell reload` and on change (inotify on the config directory).
  `scripts/check-config.sh` checks it headless.
- Theme (`src/theme.zig`): `Palette` holds the Material 3 colour roles
  (surface ... scrim, snake_case). Every role is a `[theme]` key of the same
  name (`#rrggbb`); defaults are the upstream compiled fallbacks (desktop
  `Scheme.qml`, else `Theme.qml`). `Rgb.mix` pre-mixes tints (no alpha in the
  shm buffers). `scripts/check-config.sh` checks a role headless.
  `[theme] source = matugen` reads `colors_file` (default
  `$XDG_CACHE_HOME/ryoku/colors.json`, else `~/.cache/ryoku/colors.json`) in
  `src/theme_file/`. Layering: defaults, then the file, then roles set in
  `[theme]` (pinned). The file's directory is watched (`src/loop/theme_source.zig`),
  so an atomic replace repaints live; a bad or missing file keeps the current
  colours. `source = static` reads nothing. `scripts/check-theme.sh` checks it.
- Mango IPC (`src/mango/`): watches `all-monitors` and `all-tags` on
  `$MANGO_INSTANCE_SIGNATURE`, opened only when the bar shows `tags` or
  `title`; `viewTag` sends `dispatch view,N`. `tools/fake_mango_server.zig`
  (`zig build fake-mango`) is the test server; `scripts/check-mango.sh`
  checks it headless. Also `get all-clients` (`{"clients":[...]}` with id,
  title, appid, monitor, 1-based tags, floating and `x y width height`) and
  `dispatch client,<id>,focusid` to focus a window.
- Overview (opt-in `[overview] enabled = false`): shows tags 1-9 of the
  focused monitor as a grid of cells, each listing its windows as boxes at
  their scaled Mango positions with app icons (app id to desktop `Icon`).
  Data comes from `get all-clients` on open and on Mango changes while open.
  Keys: arrows, Tab, 1-9, Enter; pointer: hover, click a cell or window;
  Escape or click outside closes. Switches send `view,N` then `focusid`.
  IPC `overview toggle|show|hide`; `scripts/check-overview.sh` (33 PASS)
  runs it headless against `fake-mango`.
- Event loop (`src/event_loop.zig`) is a plain loop over a poll-slot table.
  Each optional source is a `src/loop/<name>_source.zig` listed in
  `src/loop/sources.zig`: open or close from config, poll fds, process, show
  into the bars. Sources: Mango, clock, tray, system (the shared system bus),
  audio, plus the Wayland display, signalfd, daemon socket and config watcher.
- Indicators (opt-in `[bar]` modules `audio`, `network`, `bluetooth`,
  `battery`): each is event-driven and costs nothing unless
  an area lists it. Battery, network and bluetooth read UPower, NetworkManager
  and BlueZ over one system bus (`src/system/system_bus.zig`, opened only
  while one of them is shown) with `GetAll` and `PropertiesChanged` (`src/dbus/properties.zig`).
  Audio uses PipeWire through a small C shim (`src/audio/`): default sink,
  volume and mute, with the pipewire loop fd in our poll. Modules are in
  `src/bar/modules/`; readers in `src/battery/`, `src/network/`,
  `src/bluetooth/`, `src/audio/`. Log lines `battery:`, `network:`,
  `bluetooth:`, `audio:` on change. `scripts/check-indicators.sh` runs them
  headless against fake services (`tools/fake_upower.zig`,
  `fake_network_manager.zig`, `fake_bluez.zig`) and a private PipeWire.
- Popouts (`[bar] popouts`, default true): hovering a bar module opens a card
  under it after 200 ms; leaving closes it after 300 ms; a click pins it, a
  second click or the card's close spot closes it. One card at a time, one
  layer surface made on open and destroyed on close, never grabs the
  keyboard. The state machine is `src/popout/popout_controller.zig` with a
  timerfd source (`src/loop/popout_source.zig`); small widgets (card, header,
  text row, toggle, slider, list row, icon button) are in
  `src/popout/widgets/`. Cards: battery (icon, percent, state, time left),
  audio (volume slider with click/drag/scroll, mute, output list sets the
  default sink), network (wifi switch, access points, click joins a saved
  one), bluetooth (power switch, paired devices connect/disconnect), music
  (title, artist, previous/play-pause/next, PNG cover). Log lines
  `popout: open|closed <name>` and `<name>: <action>`.
  `scripts/check-popouts.sh` runs every card headless with the fakes (cases
  in `scripts/popouts/`, one per card).
- Music module (opt-in `[bar]` module `music`): reads MPRIS players on the
  session bus (`src/music/`, own bus, opened only while shown), picks the
  playing one else the most recent, shows a note icon and "title - artist"
  (hidden with no player). `tools/fake_mpris_player.zig` for checks.
- Animation (`src/anim/`, off by default): `[animation] enabled = false`
  and `duration_scale` (0.25..4, multiplies durations, so 4 is slower).
  Tweens run only while something moves, driven by `wl_surface.frame`
  callbacks (`src/wayland/frame_callback.zig`), no timers; disabled means no
  tweens and no frame requests. Animates: popout reveal/close, tag mark
  slide, bar module and popout row/button hover fade, popout slider glide.
  Log lines `anim: start <what>` and `anim: idle <surface>`.
  `scripts/check-animation.sh` (cases in `scripts/animation/`).
- Notifications (opt-in `[notifications] enabled = false`; off means no bus
  name is claimed): `org.freedesktop.Notifications` on its own session bus
  (`src/notifications/server.zig`, loop source `src/loop/notification_source.zig`).
  Pure model: newest-first history bounded by `history_size`, popups bounded
  by `max_popups`, `replaces_id` in place, same app+summary+body dedups, expiry
  from urgency and `timeout_ms` (critical or 0 persists), DND hides popups only.
  Popups: one overlay layer surface in `corner` (`top_right`, `top_left`,
  `bottom_right`, `bottom_left`) with cards (icon, app, time, summary, 2-line
  body with markup stripped, close, up to 3 actions), slide+fade under
  `[animation]`. Config keys: `corner`, `timeout_ms`, `max_popups`,
  `history_size`, `dnd`. IPC: `notifications list|clear`, `dnd on|off|toggle`.
  `scripts/check-notifications.sh` (35 PASS). Open: no sound. The history
  list lives in the control centre.
- OSD (opt-in `[osd] enabled = false`; off means nothing is watched or drawn):
  a passive overlay panel (icon, bar, percent) shows when the default sink's
  volume or mute changes (PipeWire, `src/loop/osd_source.zig`) or the
  backlight changes (`src/brightness/`: sysfs read, inotify plus POLLPRI,
  logind `SetBrightness` with sysfs fallback). Pure model in
  `src/osd/osd_model.zig` (startup grace, hide deadline); panel in
  `src/osd/osd_panel.zig`, one overlay surface made on show, click-through.
  Config keys: `timeout_ms`, `position` (bottom, top, center), `backlight`,
  `backlight_dir`. IPC: `volume up|down|mute|set N`, `brightness up|down|set N`
  (step 5 %), replies `ok 45` or `ok 45 muted`; they work with the OSD off.
  `tools/fake_logind.zig` (`zig build fake-logind`) for checks;
  `scripts/check-osd.sh` (28 PASS).
- Keyboard input: `src/wayland/keyboard.zig` (`wl_keyboard` made on demand by
  a surface that wants keys, destroyed with it) with xkbcommon
  (`src/wayland/xkb.zig`: keymap from the compositor's fd, key symbol, UTF-8
  text, modifiers) and key repeat from the compositor's `repeat_info` through
  a timerfd (`key_repeat.zig`). `tools/key_probe.zig` (`zig build key-probe`).
- Launcher (opt-in `[launcher] enabled = false`; off means no index and no
  keymap, verbs reply `disabled`): `src/launcher/`. Desktop entries from the
  XDG data dirs (`app_index.zig`, rebuilt on open when a folder changed),
  fuzzy match ranked by use (`fuzzy.zig`), use counts in
  `$XDG_STATE_HOME/ryoku/launcher-usage` (`usage.zig`), arithmetic answer
  row `= 14` (`calculator.zig`), Exec parsing and a double-fork spawner
  (`exec_line.zig`, `spawner.zig`; `Terminal=true` apps run through
  `terminal -e`). One full-output overlay surface with a scrim backdrop (a
  click on it closes) and exclusive keyboard (`launcher_panel.zig`). Keys:
  type, Backspace, Ctrl+U, Up/Down or Ctrl+P/N, Enter, Escape. IPC
  `launcher toggle|show|hide`. Config keys `max_results`, `terminal`, `width`.
  The search icon opens its own icon font if the bars have none. A surface
  closed by the compositor marks the launcher closed. All overlays (the 14
  surfaces, launcher included) live in `src/overlays/overlay_set.zig`, held by
  the bar set. It owns their showing, input (one key-repeat timer, pointer
  hit-tests) and lost surfaces; sources hand it a view. `src/loop/overlay_routes.zig`
  sends keys and clicks to the sources. The idle inhibitor is in
  `src/loop/controls_feature.zig`.
  `scripts/check-launcher.sh` (27 PASS).
- Power menu (opt-in `[power] enabled = false`; off means nothing is created,
  verbs reply `disabled`): `src/power/`. A centred overlay with Lock, Suspend,
  Log out, Restart and Shut down, keyboard (Left/Right/Tab, Enter/Space,
  Escape) and pointer. Actions go over logind on the system bus (`Suspend`,
  `Reboot`, `PowerOff`); `Can*` answers dim buttons that answer `no`. Log
  out, restart and shut down ask first when `confirm = true`. Lock starts
  the lock screen (or runs `lock_command` when `[lock]` is off); log out runs `logout_command`, else
  Mango `dispatch quit` (name not yet checked against real Mango). IPC
  `power toggle|show|hide`. `scripts/check-power.sh` (33 PASS) runs it
  headless against `fake-logind` and `fake-mango`.
- Lock screen (opt-in `[lock] enabled = false`; off means nothing is loaded
  and `lock` replies `disabled`): `src/lock/`, `src/wayland/session_lock.zig`.
  Uses `ext-session-lock-v1`: one surface per output (time, date, user name,
  password dots, status line, caps-lock warning; fade-in when animations are
  on). The password is checked by PAM in a forked child (pipe result, 30 s
  timeout); 3 failures give a 5 s delay; `unlock_and_destroy` is sent only
  after PAM success, and a shutdown while locked keeps the session locked.
  Config `[lock]`: `pam_service` (`ryoku-shell`, falls back to `login`),
  `lock_before_suspend`, test-only `pam_config_dir`. IPC `lock` (`ok`,
  `disabled`, `already locked`); the power menu's Lock (and Suspend with
  `lock_before_suspend`) lock directly. `scripts/check-lock.sh` (26 PASS)
  runs it headless with a scratch PAM dir from `scripts/lock/make-test-pam.sh`
  (accepts only `ryoku-test`).
- Clipboard history (`src/clipboard/`, `src/wayland/data_control.zig`, loop
  source `src/loop/clipboard_source.zig`): opt-in, `[clipboard] enabled = false`
  by default (then nothing is bound or stored and verbs reply `disabled`).
  Follows the selection through ext-data-control-v1 (wlr fallback). Per offer
  it picks text (`text/plain;charset=utf-8`, `text/plain`, `UTF8_STRING`,
  `STRING`), else `image/png` if `images`; reads through a non-blocking
  size-capped pipe; skips offers over `max_entry_bytes`, the shell's own
  re-sets, and any offer with `x-kde-passwordManagerHint` (never stored).
  History is newest first, a duplicate moves to the front, unstarred entries
  are capped at `max_entries`; starred entries do not count and survive
  `clear`. Only starred entries are persisted (one file each plus an index,
  temp + rename) under `$XDG_STATE_HOME/ryoku/clipboard/`, and only when
  `persist_starred`. Picking an entry re-offers it (no synthetic paste).
  Panel like the launcher (search, rows with 200-char preview or thumbnail,
  star and delete; keys Up/Down, Enter, Ctrl+S, Delete, Escape; click copies).
  IPC `clipboard toggle|show|hide|list|clear|copy <index>`; the launcher calc
  Enter copies the result when enabled. Config keys: `enabled`, `max_entries`,
  `max_entry_bytes`, `images`, `persist_starred`.
  `scripts/check-clipboard.sh` (29 PASS) runs it headless.
- Control centre (opt-in `[controls] enabled = false`; off creates nothing,
  IPC replies `disabled`). A layer `overlay` panel on `edge` (right|left,
  `width` 380) with a click-away surface behind it and exclusive keyboard
  (Escape closes, Tab moves focus, Enter/Space act, Left/Right step sliders).
  `sections` (ordered; unknown or missing names are hidden and open nothing):
  header (user, uptime, settings via `settings_command`, power menu), toggles
  (`toggles` ordered: wifi, bluetooth, dnd, idle_inhibit via
  `zwp_idle_inhibit_manager_v1`), levels (volume + mute, brightness if a
  backlight exists), connections (Wi-Fi and Bluetooth rows expand inline,
  reusing popout row code), media (hidden with no player), notifications
  (newest rows, click acts or dismisses, Clear all). Readers (system bus,
  PipeWire, MPRIS, brightness) are opened with the panel through
  a `controls_demand` request (`request_delivery.zig`) and shared with bar modules, not duplicated.
  Bar module `controls`; IPC `controls toggle|show|hide`. Sliders set on
  click or keys, no drag. `scripts/check-controls.sh` runs it headless.
- Foreign toplevels (`src/wayland/foreign_toplevel.zig`): binds
  `zwlr_foreign_toplevel_manager_v1` only while the dock is enabled. Keeps a
  list of handles (title, app_id, state, outputs) with change events,
  and sends activate and close requests. Its loop source is
  `src/loop/dock_source.zig`.
- Dock (opt-in `[dock] enabled = false`; off binds, indexes and draws
  nothing): `src/dock/`. Config: `edge` (bottom, left, right), `icon_size`,
  `pinned` (desktop ids), `reserve` (exclusive zone), `auto_hide`.
  Items are pinned ones in order, then running apps in first-seen order.
  A window matches an app by app_id = desktop id, else StartupWMClass, else
  a case-insensitive match on the last dotted part of the id; unmatched
  windows get a generic icon. One dot per window, the focused app's dot uses
  `primary`. Menu pin/unpin writes `$XDG_STATE_HOME/ryoku/dock-pins`, which
  wins over `pinned` once it exists. Left click activates (repeats cycle
  windows) or launches a pinned app; middle launches a new instance; right
  click opens a menu (New window, Pin/Unpin, Close when running). Hover shows
  a tooltip. Auto-hide slides the dock off after a grace delay and a thin
  trigger strip at the edge reveals it. `scripts/check-dock.sh` (36 PASS).
- Desktop clock (opt-in `[desktop_clock] enabled = false`; off creates no
  surface and no timer): `src/desktop/`. One layer `bottom` surface per
  chosen output, click-through, no exclusive zone. Faces `digital`,
  `column`, `minimal`, `analog`; `position` (nine places), `margin`, `size`,
  `date` line, `seconds` (analog only), `color` (a palette role). The minute
  tick is shared with the bar clock (`src/loop/clock_source.zig`); a 1 s tick
  runs only for analog with seconds. Reload applies face, position and size
  live. `scripts/check-desktop-clock.sh` (25 PASS) runs it headless.
- Wallpaper (opt-in `[wallpaper] enabled = false`; off decodes, draws and
  runs nothing): `src/wallpaper/`. Decodes PNG, JPEG and WebP onto each
  output's background layer, fill modes `cover`, `contain`, `center`, `tile`,
  `stretch` (default cover); solid `surface` colour when no path is set.
  `wallpaper set <path> [output]` and `wallpaper get [output]` over IPC change
  it live; the choice is remembered in a state file. Retheme (`retheme = true`,
  `matugen_mode = dark|light`) runs `matugen` in a child with a 20 s timeout,
  maps its colours and writes the task 18 colours file, so the bar repaints
  when `[theme] source = matugen`. A 400 ms crossfade runs only with
  `[animation]` enabled. `scripts/check-wallpaper.sh` (52 PASS) runs it headless.
- Polkit agent (opt-in `[polkit] enabled = false`; off registers nothing):
  `src/polkit/`. Registers with polkitd on the system bus for the session in
  `XDG_SESSION_ID`; another agent holding the slot logs and leaves it off. One
  request at a time. The helper (`helper`, or the `helper_socket` when it
  exists) runs the PAM conversation; a wrong password retries up to 3 times,
  then polkitd gets `Failed`. Messages are g_strcompress'd. Debug-only test
  hook `RYOKU_TEST_POLKIT_ANSWER`. Test fakes: `zig build fake-polkit` and
  `fake-polkit-helper` (accepts only `ryoku-test`). Never touch the real
  polkitd or bus in tests.
- Keyring prompter (opt-in `[keyring] enabled = false`; off claims no name):
  `src/keyring/`. Claims `org.gnome.keyring.SystemPrompter` on the session bus
  and serves gcr's `Prompter` protocol. Secrets travel only through the
  sx-aes-1 exchange (DH group 5, HKDF-SHA256, AES-128-CBC); secrets are zeroed
  and never logged. Debug-only test hook `RYOKU_TEST_KEYRING_ANSWER`. Test
  fake: `zig build fake-keyring-client <expected> [password|confirm]`.
- Prompt surface (`src/prompt/`, shared by both backends, joined by
  `src/loop/prompt_source.zig`): a card with the password field
  (`src/password_field/`), Return submits, Escape and backdrop click cancel.
  `scripts/check-prompts.sh` (34 PASS) runs both backends headless against the
  fakes.
- Screenshot tool (opt-in `[screenshot] enabled = false`; off binds no capture
  protocol and verbs reply `disabled`): `src/screenshot/`. Captures every
  output into memory first (ext-image-copy-capture, wlr-screencopy fallback;
  `src/wayland/screen_capture.zig`), then shows one frozen, dimmed overlay per
  output. Modes `region` (drag, arrows nudge, Enter confirms), `output` (click),
  `window` (click a Mango client; hidden without geometry); Space cycles, Escape
  cancels. After a region, a toolbar adds rectangle, arrow, pen and redact marks
  (R/A/P/X, Ctrl+Z, Enter saves). Saves a PNG (`src/image/png_write.zig`) to
  `directory` with `filename` (strftime), copies it (`copy`) and posts a
  notification (`notify`). IPC `screenshot region|output|window` replies `ok`;
  `screenshot output --now [<name>]` saves with no UI. Log lines
  `screenshot: captured|saved|cancelled|copied`. `scripts/check-screenshot.sh`
  (40 PASS).
- Shell settings UI (opt-in `[settings] enabled = false`; off replies `disabled`
  to the verbs): `src/settings/`. `catalog.zig` is the single description of
  every section and key (kind, label, help, default read from `schema`); a
  drift test fails if a schema field has no entry or an entry does not parse.
  Writes go through `src/config/config_edit.zig` (pure text edit: replace the
  last duplicate, reset removes all, other lines kept) and `config_writer.zig`
  (refuses anything `apply` rejects or warns about, temp file + rename, creates
  the file and folder). The window (`settings_panel.zig`, layer `top`) shows
  sections on the left and controls on the right, re-reads values from the
  reloaded config, and is opened by `settings toggle|show|hide [section]` and
  the control centre's settings button. IPC `settings get|set|reset <key>`
  serves scripts. `scripts/check-settings.sh` (25 PASS) runs it headless.
- Presets: `presets/minimal.conf` (every key at its default, changes nothing)
  and `presets/ryoku.conf` (every surface on, animation, matugen colours,
  upstream fonts, bar modules in upstream order), both embedded with
  `@embedFile` (`src/preset/`). CLI `ryoku-shell preset list|show|apply`
  is file-only and needs no daemon; `apply` keeps the old `shell.conf` as
  `shell.conf.bak-<time>` and the running shell reloads it.
  `scripts/check-presets.sh` (30 PASS) runs both headless, including live
  switches.
- Session start and keybinds: `session/mango-ryoku-shell.conf` (binds for
  launcher, overview, clipboard, settings, controls, power, DND, lock,
  screenshot, volume and brightness keys; an active `exec_once=ryoku-shell
  daemon` starts the shell with Mango, so no service is needed). Optional:
  `session/ryoku-shell.service` (systemd, `--systemd`) and
  `session/runit/ryoku-shell/run` (runit, `--runit`; needs `WAYLAND_DISPLAY`
  and `XDG_RUNTIME_DIR` in the runsvdir's environment). All are embedded in
  the binary. `ryoku-shell install-session [--print] [--force] [--systemd]
  [--runit]` writes the snippet to `$XDG_CONFIG_HOME/mango/` (unit to
  `systemd/user/`, runit script to `ryoku/runit/ryoku-shell/`), refuses to
  overwrite edited files without `--force`, and prints the `source=` line
  (plus the `systemctl` or runit linking hint only for the option used).
  `scripts/check-session.sh` (48 PASS) runs it and starts the daemon both as
  the unit and as the runit script do.
- Lightness (release build, headless, 120 s idle): `minimal` PSS 8.4 MiB, 1
  thread, 0.000 % CPU, 1.5 wakeups/min; `ryoku` PSS 13.8 MiB, 1 thread, 0.000 %
  CPU, 2.0 wakeups/min (clock tick and redraw). All `minimal` budgets are met.
  Details and method: `docs/lightness.md`; measure with
  `scripts/measure-lightness.sh`.
- Docs: `docs/architecture.md` (guide to the code) and `README.md` (build, run,
  test, configure). `scripts/check-docs.sh` checks that every path, link,
  `zig build` step and `ryoku-shell` verb they mention exists. It takes the
  verbs from `ryoku-shell commands` (304 refs, PASS).
- `zig build test` runs every file with a `test` block (1231 tests): each is
  listed in `src/test_modules.zig`, and `scripts/check-test-list.sh` (a step
  of `zig build test`) fails the build when one is missing.
- Commands: `src/loop/commands.zig` parses, runs, shows and replies for every
  feature command; launcher, power, controls, overview and settings are
  `*_feature.zig` (no poll slots; `Sources` skips them). Prompt is a source
  (`prompt_source.zig`), so it has poll slots. Shared reply lines are
  `ok_line` and `disabled_line` in `src/ipc/protocol.zig`.
- Requests: sources leave `Request` values (`src/loop/request.zig`) in a
  fixed queue (`request_router.zig`); `request_delivery.zig` carries them out
  after each loop turn. Sources never call each other.
- - Bar modules (task 41): each is one file in `src/bar/modules/` with its
  state, `take`, `width` and `draw`; sources call `BarSet.update(change)` with
  a `Change` case from `src/bar/bar_modules.zig`; the `showX` forwarders and
  the `Item` mirror are gone.
- Config keys (task 42): simple keys are described once, in
  `src/settings/catalog.zig` (name, kind and range, plus a `.at(...)` target
  that names an accessor in `src/settings/targets/`). `apply/from_catalog.zig`
  sets them; only special keys keep hand-written apply code. Round-trip test in
  `catalog_test.zig`.
- Roadmap tasks 1-42 are done (tasks 37-42 are the module-deepening refactor).

## Container

- Fedora container (`customos-ryoku`) with only this folder mounted at
  `/work`. No VM, no `/dev/kvm`.
- Storage: this folder has its own 10 GB cap. Delete scratch files and
  build leftovers each cycle.

## Installed packages

- `git` (used to fetch the reference)
- `ShellCheck` (checks the shell scripts)
- `sway` (headless Wayland compositor for the test rig; after install run
  `setcap -r /usr/bin/sway`, its file capability cannot be used here)
- `grim` (takes the rig's screenshots)
- `swaybg` (solid-colour test client for the rig)
- `wayland-devel` (libwayland-client headers and `wayland-scanner` for the
  shell's build)
- `freetype-devel` (FreeType headers and library, rasterises glyphs)
- `fontconfig-devel` (finds a font file by family name)
- `harfbuzz-devel` (shapes text: kerning, ligatures, advances)
- `wayland-protocols-devel` (xdg-shell XML; the layer-shell code references it)
- `material-icons-fonts` (test icon font for the drawing kit)
- `wlrctl` (installed while trying the click test; its virtual pointer lives
  too briefly, so `tools/virtual_pointer.zig` is used instead)
- `wlr-protocols-devel` (virtual-pointer XML for `zig build virtual-pointer`)
- `systemd-devel` (sd-bus headers and libsystemd for the D-Bus wrapper)
- `dbus-daemon` (private test buses for the D-Bus tests)
- `libpng-devel` (libpng headers and library, decodes tray icon PNGs)
- `libxkbcommon-devel` (xkbcommon: keymaps, key symbols and text for the
  keyboard wrapper)
- `wtype` (types text through the virtual-keyboard protocol in checks)
- `pipewire-devel` (libpipewire headers for the audio indicator's C shim)
- `pipewire` and `wireplumber` (runtime daemons and `wpctl`; the audio
  checks start private ones)
- `libnotify` (provides `notify-send`, the notification check's client)
- `pam-devel` (libpam headers for the lock screen's password check)
- `wl-clipboard` (`wl-copy`/`wl-paste` for the clipboard checks)
- `libjpeg-turbo-devel` (libjpeg headers and library, decodes JPEG wallpapers)
- `libwebp-devel` (libwebp headers and library, decodes WebP wallpapers)
- `matugen` (makes theme colours from a wallpaper; the retheme runs it)

## Roadmap

Each task runs as its own `/staged-handoff` run, in order. Every feature
after task 13 is opt-in through the config and off by default.

- A Foundation (done: 1-8)
  1 Reference copy (Ryoku v1.1.0)
  2 Project rules (readable code in CLAUDE.md, GPL-3.0 LICENSE)
  3 Zig 0.17.1 toolchain and hello world
  4 Headless test rig (sway + grim, POSIX script)
  5 Wayland connection
  6 Placeholder top bar
  7 Daemon and client socket (ping, quit)
  8 Text rendering (fonts)
  9 Config core: schema, defaults, module list, live reload
  10 Drawing kit (rectangles, rounded shapes, icons; no animation)
  11 Theme: static colours from config
- B Minimal bar (the no-config default)
  12 Mango IPC client
  13 Default bar: tags 1-9, focused window title, clock
- C Opt-in bar modules
  14 System tray
  15 Audio, network, bluetooth and battery indicators
  16 Bar popouts (audio, network, bluetooth, battery, music)
  17 Animation (off by default)
  18 Live matugen theme
- D Opt-in surfaces
  19 Notifications
  20 OSD (volume, brightness)
  21 Launcher
  22 Power menu
  23 Lock screen
  24 Overview
  25 Clipboard history
  26 Control centre and sidebar (quick toggles)
  27 Dock
  28 Desktop clock widget
  29 Wallpaper and retheme
  30 Polkit and keyring prompts
  31 Screenshot tool (ryoshot)
- E Settings and presets
  32 Shell settings UI (edits the same dotfile)
  33 Presets: `minimal` and `ryoku` configs
- F Finish
  34 Mango keybinds and session start
  35 Lightness check: memory and idle CPU of `minimal` vs `ryoku`
  36 Architecture doc
- G Deepen modules (from the 2026-12-07 architecture review; plans in
  `plans/task37-*.md` to `task42-*.md`, terms in `GLOSSARY.md`)
  37 Checked test list (every test runs)
  38 Overlay set owns every overlay (one key-repeat timer; lock closes
     every keyboard overlay)
  39 Commands: one module answers IPC verbs
  40 Request router between sources
  41 Bar modules own state, width and drawing
  42 Config keys described once, in the catalog

Left out: visualizer, game bar, AI "ask", phone link, stage, welcome
wizard, keys cheatsheet, ryopin, the other 6 bar styles, Hub GPU/RGB/QMK/rice
pages.

## Open items

- `scripts/check-presets.sh` is flaky: 'minimal draws the same pixels as no config' sometimes fails in a full check run and passes alone (seen in tasks 37 and 40).
- Presets: `ryoku` cannot yet express the islands bar, bar opacity, the logo,
  voice, weather, system, VPN, updates, keyboard and AI modules, or the upstream
  dock designs (listed in the file header).
- Overview has no live window previews yet (boxes and icons only).
- Bar does not follow output hot-plug yet.
- Text has no per-glyph font fallback yet (emoji, CJK in window titles).
- "Material Symbols Rounded" (upstream's icon font) is not packaged in the
  container; tests use "Material Icons".
- Text has no HiDPI scaling yet.
- Mango app-id changes send no IPC event; only title changes of the focused
  window do.
- Popouts: no wifi password entry (only saved networks join), no bluetooth
  pairing or scanning, wifi strengths refresh only when the list changes, a
  wifi device that appears later is not found, music shows no position and
  only `file://` PNG covers.
- Launcher: desktop names are not localised.
- Tray: no dbusmenu menus yet; SVG-only icons show a letter fallback.
