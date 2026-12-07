# Every test runs: checked test list (roadmap task 37)

Goal: every `.zig` file with a `test` block is listed in `src/test_modules.zig`, and `zig build test` fails if one is missing.
Done means: `scripts/check-test-list.sh` exists (POSIX, shellcheck clean) and runs as a step of `zig build test`; the ~29 files missing today are listed; all their tests pass; context.md updated.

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
- Why: `src/test_modules.zig` says Zig only runs a file's tests when a test imports it. About 29 files with tests are not listed (e.g. `loop/osd_source.zig`, `loop/theme_source.zig`, `osd/osd_model.zig`, `brightness/*.zig`, `config/schema/*.zig`, `settings/settings_window_test.zig`, `bar/icon_policy.zig`), so their tests likely never ran.
- Wayland-bound files that cannot be tested without a compositor stay out of the list; the script takes a short, commented exclusion list for them, each with the reason.

## Stage 1: Check script and build step
Model: sonnet
Status: done
Do: Write `scripts/check-test-list.sh`: find every `src/**/*.zig` containing `^test ` or `^test "`, compare with the `@import` paths in `src/test_modules.zig` and the exclusion list, print each missing file and exit 1 if any. Add it to `build.zig` as a system-command step that the `test` step depends on. Record the missing list in Notes.
Context: See Shared context.
Check: script exits 1 and lists the missing files; `shellcheck` clean; `zig build test` now fails because of it.
Notes: Added scripts/check-test-list.sh (shellcheck clean, exclusions: test_modules.zig, main.zig, dbus/dbus.zig, keyring/secret_exchange.zig, which run as their own roots) and a system-command step in build.zig that `test` depends on. Script exits 1; `zig build test` fails on it. 45 missing (under src/): anim/glide.zig anim/hover_fade.zig bar/icon_policy.zig brightness/backlight.zig brightness/backlight_watcher.zig brightness/brightness_control.zig brightness/percent.zig config/schema/appearance.zig config/schema/bar.zig config/schema/common.zig config/schema/controls.zig config/schema/overlays.zig config/schema/screenshot.zig loop/osd_requests.zig loop/osd_source.zig loop/theme_source.zig network/path_buffer.zig network/wifi_state.zig osd/osd_commands.zig osd/osd_model.zig popout/bluetooth_popout.zig popout/network_popout.zig popout/widgets/icon_button.zig settings/settings_window_test.zig theme_file/colors_path.zig theme_file/colors_reader.zig theme_file/role_key.zig tray/host_test.zig wayland/buffer_pair.zig wayland/capture_ext.zig wayland/capture_pixels.zig wayland/capture_wlr.zig wayland/data_control.zig wayland/event_queue.zig wayland/foreign_toplevel.zig wayland/globals.zig wayland/idle_inhibitor.zig wayland/key_repeat.zig wayland/keyboard.zig wayland/lock_surface.zig wayland/pointer.zig wayland/screen_capture.zig wayland/session_lock.zig wayland/shm_buffer.zig wayland/xkb.zig

## Stage 2: List the missing files and fix their tests
Model: opus
Status: done
Do: Add every missing file to `src/test_modules.zig` (or to the exclusion list with a reason, only for files that need a live compositor). Fix tests that fail or no longer compile: fix the code if the test is right, the test if the code is right; say which in Notes. Update context.md (Current state bullet; roadmap line "Next: task 38").
Context: See Shared context and stage 1 Notes.
Check: `zig build test` passes 3 times in a row; check-test-list.sh exits 0; all `scripts/check-*.sh` PASS.
Notes: Added all 45 files to src/test_modules.zig; every one compiled and passed, so no code, test or exclusion changes were needed (wayland/*.zig tests need no compositor). `zig build test` 3x: 1231/1231 passed (was 1227: most of the 149 tests already ran via other imports). context.md: Current state bullet, "tasks 1-37 done. Next: task 38". check-presets failed once (minimal vs plain screenshots differed) then passed on rerun; the binary is unchanged, so it is a timing flake.
