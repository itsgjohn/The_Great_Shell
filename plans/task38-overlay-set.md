# Overlay set owns every overlay (roadmap task 38)

Goal: one deep overlay set module owns every overlay's lifetime, showing, keyboard and pointer handling. Sources hand it a view. `event_loop.zig`, `pointer_router.zig` and `overlay_shows.zig` stop naming overlays one by one.
Done means: `src/overlays/overlay_shows.zig` is deleted; no file in `src/loop/` touches `bars.overlays.<panel>`, `bars.connection` or `bars.allocator`; one key-repeat timer; locking closes every keyboard overlay; new tests cover lifetime, focus handoff and lock; all checks PASS; docs and context.md updated.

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
- Decisions (review Q1, Q2, Q11, Q12, Q13):
  - One module, not two: display and input share one list of overlays.
  - The overlay set owns all 14 surfaces in `OverlaySet` (notifications, osd, launcher, clipboard, power, overview, lock, prompt, controls, dock, desktop_clock, wallpaper, screenshot, settings). Each overlay says whether it is a keyboard overlay. The lock panel stays in the set but is never closed by "close every keyboard overlay".
  - The idle inhibitor is not a surface: it moves out of `OverlaySet` to the controls feature.
  - Every per-overlay operation (deinit, markDirty, frameCount, icon-font use, surface loss, hit-test) goes through the overlay fields with one `inline for`, the same pattern `Sources` uses. No hand-kept lists, no tagged union, no pointer array.
  - Only one surface has keyboard focus, so the overlay set has a single key-repeat timer (one fd, one poll slot) that follows the focused keyboard overlay.
  - Behaviour change, the only one: `lock` closes every keyboard overlay, including clipboard, screenshot and prompt; an open polkit/keyring prompt is cancelled (its request fails, the caller may ask again).
- Today (from the review): `event_loop.zig` repeats a poll index, `repeatFd`, `handleRepeatTimer`, a `nextKey` drain and `takeCompositorClosed`→`surfaceGone` for 9 overlays (L41-58, 101-139, 170-267, no tests). `pointer_router.zig` repeats `isSurface`/`hitAt` for 7 overlays, twice. `OverlaySet.showX` x5 share one shape; `deinit` covers 15, `markDirty` 13, `frameCount` 9, `closeIconsWhenIdle` 5. Three routes to show an overlay: via `overlay_shows`, via `OverlaySet.showOverview`, and direct `bars.overlays.<panel>.show` (clock_source L53, dock_source L123, wallpaper_source L94/135, lock_source L139-163, screenshot_source L133-138, overview_source L77). `controls.panelHeight()` and `settings.heights()` leak through event_loop.

## Stage 1: One list for lifetime
Model: opus
Status: done
Do: Replace the hand-kept per-overlay lists in `overlay_set.zig` (deinit, markDirty, frameCount, closeIconsWhenIdle, icon fallback in update) with `inline for` over the overlay fields, each panel exposing the same small set of members. Move the idle inhibitor to the controls feature. Add tests: icon font closes when the last overlay using it closes; markDirty reaches every overlay.
Context: See Shared context.
Check: build + tests pass; all `scripts/check-*.sh` PASS; headless screenshot of the `ryoku` preset looks as before (compare with one taken before the change; give both paths in Notes, then delete them).
Notes: `overlay_set.zig` deinit/markDirty/frameCount/update/closeIconsWhenIdle are one `inline for` over `overlayNames(OverlaySet)` (every field but `overlay_icons`); all 14 panels now share `deinit`, `markDirty`, `frameCount`, `update(font, icons, palette)` and `pub const uses_own_icon_font` (wallpaper gained a no-op markDirty and counts its crossfade frames; prompt/desktop clock/screenshot/settings report 0 frames). Idle inhibitor moved to `src/loop/controls_source.zig` (`attach`, `setIdleInhibit`, `drawIdleInhibitor`, freed in `close`); `sources.zig`/`event_loop.zig` follow. New tests in overlay_set.zig (icon font lifetime, markDirty reach, 14 overlays) and controls_source.zig.
Evidence: 1236/1236 tests, all 27 check scripts PASS; ryoku shots `/work/.scratch/before.ppm` and `/work/.scratch/after.ppm` identical except the clock time (deleted). overlay_set.zig is 413 lines until stage 2 removes the showX copies.

