# Maintaining the shell

This is the guide for the person who looks after this repo: how it is laid
out, how to set up a machine, how to build, run and test, how to make a change
safely, and what to do when something breaks.

The other docs go deeper:

- [architecture.md](architecture.md): how the shell works inside, and step by
  step recipes for adding a bar module, an overlay or a config key (section 11).
- [files.md](files.md): every file in the repo, with one line on what it does.
- [glossary.md](glossary.md): the words the code uses (overlay, source,
  request, catalog, ...) and what each one means.
- [lightness.md](lightness.md): how light the shell is and how that is measured.

## 1. The repo at a glance

```
the-great-shell/
├── README.md            front page: build, run, configure
├── LICENSE              GPL-3.0
├── build.zig            the build: executable, tests, test tools
├── build.zig.zon        package name and version
├── build/               helpers build.zig calls (libraries, protocols, tools)
├── src/                 the shell itself; src/main.zig is where it starts
├── tools/               small fake services and probes the checks use
├── scripts/             test rig, one check per feature, helper scripts
├── presets/             ready-made config files (minimal, ryoku)
├── session/             files that start the shell with Mango
├── protocols/           Wayland protocol XML the build needs
└── docs/                these docs
```

Inside `src/`, each feature has its own folder (`src/bar/`, `src/launcher/`,
`src/lock/`, ...). A few folders are shared plumbing that everything else
uses:

| Folder | What it is |
| --- | --- |
| `src/loop/` | The event loop's pieces. Every feature plugs in here. |
| `src/config/` | Reading and checking `~/.config/ryoku/shell.conf`. |
| `src/settings/` | The settings window and the catalog of every config key. |
| `src/wayland/` | The only code that touches libwayland. |
| `src/dbus/` | The only code that touches sd-bus (D-Bus). |
| `src/draw/`, `src/text/` | Drawing shapes, icons and text into a buffer. |
| `src/overlays/` | Panels drawn on top of everything, and their input. |

Section 12 of [architecture.md](architecture.md) has a table from each
feature to its folder, its config section and its check script.

Generated or local folders are not in git (see `.gitignore`): `zig-out/`
(the built binary), `.zig-cache/` (the compiler's cache, often hundreds of
MB), `.toolchain/` (Zig, if `scripts/install-zig.sh` put it there), and
`.rt/` and `.scratch/` (temporary files the checks make).

## 2. Setting up a machine

### To build and run

You need Zig **0.17.1** exactly. Zig changes between versions, and a newer or
older one will not build this code. `scripts/install-zig.sh` downloads the
official build, checks its checksum and links it to `/usr/local/bin/zig`
(that last step needs root). You can also download it from ziglang.org and
put it on your `PATH` yourself.

The libraries and headers, on Void Linux:

```sh
sudo xbps-install -S pkg-config wayland-devel wayland-protocols libxkbcommon-devel \
  fontconfig-devel freetype-devel harfbuzz-devel elogind-devel \
  libpng-devel libjpeg-turbo-devel libwebp-devel pipewire-devel pam-devel
```

The wlr protocol XML files the build needs are in `protocols/` (Void has no
package for them); the rest come from `wayland-protocols`.

### To run the headless checks

The checks start their own compositor and fake services, so they also need:
`sway`, `grim`, `swaybg`, `wtype`, `wl-clipboard`, `dbus` (for
`dbus-daemon`), `pipewire` and `wireplumber`, `libnotify` (`notify-send`),
`matugen`, `ShellCheck`, and an icon font (the checks use "Material Icons").
Package names differ between distributions; search for each.

## 3. Building

```sh
zig build                          # debug build: zig-out/bin/ryoku-shell
zig build -Doptimize=ReleaseSafe   # the build you install and use every day
zig build -l                       # lists every build step
```

- A **debug** build compiles fast and checks more at run time. Use it while
  changing code.
- **ReleaseSafe** is small and fast and still catches bugs like an
  out-of-bounds index. Install this one.
- `-Dsd_bus=systemd|elogind|auto` picks where D-Bus support comes from. The
  default `auto` finds whichever is installed (elogind on Void).

To install for your user (the binary goes to `~/.local/bin/ryoku-shell`):

```sh
zig build -Doptimize=ReleaseSafe --prefix ~/.local
```

If the build says it cannot find a library, `pkg-config --libs <name>` tells
you whether that library's `-devel` package is installed.

### Building in a container (nothing extra on the host)

To keep Zig and the `-devel` packages off your machine, build inside a Void
Linux container. The host needs only `podman` (or `docker`):

