# Drawing kit (roadmap task 10)

Goal: small CPU drawing helpers for later surfaces: filled rectangles, anti-aliased rounded rectangles and circles, and icons drawn from an icon font by name. No animation. Nothing is opened or allocated unless the config uses it.
Done means: `zig build` and `zig build test` pass; a headless check shows a rounded "pill" behind the bar label and, when `[bar] label_icon` is set, an icon drawn on the bar; with the default config no icon font is opened (log shows no icon font line); `scripts/check-config.sh` still passes; `context.md` updated.

## Rules for every stage
- Do only the stage you were given. Do not start another one.
- Follow /work/CLAUDE.md (SPDX header plus `//!`, `///` on public functions, clear names, files under ~400 lines, short functions, early returns, no magic numbers, `try`, explicit allocators with defer/errdefer, `test` blocks, POSIX sh + shellcheck for scripts, `zig fmt`, never commit, never touch `.git` or `.github/workflows`).
- Work only inside /work and /tmp/ryoku-scratch; write nowhere else except this plan file's Status/Notes.
- Never print full logs: redirect to a scratchpad file and tail/grep it. Check `zig build test` by exit code (it prints nothing on success).
- Wrap every shell run in `scripts/headless-run.sh` or `timeout`.
- New source files go in the `test { _ = @import(...); }` block at the end of `src/main.zig`.
- On success: set Status to `done`, 1-3 lines in Notes. On failure (Check fails, or 3 attempts at one problem): Status `failed (<model>)`, Notes with what you tried, the error, best guess. If later stages look wrong: `needs replan` in Notes with one line why.
- Final reply at most 5 lines: PASS or FAIL, what changed, evidence.

## Background (all stages read this)
- Zig 0.17.1 rebuild of the Ryoku shell in /work. Aim: extremely light; base has no animation, no GPU; features off in the config cost nothing.
- Drawing is CPU into shm buffers: `src/draw/canvas.zig` (`Canvas` with `fill(Rgb)`, `blendPixel(x, y, Rgb, coverage u8)`), colours are `theme.Rgb` in `src/theme.zig` (has `parseHex`).
- Text: `src/text/font.zig` `Font.open(allocator, library, family, pixel_size)`, `measure`, `draw(canvas, x, baseline, text, colour)`, `metrics()`; shaping is HarfBuzz, so ligature icon fonts work by drawing the icon's name as text. Fonts are found by fontconfig (`src/text/font_finder.zig`), which falls back to any font when the family is missing.
- Config: INI file `shell.conf`, code in `src/config/` (`schema.zig` holds `Config` with defaults, `value_parser.zig`, `apply.zig`). Bar: `src/bar/placeholder_bar.zig`, built by `src/bar/bar_set.zig`, takes height/position/colours from config. Fonts are opened in `src/main.zig`.
- Upstream reference (read-only): `/work/reference/ryoku/`. It uses the "Material Symbols Rounded" ligature font. The container has the packaged "Material Icons" / "Material Icons Round" fonts (`material-icons-fonts`) for testing.
- Headless rig: `scripts/headless-run.sh [-o shot.ppm] [-w settle] [-t timeout] -- cmd`; `scripts/check-config.sh` shows how to start the daemon with a scratch `XDG_CONFIG_HOME` and read a pixel from a `.ppm` with `od`.

## Stage 1: Shapes
Model: sonnet
Status: done
Do: Create `src/draw/shapes.zig` with `fillRect`, `fillRoundedRect` (radius clamped to half the shorter side; anti-aliased corners using coverage from the distance to the corner circle, plain fills for the straight parts) and `fillCircle` (anti-aliased), all clipped to the canvas and taking a `Rect { x, y, width, height }` with signed position. Use `Canvas.blendPixel` for edge pixels; add a fast row fill to `canvas.zig` if it helps readability. Keep the maths plain and commented (why, not what).
Context: see Background.
Check: `zig build test` passes, with tests on a small in-memory canvas: rect fills exactly its pixels, clipping off every edge does not crash or write outside, rounded rect corner pixel is untouched/blended/full at the right places, radius 0 equals fillRect, circle centre full and outside untouched.
Notes: Added src/draw/shapes.zig (Rect, fillRect, fillRoundedRect, fillCircle = inscribed circle in rect) and Canvas.fillSpan; offsets saturate so extreme positions cannot overflow. Tests pass.

