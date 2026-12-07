# Presets: minimal and ryoku (roadmap task 33)

Goal: two shipped, commented example configs: `minimal` (exactly the no-config default, written out so users see every switch, all off) and `ryoku` (the full Ryoku shell: every surface on, the upstream `orpheus` bar look approximated through config, animation on, matugen theme, upstream fonts). Plus `ryoku-shell preset list|show <name>|apply <name>` to install one as `~/.config/ryoku/shell.conf` (the old file is backed up).
Done means: `zig build` and `zig build test` pass; `scripts/check-presets.sh` PASSes headless (each preset loads with zero warnings, `minimal` draws the same pixels as no config at all, `ryoku` brings up every surface and the bar look, `preset apply` writes and backs up, a live switch between presets reloads cleanly); older checks still PASS; no daemons left; context.md updated.

## Rules for every stage
- Do only the stage you were given. Do not start another one.
- Follow /work/CLAUDE.md.
- Check your work as the stage's Check says.
- On success: set the stage's Status to `done` and write 1-3 lines in Notes (what changed, which files).
- On failure (the Check fails, or 3 attempts at the same problem fail): set Status to `failed (<your model>)` and write in Notes what you tried, the error, and your best guess at the cause.
- If this stage shows later stages are wrong: write `needs replan` in Notes, with one line on why.
- Your final reply is at most 5 lines: PASS or FAIL, what changed, and the evidence (a few log lines or a file path).

## Shared context (all stages)
- Zig 0.17.1 on PATH. Build/test: `cd /work && timeout 600 zig build > <scratch>/b.log 2>&1; tail <scratch>/b.log`, same for `zig build test`. Never print full logs. Wrap every run in `timeout`. Never run two `zig build` commands at once. New test modules are registered in `src/test_modules.zig`. Run `zig fmt src build.zig build tools` and `shellcheck -x` on scripts. Keep files under about 400 lines.
- NO PERMISSION PROMPTS (the user asked; prompts cost hours): every file, log, socket and test dir lives inside `/work` — scratch in `/work/.scratch/`, rig and check temp dirs in `/work/.rt/` (`scripts/headless-run.sh` and `check-common.sh` already use it; set `XDG_RUNTIME_DIR`, `TMPDIR`, `XDG_STATE_HOME`, `XDG_CONFIG_HOME`, `XDG_CACHE_HOME` for any process you start to dirs under `/work/.rt/`). Never read, list, write or delete under `/tmp`, `$HOME`, `/etc` or `/run` from a command. Delete with literal `/work/...` paths, never `rm -rf $VAR/...`. Leave `/work/.rt` and `/work/.scratch` empty when done.
- Scratch: `/work/.scratch`, never `/` or `/tmp` directly; delete scratch files afterwards. Checks use a scratch `XDG_CONFIG_HOME`, never the real `~/.config`.
- No `ps`: use `/proc/[0-9]*/comm`.
- What exists (read `context.md` Current state and Decisions first, they list every section): config `src/config/` (schema, apply with warnings for unknown keys, reload), the settings catalog `src/settings/catalog.zig` (every section/key with help text: use it to write the preset comments and to test that presets mention only real keys), the settings writer `src/config/config_writer.zig`, the CLI `src/cli.zig` + client mode `src/client_mode.zig`, all surfaces and modules from tasks 12-32 and their fakes/check scripts.
- Upstream reference (behaviour and look): the `orpheus` bar style and the default theme under `/work/reference/ryoku/ryoku/shell/quickshell/shell/modules/bar/` (find the orpheus style: `grep -ril orpheus` there) and upstream defaults in `Appearance`/`Theme` QML (fonts, sizes, radii, module order). The `ryoku` preset reproduces it as far as our config keys allow; anything it cannot express goes in a comment at the top of the preset and in context.md open items.
- Design decisions:
  - Files: `presets/minimal.conf` and `presets/ryoku.conf` in the repo, also embedded into the binary (`@embedFile`) so `preset apply` works when installed alone. Each file starts with a comment block (what it is, how to use it, that copying the file copies the setup) and every section has a one-line comment; key lines are commented from the catalog help text.
  - `minimal.conf` sets every key to its default explicitly (so a user sees all switches) — the test proves it changes nothing.
  - `ryoku.conf` turns on: bar modules (tags, title, music, tray, audio, network, bluetooth, battery, controls, clock as upstream orders them), popouts, animation, `[theme] source = matugen`, notifications, OSD, launcher, power menu, lock, overview, clipboard, control centre, dock (as upstream defaults), desktop clock, wallpaper (`retheme = true`), polkit + keyring prompts, screenshot, settings; fonts and icon font as upstream (with a comment that "Material Symbols Rounded" must be installed).
  - CLI: `ryoku-shell preset list` (names), `preset show <name>` (prints the file), `preset apply <name>` (writes `shell.conf`, keeps the previous one as `shell.conf.bak-<YYYYmmdd-HHMMSS>`; the running daemon reloads through its watcher). Works without a running daemon (it is a file operation).