```sh
sh scripts/container-build.sh
install -Dm755 dist/bin/ryoku-shell ~/.local/bin/ryoku-shell
```

The script builds a Void image from `container/Containerfile` (slow the first
time, then cached), runs `zig build test` in it, and writes the ReleaseSafe
binary to `dist/bin/`. It picks the glibc or musl Void image to match the
host, because a binary only runs on the C library it was built against. The
container must be the same distribution as the host for the same reason: a
binary built on Fedora would ask for Fedora's library versions.

If the tests fail, the binary is not written. The output names each failed
test (`error: '...' failed`). The image carries what the tests need: a font
(DejaVu), `dbus-daemon`, the PAM modules and `find`. If a test fails
only because of the container, `RYOKU_SKIP_TESTS=1 sh scripts/container-build.sh`
builds without the tests; fix the cause rather than leaving it that way.

The binary still loads the normal run-time libraries on the host (Wayland,
fontconfig, FreeType, HarfBuzz, xkbcommon, libelogind, libpng, libjpeg,
libwebp, PipeWire, PAM). A Void desktop has most of them already;
`ldd ~/.local/bin/ryoku-shell | grep "not found"` lists any that are missing.
Install those packages without `-devel`.

## 4. Running while you work on it

The shell is one program. `ryoku-shell daemon` is the shell itself, and every
other `ryoku-shell <command>` is a small client that talks to the running
daemon over a socket. To try a change inside your real Mango session:

```sh
ryoku-shell quit                   # stop the installed shell
zig build && zig-out/bin/ryoku-shell daemon
```

It logs to the terminal, so you see warnings there (a bad config line, a
service that is missing). Press Ctrl+C to stop it, then start the installed
one again (`ryoku-shell daemon &`) or log out and in.

Useful commands while it runs: `ryoku-shell ping` (prints `ok`),
`ryoku-shell reload` (re-reads the config), `ryoku-shell commands` (lists
everything it answers).

## 5. Testing

There are three layers. Run the first two for every change, and the third
for the feature you touched.

1. **Unit tests**, inside the Zig files (`test "..." { ... }` blocks):

   ```sh
   zig build test
   ```

   Zig only runs a file's tests when something imports it, so every file with
   tests is listed in `src/test_modules.zig`. When you add a file, add it
   there; `scripts/check-test-list.sh` fails if you forget.

2. **Static checks**, for scripts and docs:

   ```sh
   zig fmt --check src tools build build.zig   # code formatting
   shellcheck -x scripts/*.sh scripts/*/*.sh   # shell script mistakes
   sh scripts/check-docs.sh                    # docs still match the code
   ```

   `zig fmt src tools build build.zig` (without `--check`) fixes the
   formatting for you.

3. **Headless checks**, which run the real shell in an invisible compositor
   and look at screenshots:

   ```sh
   zig build
   sh scripts/check-bar.sh
   ```

   There is one `scripts/check-<feature>.sh` per feature. Each prints one
   `PASS` or `FAIL` line per case. If a check needs a fake service it says so
   (for example "build the fake server first with zig build fake-mango"); build
   it and run the check again. A screenshot case can fail once by bad timing;
   if it passes when you run it again, it is that, not your change.

## 6. Making a change

The loop for any change, small or big:

1. **Start a branch** so `master` always builds:
   `git switch -c fix-clock-format`.
2. **Find the code.** Look up the feature in
   [architecture.md](architecture.md) section 12, then the file in
   [files.md](files.md). Every source file starts with a comment that says
   what it is for.
3. **Make the change, with a test.** A bug fix gets a test that failed before
   the fix. Pure logic (models, layouts, parsers) is tested directly; see the
   `test` blocks next to the code you change for examples.
4. **Check it:** `zig fmt`, `zig build test`, the feature's headless check, and
   `sh scripts/check-docs.sh` if you touched docs or added or removed a file.
5. **Update the docs.** If you add, remove or rename a file, or change a
   file's header comment, run `sh scripts/file-map.sh` to rewrite
   [files.md](files.md). If behaviour changed, fix the README or
   architecture.md where they describe it.
6. **Commit** (section 8), then merge the branch into `master`.

### Common changes

- **Add a bar module, an overlay or a config key:** follow the numbered
  recipes in [architecture.md](architecture.md) section 11. The compiler
  points at every `switch` you missed.