## Stage 2: Icons
Model: sonnet
Status: done
Do: Create `src/draw/icon_set.zig`: `IconSet.open(allocator, library, family, pixel_size)` opens the icon font through `Font`, but first checks that fontconfig really matched the requested family (case-insensitive compare of the matched family name; extend `font_finder.zig` to report it if needed). If not matched, return an error the caller logs once as a warning and then draws no icons. `draw(canvas, x, baseline, name, colour)` draws the ligature; `width(name)`. Config: add `[theme] icon_font` (string, default `Material Symbols Rounded`, store in a fixed-size buffer so `Config` owns no memory; max length a named constant) and `[bar] label_icon` (string, default empty = no icon). In the bar: only if `label_icon` is non-empty, `main.zig`/`bar_set.zig` opens the icon set (once, shared by bars, reopened on reload if the font name changed) and the bar draws the icon left of the label. Log one info line `icons: opened <file>` when opened. With the default config no icon font is opened.
Context: see Background. Stage 1 added `src/draw/shapes.zig`.
Check: `zig build test` passes, including: icon set opens "Material Icons" and draws non-empty pixels for `home` (skip the test with `error.SkipZigTest` if the font is missing), a made-up family is refused, config parses both new keys and rejects a too-long font name.
Notes: Added src/draw/icon_set.zig, font_finder.findInstalledFont (checks every family name of the match), Font.openFile, config Name type with [theme] icon_font and [bar] label_icon. BarSet owns the icon set, opens it only when the bar is on and label_icon is set, swaps it after old bars are gone, and does not retry a failed family until it changes. Tests pass.

## Stage 3: Bar pill, headless check
Model: sonnet
Status: done
Do: Add `[theme] surface_container` colour (default: the upstream matugen fallback for surfaceContainer; find it under /work/reference/ryoku, else `#211f27`). In the bar, draw a rounded pill (`fillRoundedRect`, height and padding as named constants, radius half its height) in `surface_container` behind the icon and label. Write `scripts/check-draw.sh` (POSIX, shellcheck clean, same style as `scripts/check-config.sh`): (1) default config: a pixel inside the pill has `surface_container`, a pixel well right of the pill has `surface`, and the log has no `icons:` line; (2) `[theme] icon_font = Material Icons` and `[bar] label_icon = home`: the log has `icons: opened`, and the icon area has pixels differing from the pill colour; (3) `icon_font = No Such Font` with `label_icon = home`: one warning line, bar still drawn. Prints PASS/FAIL per case, exits non-zero on fail, cleans up. Run `scripts/check-config.sh` too; adjust its expected pixel position only if the pill now covers it (keep its intent).
Context: see Background.
Check: `zig build test` passes; `shellcheck` clean; `scripts/check-draw.sh` and `scripts/check-config.sh` both all PASS.
Notes: Added [theme] surface_container (#26242d, upstream desktop Scheme.qml fallback) and the rounded pill. Shared check helpers moved to scripts/check-common.sh (sourced by check-config.sh and new check-draw.sh). Both checks all PASS, shellcheck clean.

## Stage 4: Tidy and context.md
Model: haiku
Status: done
Do: Run `zig fmt src build.zig` and `zig build test`. Update /work/context.md following its editing rules (present state only): add a Current state bullet for the drawing kit (`src/draw/shapes.zig`, `src/draw/icon_set.zig`, icon font chosen by `[theme] icon_font`, opened only when used, refused if fontconfig does not match it, `scripts/check-draw.sh`); in the bar bullet mention the pill and optional `label_icon`; change "Roadmap tasks 1-9 are done. Next: task 10 (Drawing kit)." to "Roadmap tasks 1-10 are done. Next: task 11 (Theme: static colours from config)."; in Open items replace "icon fonts come with task 10" wording so it no longer promises it; add `material-icons-fonts` (test icon font) to "Installed packages". Delete leftover scratch files except plan files.
Context: /work/context.md; earlier stage Notes in this file.
Check: `zig build test` passes; `grep -n "Next:\|material-icons" /work/context.md` shows the updates.
Notes: zig fmt clean, tests pass, context.md updated.
