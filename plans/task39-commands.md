# Commands: one module answers IPC verbs (roadmap task 39)

Goal: answering IPC commands is its own role, separate from being a source. One command module parses the verb, gates on "disabled", runs the feature's command, shows the result and replies.
Done means: no source has `slot_count = 0` or no-op poll members; no file defines `usage_reply`/`ok_reply`/`disabled_reply`; reply text is byte-identical to today; one table-driven test covers every command; all checks PASS; docs and context.md updated.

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
- Decisions (review Q3, Q14): a feature can be a source, a command, or both; command-only features (launcher, power, controls, overview, settings, prompt) leave the poll table. The usage line `err usage: <feature> a|b|c\n` is built from the feature's `Verb` enum; features with extra words (clipboard `copy <index>`) give their own usage line. Replies stay `ok\n`, `disabled\n`, `err usage: ...\n`.
- Today: `src/loop/client_requests.zig` (1 test) has 10 copies of `request.respond(io, reply) catch |err| log`, mostly "reply, then show". 8 sources each define the three reply constants and parse with `std.meta.stringToEnum`. `reply` signatures drift: `(argument)`, `(argument, value)`, `(argument, watched)`, `(words, focused, watched)`, `(bars, w1, w2, w3)`.

## Stage 1: Command module
Model: opus
Status: done
Do: Add the command module (e.g. `src/loop/commands.zig`) and move client_requests' dispatch onto it. Before changing anything, record every current reply string with `ryoku-shell <cmd>` in a headless run (feature on and off, bad verb) into `/work/.scratch/replies-before.txt`.
Context: See Shared context.
Check: build + tests pass; the same replies recorded after the change are identical (`cmp`); all `scripts/check-*.sh` PASS.
Notes: New `src/loop/commands.zig` (`answer`, `usageLine`, `parseVerb`, `ok_reply`/`disabled_reply`, `errorLine`) parses, runs, shows and replies once for every feature command; `client_requests.zig` keeps only receive + ping/quit/reload. Launcher/power/overview/settings sources gained `command(verb)` (their old `reply` now wraps it, left for stage 2 to delete along with `SettingsSource.isWindowVerb`); `osd_requests.replyFor` writes into the caller's buffer. Clipboard, screenshot, wallpaper still parse their own words via `reply`. 104 client replies (off/on/bad verb) cmp-identical; 28/28 checks PASS; architecture.md section 2 socket paragraph updated.

## Stage 2: Command-only features leave the poll table
Model: sonnet
Status: done
Do: Remove `slot_count = 0`, no-op `setPollFds`/`process` and the reply constants from the six command-only sources (rename or merge files where a "source" no longer polls anything). Replace the 8 per-source reply tests with one table-driven test over every command: bad verb → usage, feature off → disabled, good verb → ok. Update `docs/architecture.md` (sections 3 and 11) and context.md ("Next: task 40").
Context: See Shared context and stage 1 Notes.
Check: as stage 1; `grep -rn "slot_count = 0\|usage_reply\|disabled_reply" src` prints nothing; `scripts/check-docs.sh` PASS.
Notes: launcher, power, controls, overview, settings, prompt renamed `*_source.zig` to `*_feature.zig` (no `slot_count`, `setPollFds`, `process` or reply code; `Sources` skips members without `slot_count`; controls keeps `uptimeTimeout`/`refreshUptimeWhenDue`). Reply lines now `protocol.ok_line`/`disabled_line`; `usage_reply`/`disabled_reply` names gone everywhere. One table test in `commands.zig` replaces the per-source reply tests (clipboard, screenshot, lock keep tests of their own words). Docs and context.md updated; `SettingsSource.isWindowVerb` and old `reply` wrappers deleted.
