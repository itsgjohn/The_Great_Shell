# Lightness check: memory and idle CPU of minimal vs ryoku (roadmap task 35)

Goal: measure, record and guard how light the shell is: resident memory, idle wakeups and idle CPU time of the daemon with the `minimal` preset and with the `ryoku` preset, in the headless rig; fix the worst offenders found; keep a repeatable script and a results table in the repo.
Done means: `scripts/measure-lightness.sh` runs both presets and prints a table; results are written to `docs/lightness.md` with the method and the numbers; the `minimal` preset meets its budget (below); any `ryoku` idle wakeup that is not explained by a shown feature is fixed or listed as an open item; `zig build test` and all checks still PASS; context.md updated.

## Rules for every stage
- Do only the stage you were given. Do not start another one.
- Follow /work/CLAUDE.md.
- Check your work as the stage's Check says.
- On success: set the stage's Status to `done` and write 1-3 lines in Notes (what changed, which files).
- On failure (the Check fails, or 3 attempts at the same problem fail): set Status to `failed (<your model>)` and write in Notes what you tried, the error, and your best guess at the cause.
- If this stage shows later stages are wrong: write `needs replan` in Notes, with one line on why.
- Your final reply is at most 5 lines: PASS or FAIL, what changed, and the evidence (a few log lines or a file path).

