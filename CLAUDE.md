# Ryoku shell

## Project

* This folder rebuilds the Ryoku shell in Zig. The original is the Quickshell (QML) desktop shell from the Ryoku distribution; use it only as a reference for behaviour and design.
* Scope is the shell only, including its settings (the control centre and the shell's own settings UI). Do not rebuild Ryoku's apps (Ryotunes, Ryostore, Ryomanager), installer, system tools or anything else.
* Sibling projects, the Image and the Installer, live in separate folders and containers you cannot see. Do not plan their work.
* Read `context.md` when a task needs project background, decisions or current state. Do not load it for small, self-contained tasks.

## How to work

* Once given a task, work through to the end without asking for confirmation, unless an action would break a hard rule below.
* Finish with a short summary: what changed, why, and what was tested. Explain the reasoning plainly; the user is learning from this.

## Hard rules

* Every shell script is POSIX `#!/bin/sh`. No bashisms: no arrays, `[[ ]]`, `pipefail`, `trap ... ERR`, `local` in portable code, or `source`.
* Never edit anything in `.github/workflows`, and never touch files inside `.git` by hand.
* Never `git push`. Stage agents do not commit; the coordinator commits locally after each finished stage.
* Never read secrets, keys, tokens or credential files.
* Never try to reach or control anything outside this container.

## Code style

* Code must be easy for a person to read; the user is learning from it.
* Use clear names; abbreviate only well-known terms (`fd`, `ipc`, `rgb`).
* Zig naming: `camelCase` functions, `snake_case` variables, fields and file names, `PascalCase` types.
* One concern per file (one surface or module); split files that grow past about 400 lines.
* Keep functions short and doing one thing; return early instead of nesting deeply.
* Start each source file with `// SPDX-License-Identifier: GPL-3.0-or-later`, then a `//!` comment saying what the file is for.
* Give every public function a `///` doc comment. Comments explain why, not what.
* No clever tricks: prefer plain loops and control flow; use comptime only where it clearly removes repetition.
* Propagate errors with `try`; use `catch {}` only with a comment saying why. Log an error once, where it is handled.
* Pass allocators explicitly and say who frees; put `defer` or `errdefer` right after the allocation.
* No magic numbers: name sizes and timings as constants; take colours from the theme or config.
* Keep Wayland C interop behind a small Zig wrapper; other code never touches raw C pointers.
* Give every module with logic `test` blocks that `zig build test` runs.
* Run `zig fmt` before finishing a task.
* Scripts follow the POSIX rule under Hard rules; run `shellcheck` on them.

## Loop guard

* After 3 failed attempts at the same problem, stop. Report what you tried, what failed, and your best guess at the cause. Do not try a 4th variation.

## Token discipline

* Never print full build or run logs. Redirect output to a file, then `tail` or `grep` it for errors.
* Do not re-read files whose contents you already have.
* Keep summaries and explanations short.

## Environment

* Fedora container. Only `/work` (this folder) is visible. There is no VM and no `/dev/kvm`.
* You may install packages with `dnf`. Add every package you install to the "Installed packages" list in `context.md`, so the container can be rebuilt.

## Disk

* This folder has its own 10 GB cap. The container is stopped if it goes over.
* Check `du -sh /work` before large downloads or builds.
* Delete scratch files, screenshots and build leftovers after each test cycle.

## Testing

* Build with `zig build` and run `zig build test` before running anything.
* Run the shell inside a headless Wayland compositor in this container (for example sway with `WLR_BACKENDS=headless`), and take screenshots with `grim` to check what it draws.
* Wrap every run in `timeout` so it can never hang.
* Use the rig: `scripts/headless-run.sh [-o shot.png] [-w settle_seconds] [-t timeout_seconds] -- command [args...]`; `scripts/check-headless.sh` is its self-test.

## Done means tested

* A task is finished only when the result builds, its tests pass, and the affected part of the shell is checked in a headless run. Report pass or fail with the evidence (a few log lines or a screenshot path, not the whole log).

## Keep context.md current

* After major changes (decisions, completed steps, design changes), update `context.md` following its own editing rules.
