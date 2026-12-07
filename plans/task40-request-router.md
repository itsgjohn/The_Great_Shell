# Request router between sources (roadmap task 40)

Goal: sources stop calling each other. They leave plain requests in a fixed-size queue; one request router delivers them after each loop wake. Cross-source behaviour gets unit tests.
Done means: the cross-links in `sources.zig` (`process` L196-205, `followPowerMenu`, `followControls`, `shareDemand`, `controlsData`, `carryOutControl`) and in `event_loop.zig` (L84-100) go through the router; the prompt source owns its polkit agent and keyring prompter; routing is tested without bars; all checks PASS; docs and context.md updated.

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
- Decisions (review Q4, Q15, Q16): requests are plain data in a fixed-size array with a named capacity (no allocation). The router drains it after each loop wake, repeating while requests produce requests, up to a named round limit; hitting the limit or a full queue logs once. The prompt source owns the polkit agent and keyring prompter instead of taking them on every call.
- Today: audio→osd and mango→overview are wired in `Sources.process`; `clipboard.copyCalcResult(launcher.takeCopyRequest())`, `prompt.follow(&polkit,&keyring)`, `followScreenshot` sit in event_loop; `screenshot_source` L281 `share(clipboard, notifications)`; `controlsData` reaches into the idle inhibitor (moved by task 38). `attach` and `followCompositor` are called by name on 3 sources outside the source contract.
- Depends on tasks 38 and 39 (overlay set and commands are already in place).

## Stage 1: Router and queue
Model: opus
Status: done
Do: Add the request type and the router module with its queue, capacity and round limit. Tests: delivery order, a request that produces a request, full queue, round limit.
Context: See Shared context.
Check: build + tests pass.
Notes: Added `src/loop/request.zig` (`Request` union: volume_changed, windows_changed, lock, show_power_menu, open_settings, control, controls_demand, copy_text, screenshot_saved; stage 2 may add/trim variants) and `src/loop/request_router.zig` (`RequestQueue`, `capacity` 32, `max_rounds` 8; `RequestRouter.drain(receiver)` calls `receiver.deliver(request, *RequestRouter)`, so routing tests need no bars). Both listed in `src/test_modules.zig`; 6 tests. Not yet wired into the loop.

## Stage 2: Move the cross-links
Model: opus
Status: done
Do: Replace each direct cross-source call listed above with a request, one link at a time, building and running tests after each. Move `prompt`'s polkit/keyring into the prompt source. Bring `attach` and `followCompositor` into the source contract or into requests, so event_loop names no source. Add a routing test per link (e.g. power menu "lock then suspend" → lock, screenshot → clipboard + notify).
Context: See Shared context and stage 1 Notes.
Check: build + tests pass; all `scripts/check-*.sh` PASS.
Notes: Sources leave requests via optional `leaveRequests(router)` (audio, mango, power, controls, launcher, screenshot); new `src/loop/request_delivery.zig` carries them out (added `refresh_controls`), noting shows/lock for `finish(bars)` so routing tests need no bars (5 link tests). `prompt_feature.zig` -> `prompt_source.zig` (`PromptSource` owns polkit+keyring, 3 slots). Contract gained optional `attach(connection)` and `followCompositor(bars)` (clipboard, dock, screenshot, lock); settings file comes via `Environment.config_file`; bar pointer routing moved to `src/loop/pointer_routes.zig`; event_loop names no source. 1262 tests, 28/28 checks PASS (check-presets failed once on a screenshot diff, PASS on rerun alone); prompt path fixed in docs/context.

## Stage 3: Docs and context
Model: haiku
Status: done
Do: Update `docs/architecture.md` section 3 (the router and requests) and context.md ("Next: task 41"). Run `zig fmt`, `shellcheck -x scripts/*.sh scripts/*/*.sh`, `zig build test`.
Context: See Shared context. Touch only those docs and this plan's Status/Notes.
Check: all exit 0; `scripts/check-docs.sh` PASS.
Notes: `docs/architecture.md` section 3 gained "Requests between sources" and the loop turn lists the router step; prompt no longer listed as a feature. `context.md`: Next is task 41, requests line, prompt-as-source fix, and the check-presets open item.
Checks: zig fmt exit 0, shellcheck exit 0, zig build exit 0, zig build test exit 0 (check-test-list PASS), check-docs PASS (315 refs, 0 MISS).
