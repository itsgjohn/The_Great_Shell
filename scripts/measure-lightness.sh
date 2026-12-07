#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Measures how light the daemon is when idle: memory, CPU time and wakeups
# with the `minimal` and the `ryoku` preset, inside the headless rig.
#
# Usage: measure-lightness.sh [-n runs] [-d window_seconds] [-s settle_seconds]
#                             [-r results_file] [preset...]
#        measure-lightness.sh --table results_file
# With no preset, both are measured. Every run appends one raw line to the
# results file; the table shows the median of each column per preset. Use
# `-r` to split a long measurement over several commands, then `--table`.
# MEASURE_MAPS=yes also appends the largest mappings to <results_file>.maps;
# MEASURE_THREADS=yes appends the daemon's thread names to <results_file>.threads.
# Both files get one block per run, headed `# <preset> pid <daemon_pid>`.
# Release build recommended: zig build -Doptimize=ReleaseSafe.
set -eu

default_runs=3
# 120 s holds at least one clock minute tick.
default_window_seconds=120
default_settle_seconds=10
# Time for the private bus, sound server and fakes before the daemon starts.
fake_budget_seconds=20
# Slack after the window before the rig stops the session.
rig_slack_seconds=15
rig_limit_extra_seconds=20
kib_per_mib=1024
# Mappings listed when MEASURE_MAPS=yes.
mapping_lines=8

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
presets_dir=$script_dir/../presets
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"
# shellcheck source=scripts/preset-fakes.sh
. "$script_dir/preset-fakes.sh"

# Usage: status_field pid name   (a number from /proc/pid/status)
status_field() {
	sed -n "s/^$2:[[:space:]]*\([0-9]*\).*/\1/p" "/proc/$1/status"
}

# Usage: pss_kib pid
pss_kib() {
	sed -n 's/^Pss:[[:space:]]*\([0-9]*\).*/\1/p' "/proc/$1/smaps_rollup"
}

