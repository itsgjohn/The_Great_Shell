# ryoku-shell

A light desktop shell for the Mango Wayland compositor, written in Zig. It
rebuilds the shell of the Ryoku desktop (originally QML on Quickshell): bar,
launcher, notifications, lock screen, control centre, dock, settings window and
more, as one small program.

With no config it is a plain bar (tags, window title, clock) that idles at
about 8 MiB and one thread. One file, `~/.config/ryoku/shell.conf`, turns
features on, up to the full Ryoku look. A feature the file leaves out costs no
memory, sockets, timers or threads.

- Looking after it (set-up, building, testing, making changes): [docs/maintaining.md](docs/maintaining.md)
- Every file and what it does: [docs/files.md](docs/files.md)
- How it is built, and where to find things: [docs/architecture.md](docs/architecture.md)
- How light it is, and how that was measured: [docs/lightness.md](docs/lightness.md)
- The words the code uses: [docs/glossary.md](docs/glossary.md)

## Build

Needs Zig 0.17.1 (`scripts/install-zig.sh` downloads the pinned official
build) and these system libraries with their headers: libwayland-client and
`wayland-scanner`, the wayland-protocols and wlr-protocols XML files,
xkbcommon, fontconfig, FreeType, HarfBuzz, sd-bus (from libsystemd or
libelogind), libpng, libjpeg, libwebp, libpipewire and PAM, plus `pkg-config`.

On Void Linux (the target system) that is roughly:

```sh
xbps-install -S pkg-config wayland-devel wayland-protocols libxkbcommon-devel \
  fontconfig-devel freetype-devel harfbuzz-devel elogind-devel \
  libpng-devel libjpeg-turbo-devel libwebp-devel pipewire-devel pam-devel
```

Void package names may differ, check `xbps-query -Rs <name>`. The
wlr-protocols XML files (for data-control, foreign-toplevel and screencopy)
may need their own package; check with xbps-query. The build expects the
protocol XML under `/usr/share/wayland-protocols` and `/usr/share/wlr-protocols`.

Then:

```sh
zig build                          # binary in zig-out/bin/ryoku-shell
zig build -Doptimize=ReleaseSafe   # the build the lightness numbers use
```

To build without installing any of this on your machine, use a Void
container (needs only podman or docker): `sh scripts/container-build.sh`
writes the binary to `dist/bin/ryoku-shell`. See
[docs/maintaining.md](docs/maintaining.md), section 3.

sd-bus can come from systemd or elogind: `-Dsd_bus=systemd|elogind|auto`. The
default `auto` uses `libsystemd` when `pkg-config` finds it, else `libelogind`
(Void's `elogind-devel`). The elogind build has not yet been tried on a real
Void system.

At run time the shell wants a D-Bus session bus, PipeWire for the volume
features, and the fonts "Space Grotesk" (text, falls back to any sans font)
and "Material Symbols Rounded" (icons).

## Run

Start it with Mango. `ryoku-shell install-session` writes the keybinds file
`ryoku-shell.conf` into Mango's config folder; it contains
`exec_once=ryoku-shell daemon`, which starts the shell with Mango. Add the
`source=` line it prints to your Mango config. No service manager is needed.
For a supervised start instead, `install-session --runit` writes a runit
service and `--systemd` a systemd user unit (then remove the `exec_once=` line).

By hand, inside a Wayland session:

```sh
zig-out/bin/ryoku-shell daemon       # run the shell
zig-out/bin/ryoku-shell ping         # "ok" when it runs
zig-out/bin/ryoku-shell reload       # re-read the config
zig-out/bin/ryoku-shell quit
zig-out/bin/ryoku-shell commands   # list every command
```

Other commands (`launcher toggle`, `lock`, `volume up`, `settings get
bar.height`, ...) are listed in [docs/architecture.md](docs/architecture.md),
section 2.

## Configure

Edit `~/.config/ryoku/shell.conf` (INI style). The shell reloads it as soon as
it is saved. A bad value keeps the last good config and logs one line with the
line number. Or start from a shipped preset:

```sh
ryoku-shell preset list
ryoku-shell preset show ryoku
ryoku-shell preset apply ryoku     # old file kept as shell.conf.bak-<time>
```

- [presets/minimal.conf](presets/minimal.conf): every key at its default, with
  comments. A good reference for what can be set.
- [presets/ryoku.conf](presets/ryoku.conf): every surface on, animation, colours
  from the wallpaper (needs `matugen`).

With `[settings] enabled = true` the shell's own settings window
(`ryoku-shell settings toggle`) edits the same file.

## Test

```sh
zig build test                     # unit tests
sh scripts/check-bar.sh            # one headless check (needs sway and grim)
```

The headless checks run the shell in a headless sway and inspect screenshots;
each feature has a `check-<feature>.sh` script in `scripts/`. Some need the fakes built first
(`zig build fake-mango`, ...; `zig build -l` lists them). See
[docs/architecture.md](docs/architecture.md), section 10.

## Licence

GPL-3.0-or-later, the same as upstream Ryoku. See [LICENSE](LICENSE).