## Stage 2: One path from view to screen
Model: opus
Status: done
Do: Sources hand a view to the overlay set; it alone creates/destroys surfaces, opens icon fonts, releases the pointer and redraws. Delete `overlay_shows.zig` and the five `showX` copies; remove every `bars.overlays.<panel>`, `bars.connection`, `bars.allocator` use from `src/loop/`. Add a test: a surface that disappears releases the pointer.
Context: See Shared context and stage 1 Notes.
Check: as stage 1, plus `grep -rn "bars\.overlays\.\|bars\.connection\|bars\.allocator" src/loop` prints nothing.
Notes: One generic `OverlaySet.show(which, lent, view)` replaces the showX copies and `overlay_shows.zig` (deleted): it opens/closes the own icon font and `showReleasing` lets the pointer go from a surface that went (via each panel's `isSurface`). All 14 panels now take `show(screen, view)` with the new `src/overlays/overlay_screen.zig` `Screen` (allocator, io, connection, font, library, animation); osd gets `View{display, position}`, overview `OnMonitor{view, monitor}`, dock lost `Gone`, lock `begin(screen)`. Sources call `bars.showOverlay(.name, view)`; `BarSet` gained `io`, `beginLock`, `stageWallpaper`, `hasOutput` and a read-only `overlay(.name)` (screenshot hit lookup until stage 3). Tests: pointer released when the surface goes / kept on another surface; every overlay has `show` and `isSurface`. overlay_set.zig 413 -> 325 lines.
Evidence: 1237/1237 tests; all 27 check scripts PASS; src/loop grep empty; ryoku shots `/work/.scratch/before.ppm` / `after.ppm` differ only in the bar clock and desktop clock regions (1400 pixels, time changed), deleted.

## Stage 3: Keyboard and pointer in the overlay set
Model: opus
Status: done
Do: Move key repeat (one timer), the key drain with its changed flag, the shared enter/leave/released filter, surface loss and hit-testing into the overlay set. `event_loop.zig` and `pointer_router.zig` call the overlay set once instead of naming each overlay; per-overlay heights stop passing through event_loop. Test focus handoff without Wayland (power menu → lock, controls → settings).
Context: See Shared context and stage 2 Notes.
Check: as stage 1; `grep -c repeatFd src/event_loop.zig` is at most 1; the daemon's open fd count with the `ryoku` preset drops (measure via `/proc/<pid>/fd`, give before/after in Notes).
Notes: New `src/overlays/overlay_input.zig` (key drain with dropped enter/leave/release, `drainKeys` changed set, `keyboardHolder`, repeat follows the holder, `pointerInput`, `takeLost`, `showReleasing`, OverlayKey/OverlayInput unions) and `pointer_gesture.zig` (PointerAt, Gesture, button codes). The overlay set owns one `key_repeat` timer (open only while a keyboard overlay holds the keyboard), lent via `Screen.key_repeat`; `Keyboard.create` borrows it. All 14 panels say `takes_keyboard`; keyboard panels expose `keyboardInUse` (controls/settings add `keyContext`), pointer panels `pointerInput`. New `src/loop/overlay_routes.zig` routes keys/pointer/lost surfaces to sources; `event_loop.zig` has one repeat slot (302 -> 192 lines), `pointer_router.zig` one `.overlay` action; screenshot gets `PointerInput` with surface sizes (no more `bars.overlay(.screenshot)`, accessor removed). Tests: power menu -> lock and controls -> settings focus handoff, filter, idle set, timer closes when idle.
Evidence: 1245/1245 tests; all 28 check scripts PASS; `grep -c repeatFd src/event_loop.zig` = 0; src/loop grep empty. Fd count with ryoku: idle 31 -> 31, launcher open 32 -> 32: it cannot drop, because keyboards were already exclusive (`KeyboardAlreadyOpen`), so at most one repeat timer was ever open. needs replan: that Check item assumed 9 open timers. Ryoku shots before/after differ only in the desktop and bar clock regions (time changed); deleted. `event_loop.zig` still names `lock.takeEvent` (lock protocol events, not input).

## Stage 4: Lock closes every keyboard overlay
Model: sonnet
Status: done
Do: Replace the hand-written list in `Sources.lockScreen` with the overlay set's "close every keyboard overlay"; an open prompt cancels its polkit/keyring request. Tests: lock with each keyboard overlay open closes it; lock with a prompt open cancels the request. Update the lock section of `docs/architecture.md`.
Context: See Shared context and stage 3 Notes.
Check: build + tests pass; all `scripts/check-*.sh` PASS; a headless run that opens the clipboard picker then runs `ryoku-shell lock` shows only the lock screen (screenshot path in Notes, then delete).
Notes: `OverlaySet.closeKeyboardOverlays(lent)` (via `overlay_input.openKeyboardOverlays`, every keyboard overlay holding the keyboard except lock) closes them and returns which; `Sources.lockScreen` hands that to `OverlayRoutes.surfacesGone`, so each source resets and the prompt cancels its request. Tests: fake-set lock exclusion, empty real set, prompt cancel wipes secret. `scripts/check-lock.sh` gained a clipboard-picker-then-lock case. Lock section of architecture.md updated.
Evidence: tests pass (zig build test), all 29 check scripts PASS; check-lock.sh opens the clipboard picker then `lock` and sees only the lock surface.

## Stage 5: Docs and context
Model: haiku
Status: done
Do: (Replan after stage 3: the fd count did not drop, because only one keyboard could ever be open, so there was always at most one repeat timer; do not claim an fd saving in the docs.) Update `docs/architecture.md` sections 3, 8 and 11 ("how to add an overlay" lists the new, shorter file set) and context.md (Current state bullet; "Next: task 39"). Run `zig fmt`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test`.
Context: See Shared context. Touch only those docs and this plan's Status/Notes.
Check: all exit 0; `scripts/check-docs.sh` PASS.
Notes: Docs done: architecture.md sections 3 (poll diagram, turn steps 2 and 4), 8 (overlay set owns all surfaces, input) and 11 (overlay steps 3 and 5 rewritten: members, overlay_routes.zig switches); context.md "Next: task 39" and the overlay bullet (includes controls_source idle inhibitor). Build, `zig build test`, `zig fmt --check`, check-docs (PASS, 305 refs) all exit 0. FAILED on `shellcheck scripts/*.sh` (exit 1): 20 findings (SC1091 "not following source", SC2034 unused variable) in scripts this stage does not touch: check-controls.sh (13), check-popouts.sh (4), check-wallpaper.sh (2), check-animation.sh (1). None of these scripts changed in this stage; fixing them means editing scripts, which is outside "touch only those docs". Logs deleted.
Coordinator: the failure was the plan's `shellcheck` command missing `-x` (SC1091 on sourced helpers); `shellcheck -x scripts/*.sh scripts/*/*.sh` exits 0, so the stage is done. Plans 38-42 now use `-x`.
