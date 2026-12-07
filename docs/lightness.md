# Lightness: memory and idle CPU of `minimal` vs `ryoku`

How light the shell daemon is when nothing happens, measured with
`scripts/measure-lightness.sh`. Roadmap task 35.

## Method

- The daemon starts with one preset (`presets/minimal.conf` or
  `presets/ryoku.conf`) inside the headless rig (`scripts/headless-run.sh`).
  The `ryoku` preset also starts the fakes it needs (`scripts/preset-fakes.sh`).
- A 10 s settle lets start-up work finish, then a 120 s idle window is sampled.
  No input is sent during the window. 120 s holds at least one clock minute tick.
- Recorded per run: PSS and RSS at the start and end of the window, CPU ticks
  used during the window (user + system), context switches during the window
  (counted as wakeups), fd count, thread count and memory growth.
- Each preset is run several times; the table shows the median of each column.
- The script writes one raw line per run to a results file (`-r`); `--table`
  prints the medians. `MEASURE_MAPS=yes` also lists the largest mappings;
  `MEASURE_THREADS=yes` lists thread names.

## Environment

- Container: Fedora, no VM, no `/dev/kvm`.
- Compositor: sway with `WLR_BACKENDS=headless`, run by the rig.
- Build: `zig build -Doptimize=ReleaseSafe` with Zig 0.17.1.
- Command: `sh scripts/measure-lightness.sh -n 1 -r <file> <preset>`, repeated,
  then `sh scripts/measure-lightness.sh --table <file>`.

## Results

Medians, release build, 120 s idle window.

| preset  | runs | PSS MiB | RSS MiB | CPU %  | wakeups / 120 s | wakeups / min | fds | threads | growth KiB |
|---------|------|---------|---------|--------|-----------------|---------------|-----|---------|------------|
| minimal | 4    | 8.4     | 14.0    | 0.000  | 3               | 1.5           | 9   | 1       | -18        |
| ryoku   | 3    | 13.8    | 25.1    | 0.000  | 4               | 2.0           | 31  | 1       | -69        |

Notes on the table:

- `minimal` has 4 recorded runs, not the 3 planned: an earlier measurement loop
  was cut off, and its partial run was kept. All 4 runs agree within 1 MiB PSS.
- `ryoku` CPU is 0 to 1 clock ticks per window in each run (0.008 % in one
  run, 0.000 % in the others). Below the tick resolution.
- Earlier numbers (stage 1, before the fixes in stage 2): `minimal` PSS 9.3 MiB,
  `ryoku` PSS 14.4 MiB, 35 fds, 2 threads. Stage 2 removed PipeWire's realtime
  thread (`module.rt` off) and fds went from 35 to 31.

## What dominates memory

Measured with `MEASURE_MAPS=yes` (summed PSS per mapping, from stage 1):

- `minimal` (about 9 MiB PSS): the binary about 2.0 MiB, stack about 1.3 MiB,
  heap about 1.3 MiB, HarfBuzz about 0.65 MiB, FreeType about 0.4 MiB, the
  NotoSans font about 0.37 MiB, one shm buffer about 0.36 MiB.
- `ryoku` adds about 4.2 MiB of shm buffers (the bar and the other surfaces
  drawn on the CPU) and about 1.7 MiB of heap, for the features the preset turns on.

Nothing large and unexplained is left. The main stack RSS (about 1.4 MiB) is
the one item not looked at closely.

## Wakeups

- Both presets wake about once per minute for the clock tick, and once more
  for the redraw that follows it. That gives 2 wakeups per minute in the
  window. `ryoku` measures 2.0 per minute, which matches. `minimal` measures
  1.5 per minute (3 per window), so its redraw is not seen in every window.
- No other periodic wakeup was found. Stage 1 checked this by comparing
  switches with the clock tick; the `ryoku` features were not bisected one by
  one because nothing unexplained showed up.
- Thread and fd counts are the same during the window as at start (growth
  under 0.1 MiB), so nothing is accumulating while idle.

## Fixes made (stage 2)

- PipeWire's client library ran a realtime-request thread (`module-rt`).
  `src/audio/pipewire_shim.c` now turns off `module.rt`,
  `module.client-node`, `module.client-device`, `module.adapter` and
  `module.session-manager` in the context properties. Only the protocol-native
  and metadata modules are needed. Result: `ryoku` threads 2 to 1, fds 35 to 31,
  PSS 14.4 to 13.9 MiB (stage 2 numbers).

## Budgets for `minimal`

The budgets are for the 20-year-old-laptop goal.

| budget                              | limit        | measured (median) | met |
|-------------------------------------|--------------|-------------------|-----|
| PSS                                 | 25 MiB       | 8.4 MiB           | yes |
| threads beyond the main one         | 0            | 0                 | yes |
| idle CPU                            | 0.1 % of a core | 0.000 %        | yes |
| wakeups per window                  | 2 per minute | 1.5 per minute (3 per 120 s, limit 4) | yes |

All `minimal` budgets are met. `ryoku` has no budget; each of its wakeups has
a named cause (the clock tick and its redraw).

## Comparison with upstream

Upstream Quickshell is not run here, so there are no numbers for it. The
qualitative point: the Zig shell draws into shm on the CPU with no animation
or GPU work, and a module the config leaves out costs no memory, sockets,
timers or threads. Quantitative comparison needs a run of the upstream shell
in the same rig.

## Known limits

- Measured in a container with a headless compositor, not on real hardware.
  Real GPU drivers, real outputs and real fonts can change the numbers.
- One idle window of 120 s per run. Longer windows and runs on several
  minutes would show slow leaks, but none was seen in the growth column.
- The `ryoku` preset depends on fakes for its services (network, bluetooth,
  power, media, tray, keyring, polkit). Real services would add their own
  wakeups, which this measurement does not include.
- Only the daemon is measured, not the bar and popouts being open or in use.
