# Animation, off by default (roadmap task 17)

Goal: short, cheap transitions (popout reveal, tag indicator slide, hover highlights, slider glide) driven by Wayland frame callbacks only while something moves. Off by default: with `[animation] enabled = false` no frame callback is requested, no timer runs and no extra memory is taken.
Done means: `zig build` and `zig build test` pass; `scripts/check-animation.sh` PASSes headless; all older checks still PASS (check-config, check-draw, check-mango, check-bar, check-tray, check-indicators, check-popouts, check-headless); no daemons left; context.md updated.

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
- Build/test: `cd /work && timeout 600 zig build > <scratch>/b.log 2>&1; tail <scratch>/b.log`, same for `zig build test`. Never print full logs. Wrap every run in `timeout`. Run `zig fmt src build.zig tools` and `shellcheck -x` on scripts. Keep files under about 400 lines.
- Scratch: `/tmp/claude-0/s/809541034092/scratchpad`, never `/` or `/tmp` directly; delete scratch files afterwards. Never run a command with an empty path variable. Do not set TMPDIR to the scratch folder for PipeWire cases (socket path too long).
- No `ps`: use `/proc/[0-9]*/comm`. Daemons in checks are started and SIGKILLed through `scripts/check-common.sh` helpers.
- Before the checks build the tools: `zig build fake-network-manager virtual-pointer fake-upower fake-bluez fake-mpris-player fake-tray-item fake-mango`.
- What exists (read as needed): `context.md` Current state; plans `/work/plans/task15-indicators.md` and `/work/plans/task16-popouts.md` Notes. Config: `src/config/schema.zig` already has `animation: Switch = .{}` (`[animation] enabled`, default false) and `apply.zig`. Wayland: `src/wayland/{layer_surface,buffer_pair,shm_buffer,connection,pointer}.zig` (shm supports XRGB and premultiplied ARGB). Loop sources: `src/loop/` (`sources.zig`, `poll_slot.zig`; each source has sync/close/watch/handle/show). Bar: `src/bar/{bar,bar_painter,pointer_router,layout,bar_set}.zig`, modules in `src/bar/modules/`. Popouts: `src/popout/` (`popout_controller.zig` hover/pin state machine with timers, `popout_surface.zig`, widgets in `src/popout/widgets/`). Colours: `src/theme.zig` (`Rgb.mix`).
- Upstream reference (behaviour only): `/work/reference/ryoku/ryoku/shell/quickshell/` (look for `Anim`, `Behavior`, `duration`, `easing` in `shell/` and its `Appearance`/`Theme` config for durations and curves). Skip the popout "blob/melt" shape morph: a plain reveal is enough.
- Design decisions:
  - Config: `[animation] enabled = false` (existing) and `[animation] speed = 1.0` (a duration multiplier, named limits e.g. 0.25..4). Named base durations in one file (`src/anim/durations.zig`), e.g. popout reveal 180 ms, tag slide 160 ms, hover 120 ms, slider 100 ms.
  - Core in `src/anim/`: `Tween` (from, to, start time, duration, easing; `valueAt(now)`, `done(now)`), easing curves (standard decelerate/emphasized as cubic beziers, named constants), and a per-surface `Animator` that knows whether anything is running. Time from `CLOCK_MONOTONIC`.
  - Driving: while a surface has a running tween it requests a `wl_surface.frame` callback each frame and redraws on `done`; when all tweens finish it stops asking. With animation disabled tweens are never created; values jump to their end state exactly as today. No timerfd ticks for animation.
  - Logs for checks: `anim: start <what>` when a tween starts and `anim: idle <surface>` when a surface's last tween finishes; never one per frame.

