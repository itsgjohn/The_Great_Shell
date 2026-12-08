# Config keys described once, in the catalog (roadmap task 42)

Goal: the settings catalog is the only place a simple config key's name, kind and range are written; apply reads it instead of hand-written `eql(key, "...")` branches.
Done means: simple int/bool/enum/colour keys are applied from the catalog by plain runtime code; `schema.min_*`/`max_*` constants are gone; only special keys keep hand-written apply code; one table-driven round-trip test over the catalog; config behaviour (values, warnings) unchanged; docs and context.md updated.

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
- Decisions (review Q5, Q17): a plain runtime table, no comptime reflection over the schema (CLAUDE.md limits comptime). The catalog holds name, kind and range; the `Config` struct keeps types and defaults; presets stay hand-written `.conf` files. Hand-written apply stays for controls sections with list warnings, theme palette roles and paths.
- Today: `src/config/apply.zig` `Section` enum L45-66 mirrors `Config`, 20-arm switch L92-113; `src/config/apply/*.zig` has ~80 key-name branches; `src/settings/catalog.zig` repeats ranges (e.g. L143-150). `settings/catalog_test.zig` catches drift after the fact.
- The catalog needs a way to reach the `Config` field it describes without comptime field lookup by string: decide in stage 1 (e.g. a small setter per kind taking a pointer the catalog entry names) and write the choice in Notes.

## Stage 1: Catalog-driven apply for one section
Model: opus
Status: done
Do: Before changing anything, record the parsed result and warnings for both presets and a test file with out-of-range and unknown values (`/work/.scratch/config-before.txt`, via an existing debug/dump path or a test). Make one section (e.g. `[bar]`) apply from the catalog; move its ranges into the catalog and delete its `min_*`/`max_*`.
Context: See Shared context.
Check: build + tests pass; the recorded results are identical after the change.
Notes: Done. check-presets "minimal draws the same pixels" failed once and passed on rerun (screenshot flake). Choice: `Setting.target` (`catalog.Target`, in `src/settings/catalog_targets.zig`) names a tiny accessor per key (`fn(*Config) *u32` / `*bool` / `*Name`; enums use a `choiceSetter(T, field)` that takes the name). Entries opt in with `.at(.{ .int = catalog_targets.barHeight })`; `src/config/apply/from_catalog.zig` applies any key with a target (kind+range from the catalog) before the hand-written switch in `apply.zig`; `[bar]` enabled/position/height/label_icon/popouts moved, lists stay in `apply/bar.zig`; `min_/max_bar_height` deleted; catalog_test checks target tag == kind tag. Stage 2 adds a `float` tag the same way; catalog.zig plus accessors will pass 400 lines, so split accessors per section.
Before/after: `/work/.scratch/config-before.txt` (4077 lines, KEEP until stage 2 is done) matched the after run exactly (cmp). The dump source `/work/.scratch/config_dump_scratch.zig` is kept too. Re-record with `/work/.scratch/config_dump_scratch.zig`: copy to `src/config/`, add to `src/test_modules.zig`, `zig build test`, `grep -E "^(DUMP|  )"` the log, then remove it again.

## Stage 2: Remaining sections and the round-trip test
Model: sonnet
Status: done
Do: Move every other simple key the same way; keep hand-written apply only for the special keys listed above. Replace per-key rejected-value tests with one table-driven round trip over the catalog (each key: default, min, max, below min, above max, bad text).
Context: See Shared context and stage 1 Notes.
Check: build + tests pass; recorded results identical; all `scripts/check-*.sh` PASS.
Notes: Every simple toggle/int/float/choice/text/path key now has a catalog target (accessors per group in `src/settings/targets/*.zig`; `Target` gained `float` and `path`; a `text`-kind command may use a `path` target). All `schema.min_*/max_*` range constants are gone; ranges live in `catalog.zig`. Hand-written apply stays only for theme roles, bar/controls/dock lists, desktop_clock outputs/color, screenshot directory/filename. `overlays.zig`/`wallpaper.zig` became `overlays_test.zig`/`wallpaper_test.zig`. `launcher_results.max_rows = 20` is a capacity checked against the catalog by a test; `clock_placement` clamps to i32. New table-driven round-trip test in `catalog_test.zig`; per-key rejected tests removed. Recorded config results identical (cmp).

## Stage 3: Docs and context
Model: haiku
Status: done
Do: Update `docs/architecture.md` sections 4 and 11 ("how to add a config key") and context.md (Current state bullet; roadmap "Tasks 37-42 done"). Run `zig fmt`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test`.
Context: See Shared context. Touch only those docs and this plan's Status/Notes.
Check: all exit 0; `scripts/check-docs.sh` PASS.
Notes: Section 4 says simple keys are set by `apply/from_catalog.zig` through catalog targets (`src/settings/targets/`); section 11 "A config key" rewritten to the catalog steps (the round-trip test covers the per-key checks). context.md: new Current state bullet for task 42; "Roadmap tasks 1-42 are done" replaces "1-41, Next: task 42". Files: docs/architecture.md, context.md. build, test, zig fmt, shellcheck and check-docs (322 refs) all exit 0.
