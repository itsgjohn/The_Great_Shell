# Audio, network, bluetooth and battery indicators (roadmap task 15)

Goal: four opt-in bar modules (`audio`, `network`, `bluetooth`, `battery`; already names in `schema.BarModule`) that show live state, event-driven, each costing nothing unless a bar area lists it. No popouts (task 16), no animation.
Done means: `zig build` and `zig build test` pass; `scripts/check-indicators.sh` PASSes headless for all four modules; every older check script still PASSes (check-config, check-draw, check-mango, check-bar, check-tray, check-headless); no `dbus-daemon`, `pipewire` or `wireplumber` process is left afterwards (inspect `/proc/*/comm`, there is no `ps`); context.md updated.

## Rules for every stage
- Do only the stage you were given. Do not start another one.
- Follow /work/CLAUDE.md.
- Check your work as the stage's Check says.
- On success: set the stage's Status to `done` and write 1-3 lines in Notes (what changed, which files).
- On failure (the Check fails, or 3 attempts at the same problem fail): set Status to `failed (<your model>)` and write in Notes what you tried, the error, and your best guess at the cause.
- If this stage shows later stages are wrong: write `needs replan` in Notes, with one line on why.
- Your final reply is at most 5 lines: PASS or FAIL, what changed, and the evidence (a few log lines or a file path).

## Shared context (all stages)
- Zig 0.17.1 is on PATH. Gotchas: no `"x" ** n` (use `const a: [n]u8 = @splat('x');`); `std.meta.fields` is gone (use `@typeInfo(T).@"struct".field_names`).
- Build/test: `cd /work && timeout 600 zig build > <scratch>/b.log 2>&1; tail b.log`, same for `zig build test`. Never print full logs. Wrap every run in `timeout`. Run `zig fmt src build.zig tools` and `shellcheck` on scripts.
- Scratch files go in `/tmp/claude-0/s/809541034092/scratchpad`, never `/` or `/tmp` directly; delete them when done.
- There is no `ps`/`pgrep`: find processes via `/proc/[0-9]*/comm`. `dbus-daemon` started here inherits a blocked SIGTERM, so stop it with `kill -KILL`.
- Existing pieces to copy patterns from:
  - D-Bus wrapper `src/dbus/` (`bus.zig`: `Bus.openSession`, `openAddress`, `fd`, `events`, `timeoutMs`, `process`, `newMethodCall`, `call`, `send`; `message.zig`; `object.zig`; `callbacks.zig`; `test_bus.zig`: a private `dbus-daemon` for unit tests, `pumpUntil`/`pumpUntilCheck`).
  - The tray as the model of an opt-in service: `src/tray/tray_service.zig` (`Tray.open/close/pollFd/timeoutMs/process`, and `sync(...)` which opens or closes it from the config), shown in bars by `src/bar/modules/tray.zig`, wired in `src/event_loop.zig`, and checked by `scripts/check-tray.sh` with a stand-in tool `tools/fake_tray_item.zig` (`zig build fake-tray-item`, see build.zig).
  - Bar: `src/bar/bar.zig`, `src/bar/layout.zig`, `src/bar/modules/{tags,title,clock,tray}.zig`; icons via `src/draw/icon_set.zig` (ligature icon font, `[theme] icon_font`, tests use "Material Icons"); colours only from `theme.Palette` (`src/theme.zig`).
  - Config: `src/config/schema.zig` (`BarModule` enum already has `audio, network, bluetooth, battery`; `Bar.shows(module)`), `src/config/apply.zig`.
  - Check scripts: `scripts/check-common.sh` (report, read_pixel, daemon_session, run_case, expect_pixel, expect_log_lines, begin_check; sourced with `# shellcheck shell=sh`), `scripts/headless-run.sh` (sway headless, output HEADLESS-1 1280x720, grim).
