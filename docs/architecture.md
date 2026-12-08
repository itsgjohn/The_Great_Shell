# How the Ryoku shell is built

This is a guide for a person who wants to read, learn from or change this
code. It explains what the shell is, how its parts fit together, and where
to look for each feature. It describes the code as it is now; when the two
disagree, the code wins and this file should be fixed.

Contents:

1. What this is, and the lightness goal
2. One process: daemon, client and the command line
3. The event loop and its sources
4. Config: file, schema, apply, reload, settings writer, presets
5. Wayland: connection, outputs, layer surfaces, buffers, input, protocols
6. Drawing: canvas, theme, text, icons, images, animation
7. The bar and its modules
8. Overlays (one paragraph each)
9. Services: Mango, D-Bus, PipeWire, PAM, polkit, keyring
10. Testing
11. How to add a bar module, an overlay or a config key
12. Where things are
13. Known limits

## 1. What this is, and the lightness goal

The Ryoku shell is the desktop around your windows: the bar at the top of
each screen, the app launcher, notifications, the lock screen, the dock and
so on. The original Ryoku shell is written in QML for Quickshell. This
project rebuilds it in Zig as one small program, `ryoku-shell`. The QML
original is used only as a reference for how things should look and behave.

It runs on the Mango compositor (mangowc), a Wayland compositor. A
*compositor* is the program that owns the screen: it places windows, sends
input to them and puts their pixels on the display. The shell is a client of
the compositor, like any other app, but it uses special protocols to draw
bars and panels at the screen edges instead of normal windows.

The target system is Void Linux, which uses runit (not systemd) to start
services and elogind for login sessions. The shell needs no service manager:
Mango starts it with an `exec_once=` line (see section 2).

The main goal is **lightness**. The rules that follow from it:

- With no config file the shell is a plain bar (tags, window title, clock),
  like a default waybar, light enough for a 20-year-old laptop.
- One config file, `~/.config/ryoku/shell.conf`, turns features on. Copying
  that one file copies the whole setup.
- **A feature the config leaves out costs nothing**: no memory, no open
  sockets, no timers and no threads. The code is written so that a disabled
  feature never opens its connection or creates its surface.
- No GPU. Everything is drawn on the CPU into shared memory.
- No polling. The shell sleeps until something happens (a key, a D-Bus
  signal, a clock minute) and redraws only what changed.
- No animation unless `[animation] enabled = true`.

How light it is, measured: with the `minimal` preset the idle daemon uses
about 8.4 MiB (PSS), one thread, and wakes about twice a minute (the clock
tick and its redraw). With every feature on (`ryoku` preset) it is about
13.8 MiB, still one thread. The method and the numbers are in
[lightness.md](lightness.md).

## 2. One process: daemon and client

There is one executable, built from [src/main.zig](../src/main.zig). What it
does depends on its first argument ([src/cli.zig](../src/cli.zig) decides):

| Command | Mode | What it does |
| --- | --- | --- |
| `ryoku-shell daemon` | daemon | Runs the shell: every bar, panel and service. |
| `ryoku-shell preset ...` | preset | Lists, shows or applies a shipped config. Works without a daemon. |
| `ryoku-shell install-session ...` | install-session | Writes the Mango keybinds (and optional service files). Works without a daemon. |
| `ryoku-shell commands` | commands | Prints every word accepted as the first argument, one per line. Works without a daemon. |
| `ryoku-shell` (nothing) | usage | Prints the usage text, exits 2. |
| anything else | client | Sends the words as one line to the running daemon and prints its reply. |

**Why one process for everything?** Every surface shares one Wayland
connection, one font, one config and one event loop. A second process per
surface would repeat all of that in memory. The cost is that a crash takes
down the whole shell; the code avoids that by handling every error where it
happens and logging it once.

### The socket (IPC)

*IPC* (inter-process communication) here means a Unix socket: a file-like
address that two programs on the same machine can connect through. The
daemon listens on `$XDG_RUNTIME_DIR/ryoku-shell.sock` (see
[src/ipc/socket_path.zig](../src/ipc/socket_path.zig)). The protocol is as
simple as possible ([src/ipc/protocol.zig](../src/ipc/protocol.zig)): the
client connects, sends one line such as `launcher toggle`, and reads one reply
line: `ok`, `err <message>`, `disabled`, or some text. Then the connection
closes.

Only one daemon may run. [src/ipc/server.zig](../src/ipc/server.zig) takes an
exclusive `flock` on `<socket>.lock` before it listens. The daemon claims the
socket *before* it connects to Wayland, so a second daemon exits without ever
drawing anything.

The client side is [src/client_mode.zig](../src/client_mode.zig) and
[src/ipc/client.zig](../src/ipc/client.zig). Both sides read with a timeout
([src/ipc/timed_read.zig](../src/ipc/timed_read.zig)), so a silent peer cannot
hang either of them.

The daemon's commands (the first word of the line) are listed in
`protocol.Command`: `ping`, `quit`, `reload`, `notifications`, `dnd`,
`volume`, `brightness`, `launcher`, `power`, `overview`, `lock`, `clipboard`,
`controls`, `wallpaper`, `screenshot`, `settings`.
[src/loop/client_requests.zig](../src/loop/client_requests.zig) answers the
loop's own (`ping`, `quit`, `reload`) and hands every feature command to
[src/loop/commands.zig](../src/loop/commands.zig), which parses the verb,
runs it, shows the result and sends the one reply. A command for a feature
that is turned off replies `disabled`.

Examples:

```sh
ryoku-shell ping                  # replies "ok" if a daemon is running
ryoku-shell reload                # re-read shell.conf now
ryoku-shell launcher toggle       # open or close the launcher
ryoku-shell volume up             # replies e.g. "ok 45"
ryoku-shell settings get bar.height
```

### Starting the shell with the session

[session/mango-ryoku-shell.conf](../session/mango-ryoku-shell.conf) holds the
keybinds and the line `exec_once=ryoku-shell daemon`, so Mango starts the
shell when it starts and the shell ends with it. That is the default and works
on Void (runit) and any other system. `ryoku-shell install-session` writes that
file into the Mango config folder and prints the `source=` line to add to
Mango's own config. Two opt-ins exist for people who want a supervisor to
restart the shell after a crash:

- `--systemd` also writes [session/ryoku-shell.service](../session/ryoku-shell.service)
  as a systemd user unit.
- `--runit` also writes the runit service script
  [session/runit/ryoku-shell/run](../session/runit/ryoku-shell/run). runit does
  not start inside the Wayland session, so the user's runsvdir must have
  `WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR` in its environment.

With either opt-in, delete the `exec_once=` line, or the shell starts twice
(the second one exits at the socket lock). The session files are compiled into
the binary (`@embedFile` through `addAnonymousImport` in
[build.zig](../build.zig)), so the installed binary works alone. The code is
in [src/session/](../src/session/); `scripts/check-session.sh` checks it.

