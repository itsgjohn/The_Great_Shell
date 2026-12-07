# Dock (roadmap task 27)

Goal: an opt-in dock: a bar of app icons at a screen edge showing pinned apps and running windows (from the compositor's foreign-toplevel list), with running indicators, click to focus or launch, middle-click for a new instance, a right-click menu (new window, pin/unpin, close), and optional auto-hide. Off by default: with `[dock] enabled = false` nothing is bound, indexed or drawn.
Done means: `zig build` and `zig build test` pass; `scripts/check-dock.sh` PASSes headless with real windows (`foot` in the headless sway): pinned icons drawn, a running window appears with an indicator, click focuses it, click on a pinned non-running app launches it, the menu pins/unpins and closes a window, auto-hide hides and reveals, disabled draws nothing; older checks still PASS; no daemons left; context.md updated.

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
- Build/test: `cd /work && timeout 600 zig build > <scratch>/b.log 2>&1; tail <scratch>/b.log`, same for `zig build test`. Never print full logs. Wrap every run in `timeout`. Never run two `zig build` commands at once. Tests that log warnings on purpose must hide them. Run `zig fmt src build.zig tools` and `shellcheck -x` on scripts. Keep files under about 400 lines.
- NO PERMISSION PROMPTS (the user asked; prompts cost hours): every file, log, socket and test dir lives inside `/work` — scratch in `/work/.scratch/`, rig and check temp dirs in `/work/.rt/` (`scripts/headless-run.sh` and `check-common.sh` already use it; set `XDG_RUNTIME_DIR`, `TMPDIR`, `XDG_STATE_HOME`, `XDG_CONFIG_HOME`, `XDG_CACHE_HOME` for any process you start to dirs under `/work/.rt/`). Never read, list, write or delete under `/tmp`, `$HOME`, `/etc` or `/run` from a command. Delete with literal `/work/...` paths, never `rm -rf $VAR/...`. Leave `/work/.rt` and `/work/.scratch` empty when done.
- Scratch: `/work/.scratch`, never `/` or `/tmp` directly; delete scratch files afterwards. Never run a command with an empty path variable.
- The dock is its own surface owner: put it in `src/dock/` and hook it from `src/overlays/overlay_set.zig` (one small field), never grow `src/bar/bar_set.zig`.
- No `ps`: use `/proc/[0-9]*/comm`. Build all tool steps listed in build.zig before checks. Kill every `foot` window a check starts (trap).
- What exists (read `context.md` Current state first): Wayland wrapper `src/wayland/` (protocol generation in build.zig via `addWaylandProtocol`, globals, pointer, keyboard, layer surfaces with exclusive zone), desktop index + launching + usage in `src/launcher/` (desktop entries by id, Exec splitting, spawner, icon names), icon lookup `src/tray/icon_lookup.zig` + `src/image/`, widgets `src/popout/widgets/`, animation `src/anim/`, timers as in `src/popout/popout_controller.zig` (hover/grace timers), loop sources `src/loop/`, IPC verbs. `foot` is installed and runs in the headless sway (`scripts/headless-run.sh`).
- Protocol: `/usr/share/wlr-protocols/unstable/wlr-foreign-toplevel-management-unstable-v1.xml` (sway and wlroots compositors like Mango support it): handles with title, app_id, state (activated/minimized/maximized), outputs; requests activate(seat), close, set_minimized.
- Upstream reference (behaviour only): `/work/reference/ryoku/ryoku/shell/quickshell/shell/modules/dock/` (`DockSurface.qml`, `DockItem.qml`, `DockMenu.qml`, `ii/DockContextMenu.qml`). Skip forms (rail/ledger), media item, edit mode, window previews.
- Design decisions:
  - Config `[dock]`: `enabled = false`, `edge = bottom|left|right` (default bottom), `icon_size = 40`, `pinned = foot, firefox` (desktop ids without `.desktop`; default empty list), `reserve = false` (exclusive zone so windows avoid it), `auto_hide = false`.
  - Pins: start from `[dock] pinned`; menu pin/unpin edits a state file `$XDG_STATE_HOME/ryoku/dock-pins` (fallback `~/.local/state/...`, one id per line, temp + rename) which, once it exists, wins over the config list. Say this in context.md.
  - Matching windows to apps: toplevel `app_id` equals the desktop id, else its `StartupWMClass`, else a case-insensitive match on the id's last dotted part; unmatched windows still show with a generic icon and their app_id.
  - Items: pinned first (in order), then running unpinned apps in first-seen order. Indicator: one dot per window up to a named max, the focused app's dot uses `primary`.
  - Clicks: left on a running app activates its most recent window (cycle through its windows on repeated clicks); left on a non-running pinned app launches it (log); middle launches a new instance; right opens the menu (a small overlay surface near the item; entries: New window, Pin/Unpin, Close (all windows of the app) — Close only when running); hover shows the app name as a tooltip (simple text plate above the item after a named delay).
  - Auto-hide: the dock slides off when no pointer is on it and no menu is open, after a grace delay; a thin trigger surface (named px) at the edge shows it on pointer enter. No polling. Instant when animation is off.
  - Log lines: `dock: <n> item(s)`, `dock: activate <app>`, `dock: launch <app>`, `dock: pin <app>`, `dock: unpin <app>`, `dock: close <app>`, `dock: hidden`, `dock: shown`.

## Stage 1: Foreign toplevels and dock model
Model: sonnet
Status: done
Do: First a chore: `scripts/check-controls.sh` is 465 lines; move its case groups into sourced files under `scripts/controls/` (as `scripts/popouts/` does for check-popouts), behaviour unchanged, and re-run it to PASS. Then: Generate/bind `zwlr_foreign_toplevel_manager_v1` behind a small Zig wrapper (`src/wayland/foreign_toplevel.zig`: a list of handles with title/app_id/state, change events, activate/close requests); bind only while the dock is enabled. `[dock]` config (schema, apply, tests). `src/dock/` pure parts with unit tests: the app-matching rules, the item list model (pins + running, order, indicators, focused), the pins state file, the click-cycling rule.
Context: See Shared context.
Check: build + tests pass; headless smoke: with `[dock] enabled = true`, start `foot` in the rig and see a `dock: <n> item(s)` log line count up and down when it exits; check-launcher still PASSes; no daemons/foot left.
Notes: check-controls.sh split into `scripts/controls/*.sh` (465 -> 252 lines), PASS. Added `src/wayland/foreign_toplevel.zig` (+ globals/connection/c.h/build), `[dock]` config (`src/config/schema/dock.zig`, `apply/dock.zig`), `src/dock/{app_match,click_cycle,dock_model,pin_store}.zig` with tests, `src/loop/dock_source.zig` (hooked in sources.zig/event_loop.zig; `StartupWMClass` added to desktop_entry). Smoke: `dock: 0,1,2,1,0 item(s)` as foot windows came and went; launcher and config checks PASS.
Stage 2 hints: DockSource has `model` (items with key/name/icon/windows/clickTarget), `toplevels.activate(id)/closeWindow(id)`, `pins` (no save wiring yet; use `pin_store.save`), `show(bars)` is an empty stub to fill; the overlay_set hook is not yet added.

## Stage 2: Dock surface, menu, auto-hide and headless check
Model: opus
Status: done
Do: The dock surface (rounded plate from `surface_container`, icons via the launcher's desktop index + icon lookup, indicators, hover highlight, tooltip), clicks as designed, the right-click menu surface, auto-hide with the trigger surface, `reserve`, optional slide animation. Write `scripts/check-dock.sh` (POSIX, uses check-common.sh; scratch `XDG_DATA_DIRS` with `.desktop` files + PNG icons for `foot` and a fake `marker` app whose Exec touches a marker file; scratch `XDG_STATE_HOME`): pinned icons drawn (pixels at the bottom centre); start `foot`: its indicator appears; a second window, then click on the dock item activates (check via the log and `swaymsg -t get_tree` focused app_id); click on the pinned `marker` app creates the marker; middle-click launches another instance; right-click menu → Unpin removes it (state file + redraw), Pin adds it back; menu Close closes the foot windows; `auto_hide = true`: the dock is not drawn after the grace delay, moving the pointer to the bottom edge shows it; `enabled = false` draws nothing. Fix any bug found.
Context: See Shared context and stage 1 Notes.
Check: check-dock.sh PASSes; build + tests pass; check-launcher and check-bar still PASS; no daemons/foot left.
Notes: New `src/dock/{dock_layout,dock_menu,dock_input,dock_behaviour,dock_clicks,dock_actions,dock_painter,dock_placement,dock_panel,surface_slot}.zig`, `src/loop/deadline_timer.zig`; `dock_source.zig` now owns icons/behaviour/timer (1 slot); `OverlaySet.dock` field; dock routing in `pointer_router.zig` + `event_loop.zig`; `LayerSurface.setInputRect`; `IconCache.side`; `durations.dock_slide_ms`; virtual-pointer `click [left|middle|right]`. Tooltip/menu are separate surfaces centred on the dock's edge (no output size needed); the trigger reveal grace is 1500 ms (`reveal_grace_ms`), the away grace 600 ms. `scripts/check-dock.sh` 36 PASS (main, auto-hide, slide, disabled, no foot left); check-launcher 27, check-bar 11 PASS. `reserve` is unit-tested only (placement), not checked headless.

## Stage 3: Tidy and context.md
Model: haiku
Status: done
Do: Run `zig fmt src build.zig tools`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test` (3 times, one after another), build the tools, then every check script in `scripts/check-*.sh`, each in `timeout`, output to scratch files, only tails read. Check files under src/, tools/, scripts/ are under about 400 lines (`wc -l`); list any that are not in Notes. Update /work/context.md following its own editing rules (present state, short): a Current state bullet on foreign-toplevel tracking and one on the dock (items, matching, pins file, clicks, menu, auto-hide, config, `scripts/check-dock.sh`); roadmap line to "Roadmap tasks 1-27 are done. Next: task 28 (Desktop clock widget)." Delete scratch files.
Context: See Shared context. Do not touch other files except this plan's Status/Notes.
Check: all of the above exit 0 / PASS; `grep -n "Next:" /work/context.md` shows the new line; no leftover daemons.
Notes: zig fmt, shellcheck, `zig build test` (3 runs), `zig build` all exit 0; no src/tools/scripts file over 400 lines. All 19 check scripts PASS (dock 36, launcher 27, controls 46, popouts 51, notifications 35, animation 32, clipboard 29, ...; 0 FAIL); no daemons or foot left; `/work/.rt` and `/work/.scratch` empty. context.md: two Current state bullets (foreign toplevels, dock), roadmap line "Next: task 28". Background check runs wrote to /tmp (harness task output only; no /tmp files were read by me). Stage 3 is the last stage; roadmap 27 is complete.