- Design decisions for this task:
  - Battery, network and bluetooth read system services over the **system bus**: UPower (`org.freedesktop.UPower`, display device `/org/freedesktop/UPower/devices/DisplayDevice`, interface `org.freedesktop.UPower.Device`: `IsPresent`, `Percentage`, `State`), NetworkManager (`org.freedesktop.NetworkManager` at `/org/freedesktop/NetworkManager`: `State`, `PrimaryConnection`, `PrimaryConnectionType`; for wifi the primary active connection's `SpecificObject` access point `Strength`), BlueZ (`org.bluez`, `org.freedesktop.DBus.ObjectManager.GetManagedObjects` on `/`, `org.bluez.Adapter1.Powered`, `org.bluez.Device1.Connected`; follow `InterfacesAdded`/`InterfacesRemoved`). Read once with `GetAll`/`Get`, then follow `org.freedesktop.DBus.Properties.PropertiesChanged` via match rules. No polling.
  - The system bus is opened with `sd_bus_open_system`, which honours `DBUS_SYSTEM_BUS_ADDRESS`; checks point that at a private `dbus-daemon --session`-style bus where a fake service runs.
  - All three system-bus indicators share ONE system bus connection, opened only while at least one of them is shown.
  - Audio uses PipeWire's native client library (`libpipewire-0.3`, package `pipewire-devel`): default sink from the `default` metadata (`default.audio.sink`), its volume (cubic channel volumes from `Props`, shown as percent like wpctl) and mute. Integrate the pw loop fd into our poll (`pw_loop_get_fd`, `pw_loop_iterate(loop, 0)`), no extra thread. Opened only while a bar shows `audio`.
  - Hidden when unknown: battery hides when there is no present battery; network/bluetooth/audio show an "off/unavailable" icon when the service is missing (log once `<module>: no <service>`), not an error.
  - Icons (Material Icons ligature names): battery `battery_full`, `battery_6_bar` .. `battery_1_bar`, `battery_0_bar`, `battery_charging_full`, `battery_alert` (<= 10 %); network `wifi`, `network_wifi_3_bar`, `network_wifi_2_bar`, `network_wifi_1_bar`, `lan`, `signal_wifi_off`; bluetooth `bluetooth`, `bluetooth_connected`, `bluetooth_disabled`; audio `volume_up`, `volume_down`, `volume_mute`, `volume_off`. Battery and audio also draw the percent as text. Thresholds are named constants.
  - Log lines (one per change, for the checks): `battery: <n>% <state>`, `network: <wifi <strength>%|ethernet|offline>`, `bluetooth: <off|on|<n> connected>`, `audio: <n>%[ muted]`.

## Stage 1: Split the event loop, harden scripts
Model: opus
Status: done
Do: `src/event_loop.zig` is 391 lines and needs room for four more sources. Refactor so each optional source (Mango, clock, tray, and next the indicators) plugs in through a small, uniform shape instead of more fixed indices and show/sync helpers in event_loop.zig. For example a `src/loop/` folder with one file per source hookup (open/close from config, poll fds, process, show into bars) and a poll-slot table, keeping event_loop.zig as the plain loop. Keep behaviour identical. Also make every check script and `check-common.sh` stop any `dbus-daemon` it starts with `kill -KILL` (it ignores SIGTERM), and make sure traps clean up everything they start. Leave a short note in this plan's Notes describing the new hookup shape so stages 2-5 follow it.
Context: See Shared context. Files: src/event_loop.zig, src/main.zig, scripts/check-*.sh. All files under about 400 lines.
Check: `zig build` and `zig build test` exit 0; check-config, check-draw, check-mango, check-bar, check-tray, check-headless all PASS; afterwards no `dbus-daemon` in `/proc/*/comm`.
Notes: done. event_loop.zig (141 lines) is now the plain loop; new `src/loop/`: `poll_slot.zig` (unused_fd, wait_forever, `empty`, shorterTimeout), `sources.zig` (the table), `mango_source.zig`, `clock_source.zig`, `tray_source.zig`, `client_requests.zig`, `stop_signals.zig`; tests registered in main.zig. check-common.sh gained begin_session/stop_session, `start_private_bus <address_file>` (sets private_bus_pid/private_bus_address, records the pid in `$CHECK_BUS_PIDS`), kill_buses (SIGKILL, only if /proc comm is dbus-daemon), `session_extra_pids`; check-tray uses them (its old EXIT trap was overwritten by daemon_session, leaking the bus).
Hookup shape for stages 2-5: write `src/loop/<name>_source.zig` with a struct having `pub const slot_count`, `sync(self, *const schema.Config)`, `close(self)`, `setPollFds(self, *[slot_count]posix.pollfd) i32` (fill slots, `poll_slot.unused_fd` when closed; return a timeout or `poll_slot.wait_forever`), `process(self, *const [slot_count]posix.pollfd) bool` (true = show again), `show(self, *BarSet)`; give it an `init(...)` if it needs io/allocator/environment, then add one field to `Sources` (and its `init`) in `src/loop/sources.zig`; the loop iterates the fields itself. A shared system bus can be its own source that the indicator sources reference, or one source that owns the bus plus the three readers. Bar data goes in via a new `BarSet.show<Thing>`.

## Stage 2: System bus, property watching, battery
Model: sonnet
Status: done
Do:
  1. Add `Bus.openSystem()` (sd_bus_open_system) and a small reusable helper in `src/dbus/` to read all properties of an object (`GetAll`) and subscribe to `PropertiesChanged` for a given sender/path/interface (match rule), handing changed properties to a callback. Unit-test it against `test_bus.zig` with a tiny exported object.
  2. Add a shared system-bus owner (e.g. `src/system/system_bus.zig`) opened only while a bar shows battery, network or bluetooth, plus its loop hookup following stage 1's shape.
  3. Battery: `src/battery/` (state parsing, UPower reader) and `src/bar/modules/battery.zig` (icon + percent, hidden without a present battery). Log `battery: <n>% <state>` on change.
  4. `tools/fake_upower.zig` (`zig build fake-upower`): claims `org.freedesktop.UPower` on the bus at `DBUS_SYSTEM_BUS_ADDRESS`, exports the display device with given percent/state, and changes them on a signal or a stdin line so the check can see a live update.
  5. `scripts/check-indicators.sh` (POSIX, uses check-common.sh): starts a private dbus-daemon, sets `DBUS_SYSTEM_BUS_ADDRESS`, runs the fake, runs the shell headless with `[bar] right = battery, clock`, expects the log line and a drawn icon pixel, then a changed percent. Kill dbus-daemon with `kill -KILL` in a trap.
Context: See Shared context and stage 1's Notes for the hookup shape.
Check: build + tests pass; `scripts/check-indicators.sh` PASSes (battery cases); check-tray still PASSes; no `dbus-daemon` left.
Notes: done. Added `Bus.openSystem`, `Message.readDouble/appendDouble`, `src/dbus/properties.zig` (blocking `readAll` + `watch` PropertiesChanged, both feed a `Listener{onProperty,onDone}`), `src/system/system_bus.zig` (`SystemBus`, `isWanted` lists battery/network/bluetooth), `src/loop/system_source.zig` (owns the bus + readers; stages 3-4 add a reader field, a `syncX`, and a line in `takeChanges`/`show`), `src/battery/{battery_state,upower_reader}.zig`, `src/bar/modules/battery.zig`, `src/bar/area_content.zig` (split out of bar.zig; add new `Item`s there), `tools/fake_upower.zig`, `scripts/check-indicators.sh` (add cases by copying `case_battery`; `indicator_session` starts the fakes). Bars now open the icon font when any indicator module is shown (`wantsIcons`).
Gotcha for later stages: the installed test font "Material Icons" has no `battery_N_bar` (nor probably `network_wifi_N_bar`) names, only the older ones (`battery_full`, `battery_charging_full`, `battery_alert`, `wifi`, ...); checks must pick pixels from icons that exist in both fonts, and a missing name draws blank but still takes width. Logs appear as `info(battery): battery: ...`. Plan's Check ran: build, 292 tests, check-indicators (7 PASS), config/draw/mango/bar/tray/headless PASS, no dbus-daemon left.

## Stage 3: Network
Model: sonnet
Status: done
Do: `src/network/` (NetworkManager reader on the shared system bus: State, PrimaryConnectionType, wifi Strength via the primary connection's SpecificObject access point; follow PropertiesChanged on the manager and on the access point, re-reading when PrimaryConnection changes), `src/bar/modules/network.zig`, its hookup, `tools/fake_network_manager.zig` (`zig build fake-network-manager`) with a way to switch wifi strength / ethernet / offline live, and network cases in `scripts/check-indicators.sh`. Log `network: ...` on change.
Context: See Shared context; reuse stage 2's system bus owner and property helper.
Check: build + tests pass; check-indicators.sh PASSes (battery and network cases); no `dbus-daemon` left.
Notes: done. Added `src/network/{network_state,network_manager_reader}.zig`, `src/bar/modules/network.zig`, `Message.readByte/appendByte`, `tools/fake_network_manager.zig` (stdin: `wifi <n>`, `ethernet`, `offline`), network cases in `scripts/check-indicators.sh` (15 PASS); `SystemSource` got a `network` reader (`syncNetwork`, `takeChanges`, `show`), `Item.network`, `Bar/BarSet.showNetwork`. The reader re-reads the access point in `takeChanged`, not inside the signal callback. The test font lacks `lan` and `network_wifi_N_bar`; check pixels use `wifi` and `signal_wifi_off`. `start_fake` in the script sleeps 1 s so the fake owns its name before the shell reads it (stage 4 should use it). Limit: roaming to another AP on the same connection is not followed.


## Stage 4: Bluetooth
Model: sonnet
Status: done
Do: `src/bluetooth/` (BlueZ reader on the shared system bus: GetManagedObjects, Adapter1.Powered, count of Device1 with Connected=true, follow InterfacesAdded/Removed and PropertiesChanged), `src/bar/modules/bluetooth.zig`, its hookup, `tools/fake_bluez.zig` (`zig build fake-bluez`) with live power/connect changes, and bluetooth cases in `scripts/check-indicators.sh`. Log `bluetooth: ...` on change.
Context: See Shared context; reuse stage 2's system bus owner and property helper.
Check: build + tests pass; check-indicators.sh PASSes (battery, network, bluetooth cases); no `dbus-daemon` left.
Notes: done. Added `src/bluetooth/{bluetooth_state,bluez_reader}.zig` (GetManagedObjects, then two matches: PropertiesChanged under `/org/bluez` and the ObjectManager signals; entries kept in a path-keyed map), `src/bar/modules/bluetooth.zig`, `tools/fake_bluez.zig` (stdin: `power on|off`, `connect|disconnect|add|remove <1..3>`), `properties.deliver` made public, `SystemSource` got a `bluetooth` reader, `Item.bluetooth`, `Bar/BarSet.showBluetooth`. check-indicators.sh has 24 PASS (bluetooth and no-BlueZ cases added; `long_settle_seconds` raised to 14). All older checks PASS, no dbus-daemon left.

## Stage 5: Audio through PipeWire
Model: opus
Status: done
Do: Install `pipewire-devel` with dnf (add it, and anything else installed, to context.md "Installed packages"). Write a small C-interop wrapper (`src/audio/` with a `c.h` like `src/dbus/c.h`; PipeWire uses many inline/macro functions, so a tiny C shim compiled by build.zig is acceptable if needed) that follows the default sink's volume and mute with the pw loop fd in our poll. `src/bar/modules/audio.zig` (icon + percent), its hookup, log `audio: <n>%[ muted]`. Add audio cases to `scripts/check-indicators.sh`: start a private `pipewire` and `wireplumber` with `XDG_RUNTIME_DIR` in a scratch dir and a null sink (`support.null-audio-sink`; a small pipewire conf drop-in in the scratch dir), change volume with `wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.3` and mute with `wpctl set-mute`, expect the log lines; trap kills pipewire/wireplumber/dbus-daemon with KILL. If PipeWire cannot run in this container at all, keep the module (it shows `volume_off` and logs `audio: no pipewire`), test that path, and write `needs replan` with why.
Context: See Shared context. pipewire, wireplumber and wpctl binaries are installed already.
Check: build + tests pass; check-indicators.sh PASSes (all cases); no pipewire/wireplumber/dbus-daemon left.
Notes: done. PipeWire runs fine here. Added `src/audio/{c.h,pipewire_shim.c}` (C shim built by build.zig `addAudio`: default metadata -> default sink node -> Props channelVolumes/mute), `src/audio/{pipewire_client,audio_state}.zig`, `src/loop/audio_source.zig` (new `Sources.audio`), `src/bar/modules/audio.zig`, `Item.audio`, `Bar/BarSet.showAudio`. check-common.sh: `kill_buses` became `kill_daemons` (also SIGKILLs pipewire/wireplumber) plus `record_daemon`; check-indicators.sh got audio + no-PipeWire cases (34 PASS), using `PIPEWIRE_RUNTIME_DIR` so the shell's XDG_RUNTIME_DIR stays sway's. All older checks PASS, 319 tests, no daemons left. `pipewire-devel` added to context.md.

## Stage 6: Tidy and context.md
Model: haiku
Status: done
Do: Run `zig fmt src build.zig tools`, `shellcheck scripts/*.sh`, `zig build test`, and all check scripts (check-config, check-draw, check-mango, check-bar, check-tray, check-indicators, check-headless), each in `timeout`, output to scratch files, only tails read. Check every file under src/ and tools/ is under about 400 lines (`wc -l`); list any that are not in Notes. Update /work/context.md following its own editing rules (present state, short): add a Current state bullet on the loop hookups (`src/loop/`) and one on the indicators (modules, services, system bus opened only when shown, PipeWire for audio, `scripts/check-indicators.sh`); change the roadmap line to "Roadmap tasks 1-15 are done. Next: task 16 (Bar popouts)."; make sure Installed packages lists everything installed in this task. Delete scratch files.
Context: See Shared context. Do not touch other files except this plan's Status/Notes.
Check: all of the above exit 0 / PASS; `grep -n "Next:" /work/context.md` shows the new line; no leftover daemons in `/proc/*/comm`.
Notes: done. zig fmt, shellcheck, build, test (319 pass) and all 7 check scripts PASS (indicators 34 PASS); no file over 400 lines (largest src/bar/bar.zig, 391), so none listed. context.md: Current state gained loop-hookup and indicators bullets, the stale "not built yet" sentence was removed, roadmap line set to tasks 1-15 done / next task 16, and pipewire + wireplumber added to Installed packages. Files: /work/context.md, this plan. No leftover daemons; scratch logs deleted.