### Start-up order

`runDaemon` in [src/main.zig](../src/main.zig) does, in order:

1. Print `ryoku-shell <version>`.
2. Claim the socket (exit 1 if another daemon runs).
3. Load the config (a missing or bad file means defaults).
4. Read the environment variables the features need (Mango's socket, XDG
   folders) into an `Environment` struct, once, so no feature reads the
   environment by itself.
5. Connect to Wayland (exit 1 with one log line if there is no compositor).
6. Open FreeType and the UI font.
7. Build the bars and run the event loop until `quit`, SIGINT or SIGTERM.

A `defer` right after each step undoes it on the way out, in reverse order.

## 3. The event loop and its sources

The shell is single-threaded. All the work happens in one loop in
[src/event_loop.zig](../src/event_loop.zig). The loop sleeps in `poll`, a
system call that waits until one of a list of *file descriptors* (fds: numbers
the kernel gives for open files, sockets, timers) has something to read, or a
timeout passes. Everything the shell reacts to is an fd:

```
                       +-----------------------------+
 Wayland display fd -->|                             |
 signalfd (TERM/INT) ->|                             |
 daemon socket ------->|          poll()             |
 config watcher ------>|   (sleeps until one is      |
 key repeat timer  --->|    ready or a timeout ends) |
 optional sources ---->|                             |
   Mango, clock, tray, +--------------+--------------+
   system bus, audio,                 |
   music, ... settings                v
                       handle what is ready, update state,
                       repaint surfaces whose state changed,
                       go round again
```

Some terms:

- A **timerfd** is a timer the kernel turns into an fd: it becomes readable
  when the time is up. The clock uses one that fires on each minute boundary
  ([src/clock/clock_timer.zig](../src/clock/clock_timer.zig)), so the shell does
  not wake every second.
- A **signalfd** turns signals such as SIGTERM into an fd, so stopping is just
  another event ([src/loop/stop_signals.zig](../src/loop/stop_signals.zig)).
- **inotify** is the kernel's file change notice. The config watcher uses it on
  the config folder ([src/config/config_watcher.zig](../src/config/config_watcher.zig)).
  It watches the folder, not the file, because editors save by writing a new
  file and renaming it over the old one.

### One turn of the loop

1. `dispatchPending` runs the Wayland callbacks for events already read.
   Callbacks only queue input events; they do no work themselves.
2. Pointer events go to `handlePointer`, which asks the overlay set who owns
   the surface under the pointer. Keys are drained by the overlay set
   (`drainKeys`) and each one goes to the source of the keyboard overlay that
   holds the keyboard; the overlays that changed are then shown once.
3. Sources leave their requests for other sources and the request router
   delivers them (see "Requests between sources" below).
4. `bars.update()` repaints every surface marked as changed.
5. `prepareRead` / `setPollFds` / `poll` / `readEvents`: this is libwayland's
   safe way to read from the display fd while also waiting on other fds. The
   overlay set's one key-repeat timer is one of these fds, open only while a
   keyboard overlay holds the keyboard.
6. Ready fds are processed: a stop signal ends the loop, the socket answers
   one client, the watcher reloads the config, each source handles its own
   slots.
7. After a reload, every source is synced to the new config and shows its
   state to the freshly built bars.

### Sources

Optional parts plug into the loop as **sources** (something with file
descriptors to poll) or **features** (an overlay with nothing to poll, only
commands, keys and clicks). Each is a struct in its own file under
[src/loop/](../src/loop/), all gathered in one table, `Sources`, in
[src/loop/sources.zig](../src/loop/sources.zig). Every source has the same
shape:

| Member | Job |
| --- | --- |
| `slot_count` | How many poll slots it needs. |
| `sync(config)` | Open or close itself to match the config. |
| `close()` | Close whatever is open. |
| `setPollFds(slots)` | Fill its slots (`-1` when closed, so `poll` skips them) and return a timeout or "wait forever". |
| `process(slots)` | Handle its ready slots; return true when the bars should be shown its state again. |
| `show(bars)` | Hand its state to the bars and overlays. |

A feature (launcher, power menu, control centre, overview, settings window)
has only `sync`, `close` and `show`, in files
whose names end in "_feature". It declares no `slot_count`, and the table skips
`setPollFds` and `process` for any member without one. The control centre is
the one feature the loop also asks for a timeout (`uptimeTimeout`), because
its header shows the uptime. A feature's commands (`launcher toggle`) are not
answered by the feature: the command module,
[src/loop/commands.zig](../src/loop/commands.zig), parses the verb, calls the
feature's `command(verb)`, shows the result and sends the reply. Its usage
line is built from the feature's `Verb` enum.

`Sources` loops over its fields with `inline for`, so the event loop calls
`sources.sync`, `sources.setPollFds`, `sources.process` and `sources.show`
once and every member takes part. This is the one place the code uses
comptime to remove repetition.

**Why "a feature left out costs nothing" holds:** a source's `sync` is the
only place it opens anything, and it opens only when the config shows its
feature. A closed source puts `-1` in its poll slots (see
[src/loop/poll_slot.zig](../src/loop/poll_slot.zig)), so `poll` ignores them,
and returns "wait forever" as its timeout, so it never wakes the loop. Look at
[src/loop/clock_source.zig](../src/loop/clock_source.zig) for the smallest
example, and its test "the slot is used only while a clock is shown".

The sources, in table order: Mango, clock, tray, system (the shared system
bus for battery, network, bluetooth), audio, music, notifications, keyring,
polkit, prompt, popout, osd, launcher, power, controls, overview, lock,
clipboard, dock, theme (the palette file watcher), wallpaper, screenshot,
settings.

