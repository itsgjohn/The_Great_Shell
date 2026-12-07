# Live matugen theme (roadmap task 18)

Goal: with `[theme] source = matugen` the shell takes its colours from the generated palette file (upstream: `$XDG_CACHE_HOME/ryoku/colors.json`, default `~/.cache/ryoku/colors.json`) and repaints live when that file changes. With `source = static` (default) nothing is read or watched.
Done means: `zig build` and `zig build test` pass; `scripts/check-theme.sh` PASSes headless (colours taken from the file, live change repaints, bad/partial file handled, static opens nothing); older checks still PASS; context.md updated.

## Rules for every stage
- Do only the stage you were given. Do not start another one.
- Follow /work/CLAUDE.md.
- Check your work as the stage's Check says.
- On success: set the stage's Status to `done` and write 1-3 lines in Notes (what changed, which files).
- On failure (the Check fails, or 3 attempts at the same problem fail): set Status to `failed (<your model>)` and write in Notes what you tried, the error, and your best guess at the cause.
- If this stage shows later stages are wrong: write `needs replan` in Notes, with one line on why.
- Your final reply is at most 5 lines: PASS or FAIL, what changed, and the evidence (a few log lines or a file path).

## Shared context (all stages)
- Zig 0.17.1 on PATH. Gotchas: no `"x" ** n` (use `@splat`); `std.meta.fields` is gone (use `@typeInfo(T).@"struct".field_names`).
- Build/test: `cd /work && timeout 600 zig build > <scratch>/b.log 2>&1; tail <scratch>/b.log`, same for `zig build test`. Never print full logs. Wrap every run in `timeout`. Run `zig fmt src build.zig tools` and `shellcheck -x` on scripts. Keep files under about 400 lines.
- Scratch: `/tmp/claude-0/s/809541034092/scratchpad`, never `/` or `/tmp` directly; delete scratch files afterwards. Never run a command with an empty path variable.
- No `ps`: use `/proc/[0-9]*/comm`. Build test tools before checks: `zig build fake-network-manager virtual-pointer fake-upower fake-bluez fake-mpris-player fake-tray-item fake-mango`.
- What exists: `src/theme.zig` (`Palette`, 31 snake_case Material roles, `setRole(name, colour) bool`, `hasRole`, `Rgb`, `Rgb.mix`); `src/config/schema.zig` (`Theme{source: ThemeSource = .static, palette, icon_font}`; check what `ThemeSource` values exist); `src/config/apply.zig`; `src/config/value_parser.zig` (`parseColour`); `src/config/config_watcher.zig` (inotify on a directory: `init(directory)`, `fd`, `drain`, `deinit`) — reuse or generalise it; loop sources in `src/loop/` (`sources.zig`; each source has sync/close/watch/handle/show; see `context.md` Current state); `src/bar/bar_set.zig` holds `palette` and hands it to bars and the popout card. `scripts/check-common.sh` helpers; `scripts/check-config.sh` `case_palette_role` reads a pixel to verify a role colour (copy that idea).
- Upstream reference (behaviour only): `/work/reference/ryoku/ryoku/shell/matugen/templates/colors.json` (the file's keys: camelCase Material roles like `surfaceContainer`, `onSurfaceVariant`, plus `background`, `foreground`, `color0..15`, `surfaceTint` etc.) and `/work/reference/ryoku/ryoku/shell/quickshell/shell/modules/desktop/Singletons/Scheme.qml` (how the shell resolves roles and copes with a half-written file).
- Design decisions:
  - `[theme] source = static | matugen` and `[theme] colors_file = <path>` (optional override; default `$XDG_CACHE_HOME/ryoku/colors.json`, falling back to `$HOME/.cache/ryoku/colors.json`).
  - Layering: built-in defaults, then the generated file, then any role set explicitly in `[theme]` wins (so a user can pin one colour). Keys in the file that are not roles are ignored; a role missing from the file keeps the lower layer.
  - camelCase keys map to our snake_case roles (`surfaceContainerHigh` -> `surface_container_high`, `error` -> `error`); write the mapping as a small function with tests, not a hand table.
  - Watch the file's directory (inotify `IN_CLOSE_WRITE | IN_MOVED_TO | IN_CREATE`) so atomic replace works; re-read only when the file's name matches. If the file is missing, unreadable or not valid JSON (e.g. mid-write), keep the current palette and log once per failure kind: `theme: cannot read <path> (<reason>), keeping colours`. On success log `theme: <n> role(s) from <path>`.
  - On change: update the palette in bars and any open popout and repaint once. No polling.
  - This task only consumes the file; generating it from a wallpaper is task 29.

## Stage 1: Read and follow the palette file
Model: sonnet
Status: done
Do: Implement the design above: schema/apply for `source = matugen` and `colors_file` (with tests), a `src/theme/` (or `src/theme_file/`) reader that turns the JSON into role overrides (std.json; tests for camelCase mapping, unknown keys, bad colours, invalid JSON), a loop source that watches the file only while `source = matugen`, and the live palette update in `BarSet` (respecting the explicit-`[theme]`-wins layering: keep a record of which roles the config set). Unit tests for every piece.
Context: See Shared context.
Check: build + tests pass; check-config and check-popouts still PASS.
Notes: Added `src/theme_file/` (role_key, colors_reader, colors_path) and `src/loop/theme_source.zig` (watches dir, logs `theme: n role(s)` / `theme: cannot read`); `schema.Theme` got `colors_file` (new `Path`) and `pinned_roles` (set by apply.zig); `Palette.roleIndex/setRoleAt/roleName`, `RoleSet`; `ConfigWatcher.drainFor`; `BarSet.showPalette`; main.zig passes XDG_CACHE_HOME. Build, 454 tests (3 reruns), check-config, check-popouts PASS (one first test run failed with no message, not reproducible). bar_set.zig is now ~404 lines.


## Stage 2: Headless check
Model: sonnet
Status: done
Do: First two chores: (a) split `src/bar/bar_set.zig` (404 lines) by concern; (b) `zig build test` sometimes fails once with no message (seen in tasks 16-18). Run it up to 10 times with `--summary failures`, each output to its own scratch file; when one fails, find the failing test or the crash cause (grep the output; also try running the test binary from `.zig-cache` directly in a loop) and fix it if the cause is clear, else describe it in Notes. Then write `scripts/check-theme.sh` (POSIX, uses check-common.sh; colors file in the scratch folder via `colors_file`): (1) a file with `surfaceContainer = #108040` makes the bar pill pixel that colour and logs `theme: <n> role(s)`; (2) rewriting the file (atomic `mv` of a temp file) to another colour repaints the pill live; (3) an explicit `[theme] surface_container` beats the file; (4) truncated/invalid JSON keeps the previous colour and logs `theme: cannot read`; (5) a missing file at start gives the default colour; (6) `source = static` reads nothing (no `theme:` file lines). Fix any bug the check finds in stage 1's code.
Context: See Shared context and stage 1 Notes. Pixel coordinates: see `case_palette_role` in `scripts/check-config.sh`.
Check: check-theme.sh PASSes; build + tests pass; check-config still PASSes.
Notes: Split bar_set.zig (404 -> 355 lines): icon-font policy moved to `src/bar/icon_policy.zig` with its tests. Added `scripts/check-theme.sh` (10 PASS, shellcheck clean); no stage 1 bug found. Flaky test: 10 runs of `zig build test --summary failures` and 80 direct runs of the test binary all passed, so not reproduced; a stale older binary in .zig-cache failed 3 tests (old code), likely the earlier one-off failures were from a build racing a test run.

## Stage 3: Tidy and context.md
Model: haiku
Status: done
Do: Run `zig fmt src build.zig tools`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test` (3 times), build the tools, then every check script (check-config, check-draw, check-mango, check-bar, check-tray, check-indicators, check-popouts, check-animation, check-theme, check-headless), each in `timeout`, output to scratch files, only tails read. Check files under src/, tools/, scripts/ are under about 400 lines (`wc -l`); list any that are not in Notes. Update /work/context.md following its own editing rules (present state, short): extend the Theme bullet with `source = matugen`, `colors_file`, the layering, live reload and `scripts/check-theme.sh`; roadmap line to "Roadmap tasks 1-18 are done. Next: task 19 (Notifications)." Delete scratch files.
Context: See Shared context. Do not touch other files except this plan's Status/Notes.
Check: all of the above exit 0 / PASS; `grep -n "Next:" /work/context.md` shows the new line; no leftover daemons.
Notes: zig fmt, shellcheck, build, tools, 3x `zig build test` (plus one final rebuild and test) all clean; all check scripts PASS (config 8, draw 8, mango 8, bar 11, tray 8, indicators 34, popouts 51, animation 32, theme 10, headless 1). No file over 400 lines. context.md Theme bullet extended and roadmap set to "Next: task 19". Scratch removed. Concurrent edits: another agent's shell was rewriting `src/event_loop.zig` and `scripts/check-bar.sh` in /work during this stage (not touched by me); re-check those after it finishes.
