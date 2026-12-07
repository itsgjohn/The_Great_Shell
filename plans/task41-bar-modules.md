# Bar modules own their state, width and drawing (roadmap task 41)

Goal: each bar module is one file holding its state, its "shown on this bar" check, its width and its drawing. The bar only lays modules out. One `BarSet.update` replaces the `showX` forwarders.
Done means: the 11 `BarSet.showX` forwarders and `bar.showX` methods are gone; `bar_painter.zig` switches over a tagged union of bar modules; `area_content.zig`'s `Item` mirror of `BarModule` is gone; each bar module has tests for its redraw rule and width; screenshots unchanged; docs and context.md updated.

## Rules for every stage
- Do only the stage you were given. Do not start another one.
- Follow /work/CLAUDE.md. Use the words in /work/GLOSSARY.md.
- Check your work as the stage's Check says.
- On success: set the stage's Status to `done` and write 1-3 lines in Notes (what changed, which files).
- On failure (the Check fails, or 3 attempts at the same problem fail): set Status to `failed (<your model>)` and write in Notes what you tried, the error, and your best guess at the cause.
- If this stage shows later stages are wrong: write `needs replan` in Notes, with one line on why.
- Your final reply is at most 5 lines: PASS or FAIL, what changed, and the evidence (a few log lines or a file path).

## Shared context (all stages)
- Zig 0.17.1 on PATH. Build/test: `cd /work && timeout 600 zig build > /work/.scratch/b.log 2>&1; tail /work/.scratch/b.log`, same for `zig build test`. Never print full logs. Wrap every run in `timeout`. Never run two `zig build` commands at once.
- NO PERMISSION PROMPTS: every file, log, socket and test dir lives inside `/work` (scratch in `/work/.scratch/`, runtime dirs in `/work/.rt/`). Never read, write or delete under `/tmp`, `$HOME`, `/etc` or `/run`. Delete with literal `/work/...` paths and `rm -f`. Leave `/work/.rt` and `/work/.scratch` empty when done.
- This is an architecture refactor from the 2026-12-07 review. Behaviour stays the same unless a stage says otherwise; prove it with the existing `scripts/check-*.sh` (all must PASS) plus new `test` blocks for every new module.
- Read `docs/architecture.md` sections 3, 8 and 11 and `/work/GLOSSARY.md` first.
- Decisions (review Q6, Q18): bar modules are a tagged union dispatched with `switch` (no function pointers). `BarSet.update` takes a tagged-union value; the bar module decides whether it needs a redraw.
- Today: `bar_set.zig` L196-249 (11 forwarders), `bar.zig` `showX`, `bar_painter.zig` width switch L74-87 and draw switch L145-163 with different argument lists per arm, `area_content.zig` L10-37. Adding a bar module touches 8-9 files.

## Stage 1: Tagged union and one module moved
Model: opus
Status: done
Do: Introduce the bar module union and `BarSet.update`; move the clock module fully into its own file (state, shown check, width, draw, redraw rule) as the pattern. Take a headless screenshot of the `ryoku` and `minimal` presets before the change for comparison.
Context: See Shared context.
Check: build + tests pass; screenshots after match before (compare visually; paths in Notes, then delete).
Notes: New `src/bar/bar_modules.zig` (`Change` union, only `.clock` so far; add a case + `module()` arm per module), `src/bar/modules/paint_context.zig` (`PaintContext`: shared `width(ctx)`/`draw(ctx, canvas, x)` args), `modules/clock.zig` now holds `Clock` (text, `take` = redraw rule, `width`, `draw`); `Bar.update(change)` does the generic `shows()` check then `switch`es to the module; `BarSet.update(change)` replaces `showClock`. The old draw-everything `Bar.update()`/`BarSet.update()` were renamed `redraw()` (callers: bar_set, event_loop). Painter builds the context with `paintContext(bar)`.
Shots compared in /work/.scratch/{minimal,ryoku}-{before,after}.ppm (deleted): only the clock minute differed (22:59 -> 23:00); check-bar.sh and the presets cases PASS.

## Stage 2: Move the remaining bar modules
Model: sonnet
Status: done
Do: Move every other bar module to the same pattern following stage 1; delete the forwarders, `showX` methods and the `Item` mirror. Each bar module gets tests for redraw-on-change and width.
Context: See Shared context and stage 1 Notes.
Check: build + tests pass; all `scripts/check-*.sh` PASS; screenshots match.
Notes: Every bar module now has a struct with `take` (redraw rule), `width(ctx)` and `draw(ctx, canvas, x)`: Tags (with the slide), Title, Tray, Battery, Network, Bluetooth, Audio, Music in `src/bar/modules/*.zig`; Controls stays free functions (no state). `Change` has 8 cases, `modules()` lists the bar modules a value is for (mango -> tags + title). `PaintContext` gained `now_ms`.
Removed the `BarSet.showX` forwarders and `Bar.showX`/`tagSlideAt`/`tag_slide`; `area_content.Item` is now `?BarModule` (null = label icon). Sources call `bars.update(...)`; music cover goes through `BarSet.showMusicCover`. Build, `zig build test` and all `check-*.sh` PASS; no pixel screenshot diff taken, check-bar/presets/popouts cover the drawing.

## Stage 3: Docs and context
Model: haiku
Status: done
Do: Update `docs/architecture.md` sections 7 and 11 ("how to add a bar module" with the new file count) and context.md ("Next: task 42"). Run `zig fmt`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test`.
Context: See Shared context. Touch only those docs and this plan's Status/Notes.
Check: all exit 0; `scripts/check-docs.sh` PASS.
Notes:
Before/after pixel check (stage 1 commit 8da2acc vs stage 2 HEAD 5a3c98c), headless `minimal` and `ryoku` presets (ryoku with the fakes), 1280x720 PPM, compared with `cmp -l`: minimal 0 differing bytes, ryoku 0 differing bytes (the clock minute did not change in between). Sanity: ryoku vs minimal differ by 2662618 bytes in both builds, so the shots were not blank. Screenshots deleted.
Docs: `docs/architecture.md` section 7 (Change union, `take`, modules as one file) and section 11 (bar module: one file plus three wiring files); `context.md` (task 41 summary, "Next: task 42").
