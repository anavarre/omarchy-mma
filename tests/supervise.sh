#!/usr/bin/env bash
# bin/mma-supervise must bound a command in time and, whenever the run is over,
# however it ended, leave nothing it started still running: not a background
# child, not one that ignores SIGTERM, not even when the supervisor itself is
# killed with SIGKILL.
set -u
S="$(dirname "$0")/../bin/mma-supervise"
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
fail=0
check() { [ "$2" = "$3" ] || { echo "FAIL $1: got '$2', want '$3'"; fail=1; }; }
# Wall-clock milliseconds; $SECONDS counts whole seconds, so a 2.1 s run read
# with it can come out as 2 or 3 depending on where in a second it started.
ms() { local t=${EPOCHREALTIME/[.,]/}; echo $((10#$t / 1000)); }
# name, start (ms), at least, at most (ms): how long the run took.
took() { local e=$(( $(ms) - $2 )); [ "$e" -ge "$3" ] && [ "$e" -le "$4" ] || { echo "FAIL $1: took ${e} ms, want $3 to $4"; fail=1; }; }
# A process the test started writes its pid to $d/$1; it must be gone shortly
# after the run is over. Its own cmdline marks it, so a pid reused by anything
# else does not count.
gone() {
  local pid i; pid=$(cat "$d/$1" 2> /dev/null) || { echo "FAIL $1: never started"; fail=1; return; }
  for i in $(seq 50); do
    grep -qa "marker-$1" "/proc/$pid/cmdline" 2> /dev/null || return 0
    sleep 0.05
  done
  echo "FAIL $1: still running"; fail=1
}
# Runs a marked process in the background: a sleep that may ignore SIGTERM.
straggler() { echo "( ${2:-} exec -a marker-$1 sleep 60 ) & echo \$! > $d/$1"; }

bash "$S" 5 1 bash -c 'exit 3'; check status $? 3
check output "$(bash "$S" 5 1 bash -c 'echo hi')" hi
bash "$S" 5 1 /nonexistent 2> /dev/null; check missing $? 127

# A background child outlives a successful command: ended all the same, and the
# output ends with the run rather than with the child.
start=$(ms)
out=$(bash "$S" 5 1 bash -c "$(straggler bg); echo done")
check bg-output "$out" done
took bg-time "$start" 0 900
gone bg

# Past the deadline, SIGTERM: 124.
start=$(ms)
bash "$S" 1 3 bash -c "$(straggler term); wait"; check deadline $? 124
took deadline-time "$start" 1000 1900
gone term

# A command that ignores SIGTERM: SIGKILL after the grace period, 137.
start=$(ms)
bash "$S" 1 1 bash -c "trap '' TERM; $(straggler stubborn "trap '' TERM;"); wait"; check kill $? 137
took kill-time "$start" 2000 2900
gone stubborn

# The supervisor itself killed with SIGKILL: its guard ends the run.
bash "$S" 30 1 bash -c "$(straggler orphan); wait" & sup=$!
for i in $(seq 50); do [ -s "$d/orphan" ] && break; sleep 0.05; done
kill -KILL "$sup"; wait "$sup" 2> /dev/null
gone orphan

bash "$S" 0 1 true 2> /dev/null; check bad-deadline $? 125
bash "$S" 5 1 2> /dev/null; check usage $? 125
# Every run leads a group of its own, which its command joins.
check group "$(bash "$S" 5 1 bash -c 'read -r s < /proc/$$/stat; s=${s##*) }; set -- $s; [ "$3" = "$PPID" ] && echo own')" own
[ $fail -eq 0 ] && echo ok
exit $fail