- **Change a default:** change the value in the section struct under
  `src/config/schema/`, then the same key in `presets/minimal.conf`. The
  test "minimal is the default config, key by key" in
  `src/preset/presets.zig` fails if the two disagree.
- **Change a colour:** colours come from the theme (`src/theme.zig`), never
  from numbers in a painter. Change the role there, or set it in the config's
  `[theme]` section.
- **Change a keybind:** edit `session/mango-ryoku-shell.conf`, then run
  `ryoku-shell install-session` again to write it into Mango's folder.
- **Add a script:** POSIX `#!/bin/sh` only (see section 7), with a header
  comment, and run `shellcheck` on it.

## 7. Code rules

These keep the code easy to read and the shell light. Follow them in new code.

- **Names:** `camelCase` functions, `snake_case` variables, fields and file
  names, `PascalCase` types. Write words out; only well-known short forms
  (`fd`, `ipc`, `rgb`).
- **Files:** one concern per file. Split a file that grows past about 400
  lines. Each starts with `// SPDX-License-Identifier: GPL-3.0-or-later` and
  then a `//!` comment saying what it is for (this is what
  [files.md](files.md) is built from).
- **Functions:** short and doing one thing; return early instead of nesting.
  Every `pub fn` gets a `///` comment. Comments say *why*, not *what*.
- **Errors:** pass them up with `try`. A `catch {}` needs a comment saying why
  ignoring the error is right. Log an error once, where it is handled.
- **Memory:** pass the allocator in, say in a comment who frees, and put
  `defer`/`errdefer` right after the allocation.
- **No magic numbers:** name sizes and timings as constants; take colours from
  the theme or the config.
- **C code stays behind a wrapper:** only `src/wayland/` touches libwayland,
  only `src/dbus/` touches sd-bus, and so on. Other code never sees a raw C
  pointer.
- **Light by default:** a new feature is off until the config turns it on,
  and while off it opens no sockets, timers or threads.
- **Shell scripts:** POSIX `/bin/sh`, no bash features (no arrays, `[[ ]]`,
  `local`, `source` or `pipefail`). They must pass `shellcheck`.
- **Temporary files:** scripts keep them in `.rt/` and `.scratch/` inside the
  repo, and clean up after themselves.

## 8. Git habits

- `master` should always build and pass `zig build test`. Do work on a branch.
- One change per commit, with a message that says what and why:
  `Launcher: match apps by their generic name too`. The first line names the
  area, then a short sentence.
- Never commit `zig-out/`, `.zig-cache/` or screenshots. `.gitignore` already
  leaves them out; check `git status` before `git commit`.
- Tag the versions you install, so you can go back:
  `git tag v0.1.1`.

## 9. Releasing a new version for yourself

1. Bump the version in **both** `build.zig.zon` (`.version`) and
   `src/version.zig` (`shell_version`). A comment in `src/version.zig` says
   they must match.
2. Run all the tests (section 5).
3. Build and install: `zig build -Doptimize=ReleaseSafe --prefix ~/.local`.
4. Restart the shell: `ryoku-shell quit`, then log out and in (Mango starts it
   again with its `exec_once` line).
5. Commit and tag: `git tag v0.1.1`.

To go back to an older version: `git switch --detach v0.1.0`, build and
install again, then `git switch master`.

## 10. Upgrading Zig

Zig is pinned to 0.17.1 because each Zig release changes its standard
library. To move to a new one:

1. Change the version, URL and checksum in `scripts/install-zig.sh`, and
   `.minimum_zig_version` in `build.zig.zon`.
2. Run `zig build` and fix each compile error. The Zig release notes list what
   changed.
3. Run every test layer (section 5) before you merge.

Do it on its own branch; it can touch many files.

## 11. When something goes wrong

| Problem | What to do |
| --- | --- |
| `zig build` cannot find a library | Install its `-devel` package; check with `pkg-config --libs <name>`. |
| Build cannot find a protocol XML | Install `wayland-protocols` (its XML goes under `/usr/share/wayland-protocols`). The wlr ones are in `protocols/`. |
| `daemon already running` | One is running; `ryoku-shell quit` stops it. |
| A config change has no effect | Watch the daemon's log: a bad value is reported with its line number and the last good config is kept. |
| The disk fills up | Delete the compiler cache: `rm -rf .zig-cache zig-out`. The next build makes it again. |
| A headless check fails | Read its `FAIL` line, which says what it wanted and what it got. Run it once more to rule out timing. |
| `check-docs.sh` says files.md is out of date | Run `sh scripts/file-map.sh` and commit the result. |