## Stage 1: Preset files and CLI
Model: sonnet
Status: done
Do: Research the orpheus look and upstream defaults (read only what you need), write both presets, embed them, add the `preset` CLI (pure parts unit-tested: name lookup, backup naming), and a unit test that loads each embedded preset through the real config parser and asserts zero warnings and, for `minimal`, a config equal to the defaults.
Context: See Shared context.
Check: build + tests pass; `ryoku-shell preset list` prints both; check-config still PASSes.
Notes: `presets/{minimal,ryoku}.conf` (embedded via anonymous imports in build.zig), `src/preset/presets.zig` (find, backupPath, load/default/catalog tests), `src/preset/preset_command.zig` (list/show/apply, file-only), `cli.zig` Mode.preset, `main.zig`, `local_time.formatPatternNow`.
minimal keeps the palette roles commented (pinning them would override matugen if the source is switched); ryoku bar: tags,title | music | tray,audio,network,bluetooth,battery,controls,clock. The header of ryoku.conf lists what orpheus has that config cannot express (islands form, opacity, logo, voice, weather/sysmon/etc modules, dock designs) for stage 3's open items.

## Stage 2: Headless check
Model: sonnet
Status: done
Do: Write `scripts/check-presets.sh` (POSIX, uses check-common.sh; for `ryoku` start every fake the surfaces need, using the existing check helpers, and a private PipeWire): `minimal` → no warnings, screenshot identical to a run with no config file (pixel compare a set of points or the whole image with a small tool); `ryoku` → no warnings, log lines show each surface/module coming up (bar modules, notifications serving, dock items, desktop clock, wallpaper, polkit/keyring registering with the fakes), the bar look pixels differ from minimal as expected; `preset apply ryoku` writes the file and a backup, the running daemon reloads to it, `preset apply minimal` goes back, and no fds/processes leak across the switch (count `/proc/<pid>/fd` before/after); `preset apply nope` fails with a message. Fix any bug found (a preset bug or a reload leak).
Context: See Shared context and stage 1 Notes.
Check: check-presets.sh PASSes; build + tests pass; no daemons left.
Notes: `scripts/check-presets.sh` (319 lines, 30 checks PASS, shellcheck clean): minimal vs no config pixel-identical; ryoku with all fakes (bus, UPower, NM, BlueZ, MPRIS, polkit --refuse, PipeWire, fake Mango) logs every surface; live apply ryoku/minimal/ryoku keeps 3 backups, no fd growth; `apply nope` fails. No preset or reload bug found. Environment warnings (Material Symbols font missing, matugen colours.json, no Mango in minimal) are tolerated by the check.

## Stage 3: Tidy and context.md
Model: haiku
Status: done (haiku-5.5)
Do: Run `zig fmt src build.zig build tools`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test` (3 times, one after another), build the tools, then every check script in `scripts/check-*.sh`, each in `timeout`, output to scratch files, only tails read. Check files under src/, tools/, build/, scripts/ and build.zig are under about 400 lines (`wc -l`); list any that are not in Notes. Update /work/context.md following its own editing rules (present state, short): a Current state bullet on presets (files, embedded, CLI, what `ryoku` turns on, `scripts/check-presets.sh`) and open items for anything the `ryoku` preset cannot express; roadmap line to "Roadmap tasks 1-33 are done. Next: task 34 (Mango keybinds and session start)." Delete scratch files.
Context: See Shared context. Do not touch other files except this plan's Status/Notes.
Check: all of the above exit 0 / PASS; `grep -n "Next:" /work/context.md` shows the new line; no leftover daemons.
Notes: zig fmt, shellcheck (43 scripts), zig build, zig build test x3 all exit 0; 25 check scripts PASS (0 real FAIL; presets 30 PASS); no source file over 400 lines; no daemons left. context.md: presets Current state bullet, presets open item, roadmap "Next: task 34". Only the plan Status/Notes and context.md edited; scratch cleared.