Timeouts: a source that needs a deadline (a popout's hover delay, a
notification's expiry) returns it from `setPollFds`; the loop uses the
shortest one (`poll_slot.shorterTimeout`). Sources with a single deadline can
use a timerfd instead ([src/loop/deadline_timer.zig](../src/loop/deadline_timer.zig)).

### Requests between sources

Sources never call each other. When one source needs another to act (the
power menu asks for a lock, a screenshot asks the clipboard to copy and the
notifications to announce it, the audio source asks the OSD to show a volume),
it leaves a **request** instead. A request is plain data, defined as the
`Request` union in [src/loop/request.zig](../src/loop/request.zig). It names
what should happen, not who does it, so the sender holds no pointer to the
receiver.

- **The queue** is a fixed array of 32 requests inside the router
  ([src/loop/request_router.zig](../src/loop/request_router.zig)). It never
  allocates. A full queue drops the new request and logs once.
- **Leaving requests:** a source that sends requests has an optional
  `leaveRequests(router)` member (see the contract above). `Sources` calls it
  for each source that has one, once per turn.
- **Delivering them:** `routeRequests` in
  [src/event_loop.zig](../src/event_loop.zig) runs `router.drain` with a
  `RequestDelivery`
  ([src/loop/request_delivery.zig](../src/loop/request_delivery.zig)). The
  delivery is the only code that knows which source carries out which request.
  It gives each request to the right source, and a request may leave new ones
  for the next round.
- **Rounds:** the drain repeats while requests produce requests, up to
  `max_rounds` (8). Real chains are two or three links long, so hitting the
  limit means two sources keep asking each other. The router then drops what
  is left and logs once, so the shell does not hang.
- **Showing:** the delivery records which sources changed and shows each one
  once when the drain ends. A lock waits until then too, and the last lock
  request wins.

Because the delivery takes the bars only at the end, the routing tests in
`request_delivery.zig` check what each request changes without any Wayland
surfaces.

The prompt source ([src/loop/prompt_source.zig](../src/loop/prompt_source.zig))
owns the polkit agent and the keyring prompter itself, set up in its `init`,
so the loop no longer passes them in on each call.

## 4. Config

### The file

One file: `$XDG_CONFIG_HOME/ryoku/shell.conf`, else
`~/.config/ryoku/shell.conf` ([src/config/config_path.zig](../src/config/config_path.zig)).
It is INI style:

```ini
# a comment
[bar]
left = tags
center = title
right = tray, audio, battery, clock

[launcher]
enabled = true
terminal = foot
```

Rules, chosen so a typo never breaks the desktop:

- A missing file or key means the default. The defaults are the minimal shell.
- A bad value (wrong type, out of range) rejects the **whole file**. The shell
  logs one line `config: <path>:<line>: <message>` and keeps the last good
  config. Half-applied files would be harder to understand.
- An unknown section or key only logs a warning; the rest is applied. This
  keeps a config written for a newer version usable on an older one.

### From text to a running feature

```
 shell.conf text
      |
      v
 ini_reader.zig      walks lines, yields (section, key, value) entries
      |
      v
 apply.zig           finds the section; a simple key is set from its catalog
      |               target (apply/from_catalog.zig), a special key by
      |               apply/<group>.zig; value_parser.zig turns text into values
      v
 schema.Config       one plain struct, one field per section (schema/*.zig)
      |
      v
 config_store.zig    keeps the current Config; a bad file never replaces it
      |
      v
 bar_set.rebuild()   bars rebuilt from [bar], [theme], [clock], [tray]
 sources.sync()      each source opens or closes itself
 sources.show()      each source hands its state to the new bars
```

- [src/config/schema.zig](../src/config/schema.zig) and
  [src/config/schema/](../src/config/schema/): the shape of the config. The
  **field defaults are the default config**, so `Config{}` is exactly what the
  shell runs with when there is no file. Its test "the default config is
  light" checks that the opt-in features are off.
- [src/config/apply.zig](../src/config/apply.zig) and
  [src/config/apply/](../src/config/apply/): set one field per key, with range
  checks. Simple keys (toggles, ints, floats, choices, text, paths) have no
  code here: [apply/from_catalog.zig](../src/config/apply/from_catalog.zig)
  reads their kind and range from the catalog and sets the field through the
  key's target. Only special keys keep a hand-written function (bar, dock and
  controls lists, theme roles, colours, the screenshot folder). Nothing is
  logged here; the caller decides.
- [src/config/ini_reader.zig](../src/config/ini_reader.zig) allocates nothing:
  every entry points into the file text.
- [src/config/config_store.zig](../src/config/config_store.zig) loads and
  reloads.

### Reload

A reload happens on `ryoku-shell reload` and whenever the config folder
changes (inotify). Both go through `client_requests.zig`: load the file, and if
it is good, rebuild the bars and re-sync every source. A source whose section
did not change keeps its connections open; one that was turned off closes
everything; one that was turned on opens. So editing the file is the only way
to turn a feature on or off, and it works live.

### The settings writer and catalog

The settings window and `ryoku-shell settings set|reset` change the same file.
Writing is careful, because it edits a file the user also edits by hand:

- [src/settings/catalog.zig](../src/settings/catalog.zig) is the one
  description of every section and key: name, label, help line, kind (with
  its range or choices), and the target that reaches the field. Defaults are
  read from `schema`, never copied. A target is a tiny accessor in
  [src/settings/targets/](../src/settings/targets/), named by
  [catalog_targets.zig](../src/settings/catalog_targets.zig). The loader and
  the settings UI both read this one table.
  [catalog_test.zig](../src/settings/catalog_test.zig) fails if a schema field
  has no catalog entry, if a simple key has no target, or if an entry does not
  load back to the same value. So a new key cannot be forgotten.
- [src/config/config_edit.zig](../src/config/config_edit.zig) is a pure text
  edit: set one key (replacing its last occurrence) or remove it, keeping every
  other line and comment as it was.
- [src/config/config_writer.zig](../src/config/config_writer.zig) refuses any
  value that `apply` would reject or warn about, then writes a temp file and
  renames it over `shell.conf` (a rename is atomic, so a reader never sees half
  a file). The inotify watcher then reloads it like any other edit.

### Presets

[presets/minimal.conf](../presets/minimal.conf) lists every key at its default
(it changes nothing, but documents everything).
[presets/ryoku.conf](../presets/ryoku.conf) turns on every surface, animation
and matugen colours, the closest the config gets to upstream Ryoku. Both are
compiled into the binary ([src/preset/](../src/preset/)).
`ryoku-shell preset list`, `preset show <name>` and `preset apply <name>` work
without a daemon; `apply` keeps the old file as `shell.conf.bak-<time>` and the
running shell reloads. Tests check that `minimal` equals the defaults key by
key and that both presets load without warnings.

## 5. Wayland

Wayland is the protocol between apps and the compositor. It is a list of
*interfaces* (objects with requests and events), sent over a Unix socket.
The core protocol has windows (`wl_surface`), shared memory (`wl_shm`) and
input (`wl_seat`); everything else comes in extension protocols, described in
XML files. At build time `wayland-scanner` turns each XML into C code
([build/wayland_protocol.zig](../build/wayland_protocol.zig)); the protocol
list is in [build/libraries.zig](../build/libraries.zig).

**All C interop lives in [src/wayland/](../src/wayland/).** The rest of the
shell sees plain Zig types (`Connection`, `LayerSurface`, `ShmBuffer`,
`PointerEvent`, `KeyEvent`) and never a raw C pointer. That keeps the unsafe
part small and in one place.

### Connection and outputs