## Shared context (all stages)
- Zig 0.17.1 on PATH. Build/test: `cd /work && timeout 600 zig build > <scratch>/b.log 2>&1; tail <scratch>/b.log`, same for `zig build test`. Never print full logs. Wrap every run in `timeout`. Never run two `zig build` commands at once. Measure a release build: `zig build -Doptimize=ReleaseSafe` (check build.zig for how the optimize option is passed; say which mode was measured).
- NO PERMISSION PROMPTS (the user asked; prompts cost hours): every file, log, socket and test dir lives inside `/work` — scratch in `/work/.scratch/`, rig and check temp dirs in `/work/.rt/` (`scripts/headless-run.sh` and `check-common.sh` already use it; set `XDG_RUNTIME_DIR`, `TMPDIR`, `XDG_STATE_HOME`, `XDG_CONFIG_HOME`, `XDG_CACHE_HOME` for any process you start to dirs under `/work/.rt/`). Never read, list, write or delete under `/tmp`, `$HOME`, `/etc` or `/run` from a command. Delete with literal `/work/...` paths, never `rm -rf $VAR/...`. Leave `/work/.rt` and `/work/.scratch` empty when done.
- Scratch: `/work/.scratch`, never `/` or `/tmp` directly; delete scratch files afterwards.
- No `ps`: use `/proc/<pid>/status` (`VmRSS`, `RssAnon`, `RssFile`, `Threads`, `voluntary_ctxt_switches`, `nonvoluntary_ctxt_switches`), `/proc/<pid>/stat` (utime, stime in clock ticks; `getconf CLK_TCK`), `/proc/<pid>/fd` (count), `/proc/<pid>/smaps_rollup` (Pss).
- What exists (read `context.md` Current state, Decisions "Lightness", and `/work/plans/task33-presets.md` Notes first): presets `presets/minimal.conf` and `presets/ryoku.conf`; `scripts/check-presets.sh` already starts every fake the `ryoku` preset needs (reuse its helpers, ideally by moving the setup into a sourced file under `scripts/`); the rig `scripts/headless-run.sh`.
- Design decisions:
  - Method: start the daemon with the preset in the headless rig (with fakes for `ryoku`), wait a named settle time (e.g. 5 s) so start-up work is done, then sample for an idle window of a named length (e.g. 120 s, so at least one clock minute tick happens; bounded by `timeout`): RSS/PSS at start and end of the window, CPU ticks used during it, context switches during it (≈ wakeups), fd count, thread count. No input during the window. Run each preset 3 times; report the median.
  - Budgets for `minimal` (the 20-year-old-laptop goal): PSS ≤ 25 MB, 0 threads beyond the main one, idle CPU ≤ 0.1 % of one core, wakeups ≤ (minutes in the window × 2) — the minute tick plus its redraw. If a budget is missed, find out why (fonts? buffers? libraries loaded but unused?) and fix it where the fix is clear and safe.
  - For `ryoku`, no budget, but every periodic wakeup must have a named cause (clock, a fake's signal, animation should be idle). Unexplained wakeups get investigated (e.g. a timer left running, a poll with a timeout, a busy loop) and fixed or listed.
  - Output: `docs/lightness.md` (method, machine note: container + headless sway, build mode, table for both presets, comparison to upstream Quickshell only as a qualitative note — we cannot run upstream here), and the script prints the same table.

## Stage 1: Measurement script and first numbers
Model: sonnet
Status: done
Do: Write `scripts/measure-lightness.sh` (POSIX, reuses the preset check's fake setup) and run it for both presets in the release build. Record the raw medians in this plan's Notes, with a first guess at what dominates memory (`/proc/<pid>/smaps_rollup` and a look at the largest mappings in `/proc/<pid>/smaps` — summarise, never print the whole file) and what causes each wakeup (compare switches to the clock tick; for `ryoku`, try turning sections off one at a time to find the source).
Context: See Shared context.
Check: the script runs to the end for both presets and prints the table; no daemons left.
Notes: `scripts/measure-lightness.sh` (new; `-n runs -d window -s settle -r results`, `--table`, `MEASURE_MAPS=yes` lists top mappings) and `scripts/preset-fakes.sh` (fake setup moved out of check-presets.sh, which still PASSes 30/30). Measured ReleaseSafe, container + headless sway, 120 s window, 10 s settle, 3 runs, medians:
minimal: PSS 9.3 MiB, RSS 13.9, CPU 0.000 %, 3 wakeups/120 s (1.5/min), 9 fds, 1 thread, growth -2 KiB. Budgets all met.
ryoku: PSS 14.4 MiB, RSS 25.9, CPU 0.008 % (0-1 tick), 4 wakeups/120 s (2/min), 35 fds, 2 threads, growth -69 KiB.
Memory: minimal is binary 2.0 MiB, stack 1.3, heap 1.3, harfbuzz 0.65, freetype 0.4, NotoSans font 0.37, shm buffer 0.36. ryoku adds shm buffers (4.2 MiB) and heap 1.7; the 2nd thread is not yet identified (stage 2). Wakeups: both match the clock minute tick plus redraw (ryoku 2 ticks x 2); no other periodic wakeup seen, so section-by-section bisecting was not needed. No needs-replan.

## Stage 2: Fix offenders
Model: opus
Status: done
Do: Using stage 1's Notes, fix what keeps `minimal` over budget and any unexplained `ryoku` wakeups or growth (e.g. lazily open fonts/icon fonts, free decode buffers, shrink fixed buffers sized for the full shell when the feature is off, stop timers that run while hidden, avoid poll timeouts). Each fix keeps behaviour identical and has a test where it is logic. Re-measure; if `minimal` still cannot meet a budget for a reason outside our code (e.g. libc/fontconfig baseline), explain it with numbers and propose an adjusted budget in Notes.
Context: See Shared context and stage 1 Notes.
Check: build + tests pass; all `scripts/check-*.sh` PASS; the script shows the improved numbers; no daemons left.
Notes: The 2nd ryoku thread was libpipewire's "module-rt" (client.conf loads module-rt, which runs a thread to ask RTKit for realtime priority). `src/audio/pipewire_shim.c` now passes context properties `module.rt`, `module.client-node`, `module.client-device`, `module.adapter`, `module.session-manager` = false (only protocol-native and metadata are needed). `scripts/measure-lightness.sh` gained `MEASURE_THREADS=yes` (thread names to `<results>.threads`).
Re-measured ReleaseSafe, 3 runs, 120 s: minimal unchanged (PSS 9.2 MiB, 1 thread, 0.000 %, 1.5 wakeups/min); ryoku PSS 14.4 -> 13.9 MiB, RSS 25.9 -> 25.0, fds 35 -> 31, threads 2 -> 1, 2.0 wakeups/min (clock tick), growth -70 KiB. All 28 check scripts PASS, zig build test PASS. No other offender found; main stack RSS (~1.4 MiB) is a possible later look, within budget.

## Stage 3: Results doc and context.md
Model: haiku
Status: done
Do: Run the measurement script once more for both presets. Write `docs/lightness.md` (method, environment, build mode, the table, what dominates memory, the wakeup causes, budgets and whether they are met, known limits). Run `zig fmt`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test` (3 times). Update /work/context.md following its own editing rules: a Current state bullet with the headline numbers and a pointer to `docs/lightness.md` and `scripts/measure-lightness.sh`; open items for any budget not met; roadmap line to "Roadmap tasks 1-35 are done. Next: task 36 (Architecture doc)." Delete scratch files.
Context: See Shared context. Do not touch other files except `docs/lightness.md`, context.md and this plan's Status/Notes.
Check: all of the above exit 0 / PASS; `grep -n "Next:" /work/context.md` shows the new line; no leftover daemons.
Notes: Added `docs/lightness.md` (method, environment, table, memory, wakeups, budgets all met, limits); context.md has the headline bullet and "Next: task 36". Ran `minimal` 4 times (one partial earlier run was kept, so 4 not 3) and `ryoku` 3 times, ReleaseSafe: minimal PSS 8.4 MiB, ryoku 13.8 MiB, both 1 thread, 0.000 % CPU, wakeups 1.5/min and 2.0/min.
Checks: zig fmt, shellcheck -x, `zig build test` x3 all exit 0. No daemons left; .scratch and .rt empty.
