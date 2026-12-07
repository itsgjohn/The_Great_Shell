# Architecture doc (roadmap task 36)

Goal: `docs/architecture.md`, a readable guide for a person learning from this code: what the shell is, how one process runs every surface, the event loop and its sources, how config flows into features (and why a feature left out costs nothing), the Wayland/D-Bus/PipeWire/Mango boundaries, drawing and text, how to add a module or surface, how testing works (unit tests, fakes, headless checks), and where to look for each feature. Plus a short `README.md` at the repo root pointing to it.
Done means: `docs/architecture.md` and `README.md` exist, every file path and command they mention exists and works (checked by a script), they match the code as it is, context.md updated, all tests and checks still PASS.

## Rules for every stage
- Do only the stage you were given. Do not start another one.
- Follow /work/CLAUDE.md.
- Check your work as the stage's Check says.
- On success: set the stage's Status to `done` and write 1-3 lines in Notes (what changed, which files).
- On failure (the Check fails, or 3 attempts at the same problem fail): set Status to `failed (<your model>)` and write in Notes what you tried, the error, and your best guess at the cause.
- If this stage shows later stages are wrong: write `needs replan` in Notes, with one line on why.
- Your final reply is at most 5 lines: PASS or FAIL, what changed, and the evidence (a few log lines or a file path).

## Shared context (all stages)
- NO PERMISSION PROMPTS (the user asked; prompts cost hours): every file, log and test dir lives inside `/work` (scratch in `/work/.scratch/`, rig temp dirs in `/work/.rt/`). Never read, list, write or delete under `/tmp`, `$HOME`, `/etc` or `/run` from a command; delete only with literal `/work/...` paths.
- Zig 0.17.1 on PATH. Never print full logs; wrap runs in `timeout`; scratch in `/work/.scratch`.
- Read `context.md` (Decisions, Current state, Open items) and `docs/lightness.md` first; then read the code itself where the doc describes it (do not describe from memory or from plans: plans may be out of date).
- Writing style (the user is learning from this): plain short sentences, explain why as well as what, define each term the first time (layer surface, shm buffer, D-Bus, IPC, timerfd, inotify...), use small ASCII diagrams where they help (the event loop, data flow from config to a feature), link to files with relative paths, no marketing words. Keep it to what a newcomer needs: aim for about 600-900 lines total in `docs/architecture.md`.
- Sections to cover: 1 What this is and the lightness goal; 2 One process: daemon and client, the CLI; 3 The event loop and sources (`src/event_loop.zig`, `src/loop/`); 4 Config: file, schema, apply, reload, settings writer and catalog, presets; 5 Wayland: connection, outputs, layer surfaces, buffers, input, the protocols used and why; 6 Drawing: canvas, theme, text (fontconfig/FreeType/HarfBuzz), icons, images, animation; 7 Bar and modules; 8 Overlays (popouts, notifications, OSD, launcher, power, lock, overview, clipboard, control centre, dock, desktop clock, wallpaper, prompts, screenshot, settings) — one paragraph each with its folder and opt-in key; 9 Services: Mango IPC, D-Bus (session/system), PipeWire, PAM, polkit, keyring; 10 Testing: unit tests, fakes in `tools/`, the headless rig and `scripts/check-*.sh`, measuring lightness; 11 How to add a bar module / an overlay / a config key (step lists naming the files); 12 Where things are (a table feature → folder → config section → check script); 13 Known limits (from Open items).

## Stage 1: Write the doc
Model: opus
Status: done
Do: Write `docs/architecture.md` as described and a short `README.md` (what it is, build, run, test, configure with presets, link to the doc and to `docs/lightness.md`, licence).
Context: See Shared context.
Check: the doc covers all 13 sections; every path it names exists (`grep -o` the backticked paths and test each with `[ -e ]` in a quick loop — list misses in Notes and fix them).
Notes: Wrote `docs/architecture.md` (13 sections, ~930 lines) and `README.md` (Void build packages, `-Dsd_bus`, exec_once/`--runit`/`--systemd` start). Path check: 0 misses. Hypothetical paths in the how-to steps (e.g. *src/weather/*, *src/loop/NAME_source.zig*) and the `check-<feature>.sh` pattern are in italics or not repo-prefixed, so stage 2's checker should only test backticked paths and `](...)` links (links are relative to the file's folder).

## Stage 2: Verify and wrap up
Model: sonnet
Status: done
Do: Write `scripts/check-docs.sh` (POSIX): extracts backticked repo paths from `README.md` and `docs/*.md` and fails on any that do not exist; extracts `zig build <step>` names and checks each is a step in `zig build -l`; extracts `ryoku-shell <verb>` examples and checks each verb is known (`ryoku-shell help` or the CLI's verb list). Run it, plus `zig build test` and every `scripts/check-*.sh` once (outputs to scratch, tails only). Update /work/context.md following its own editing rules: a Current state bullet pointing to `docs/architecture.md`, `README.md` and `scripts/check-docs.sh`; change the roadmap line to "Roadmap tasks 1-36 are done." Delete scratch files.
Context: See Shared context. Do not touch other files except `scripts/check-docs.sh`, context.md and this plan's Status/Notes (report doc errors in Notes as `needs replan` rather than rewriting the doc).
Check: check-docs.sh PASSes; all checks PASS; `grep -n "Roadmap tasks 1-36" /work/context.md` shows the line.
Notes: Wrote `scripts/check-docs.sh` (earlier attempt). Re-run: check-docs.sh PASS (303 refs), `zig build test` PASS, check-config.sh and check-headless.sh PASS. context.md: added Docs bullet and "Roadmap tasks 1-36 are done." Scratch removed.
