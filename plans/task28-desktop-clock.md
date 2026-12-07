# Desktop clock widget (roadmap task 28)

Goal: an opt-in clock drawn on the desktop (layer `bottom`, under windows, above the wallpaper) on each output, with a few faces (`digital`, `column`, `analog`, `minimal`) and an optional date line, positioned by config. It redraws once a minute (once a second only for the analog face with `seconds = true`). Off by default: with `[desktop_clock] enabled = false` nothing is created and no timer runs.
Done means: `zig build` and `zig build test` pass; `scripts/check-desktop-clock.sh` PASSes headless (each face draws at the configured position, date line on/off, it sits under a `foot` window, minute tick updates the text, reload changes face live, disabled draws nothing and starts no timer); older checks still PASS; no daemons left; context.md updated.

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
- Build/test: `cd /work && timeout 600 zig build > <scratch>/b.log 2>&1; tail <scratch>/b.log`, same for `zig build test`. Never print full logs. Wrap every run in `timeout`. Never run two `zig build` commands at once. Tests that log warnings on purpose must hide them. Run `zig fmt src build.zig tools` and `shellcheck -x` on scripts. Keep files under about 400 lines.
- NO PERMISSION PROMPTS (the user asked; prompts cost hours): every file, log, socket and test dir lives inside `/work` — scratch in `/work/.scratch/`, rig and check temp dirs in `/work/.rt/` (`scripts/headless-run.sh` and `check-common.sh` already use it; set `XDG_RUNTIME_DIR`, `TMPDIR`, `XDG_STATE_HOME`, `XDG_CONFIG_HOME`, `XDG_CACHE_HOME` for any process you start to dirs under `/work/.rt/`). Never read, list, write or delete under `/tmp`, `$HOME`, `/etc` or `/run` from a command. Delete with literal `/work/...` paths, never `rm -rf $VAR/...`. Leave `/work/.rt` and `/work/.scratch` empty when done.
- Scratch: `/work/.scratch`, never `/` or `/tmp` directly; delete scratch files afterwards. Never run a command with an empty path variable.
- Put the widget in `src/desktop/` and hook it from `src/overlays/overlay_set.zig` (one small field); never grow `src/bar/bar_set.zig`.
- No `ps`: use `/proc/[0-9]*/comm`. Kill every `foot` a check starts (trap).
- What exists (read `context.md` Current state first): clock `src/clock/` (`local_time.zig` via libc localtime_r/strftime, `clock_timer.zig` timerfd aligned to minute boundaries, `clock_feed.zig`), its loop source `src/loop/clock_source.zig` (share the minute tick: one timerfd for bar + desktop clock), text `src/text/` (font, fit), drawing `src/draw/` (canvas, rounded shapes; check for lines/arcs/anti-aliased circles and add a small anti-aliased line/circle helper if missing, with tests), layer surfaces `src/wayland/layer_surface.zig` (layer, anchors, margins, click-through option), outputs per name, theme `src/theme.zig`, animation off by default.
- Upstream reference (behaviour only): `/work/reference/ryoku/ryoku/shell/quickshell/shell/modules/desktop/clock/` (`ClockDigital.qml`, `ClockColumn.qml`, `ClockAnalog.qml`, `ClockMinimal.qml`, `DateInline.qml`). Skip the other faces, per-widget gradients, wallpaper-contrast ink and drag-to-place.
- Design decisions:
  - Config `[desktop_clock]`: `enabled = false`, `face = digital|column|analog|minimal`, `position = top_left|top|top_right|left|center|right|bottom_left|bottom|bottom_right` (default center), `margin = 48`, `size = 96` (main glyph px, named limits), `date = true`, `seconds = false` (analog only), `outputs = all` (or a list of output names), `color = on_surface` (any palette role name).
  - The surface is click-through (empty input region), no keyboard, no exclusive zone; one per chosen output; follows outputs present at start (hot-plug is an existing open item).
  - Faces: digital `HH:MM` (24h; `[desktop_clock] format_12h = false`), column (hours over minutes, stacked), minimal (thin weight if the font has one, else regular, smaller date), analog (round face from `surface_container` with `outline` ticks, hour/minute hands in the chosen colour, second hand in `primary` when `seconds`). Date line `%A, %d %B` via strftime (locale from the environment).
  - Log lines: `desktop_clock: <face> on <n> output(s)`, `desktop_clock: tick`.