## Stage 1: Animation core and popout reveal
Model: opus
Status: done
Do: Add frame-callback support to the Wayland wrapper (request + done event delivered as a loop-visible flag/event, behind the existing C interop boundary), the `src/anim/` core (`Tween`, easing, `Animator`, durations), `[animation] speed` in schema/apply with tests, and use it for the popout: the card reveals top-down (height clip grows) and fades its content in by pre-mixing towards the card colour (`Rgb.mix`; no alpha needed), and reverses on close (surface destroyed after the close tween). Write `scripts/check-animation.sh` (POSIX, uses check-common.sh): with animation on, hover opens the battery popout, the log shows `anim: start popout` then `anim: idle popout` within the duration plus margin, and the final screenshot matches the non-animated card pixels; with `speed = 4` a mid-way screenshot (taken right after open) shows a partly revealed card where the bottom of the card is still the bar's/background colour (make the check robust: compare a pixel near the card bottom at an early shot vs. the final shot); with animation off, no `anim:` lines appear and no frame callbacks are requested (log a debug counter or assert via a log line at exit like `anim: 0 frames`). Leave in Notes the API stage 2 should use.
Context: See Shared context.
Check: build + tests pass; check-animation.sh PASSes; check-popouts and check-bar still PASS; no daemons left.
Notes: New `src/anim/` (durations, easing curves, `Tween`, `Animator`, `monotonic.nowMs`), `src/wayland/frame_callback.zig` (held by `LayerSurface`: `requestFrame()` before `present`, `frameReady()`), `src/popout/popout_reveal.zig` (clip + pre-mixed fade), `[animation] speed` (`schema.Animation`, `parseDecimal`, 0.25..4, multiplies durations). Popout: `popout_surface.zig` reveal/close tweens, `bar_set.zig` keeps a closing card until `gone`, logs `anim: <n> frames` at exit. check-animation.sh: 17 PASS, 3 runs stable (reveal idle ~185 ms).
API for stage 2: give the surface an `Animator{ .settings = config.animation, .surface_name = "bar" }`; `animator.start(what, from, to, durations.x_ms, easing.standard, monotonic.nowMs())` returns `?Tween` (null = off, jump to `to`); per draw compute `moving = !tween.done(now)`, draw `tween.valueAt(now)`, then `if (animator.frameDrawn(moving, now)) try surface.requestFrame();` before `present`; redraw when `surface.frameReady()`; drop the tween when not moving. Add the bar's `animator.frames` to `BarSet.animation_frames` for the exit line.

## Stage 2: Bar and widget motion
Model: sonnet
Status: done
Do: Using stage 1's API: the active-tag indicator slides from the old tag to the new one (tween its x and width); hover highlights on bar modules and popout list rows/buttons fade in and out (pre-mixed colour tween); the popout slider knob and fill glide to a new value set by click or by an external change. All jump instantly when animation is off. Add cases to check-animation.sh: a tag switch via the fake Mango logs `anim: start tag` and `anim: idle bar`, final pixels match; hover on a popout row logs a start/idle pair. Add unit tests for any new logic.
Context: See Shared context and stage 1 Notes.
Check: build + tests pass; check-animation.sh PASSes; check-bar, check-mango, check-popouts still PASS; no daemons left.
Notes: New `src/anim/{glide,hover_fade}.zig`; `Bar` has an animator, tag slide (`tags.zig` `draw(..., slide)`, `activeSlot`) and module hover highlight (`bar_painter.paintHover`); popout card has `hover`/`slider` glides (`popout_surface.pointAt`, `hoverAt` in each popout, `paint_kit.Hover/lifted`, `Row.hover`, `icon_button` hover, audio `slider_percent`); `pointer_router.followHover`; `Rgb.mixFraction`. fake-mango takes an optional after.json pushed on `dispatch`; cases in `scripts/animation/motion.sh` (check-animation 3 runs PASS; check-bar/mango/popouts PASS).
Limits: the tag mark slides in x only (width stays 22); the audio slider glide has unit tests but no headless case; bar hover highlight is new (none existed before) and also shows with animation off.

## Stage 3: Tidy and context.md
Model: sonnet
Status: done
Do: First rename the `[animation] speed` key to `duration_scale` (it multiplies durations, so "speed = 4" read as faster but was slower): schema, apply, tests, check-animation.sh and its case files; keep the same range and default. Then run `zig fmt src build.zig tools`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test` (3 times; note any failing test name), build the tools, then every check script (check-config, check-draw, check-mango, check-bar, check-tray, check-indicators, check-popouts, check-animation, check-headless), each in `timeout`, output to scratch files, only tails read. Check every file under src/, tools/ and scripts/ is under about 400 lines (`wc -l`); list any that are not in Notes. Update /work/context.md following its own editing rules (present state, short): a Current state bullet on animation (`src/anim/`, frame callbacks only while moving, `[animation] enabled/speed`, what animates, `scripts/check-animation.sh`); roadmap line to "Roadmap tasks 1-17 are done. Next: task 18 (Live matugen theme)." Delete scratch files.
Context: See Shared context. Do not touch other files except this plan's Status/Notes.
Check: all of the above exit 0 / PASS; `grep -n "Next:" /work/context.md` shows the new line; no leftover daemons.
Notes: Renamed `[animation] speed` to `duration_scale` (schema, apply, animator, tests, check-animation.sh); same range 0.25..4, default 1. fmt and shellcheck clean; `zig build test` passed 3/3; all 9 checks PASS (animation 32 PASS); no file over 400 lines; no daemons left; context.md updated (Next: task 18).
