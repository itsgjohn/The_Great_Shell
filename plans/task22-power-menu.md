# Power menu (roadmap task 22)

Goal: an opt-in session menu: a centred overlay with Lock, Suspend, Log out, Restart and Shut down buttons, keyboard and pointer driven, with a short confirmation step for the actions that end the session. Opened by IPC `power toggle|show|hide`. Off by default: with `[power] enabled = false` nothing is created and the verbs reply `disabled`.
Done means: `zig build` and `zig build test` pass; `scripts/check-power.sh` PASSes headless (every action reaches the fake logind / Mango / lock hook, confirm and cancel work, keys and clicks work, disabled does nothing); older checks still PASS; no daemons left; context.md updated.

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
- Build/test: `cd /work && timeout 600 zig build > <scratch>/b.log 2>&1; tail <scratch>/b.log`, same for `zig build test`. Never print full logs. Wrap every run in `timeout`. Never run two `zig build` commands at once. Run `zig fmt src build.zig tools` and `shellcheck -x` on scripts. Keep files under about 400 lines.
- Scratch: `/tmp/claude-0/s/809541034092/scratchpad`, never `/` or `/tmp` directly; delete scratch files afterwards. Never run a command with an empty path variable. Do not set TMPDIR to the scratch folder.
- New overlay surfaces belong in `src/overlays/overlay_set.zig` (owns notifications, OSD, launcher; one small field per surface), not in `src/bar/bar_set.zig` (at 399 lines).
- No `ps`: use `/proc/[0-9]*/comm`. Daemons in checks are started and SIGKILLed through `scripts/check-common.sh` helpers. Build all `fake-*`/tool steps listed in build.zig before checks.
- NEVER call the real logind or systemctl from tests or checks: everything goes to the private system bus (`DBUS_SYSTEM_BUS_ADDRESS`) with the fake.
- What exists (read `context.md` Current state and `/work/plans/task20-osd.md`, `/work/plans/task21-launcher.md` Notes first): keyboard input `src/wayland/keyboard.zig` + xkb wrapper + key repeat (task 21), the launcher surface as a model for a keyboard-focused overlay (`src/launcher/`), `tools/fake_logind.zig` (task 20; extend it), system bus `src/system/system_bus.zig`, D-Bus wrapper `src/dbus/`, Mango IPC `src/mango/` (`mango_socket.zig` one-shot `dispatch`), widgets `src/popout/widgets/`, icons via `src/draw/icon_set.zig` (test font "Material Icons" has `lock`, `bedtime`, `logout`, `restart_alt`, `power_settings_new`; verify each exists, a missing name draws nothing), animation `src/anim/`, IPC verbs pattern `src/ipc/protocol.zig` + `src/loop/client_requests.zig`, checks using `wtype` and `virtual-pointer`.
- Upstream reference (behaviour only): `/work/reference/ryoku/ryoku/shell/quickshell/shell/modules/bar/framebars/menus/MenuQuickActions.qml`, `modules/confirm/RyokuConfirmationDialog.qml`.
- Design decisions:
  - Config `[power]`: `enabled = false`, `confirm = true` (ask before log out / restart / shut down), `lock_command` (optional; default: the shell's own lock screen once task 23 exists — for now log `power: lock (no lock screen yet)` and run `lock_command` if set), `logout_command` (optional; default: ask Mango to quit via its IPC dispatch — check `/work/reference` or Mango's docs in context.md for the dispatch name; if unsure, use logind `TerminateSession` for the caller's session and say so in Notes).
  - Actions over logind on the system bus (`org.freedesktop.login1.Manager` at `/org/freedesktop/login1`): `Suspend(b true)`, `Reboot(b true)`, `PowerOff(b true)`; check `CanSuspend`/`CanReboot`/`CanPowerOff` when the menu opens and dim buttons that answer `no`/`na`. The system bus is opened only while the menu is open (or shared if already open).
  - Surface: layer `overlay`, exclusive keyboard, full-output transparent backdrop mixed toward `scrim` (click outside the row closes), a row of round buttons with icon + label below; Left/Right/Tab move, Enter/Space activates, Escape closes (or leaves the confirm step), hover selects, click activates. Confirm step: the same panel shows "<Action>?" with Cancel and Confirm buttons, Confirm focused; nothing auto-runs.
  - Log lines: `power: open`, `power: closed`, `power: confirm <action>`, `power: <action>`.

## Stage 1: Power menu
Model: sonnet
Status: done
Do: `[power]` config (schema, apply, tests); `src/power/` with a pure action/confirm state machine (tests), the logind caller (Can* queries + actions), the lock/logout hooks, the overlay surface and input handling, IPC `power toggle|show|hide`; extend `tools/fake_logind.zig` to answer `CanSuspend`/`CanReboot`/`CanPowerOff` (configurable, e.g. via stdin or argv) and record `Suspend`/`Reboot`/`PowerOff`/`TerminateSession` calls as log lines; optional open animation with `[animation] enabled`.
Context: See Shared context.
Check: build + tests pass; a smoke run (private system bus + fake logind + shell headless) where `power show` then `wtype -k Right` ... `-k Return` reaches the fake's Suspend; check-launcher still PASSes; no daemons left.
Notes: New `src/power/{power_state,power_layout,power_painter,power_panel,power_menu,power_actions}.zig` + `src/loop/power_source.zig`; `[power]` (enabled, confirm, lock_command, logout_command) replaces the old `power_menu` switch; IPC verb `power`; `OverlaySet` now owns `power` and a shared `overlay_icons` font (`IconContext`); event loop has a second key-repeat slot. Only movement keys repeat, so holding Enter cannot also confirm.
Logout (stage 2 should check this): no `logout_command` -> Mango `dispatch quit` via new `mango_socket.dispatch` (fake-mango logs the request line); name unverified against real Mango. `TerminateSession` is only in the fake. Lock without `lock_command` logs `power: lock (no lock screen yet)`. Icon `restart_alt` is missing in the test font, so Restart uses `refresh`. `fake-logind <backlight dir> [CanSuspend|CanReboot|CanPowerOff=<answer>]` logs `Suspend`/`Reboot`/`PowerOff`/`TerminateSession <id>` to stderr. `bar_set.zig` is 406 lines. Check: tests pass; ad-hoc smoke (private bus + fake logind + headless) `power show`, Right, Enter -> fake logged `Suspend`; Log out showed the confirm step (screenshot looked right); check-launcher 27, check-osd 28, check-config 8 PASS; no daemons left.

## Stage 2: Headless check
Model: sonnet
Status: done
Do: First move the power menu's ownership from `src/bar/bar_set.zig` (now 406 lines) into `src/overlays/overlay_set.zig` like the launcher, so bar_set is under 400 again. Then: Write `scripts/check-power.sh` (POSIX, uses check-common.sh): `power show` draws the panel (pixels) and logs open; keyboard: move to Suspend + Enter calls the fake Suspend with no confirm; Restart + Enter shows the confirm step (log), Escape returns without a call, Enter on Confirm calls Reboot; Shut down via click (virtual-pointer) + click Confirm calls PowerOff; `confirm = false` runs Restart at once; a `CanPowerOff = no` fake dims that button and Enter on it does nothing; Lock with `lock_command` set runs it (marker file); Log out reaches the logout hook (fake Mango or fake logind, as stage 1 chose); click on the backdrop closes; `enabled = false` replies `disabled`. Fix any bug the check finds.
Context: See Shared context and stage 1 Notes.
Check: check-power.sh PASSes; build + tests pass; check-launcher and check-osd still PASS; no daemons left.
Notes: Power menu was already in `overlay_set.zig`; bar_set went 406 -> 398 lines by moving the pointer-release helper to `PointerState.releaseFrom` (`src/bar/pointer_router.zig`). New `scripts/check-power.sh` (33 PASS: main, refused/no-confirm, disabled cases; logout checked via fake-mango `dispatch quit`). No bugs found. check-launcher 27, check-osd 28 PASS; tests pass.

## Stage 3: Tidy and context.md
Model: haiku
Status: done (haiku)
Do: Run `zig fmt src build.zig tools`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test` (3 times, one after another), build the tools, then every check script in `scripts/check-*.sh`, each in `timeout`, output to scratch files, only tails read. Check files under src/, tools/, scripts/ are under about 400 lines (`wc -l`); list any that are not in Notes. Update /work/context.md following its own editing rules (present state, short): a Current state bullet on the power menu (actions over logind, confirm step, lock/logout hooks, IPC, config, `scripts/check-power.sh`); roadmap line to "Roadmap tasks 1-22 are done. Next: task 23 (Lock screen)." Delete scratch files.
Context: See Shared context. Do not touch other files except this plan's Status/Notes.
Check: all of the above exit 0 / PASS; `grep -n "Next:" /work/context.md` shows the new line; no leftover daemons.
Notes: zig fmt, shellcheck, build, zig build test x3 and tools all exit 0; all 16 check scripts exit 0 with 0 FAIL (power 33, launcher 27, osd 28). No src/tools/scripts file is over 400 lines (largest `bar_set.zig` 398). context.md: power menu bullet added, roadmap line now "1-22 done, Next: task 23 (Lock screen)". No leftover daemons; scratch logs deleted.