# Usage: cpu_ticks pid   (user + system clock ticks used so far)
cpu_ticks() {
	# The command name has no spaces ("ryoku-shell"), so field counting is safe.
	stat_fields=$(cut -d' ' -f14,15 "/proc/$1/stat")
	user_ticks=${stat_fields% *}
	system_ticks=${stat_fields#* }
	echo $((user_ticks + system_ticks))
}

# Usage: fd_count pid
fd_count() {
	find "/proc/$1/fd" -mindepth 1 2>/dev/null | wc -l
}

# Usage: write_largest_mappings pid file
# Writes the mappings with the most Pss (KiB, name), to see what memory is.
write_largest_mappings() {
	awk '/^[0-9a-f]+-[0-9a-f]+ / { name = ($6 == "") ? "[anonymous]" : $6 }
		/^Pss:/ { pss[name] += $2 }
		END { for (name in pss) print pss[name], name }' "/proc/$1/smaps" |
		sort -rn | head -n "$mapping_lines" >>"$2"
}

# Runs inside the rig: fakes for ryoku, the daemon, settle, then the window.
# Reads MEASURE_PRESET, MEASURE_OUT, MEASURE_SETTLE, MEASURE_WINDOW.
measure_session() {
	begin_session
	if [ "$MEASURE_PRESET" = ryoku ]; then
		start_fakes
	fi
	"$shell_binary" daemon 2>"$CHECK_LOG" &
	daemon_pid=$!
	sleep "$MEASURE_SETTLE"
	kill -0 "$daemon_pid" 2>/dev/null || {
		echo "daemon died" >>"$MEASURE_OUT.err"
		return 1
	}
	pss_start=$(pss_kib "$daemon_pid")
	ticks_start=$(cpu_ticks "$daemon_pid")
	voluntary_start=$(status_field "$daemon_pid" voluntary_ctxt_switches)
	forced_start=$(status_field "$daemon_pid" nonvoluntary_ctxt_switches)
	sleep "$MEASURE_WINDOW"
	pss_end=$(pss_kib "$daemon_pid")
	rss_end=$(status_field "$daemon_pid" VmRSS)
	ticks=$(($(cpu_ticks "$daemon_pid") - ticks_start))
	voluntary=$(($(status_field "$daemon_pid" voluntary_ctxt_switches) - voluntary_start))
	forced=$(($(status_field "$daemon_pid" nonvoluntary_ctxt_switches) - forced_start))
	if [ "${MEASURE_MAPS:-}" = yes ]; then
		echo "# $MEASURE_PRESET pid $daemon_pid" >>"$MEASURE_OUT.maps"
		write_largest_mappings "$daemon_pid" "$MEASURE_OUT.maps"
	fi
	if [ "${MEASURE_THREADS:-}" = yes ]; then
		echo "# $MEASURE_PRESET pid $daemon_pid" >>"$MEASURE_OUT.threads"
		cat "/proc/$daemon_pid"/task/*/comm >>"$MEASURE_OUT.threads"
	fi
	# preset pss_start pss_end rss_end ticks voluntary forced fds threads
	echo "$MEASURE_PRESET $pss_start $pss_end $rss_end $ticks $voluntary $forced $(fd_count "$daemon_pid") $(status_field "$daemon_pid" Threads)" >>"$MEASURE_OUT"
}

if [ "${1:-}" = --session ]; then
	measure_session
	exit 0
fi

# Usage: median column preset results_file
median() {
	awk -v preset="$2" -v column="$1" '$1 == preset { print $column }' "$3" | sort -n |
		awk '{ value[NR] = $1 } END { if (NR) print value[int((NR + 1) / 2)]; else print 0 }'
}

# Usage: print_table results_file window_seconds
print_table() {
	clock_ticks=$(getconf CLK_TCK)
	printf '%-8s %5s %8s %8s %9s %8s %8s %6s %4s %7s\n' \
		preset runs 'pss_MiB' 'rss_MiB' 'cpu_%' 'wake' 'wake/min' 'fds' 'thr' 'grow_KiB'
	for preset in minimal ryoku; do
		runs=$(awk -v preset="$preset" '$1 == preset' "$1" | wc -l)
		[ "$runs" -gt 0 ] || continue
		pss_end=$(median 3 "$preset" "$1")
		rss_end=$(median 4 "$preset" "$1")
		ticks=$(median 5 "$preset" "$1")
		voluntary=$(median 6 "$preset" "$1")
		forced=$(median 7 "$preset" "$1")
		fds=$(median 8 "$preset" "$1")
		threads=$(median 9 "$preset" "$1")
		growth=$(awk -v preset="$preset" '$1 == preset { print $3 - $2 }' "$1" | sort -n | awk '{ v[NR] = $1 } END { print v[int((NR + 1) / 2)] }')
		wakes=$((voluntary + forced))
		awk -v preset="$preset" -v runs="$runs" -v pss="$pss_end" -v rss="$rss_end" \
			-v ticks="$ticks" -v hz="$clock_ticks" -v window="$2" -v wakes="$wakes" \
			-v fds="$fds" -v threads="$threads" -v growth="$growth" -v mib="$kib_per_mib" 'BEGIN {
			printf "%-8s %5d %8.1f %8.1f %9.3f %8d %8.1f %6d %4d %7d\n", preset, runs,
				pss / mib, rss / mib, ticks / hz / window * 100, wakes, wakes / (window / 60), fds, threads, growth
		}'
	done
}

# Usage: run_one preset results_file
run_one() {
	run_dir=$work_dir/$1
	mkdir -p "$run_dir/ryoku" "$run_dir/extra"
	cp -f "$presets_dir/$1.conf" "$run_dir/ryoku/shell.conf"
	rig_wait=$((fake_budget_seconds + settle_seconds_arg + window_seconds_arg + rig_slack_seconds))
	rig_limit=$((rig_wait + rig_limit_extra_seconds))
	XDG_CONFIG_HOME=$run_dir XDG_CACHE_HOME=$run_dir/cache XDG_STATE_HOME=$run_dir/state \
		CHECK_DIR=$run_dir/extra CHECK_LOG=$run_dir/daemon.log CHECK_BUS_PIDS=$work_dir/bus.pids \
		MEASURE_PRESET=$1 MEASURE_OUT=$2 MEASURE_SETTLE=$settle_seconds_arg MEASURE_WINDOW=$window_seconds_arg \
		"$script_dir/headless-run.sh" -o "$run_dir/shot.ppm" -w "$rig_wait" -t "$rig_limit" \
		-- "$0" --session >"$run_dir/rig.log" 2>&1 || {
		echo "rig failed for $1" >&2
		tail -n 5 "$run_dir/rig.log" >&2
	}
	kill_recorded_buses
	rm -rf "$run_dir"
}

runs_arg=$default_runs
window_seconds_arg=$default_window_seconds
settle_seconds_arg=$default_settle_seconds
results_file=
presets=
while [ $# -gt 0 ]; do
	case $1 in
	-n) runs_arg=$2; shift 2 ;;
	-d) window_seconds_arg=$2; shift 2 ;;
	-s) settle_seconds_arg=$2; shift 2 ;;
	-r) results_file=$2; shift 2 ;;
	--table)
		print_table "$2" "$window_seconds_arg"
		exit 0
		;;
	minimal | ryoku) presets="$presets $1"; shift ;;
	*)
		echo "Usage: $0 [-n runs] [-d window] [-s settle] [-r results] [minimal|ryoku]... | --table results" >&2
		exit 2
		;;
	esac
done
[ -n "$presets" ] || presets="minimal ryoku"

begin_check lightness
[ -n "$results_file" ] || results_file=$work_dir/results.txt
for preset in $presets; do
	run_number=1
	while [ "$run_number" -le "$runs_arg" ]; do
		run_one "$preset" "$results_file"
		run_number=$((run_number + 1))
	done
done
[ -f "$results_file" ] || {
	echo "no results" >&2
	exit 1
}
print_table "$results_file" "$window_seconds_arg"