[src/wayland/connection.zig](../src/wayland/connection.zig) connects, reads the
*registry* (the compositor's list of available interfaces, called globals) and
binds the ones the shell uses. Which globals and which versions is decided in
[src/wayland/globals.zig](../src/wayland/globals.zig), which is plain Zig with
tests. An *output* is a monitor; the shell needs only its name (for example
`HEADLESS-1` or `DP-1`) to match it with Mango's monitor of the same name
([src/wayland/output_listener.zig](../src/wayland/output_listener.zig)).

### Layer surfaces

A normal app window is placed by the compositor. A bar must instead stick to
a screen edge and keep windows from covering it. The *wlr-layer-shell*
protocol does this: a **layer surface** sits in one of four layers
(`background`, `bottom`, `top`, `overlay`), is anchored to edges of one output,
and can reserve an *exclusive zone* (space windows will not use).
[src/wayland/layer_surface.zig](../src/wayland/layer_surface.zig) wraps it.
Uses:

- bars: `top` layer, exclusive zone the bar's height;
- wallpaper: `background`; desktop clock: `bottom`;
- launcher, power menu, notifications, OSD, control centre: `overlay`;
- keyboard focus: `none` for passive surfaces, `exclusive` for panels you
  type into (launcher, power menu, settings, ...).

Panels and popups are **made when shown and destroyed when hidden**. A closed
launcher has no surface, no buffer and no keyboard object. Only surfaces that
are always visible (bars, and while enabled the wallpaper, desktop clock and
dock) stay.

### Buffers

A *shm buffer* is a block of shared memory that both the shell and the
compositor map: the shell writes pixels, the compositor reads them, and no
pixels go over the socket. [src/wayland/shm_buffer.zig](../src/wayland/shm_buffer.zig)
creates one from a `memfd` and gives a `Canvas` to draw into.
[src/wayland/buffer_pair.zig](../src/wayland/buffer_pair.zig) keeps two per
surface, so the shell can draw the next frame while the compositor still reads
the last one (the compositor sends `release` when it is done with a buffer).

### Input

- Pointer: [src/wayland/pointer.zig](../src/wayland/pointer.zig). libwayland
  calls listeners during dispatch; they only queue plain events
  ([src/wayland/event_queue.zig](../src/wayland/event_queue.zig)). The event
  loop drains the queue afterwards. Queuing keeps the C callbacks tiny and the
  logic in ordinary Zig.
- Keyboard: [src/wayland/keyboard.zig](../src/wayland/keyboard.zig) exists only
  while a surface that wants keys is shown. The compositor sends a keymap; 
  xkbcommon ([src/wayland/xkb.zig](../src/wayland/xkb.zig)) turns key codes
  into symbols, text and modifiers. Wayland leaves key repeat to the client:
  [src/wayland/key_repeat.zig](../src/wayland/key_repeat.zig) uses a timerfd at
  the compositor's rate. Each keyboard-taking overlay has its own repeat slot in
  the event loop.

### Protocols used, and why

| Protocol | Why | Wrapper |
| --- | --- | --- |
| wl_compositor, wl_shm, wl_output, wl_seat | surfaces, shared memory, monitors, input | `src/wayland/connection.zig` |
| wlr-layer-shell-unstable-v1 | bars and panels at screen edges (XML in `protocols/`) | `src/wayland/layer_surface.zig` |
| ext-session-lock-v1 | the lock screen; the compositor shows only our surfaces until we unlock | `src/wayland/session_lock.zig`, `src/wayland/lock_surface.zig` |
| ext-data-control-v1 (wlr-data-control fallback) | read the clipboard without a focused window | `src/wayland/data_control.zig` |
| wlr-foreign-toplevel-management-unstable-v1 | the dock's list of open windows | `src/wayland/foreign_toplevel.zig` |
| idle-inhibit-unstable-v1 | the control centre's "keep awake" toggle | `src/wayland/idle_inhibitor.zig` |
| ext-image-copy-capture-v1 (wlr-screencopy fallback) | screenshots | `src/wayland/screen_capture.zig` |
| wl_surface.frame | ask for a frame only while animating | `src/wayland/frame_callback.zig` |

Optional protocols are bound only while their feature is on (for example the
foreign-toplevel manager only while the dock is enabled).

## 6. Drawing

### Canvas and shapes

A [Canvas](../src/draw/canvas.zig) is a slice of XRGB8888 pixels (4 bytes per
pixel, no alpha) with a width and height, owned by someone else, usually a shm
buffer. It can fill, fill a span and blend a pixel with a coverage value
(0..255, how much of the pixel a shape covers, used for smooth edges).
[src/draw/shapes.zig](../src/draw/shapes.zig) draws anti-aliased rectangles,
rounded rectangles and circles; [src/draw/lines.zig](../src/draw/lines.zig)
draws round-ended lines for the analog clock.

Buffers have no alpha channel on purpose: it is cheaper and the compositor
does not need to blend the bar with what is behind it. Translucent looks are
pre-mixed: `Rgb.mix` blends two colours on the CPU before drawing.

### Theme

[src/theme.zig](../src/theme.zig) holds the `Palette`: the Material 3 colour
roles (`surface`, `primary`, `on_surface`, `surface_container`, ...). Every
role is a `[theme]` key of the same name. Code never writes a colour literal;
it takes a role from the palette. Colours are layered: built-in defaults, then
the matugen file when `[theme] source = matugen` (read by
[src/theme_file/](../src/theme_file/) and watched by
[src/loop/theme_source.zig](../src/loop/theme_source.zig), so a new file repaints
live), then roles set in `[theme]`, which always win.

### Text

Three system libraries share the work, each behind one file in
[src/text/](../src/text/):

- **fontconfig** finds the font file for a family name
  ([src/text/font_finder.zig](../src/text/font_finder.zig)).
- **FreeType** loads the file at a pixel size and rasterises one glyph into a
  coverage bitmap ([src/text/font_face.zig](../src/text/font_face.zig)).
- **HarfBuzz** *shapes* a string: it picks the glyphs and their positions,
  with kerning and ligatures ([src/text/shaper.zig](../src/text/shaper.zig)).

[src/text/font.zig](../src/text/font.zig) is the API the rest of the shell
uses: open by family, `measure`, `draw` into a canvas.
[src/text/glyph_cache.zig](../src/text/glyph_cache.zig) keeps each rasterised
glyph so it is drawn from memory the next time. `fit_text.zig` shortens a
string with an ellipsis; `wrap_text.zig` breaks it into lines. The UI family is
"Space Grotesk" with fontconfig's fallback if it is missing.

### Icons

Icons are glyphs of a *ligature icon font* (default "Material Symbols
Rounded"): the font turns a word such as `battery_full` into one glyph
([src/draw/icon_set.zig](../src/draw/icon_set.zig)). That gives every icon in
any size and colour with no image files. The icon font is opened only when
something draws an icon, and refused with one warning if fontconfig cannot
find that exact family (fontconfig would otherwise hand back a text font and
draw the word itself).

### Images

[src/image/](../src/image/): PNG (libpng), JPEG (libjpeg-turbo, through a small
C shim) and WebP (libwebp), each the only file that touches its library.
[src/image/decode.zig](../src/image/decode.zig) picks the decoder from the
file's first bytes, not its name. [src/image/scale.zig](../src/image/scale.zig)
resizes with a box filter. [src/image/png_write.zig](../src/image/png_write.zig)
saves screenshots. Used for tray icons, app icons, music covers, wallpapers
and screenshots.

### Animation

Off by default. [src/anim/](../src/anim/) has plain-data tweens
([src/anim/tween.zig](../src/anim/tween.zig): a value from A to B over a time
with an easing curve), and an `Animator` per surface
([src/anim/animator.zig](../src/anim/animator.zig)) that knows whether anything
still moves. While something moves, the surface asks the compositor for a
*frame callback* (`wl_surface.frame`): the compositor answers when it is a good
time to draw. No timers are used for animation, and a still shell asks for no
frames at all. With `[animation] enabled = false` no tween starts and values
jump. `duration_scale` multiplies every duration
([src/anim/durations.zig](../src/anim/durations.zig)).

## 7. The bar and its modules

[src/bar/bar_set.zig](../src/bar/bar_set.zig) owns one bar per output and the
overlays (`overlays` field, see section 8). It is rebuilt from the config on
start and on every reload. [src/bar/bar.zig](../src/bar/bar.zig) is one bar: a
layer surface, two buffers, and one struct per module that holds what that
module shows (tags, title, clock text, tray icons, indicator readings).

Sources hand new values to the bars with one call, `BarSet.update(change)`.
`change` is a case of the tagged union `Change` in
[src/bar/bar_modules.zig](../src/bar/bar_modules.zig) (`.clock`, `.mango`,
`.tray`, `.battery`, ...). `Change.modules()` names the bar modules the value
is for; a bar that shows none of them ignores it. Otherwise `Bar.update`
`switch`es on the case and calls the module's `take`, which compares the new
value with its copy and returns true only if something visible changed. Only
then is the bar marked dirty. So a D-Bus signal that changes nothing visible
causes no repaint. The `switch` has no `else`, so a case without a module is a
compile error.

Layout: the bar has three areas, `left`, `center` and `right`, each a rounded
pill holding the modules the config lists in `[bar] left|center|right`.
[src/bar/layout.zig](../src/bar/layout.zig) does the arithmetic (pure, tested
without a compositor); [src/bar/bar_painter.zig](../src/bar/bar_painter.zig)
measures and paints each module and records where things were drawn, so a
click can be routed ([src/bar/pointer_router.zig](../src/bar/pointer_router.zig)).

Modules ([src/bar/modules/](../src/bar/modules/)), each one file with its
state, `take` (the redraw rule), `width` and `draw`; the controls button has
no state, so it has only `width` and `draw`. They share
[paint_context.zig](../src/bar/modules/paint_context.zig), the font, colours
and time a module measures and draws with:

| Module | Shows | Data from |
| --- | --- | --- |
| `tags` | Mango tags 1-9; click switches | Mango IPC |
| `title` | focused window title of this monitor | Mango IPC |
| `clock` | `HH:MM` (or with seconds) | clock timerfd |
| `tray` | StatusNotifierItem icons | session D-Bus |
| `audio` | volume and mute | PipeWire |
| `network` | wifi / wired state | NetworkManager, system D-Bus |
| `bluetooth` | power and connected devices | BlueZ, system D-Bus |
| `battery` | charge and state | UPower, system D-Bus |
| `music` | current MPRIS track | session D-Bus |
| `controls` | button that opens the control centre | none |

The default bar is `tags` / `title` / `clock`. Each module's data source opens
only when some area lists the module.

**Popouts** ([src/popout/](../src/popout/), `[bar] popouts`): hovering a module
opens a card under it after a short delay; a click pins it. The timing is a
small state machine in
[src/popout/popout_controller.zig](../src/popout/popout_controller.zig), driven
by [src/loop/popout_source.zig](../src/loop/popout_source.zig). Cards exist for
battery, audio, network, bluetooth and music; the widgets they are built from
(card, header, toggle, slider, list row, ...) are in
[src/popout/widgets/](../src/popout/widgets/) and are reused by the control
centre.

## 8. Overlays

Every surface other than the bars is an *overlay*. The overlay set
([src/overlays/overlay_set.zig](../src/overlays/overlay_set.zig)), held by the
bar set, owns all of them: one field each, and it alone creates and destroys
their surfaces, opens their icon font, redraws them, runs the one key-repeat
timer and hit-tests the pointer. A source hands it a view with
`bars.showOverlay`; the source never touches a Wayland handle. A keyboard
overlay is one that takes the keyboard while open ([GLOSSARY.md](../GLOSSARY.md)
has the terms). Each feature has its own folder for its model
(pure state, tested), layout, painter and panel (the surface), and a loop
source in [src/loop/](../src/loop/) that joins it to the event loop. All are
off by default; the opt-in key is given for each. When off, their IPC verbs
reply `disabled` and nothing is created.

**Notifications** (`[notifications] enabled`), [src/notifications/](../src/notifications/).
Serves `org.freedesktop.Notifications` on the session bus, so `notify-send` and
apps reach it. The store keeps a bounded newest-first history; popups appear in
one overlay surface in a chosen corner, expire by urgency, and Do Not Disturb
hides popups but keeps history. The bus name is claimed only while enabled.

**OSD** (`[osd] enabled`), [src/osd/](../src/osd/). A passive, click-through
panel showing volume or brightness after it changes. Volume comes from
PipeWire, brightness from sysfs in [src/brightness/](../src/brightness/)
(inotify on the backlight files, set through logind's `SetBrightness`). The
`volume` and `brightness` IPC verbs work even with the OSD off.

**Launcher** (`[launcher] enabled`), [src/launcher/](../src/launcher/). Reads
desktop entries from the XDG data folders, fuzzy-matches what you type, ranks
by use count, answers arithmetic (`= 14`), and starts apps with a double fork
so they are not children of the shell. One full-screen overlay with exclusive
keyboard.

**Power menu** (`[power] enabled`), [src/power/](../src/power/). Lock, suspend,
log out, restart, shut down. Actions go to logind over the system bus; logind's
`Can*` answers dim buttons that are not allowed.

**Lock screen** (`[lock] enabled`), [src/lock/](../src/lock/). Uses
ext-session-lock-v1: the compositor shows only the lock surfaces and sends
input only to them. If the shell crashes while locked, the session stays
locked (the protocol guarantees this). The password is checked by PAM in a
forked child (see section 9).
Locking first closes every keyboard overlay (launcher, clipboard picker, power
menu, overview, control centre, settings, screenshot tool and the password
prompt) through the overlay set, since the lock screen needs the keyboard; an
open password prompt is cancelled, so its polkit or keyring request fails and
the caller may ask again.

**Overview** (`[overview] enabled`), [src/overview/](../src/overview/). A grid
of tags 1-9 of the focused monitor, each with its windows drawn as boxes with
app icons at their scaled positions, from Mango's `get all-clients`.

**Clipboard history** (`[clipboard] enabled`), [src/clipboard/](../src/clipboard/).
Follows the selection through data-control, stores text and (optionally) PNG
images, skips anything marked as a password, and persists only starred
entries. Picking an entry sets it as the selection again.

**Control centre** (`[controls] enabled`), [src/controls/](../src/controls/). A
side panel with sections (header, quick toggles, volume and brightness sliders,
Wi-Fi and Bluetooth lists, media, notifications) in the order `sections` lists.
It reuses the bar's readers instead of opening its own:
[src/controls/reader_demand.zig](../src/controls/reader_demand.zig) works out
which readers an open panel needs, and a `controls_demand` request through the request router opens them.

**Dock** (`[dock] enabled`), [src/dock/](../src/dock/). Pinned apps then running
ones, from the foreign-toplevel protocol; windows matched to desktop files by
app id. Click to activate or launch, right-click menu, optional auto-hide.

**Desktop clock** (`[desktop_clock] enabled`), [src/desktop/](../src/desktop/).
A click-through clock on the `bottom` layer (digital, column, minimal or analog
face). It shares the bar's minute timer.

**Wallpaper** (`[wallpaper] enabled`), [src/wallpaper/](../src/wallpaper/). A
picture on each output's `background` layer with a fill mode. With `retheme`
it runs `matugen` in a child process to make a palette from the picture and
writes the colours file the theme watches.

**Prompts** (`[polkit] enabled`, `[keyring] enabled`), [src/prompt/](../src/prompt/)
and [src/password_field/](../src/password_field/). One password card shared by
the polkit agent and the keyring prompter (section 9), joined to the loop by
[src/loop/prompt_source.zig](../src/loop/prompt_source.zig).

**Screenshot** (`[screenshot] enabled`), [src/screenshot/](../src/screenshot/).
Captures every output into memory first, then shows a frozen, dimmed overlay to
pick a region, an output or a window, with simple marks (rectangle, arrow, pen,
redact). Saves a PNG, can copy it and post a notification.

**Settings window** (`[settings] enabled`), [src/settings/](../src/settings/).
Sections on the left, controls on the right, all generated from the catalog
(section 4). It writes through the config writer and re-reads values from the
reloaded config, so the file stays the one source of truth.

## 9. Services

Each outside service is behind its own wrapper, opened only when a feature
needs it.

### Mango IPC

[src/mango/](../src/mango/). Mango publishes a Unix socket at
`$MANGO_INSTANCE_SIGNATURE` that speaks JSON lines.
[src/mango/mango_watcher.zig](../src/mango/mango_watcher.zig) opens two `watch`
connections (monitors and tags) that stream changes into a `MangoState`
([src/mango/mango_state.zig](../src/mango/mango_state.zig)). One-shot requests
(`dispatch view,N` to switch tag, `get all-clients` for the overview, dock and
screenshot) use short connections in
[src/mango/mango_socket.zig](../src/mango/mango_socket.zig). A stream socket can
split or join lines, so [src/mango/line_splitter.zig](../src/mango/line_splitter.zig)
cuts the bytes into whole lines first. Mango is the only compositor supported,
but the bar only sees `MangoState`, so another backend would replace this
folder only.

### D-Bus

*D-Bus* is the message bus Linux desktops use between programs. There are two
buses: the *session bus* for the user's programs (notifications, tray, media
players, keyring) and the *system bus* for system services (UPower,
NetworkManager, BlueZ, logind, polkit). A program owns *names* (such as
`org.freedesktop.Notifications`), exports *objects* at paths with methods,
properties and signals, and calls other programs' objects.

The shell uses **sd-bus**, the D-Bus library in libsystemd (or elogind's copy
of it on Void), wrapped in [src/dbus/](../src/dbus/). Only that folder touches
the C API. It covers connecting, calls and replies, properties and their
change signals ([src/dbus/properties.zig](../src/dbus/properties.zig)), signal
matches and exported objects ([src/dbus/object.zig](../src/dbus/object.zig)).
A bus connection is an fd plus a timeout, so it fits the poll loop like
everything else.

Which library provides sd-bus is a build option, `-Dsd_bus=systemd|elogind|auto`
(in [build/libraries.zig](../build/libraries.zig)). `auto`, the default, uses
`libsystemd` if `pkg-config` finds it, else `libelogind`. The elogind build has
not yet been tried on a real Void system.

Connections: one shared system bus
([src/system/system_bus.zig](../src/system/system_bus.zig)) for battery,
network and bluetooth, opened only while one of them is shown. Features on the
session bus (tray, music, notifications, keyring) each open their own
connection, so turning one off really closes its connection.

### PipeWire

Audio comes from PipeWire, the Linux sound server. PipeWire's API is mostly C
macros and inline functions that Zig cannot import, so a small C shim does the
work ([src/audio/pipewire_shim.c](../src/audio/pipewire_shim.c)) and
[src/audio/pipewire_client.zig](../src/audio/pipewire_client.zig) is its Zig
face. It finds the default sink from PipeWire's metadata and follows its
volume and mute. PipeWire's loop gives an fd, which goes into our `poll`; the
shim turns off PipeWire modules the shell does not need, including its
realtime thread, so the shell stays single-threaded.

### PAM (lock screen)

PAM is the library that checks passwords against the system's login rules.
A PAM module can be slow or hang (network logins, fingerprint readers), so
[src/lock/auth_check.zig](../src/lock/auth_check.zig) runs PAM in a forked
child. The password goes in through a pipe and one result byte comes back
through another; the loop waits on the pipe, with a 30 s limit. The lock is
released only after PAM says yes. The PAM service name is `[lock] pam_service`
(default `ryoku-shell`, falling back to `login`).

### Polkit agent

Polkit decides whether an app may do something privileged (mount a disk,
change the time). When it needs the user's password it asks an *agent*.
[src/polkit/agent.zig](../src/polkit/agent.zig) registers as the agent for the
login session on the system bus; it does not check the password itself but
runs polkit's helper (`polkit-agent-helper-1`, or its socket on newer polkit),
which talks PAM, and passes the user's answer to it. One request at a time.

### Keyring prompter

gnome-keyring asks a *system prompter* for its password.
[src/keyring/prompter.zig](../src/keyring/prompter.zig) owns
`org.gnome.keyring.SystemPrompter` on the session bus and speaks gcr's prompter
protocol. The secret never crosses the bus in clear: it is encrypted with a key
agreed by Diffie-Hellman ([src/keyring/secret_exchange.zig](../src/keyring/secret_exchange.zig),
[src/keyring/aes_cbc.zig](../src/keyring/aes_cbc.zig)), and buffers holding it
are zeroed and never logged.

## 10. Testing

There are three layers of tests.

### Unit tests

Every module with logic has `test` blocks. `zig build test` runs them all.
Zig runs the tests of a file only when something refers to it, so
[src/test_modules.zig](../src/test_modules.zig) imports every tested module;
add new files there. The tests of the tool programs in [tools/](../tools/) run
too. Test binaries always re-run (no cached "passed"), because some tests use
sockets and timers whose failures can be intermittent.

The code is split so most logic is *pure*: models, layouts and parsers take
data and return data, with no Wayland or D-Bus. Those are tested directly.
Where a real service is needed, tests use a private one:
[src/dbus/test_bus.zig](../src/dbus/test_bus.zig) starts a private
`dbus-daemon` (tests skip if it is not installed), and
[src/mango/fake_mango.zig](../src/mango/fake_mango.zig) plays Mango's side of a
socket.

### Fakes

[tools/](../tools/) holds small programs that stand in for real services, so
checks never touch the real system. Each has a build step:

| Step | Stands in for |
| --- | --- |
| `zig build fake-mango` | Mango's IPC socket |
| `zig build fake-upower`, `fake-network-manager`, `fake-bluez` | system services for the indicators |
| `zig build fake-mpris-player` | a media player |
| `zig build fake-tray-item` | a tray app |
| `zig build fake-logind` | logind (power actions, brightness) |
| `zig build fake-polkit`, `fake-polkit-helper` | polkitd and its helper |
| `zig build fake-keyring-client` | gnome-keyring asking for a password |
| `zig build virtual-pointer`, `key-probe` | mouse clicks and key checks |
| `zig build make-test-image`, `png-probe` | test pictures and reading screenshot pixels |

`zig build -l` lists every step.

### Headless checks

The shell is a Wayland client, so the real test is to run it. There is no
screen in the container, so [scripts/headless-run.sh](../scripts/headless-run.sh)
starts sway with `WLR_BACKENDS=headless` (a compositor with a virtual
1280x720 output), runs a command in it and takes a screenshot with `grim`:

```sh
sh scripts/headless-run.sh -o .scratch/shot.png -w 3 -t 30 -- zig-out/bin/ryoku-shell daemon
```

[scripts/check-headless.sh](../scripts/check-headless.sh) is the rig's own
self-test. One check script per feature (`check-<feature>.sh` in `scripts/`) starts the
daemon with a scratch config, drives it (IPC commands, `wtype` for keys, the
virtual pointer for clicks, the fakes on private buses), then checks pixels in
the screenshot and lines in the log. Each prints one `PASS` or `FAIL` line per
case. Shared helpers are in [scripts/check-common.sh](../scripts/check-common.sh);
bigger checks keep their cases in subfolders (`scripts/popouts/`,
`scripts/controls/`, ...). Build first (`zig build` plus the fakes the check
names). All temporary files go under `.rt/` and `.scratch/` in the repo.

Every script is POSIX `/bin/sh` and passes `shellcheck`.

### Measuring lightness

[scripts/measure-lightness.sh](../scripts/measure-lightness.sh) runs the daemon
idle in the rig with a preset and records memory, CPU time, wakeups, fds and
threads. See [lightness.md](lightness.md) for the method and results.

## 11. How to add things

### A bar module

Say the new module is `weather`.

1. Add `weather` to `BarModule` in
   [src/config/schema/bar.zig](../src/config/schema/bar.zig). The `[bar]` list
   parser and the settings catalog pick up enum names by themselves.
2. Write the state (what is shown) in its own folder, e.g. *src/weather/*, with
   tests.
3. Write *src/bar/modules/weather.zig* (in [src/bar/modules/](../src/bar/modules/))
   with a `Weather` struct: the copy of what is shown, `take` (returns true
   when the new value changes what is drawn), `width(context)` and
   `draw(context, canvas, x)`, plus tests for the redraw rule and the width.
   If it draws an icon, list it in
   [src/bar/icon_policy.zig](../src/bar/icon_policy.zig).
4. Wire it in three files, and the compiler names each `switch` you miss:
   a `weather` case in `Change` and in `Change.modules()` in
   [src/bar/bar_modules.zig](../src/bar/bar_modules.zig); a `weather` field and
   a case in `Bar.update` in [src/bar/bar.zig](../src/bar/bar.zig); the
   `width` and `draw` cases in
   [src/bar/bar_painter.zig](../src/bar/bar_painter.zig). The source then calls
   `bars.update(.{ .weather = reading })`. That is the one module file plus
   three wiring files, against the nine files it took before.
5. If it needs data from outside, write *src/loop/weather_source.zig* with the
   source shape from section 3 (a thing with nothing to poll is a
   feature file with no `slot_count`, and its commands go in
   [src/loop/commands.zig](../src/loop/commands.zig)). Its `sync` must open only when
   `config.bar.shows(.weather)`. Add a field to `Sources` in
   [src/loop/sources.zig](../src/loop/sources.zig).
6. Add the new files to [src/test_modules.zig](../src/test_modules.zig).
7. Add a case to a headless check (or a new *scripts/check-weather.sh*).

### An overlay

1. Config: a section struct with `enabled: bool = false` in a file under
   [src/config/schema/](../src/config/schema/), a field in `Config`, a `Section`
   case and an apply function in [src/config/apply.zig](../src/config/apply.zig)
   and `src/config/apply/`, and catalog entries in
   [src/settings/catalog.zig](../src/settings/catalog.zig).
2. A folder *src/NAME/* with the pure model (state and transitions, tested),
   a layout, a painter and a panel. The panel makes its `LayerSurface` and
   `BufferPair` on show and destroys them on hide.
3. A field in [src/overlays/overlay_set.zig](../src/overlays/overlay_set.zig).
   The panel has the members the set calls: `deinit`, `markDirty`,
   `frameCount`, `update`, `show(screen, view)`, `isSurface`,
   `uses_own_icon_font` and `takes_keyboard`. The panel's `show` takes a
   [`Screen`](../src/overlays/overlay_screen.zig); the source calls
   `bars.showOverlay(.NAME, view)`. Nothing else in the set is named per
   overlay: the set's `inline for` loops reach the new field by itself.
4. A loop feature *src/loop/NAME_feature.zig* (or a source file when it
   polls something) and a field in `Sources`; a command goes in
   [src/loop/commands.zig](../src/loop/commands.zig).
5. Input, if it needs any: a keyboard overlay adds `keyboardInUse`, which
   gives it the set's one key-repeat timer and the key drain; an overlay that
   takes clicks adds `pointerInput`. Then add a case to the switches in
   [src/loop/overlay_routes.zig](../src/loop/overlay_routes.zig) (`handleOverlayKey`,
   `handlePointer`, `surfacesGone`). Those switches have no `else`, so the
   compiler names each case you miss.
6. IPC verbs: a `Command` in [src/ipc/protocol.zig](../src/ipc/protocol.zig)
   and its answer in [src/loop/client_requests.zig](../src/loop/client_requests.zig);
   reply `disabled` while it is off.
7. Optional: a keybind in [session/mango-ryoku-shell.conf](../session/mango-ryoku-shell.conf),
   and the section in [presets/ryoku.conf](../presets/ryoku.conf).
8. Tests in [src/test_modules.zig](../src/test_modules.zig), and a
   *scripts/check-NAME.sh* built on [scripts/check-common.sh](../scripts/check-common.sh).

### A config key

Say the new key is `[weather] units`, a choice of `metric` or `imperial`.

1. Add the field with its default to the section struct under
   [src/config/schema/](../src/config/schema/). The default must be the light
   choice. For a choice, add its enum type there too.
2. Add the accessor in the matching file under
   [src/settings/targets/](../src/settings/targets/), e.g.
   `pub fn weatherUnits(config: *Config) *Units`, or for a choice enum
   `choiceSetter(Units, weatherUnits)` as the target.
3. Add the catalog entry in [src/settings/catalog.zig](../src/settings/catalog.zig)
   with its name, label, help line and kind, and `.at(...)` pointing at the
   accessor. A simple key is then parsed and range-checked by
   [apply/from_catalog.zig](../src/config/apply/from_catalog.zig); there is no
   `eql(key, ...)` branch to write.
4. Only for a special key (a list with warnings, a theme role, a colour or a
   path with its own rules) write a hand-written function in the matching
   `apply/` file, and a `Section` case in [src/config/apply.zig](../src/config/apply.zig).
   Its test must include a rejected value.
5. Add the key at its default, with a comment, to
   [presets/minimal.conf](../presets/minimal.conf), and to
   [presets/ryoku.conf](../presets/ryoku.conf) if the full look uses it.
6. Run `zig build test`. The catalog tests fail until steps 2 and 3 are right:
   a missing entry or target, a target of the wrong kind, a range that does
   not match what the loader accepts, or a default that does not load back.
   The round-trip test in [catalog_test.zig](../src/settings/catalog_test.zig)
   checks the default, both ends, one step beyond each end and bad text for
   every target, so there is no per-key test to write.
7. Read it where it is used, from the `Config` handed to `sync` or `rebuild`.
   Do not cache it anywhere that a reload would not refresh.

## 12. Where things are

| Feature | Folder | Config section | Check script |
| --- | --- | --- | --- |
| Start-up, CLI | `src/main.zig`, `src/cli.zig` | none | `scripts/check-session.sh` |
| IPC socket | `src/ipc/` | none | `scripts/check-session.sh`, `zig build test` |
| Event loop | `src/event_loop.zig`, `src/loop/` | none | all |
| Config | `src/config/` | all | `scripts/check-config.sh` |
| Wayland wrapper | `src/wayland/` | none | all |
| Drawing kit | `src/draw/` | `[theme] icon_font` | `scripts/check-draw.sh` |
| Text | `src/text/` | none | `scripts/check-draw.sh` |
| Theme, matugen file | `src/theme.zig`, `src/theme_file/` | `[theme]` | `scripts/check-theme.sh` |
| Bar | `src/bar/` | `[bar]`, `[clock]` | `scripts/check-bar.sh` |
| Mango IPC | `src/mango/` | none | `scripts/check-mango.sh` |
| Tray | `src/tray/` | `[tray]` | `scripts/check-tray.sh` |
| Indicators | `src/battery/`, `src/network/`, `src/bluetooth/`, `src/audio/` | `[bar]` modules | `scripts/check-indicators.sh` |
| Music | `src/music/` | `[bar]` module `music` | `scripts/check-popouts.sh` |
| Popouts | `src/popout/` | `[bar] popouts` | `scripts/check-popouts.sh` |
| Animation | `src/anim/` | `[animation]` | `scripts/check-animation.sh` |
| Notifications | `src/notifications/` | `[notifications]` | `scripts/check-notifications.sh` |
| OSD, brightness | `src/osd/`, `src/brightness/` | `[osd]` | `scripts/check-osd.sh` |
| Launcher | `src/launcher/` | `[launcher]` | `scripts/check-launcher.sh` |
| Power menu | `src/power/` | `[power]` | `scripts/check-power.sh` |
| Lock screen | `src/lock/` | `[lock]` | `scripts/check-lock.sh` |
| Overview | `src/overview/` | `[overview]` | `scripts/check-overview.sh` |
| Clipboard | `src/clipboard/` | `[clipboard]` | `scripts/check-clipboard.sh` |
| Control centre | `src/controls/` | `[controls]` | `scripts/check-controls.sh` |
| Dock | `src/dock/` | `[dock]` | `scripts/check-dock.sh` |
| Desktop clock | `src/desktop/` | `[desktop_clock]` | `scripts/check-desktop-clock.sh` |
| Wallpaper | `src/wallpaper/`, `src/image/` | `[wallpaper]` | `scripts/check-wallpaper.sh` |
| Polkit, keyring prompts | `src/polkit/`, `src/keyring/`, `src/prompt/` | `[polkit]`, `[keyring]` | `scripts/check-prompts.sh` |
| Screenshot | `src/screenshot/` | `[screenshot]` | `scripts/check-screenshot.sh` |
| Settings window | `src/settings/` | `[settings]` | `scripts/check-settings.sh` |
| Presets | `src/preset/`, `presets/` | all | `scripts/check-presets.sh` |
| Session files | `src/session/`, `session/` | none | `scripts/check-session.sh` |
| D-Bus wrapper | `src/dbus/`, `src/system/` | none | `zig build test` |
| Build | `build.zig`, `build/` | none | `zig build` |

## 13. Known limits

These are open items, not design choices:

- Output hot-plug: the bars do not follow a monitor plugged in or out yet.
- Text has no per-glyph font fallback (emoji or CJK in window titles show as
  missing glyphs) and no HiDPI scaling.
- The overview draws boxes and icons, not live window previews.
- Mango sends no IPC event when a window's app id changes, only title changes
  of the focused window.
- Popouts: no Wi-Fi password entry (only saved networks join), no Bluetooth
  pairing or scanning, Wi-Fi strengths refresh only when the list changes, and
  music shows no position and only local PNG covers.
- Launcher: desktop entry names are not localised.
- Tray: no dbusmenu menus; items with only SVG icons show a letter.
- The `ryoku` preset cannot yet express upstream's islands bar, bar opacity,
  logo, the weather, system, VPN, updates, keyboard and AI modules, or the
  upstream dock designs.
- "Material Symbols Rounded" is not packaged in the test container; checks use
  "Material Icons".
- The `-Dsd_bus=elogind` build has not been tried on a real Void system, and
  the power menu's Mango `dispatch quit` has not been checked against a real
  Mango.
- Lightness was measured in a container with a headless compositor and fake
  services, not on real hardware.