## Stage 1: Faces and surface
Model: sonnet
Status: done
Do: `[desktop_clock]` config (schema, apply, tests incl. role-name colours); `src/desktop/` with the four faces as pure drawing functions into a canvas (unit-test a few pixels each with a fixed time), any missing anti-aliased line/circle helper in `src/draw/` (tests), the per-output surfaces, the shared minute tick (and a 1 s timer only for analog + seconds), live reload of face/position/size.
Context: See Shared context.
Check: build + tests pass; headless smoke screenshot shows the digital clock centred; check-bar and check-draw still PASS; no daemons left.
Notes: Done. Config `src/config/schema/desktop_clock.zig` + `apply/desktop_clock.zig`; `src/desktop/` (face_painter, analog_face, translucent, clock_placement, desktop_clock_panel); `src/draw/lines.zig`; `Layer.bottom`; `Palette.colourOf`; `local_time.partsNow`; hooked via `OverlaySet.desktop_clock`, and `ClockSource`/`ClockFeed` share one timerfd (1 s only for analog+seconds). Gaps: minimal face uses the regular weight (font finder has no weight); date format is the existing `%A, %-d %B`. Alpha is made by drawing twice (over black and white) in `translucent.zig`.

## Stage 2: Headless check
Model: sonnet
Status: done
Do: Write `scripts/check-desktop-clock.sh` (POSIX, uses check-common.sh): for each face a screenshot has clock-coloured pixels in the configured region and none in the opposite corner; `position = top_left` vs `bottom_right`; `date = false` removes the date line pixels; a `foot` window covering the centre hides the clock (window pixels win, so the layer is under windows); the minute tick logs `desktop_clock: tick` (use `faketime` only if installed; otherwise run across a minute boundary with a bounded wait ≤ 65 s, or expose a test-only `[desktop_clock] tick_seconds` and say which in Notes); `ryoku-shell reload` after changing `face` redraws the new face; `enabled = false` creates no surface and no timer (no `desktop_clock:` lines). Fix any bug found.
Context: See Shared context and stage 1 Notes.
Check: check-desktop-clock.sh PASSes; build + tests pass; check-bar still PASSes; no daemons/foot left.
Notes: Added `scripts/check-desktop-clock.sh` (25 checks PASS: 4 faces at centre, corners empty, top_left/bottom_right, date on/off, foot window hides clock, reload switches face, disabled logs nothing). No bug found in the shell. Minute tick: no faketime, so the case waits for the real next minute boundary (about 75 s) and greps `desktop_clock: tick`.

## Stage 3: Tidy and context.md
Model: haiku
Status: done
Do: Run `zig fmt src build.zig tools`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test` (3 times, one after another), build the tools, then every check script in `scripts/check-*.sh`, each in `timeout`, output to scratch files, only tails read. Check files under src/, tools/, scripts/ are under about 400 lines (`wc -l`); list any that are not in Notes. Update /work/context.md following its own editing rules (present state, short): a Current state bullet on the desktop clock (faces, layer, shared tick, config, `scripts/check-desktop-clock.sh`); roadmap line to "Roadmap tasks 1-28 are done. Next: task 29 (Wallpaper and retheme)." Delete scratch files.
Context: See Shared context. Do not touch other files except this plan's Status/Notes.
Check: all of the above exit 0 / PASS; `grep -n "Next:" /work/context.md` shows the new line; no leftover daemons.
Notes: Done. zig fmt, shellcheck, zig build and 3x zig build test pass; no src, tools or script file over 400 lines. All 21 check scripts run one by one: no FAIL (desktop-clock 25 PASS, bar 11, clipboard 29, controls 46, dock 36). check-common.sh is a helper library (no PASS lines; its exit code was not recorded). context.md updated (desktop clock bullet, roadmap 1-28, Next: task 29). Stray: stale shells from an old session (check-osd-dbg, check-bar) still run in the container; left alone. Scratch and .rt emptied.
