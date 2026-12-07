# Theme: static colours from config (roadmap task 11)

Goal: the full Material role palette later surfaces need, each role settable in `[theme]`, defaults from upstream's compiled fallbacks; a colour mixing helper. No named-scheme files (presets come in task 33, matugen in task 18).
Done means: build + tests pass; every role parses from `[theme] <role_in_snake_case> = #rrggbb`; `scripts/check-config.sh` and `scripts/check-draw.sh` all PASS; context.md updated.

## Rules for every stage
- Do only the stage you were given. Do not start another one.
- Follow /work/CLAUDE.md.
- Check your work as the stage's Check says.
- On success: set the stage's Status to `done` and write 1-3 lines in Notes (what changed, which files).
- On failure (the Check fails, or 3 attempts at the same problem fail): set Status to `failed (<your model>)` and write in Notes what you tried, the error, and your best guess at the cause.
- If this stage shows later stages are wrong: write `needs replan` in Notes, with one line on why.
- Your final reply is at most 5 lines: PASS or FAIL, what changed, and the evidence (a few log lines or a file path).

## Stage 1: Palette, config, headless case
Model: opus
Status: done
Notes: `src/theme.zig` has `Palette` (31 Material roles, snake_case, `setRole`/`hasRole`) and `Rgb.mix` (canvas blends through it). `schema.Theme` = `source`, `palette`, `icon_font`; `apply.zig` sets any role by key. Bar reads `config.theme.palette`. New `case_palette_role` in `scripts/check-config.sh`; both checks PASS.

## Stage 2: context.md
Model: haiku
Status: done
Do: Update /work/context.md following its own editing rules (present state only, keep it short):
  1. Add a Current state bullet: "Theme (`src/theme.zig`): `Palette` holds the Material 3 colour roles (surface ... scrim, snake_case); every role is a `[theme]` key of the same name (`#rrggbb`), defaults are the upstream compiled fallbacks (desktop `Scheme.qml`, else `Theme.qml`). `Rgb.mix` pre-mixes tints (no alpha in the shm buffers). `scripts/check-config.sh` checks a role headless."
  2. In the bar bullet, `[theme] surface_container` stays correct; no other change needed there.
  3. Change "Roadmap tasks 1-10 are done. Next: task 11 (Theme: static colours from config)." (it may be wrapped over two lines) to "Roadmap tasks 1-11 are done. Next: task 12 (Mango IPC client)."
  4. Update "Last updated" date to 2026-12-05 if it is not already.
Context: /work/context.md has sections "Current state", "Roadmap", "Open items". Do not touch any other file except this plan file's Status/Notes.
Check: `cd /work && zig build test` exits 0; `grep -n "Next:\|Palette" /work/context.md` shows the new lines.
Notes: Added the Theme bullet to "Current state" in /work/context.md and changed the roadmap line to "tasks 1-11 done, next task 12". "Last updated" was already 2026-12-05. `zig build test` exits 0; grep shows lines 113 (Palette) and 118 (Next: task 12).
